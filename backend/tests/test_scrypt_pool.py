"""Tests for backend.app.scrypt_pool bounded admission & cancellation behavior."""

from __future__ import annotations

import asyncio
import inspect
import threading
import time

import pytest

from app import scrypt_pool
from app.scrypt_pool import (
    DUMMY_PASSWORD_HASH,
    SCRYPT_DKLEN,
    SCRYPT_MAXMEM,
    SCRYPT_N,
    SCRYPT_P,
    SCRYPT_R,
    BoundedScryptPool,
    ScryptPoolSaturatedError,
    hash_password_sync,
    verify_password_sync,
)


def test_hash_and_verify_roundtrip_and_format() -> None:
    hashed = hash_password_sync("correct-horse-battery-staple")
    parts = hashed.split("$")
    assert len(parts) == 6
    assert parts[:4] == ["scrypt", f"n={SCRYPT_N}", f"r={SCRYPT_R}", f"p={SCRYPT_P}"]
    assert verify_password_sync("correct-horse-battery-staple", hashed) is True
    assert verify_password_sync("wrong-password", hashed) is False
    assert verify_password_sync("anything", "not-a-valid-hash") is False
    assert verify_password_sync("anything", "pbkdf2$n=16384$r=8$p=1$aa$bb") is False
    assert verify_password_sync("anything", "scrypt$n=16384$r=8$p=1$!bad!$bb") is False

    # Unique random salt per call
    hashed2 = hash_password_sync("correct-horse-battery-staple")
    assert hashed2 != hashed


def test_pool_does_not_use_threadpoolexecutor_and_enforces_max_inflight(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    src = inspect.getsource(scrypt_pool)
    assert "ThreadPoolExecutor" not in src

    entered = threading.Event()
    release = threading.Event()
    calls: list[tuple[int, int, int, int, int]] = []

    def fake_scrypt(
        password: bytes,
        *,
        salt: bytes,
        n: int,
        r: int,
        p: int,
        maxmem: int = 0,
        dklen: int = 64,
    ) -> bytes:
        calls.append((n, r, p, maxmem, dklen))
        entered.set()
        assert release.wait(timeout=5.0)
        return b"\x11" * dklen

    monkeypatch.setattr(scrypt_pool.hashlib, "scrypt", fake_scrypt)

    async def scenario() -> None:
        pool = BoundedScryptPool(max_workers=1, max_inflight=2)
        try:
            t1 = asyncio.create_task(pool.hash_password("pw-1"))
            await asyncio.to_thread(entered.wait, 5.0)

            # Slot 2 enters pending deque
            t2 = asyncio.create_task(pool.hash_password("pw-2"))
            await asyncio.sleep(0.02)

            # Slot 3 must fail fast with ScryptPoolSaturatedError
            with pytest.raises(ScryptPoolSaturatedError):
                await pool.hash_password("pw-3")

            release.set()
            r1, r2 = await asyncio.gather(t1, t2)
            assert r1.startswith("scrypt$")
            assert r2.startswith("scrypt$")
        finally:
            pool.shutdown(wait=True)

    asyncio.run(scenario())
    assert calls[0] == (SCRYPT_N, SCRYPT_R, SCRYPT_P, SCRYPT_MAXMEM, SCRYPT_DKLEN)


def test_queued_task_cancellation_releases_slot_and_wipes_secret(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    entered = threading.Event()
    release = threading.Event()
    seen_passwords: list[bytes] = []

    def fake_scrypt(
        password: bytes | bytearray,
        *,
        salt: bytes,
        n: int,
        r: int,
        p: int,
        maxmem: int = 0,
        dklen: int = 64,
    ) -> bytes:
        raw = bytes(password)
        seen_passwords.append(raw)
        if raw == b"pw-1":
            entered.set()
            assert release.wait(timeout=5.0)
        return b"\x22" * dklen

    monkeypatch.setattr(scrypt_pool.hashlib, "scrypt", fake_scrypt)

    async def scenario() -> None:
        pool = BoundedScryptPool(max_workers=1, max_inflight=2)
        try:
            t1 = asyncio.create_task(pool.hash_password("pw-1"))
            await asyncio.to_thread(entered.wait, 5.0)

            t2 = asyncio.create_task(pool.hash_password("pw-2-secret"))
            await asyncio.sleep(0.02)
            assert len(pool._queue) == 1
            queued_job = pool._queue[0]
            buf_ref = queued_job.password_buf
            assert buf_ref == bytearray(b"pw-2-secret")

            t2.cancel()
            with pytest.raises(asyncio.CancelledError):
                await t2

            # Synchronously removed from queue and secret buffer wiped
            assert len(pool._queue) == 0
            assert queued_job.password_buf is None
            assert buf_ref is not None and len(buf_ref) == 0

            # Freed queued slot accepts a new task immediately
            t3 = asyncio.create_task(pool.hash_password("pw-3"))
            await asyncio.sleep(0.02)
            with pytest.raises(ScryptPoolSaturatedError):
                await pool.hash_password("pw-4")

            release.set()
            await asyncio.gather(t1, t3)
        finally:
            pool.shutdown(wait=True)

    asyncio.run(scenario())
    assert b"pw-2-secret" not in seen_passwords
    assert b"pw-3" in seen_passwords


def test_running_task_cancellation_retains_slot_until_worker_finishes(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    entered = threading.Event()
    release = threading.Event()

    def fake_scrypt(
        password: bytes,
        *,
        salt: bytes,
        n: int,
        r: int,
        p: int,
        maxmem: int = 0,
        dklen: int = 64,
    ) -> bytes:
        if password == b"pw-1":
            entered.set()
            assert release.wait(timeout=5.0)
        return b"\x33" * dklen

    monkeypatch.setattr(scrypt_pool.hashlib, "scrypt", fake_scrypt)

    async def scenario() -> None:
        pool = BoundedScryptPool(max_workers=1, max_inflight=1)
        try:
            t1 = asyncio.create_task(pool.hash_password("pw-1"))
            await asyncio.to_thread(entered.wait, 5.0)

            t1.cancel()
            with pytest.raises(asyncio.CancelledError):
                await t1

            # Running worker has NOT finished yet: slot MUST still be occupied
            with pytest.raises(ScryptPoolSaturatedError):
                await pool.hash_password("pw-2")

            release.set()
            for _ in range(50):
                try:
                    res = await pool.hash_password("pw-2")
                    assert res.startswith("scrypt$")
                    break
                except ScryptPoolSaturatedError:
                    await asyncio.sleep(0.01)
            else:
                pytest.fail("Running slot never cleared after worker finished")
        finally:
            pool.shutdown(wait=True)

    asyncio.run(scenario())


def test_shutdown_rejects_pending_jobs(monkeypatch: pytest.MonkeyPatch) -> None:
    entered = threading.Event()
    release = threading.Event()

    def fake_scrypt(
        password: bytes,
        *,
        salt: bytes,
        n: int,
        r: int,
        p: int,
        maxmem: int = 0,
        dklen: int = 64,
    ) -> bytes:
        entered.set()
        release.wait(timeout=5.0)
        return b"\x44" * dklen

    monkeypatch.setattr(scrypt_pool.hashlib, "scrypt", fake_scrypt)

    async def scenario() -> None:
        pool = BoundedScryptPool(max_workers=1, max_inflight=2)
        t1 = asyncio.create_task(pool.hash_password("pw-1"))
        await asyncio.to_thread(entered.wait, 5.0)
        t2 = asyncio.create_task(pool.hash_password("pw-2"))
        await asyncio.sleep(0.02)

        pool.shutdown(wait=False)
        release.set()
        await asyncio.to_thread(pool.shutdown, True)

        await t1
        with pytest.raises(ScryptPoolSaturatedError):
            await t2
        with pytest.raises(ScryptPoolSaturatedError):
            await pool.hash_password("pw-3")

    asyncio.run(scenario())


def test_verify_dummy_password_runs_full_scrypt_and_returns_false() -> None:
    assert DUMMY_PASSWORD_HASH.startswith("scrypt$n=16384$r=8$p=1$")

    async def scenario() -> None:
        pool = BoundedScryptPool(max_workers=1, max_inflight=2)
        try:
            assert await pool.verify_dummy_password("not-a-user-pw") is False
            assert await pool.verify_dummy_password("__dummy_wp_b1_password__") is False
        finally:
            pool.shutdown(wait=True)

    asyncio.run(scenario())


def test_queued_cancellation_before_claim_wipes_buffer_and_skips_scrypt(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    entered = threading.Event()
    release = threading.Event()
    seen_passwords: list[bytes] = []

    def fake_scrypt(
        password: bytes | bytearray,
        *,
        salt: bytes,
        n: int,
        r: int,
        p: int,
        maxmem: int = 0,
        dklen: int = 64,
    ) -> bytes:
        raw = bytes(password)
        seen_passwords.append(raw)
        if raw == b"pw-blocking":
            entered.set()
            assert release.wait(timeout=5.0)
        return b"\x55" * dklen

    monkeypatch.setattr(scrypt_pool.hashlib, "scrypt", fake_scrypt)

    async def scenario() -> None:
        pool = BoundedScryptPool(max_workers=1, max_inflight=2)
        try:
            t1 = asyncio.create_task(pool.hash_password("pw-blocking"))
            await asyncio.to_thread(entered.wait, 5.0)

            t2 = asyncio.create_task(pool.hash_password("pw-cancelled-secret"))
            await asyncio.sleep(0.02)

            with pool._cond:
                assert len(pool._queue) == 1
                queued_job = pool._queue[0]
                buf_ref = queued_job.password_buf
                assert buf_ref == bytearray(b"pw-cancelled-secret")

            # Simulate worker wake race: mark future cancelled BEFORE done callback runs,
            # then release the blocked worker and poll synchronously without yielding to the event loop
            # so Future.add_done_callback cannot execute until the worker itself clears the job.
            queued_job.future.cancel()
            with pool._cond:
                pool._cond.notify_all()
            release.set()

            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline:
                with pool._cond:
                    if not pool._queue and queued_job.state == "cancelled":
                        break
                time.sleep(0.005)
            assert queued_job.state == "cancelled"
            assert len(pool._queue) == 0
            assert buf_ref is not None and len(buf_ref) == 0

            await t1
            with pytest.raises(asyncio.CancelledError):
                await t2

            assert seen_passwords == [b"pw-blocking"]
        finally:
            pool.shutdown(wait=True)

    asyncio.run(scenario())
