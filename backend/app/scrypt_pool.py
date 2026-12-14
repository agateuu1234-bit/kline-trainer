"""Bounded stdlib scrypt worker pool with fail-fast admission control.

Executes password hashing and verification outside DB transactions/locks using
Python's standard-library ``hashlib.scrypt`` and ``hmac.compare_digest``, backed
by fixed daemon worker threads and a bounded ``collections.deque`` queue.
"""

from __future__ import annotations

import asyncio
import base64
from collections import deque
from dataclasses import dataclass
import hashlib
import hmac
import secrets
import threading
from typing import Any, Optional, Union

SCRYPT_N = 16384
SCRYPT_R = 8
SCRYPT_P = 1
SCRYPT_DKLEN = 32
SCRYPT_MAXMEM = 64 * 1024 * 1024
SCRYPT_SALT_BYTES = 16

_MAX_VERIFIED_N = 65536
_MAX_VERIFIED_R = 32
_MAX_VERIFIED_P = 8

DUMMY_PASSWORD_HASH = (
    "scrypt$n=16384$r=8$p=1$"
    "d3AtYjEtZHVtbXktc2FsdA==$"
    "p9s8cZtZyACBaiZ8UBHXrBM44Nb+jl+fLb+QKrx9u6U="
)


class ScryptPoolSaturatedError(Exception):
    """Raised immediately when bounded scrypt capacity is saturated or shutting down."""


def _wipe_bytearray(buf: Optional[bytearray]) -> None:
    if buf is None:
        return
    for i in range(len(buf)):
        buf[i] = 0
    buf.clear()


def _password_bytes(password: Union[str, bytes, bytearray]) -> Union[bytes, bytearray]:
    if isinstance(password, str):
        return password.encode("utf-8")
    return password


def hash_password_sync(password: Union[str, bytes, bytearray]) -> str:
    """Hash a plaintext password using stdlib scrypt (N=16384, r=8, p=1)."""
    if not isinstance(password, (str, bytes, bytearray)) or not password:
        raise ValueError("password must be a non-empty string or buffer")
    salt = secrets.token_bytes(SCRYPT_SALT_BYTES)
    derived = hashlib.scrypt(
        _password_bytes(password),
        salt=salt,
        n=SCRYPT_N,
        r=SCRYPT_R,
        p=SCRYPT_P,
        maxmem=SCRYPT_MAXMEM,
        dklen=SCRYPT_DKLEN,
    )
    salt_b64 = base64.b64encode(salt).decode("ascii")
    dk_b64 = base64.b64encode(derived).decode("ascii")
    return f"scrypt$n={SCRYPT_N}$r={SCRYPT_R}$p={SCRYPT_P}${salt_b64}${dk_b64}"


def _parse_param(part: str, prefix: str) -> Optional[int]:
    if not part.startswith(prefix):
        return None
    raw = part[len(prefix) :]
    if not raw.isdigit():
        return None
    val = int(raw)
    return val if val > 0 else None


def verify_password_sync(
    password: Union[str, bytes, bytearray], stored_hash: str
) -> bool:
    """Constant-time verification of a password against an encoded scrypt hash."""
    if not isinstance(password, (str, bytes, bytearray)) or not isinstance(stored_hash, str):
        return False
    parts = stored_hash.split("$")
    if len(parts) != 6 or parts[0] != "scrypt":
        return False

    n = _parse_param(parts[1], "n=")
    r = _parse_param(parts[2], "r=")
    p = _parse_param(parts[3], "p=")
    if n is None or r is None or p is None:
        return False
    if n > _MAX_VERIFIED_N or (n & (n - 1)) != 0 or r > _MAX_VERIFIED_R or p > _MAX_VERIFIED_P:
        return False

    try:
        salt = base64.b64decode(parts[4].encode("ascii"), validate=True)
        expected_dk = base64.b64decode(parts[5].encode("ascii"), validate=True)
    except Exception:
        return False

    if len(salt) < 8 or len(expected_dk) != SCRYPT_DKLEN:
        return False

    try:
        derived = hashlib.scrypt(
            _password_bytes(password),
            salt=salt,
            n=n,
            r=r,
            p=p,
            maxmem=SCRYPT_MAXMEM,
            dklen=len(expected_dk),
        )
    except ValueError:
        return False

    return hmac.compare_digest(derived, expected_dk)


@dataclass
class _ScryptJob:
    loop: asyncio.AbstractEventLoop
    future: asyncio.Future[Any]
    op: str
    password_buf: Optional[bytearray]
    stored_hash: Optional[str]
    state: str = "queued"  # queued | running | cancelled | done


def _resolve_future_ok(future: asyncio.Future[Any], value: Any) -> None:
    if not future.done():
        future.set_result(value)


def _resolve_future_err(future: asyncio.Future[Any], exc: BaseException) -> None:
    if not future.done():
        future.set_exception(exc)


class BoundedScryptPool:
    """Fixed-worker scrypt pool with bounded total in-flight admission."""

    def __init__(self, *, max_workers: int = 2, max_inflight: int = 8) -> None:
        if max_workers < 1:
            raise ValueError("max_workers must be >= 1")
        if max_inflight < max_workers:
            raise ValueError("max_inflight must be >= max_workers")

        self.max_workers = max_workers
        self.max_inflight = max_inflight
        self._cond = threading.Condition()
        self._queue: deque[_ScryptJob] = deque()
        self._active_workers = 0
        self._closed = False
        self._workers: list[threading.Thread] = []
        for idx in range(max_workers):
            thread = threading.Thread(
                target=self._worker_loop,
                name=f"wpb1-scrypt-{idx}",
                daemon=True,
            )
            thread.start()
            self._workers.append(thread)

    async def hash_password(self, password: str) -> str:
        result = await self._submit("hash", password, None)
        return str(result)

    async def verify_password(self, password: str, stored_hash: str) -> bool:
        result = await self._submit("verify", password, stored_hash)
        return bool(result)

    async def verify_dummy_password(self, password: str) -> bool:
        """Run a constant-work scrypt verify on a fixed dummy hash to equalize unknown-email timing."""
        await self._submit("verify", password, DUMMY_PASSWORD_HASH)
        return False

    async def _submit(
        self,
        op: str,
        password: str,
        stored_hash: Optional[str],
    ) -> Any:
        loop = asyncio.get_running_loop()
        future: asyncio.Future[Any] = loop.create_future()
        job = _ScryptJob(
            loop=loop,
            future=future,
            op=op,
            password_buf=bytearray(password.encode("utf-8")),
            stored_hash=stored_hash,
        )

        with self._cond:
            if self._closed or (self._active_workers + len(self._queue)) >= self.max_inflight:
                _wipe_bytearray(job.password_buf)
                job.password_buf = None
                job.stored_hash = None
                raise ScryptPoolSaturatedError("scrypt capacity saturated")
            self._queue.append(job)
            self._cond.notify()

        def _on_future_done(done_fut: asyncio.Future[Any]) -> None:
            if done_fut.cancelled():
                self._cancel_queued_job(job)

        future.add_done_callback(_on_future_done)
        try:
            return await future
        except asyncio.CancelledError:
            self._cancel_queued_job(job)
            raise

    def _cancel_queued_job(self, job: _ScryptJob) -> None:
        with self._cond:
            if job.state == "queued":
                try:
                    self._queue.remove(job)
                except ValueError:
                    pass
                job.state = "cancelled"
                _wipe_bytearray(job.password_buf)
                job.password_buf = None
                job.stored_hash = None
                self._cond.notify_all()
            elif job.state == "running":
                # Keep _active_workers accounted until hashlib.scrypt finishes in worker thread.
                job.state = "cancelled"

    def _worker_loop(self) -> None:
        while True:
            with self._cond:
                while not self._queue and not self._closed:
                    self._cond.wait()
                if self._closed and not self._queue:
                    return
                job = self._queue.popleft()
                if job.state != "queued" or job.future.cancelled():
                    job.state = "cancelled"
                    _wipe_bytearray(job.password_buf)
                    job.password_buf = None
                    job.stored_hash = None
                    self._cond.notify_all()
                    continue
                job.state = "running"
                self._active_workers += 1
                op = job.op
                password_buf = job.password_buf
                job.password_buf = None
                stored_hash = job.stored_hash
                job.stored_hash = None

            result: Any = None
            err: Optional[BaseException] = None
            try:
                if op == "hash":
                    result = hash_password_sync(password_buf if password_buf is not None else b"")
                else:
                    result = verify_password_sync(
                        password_buf if password_buf is not None else b"",
                        stored_hash or "",
                    )
            except BaseException as exc:
                err = exc
            finally:
                _wipe_bytearray(password_buf)
                password_buf = None
                stored_hash = None
                with self._cond:
                    self._active_workers -= 1
                    job.state = "done"
                    self._cond.notify_all()

            try:
                if err is not None:
                    job.loop.call_soon_threadsafe(_resolve_future_err, job.future, err)
                else:
                    job.loop.call_soon_threadsafe(_resolve_future_ok, job.future, result)
            except RuntimeError:
                pass

    def shutdown(self, wait: bool = True) -> None:
        """Stop accepting new jobs, fail queued waiters, and optionally join workers."""
        with self._cond:
            self._closed = True
            drained = list(self._queue)
            self._queue.clear()
            for job in drained:
                job.state = "cancelled"
                _wipe_bytearray(job.password_buf)
                job.password_buf = None
                job.stored_hash = None
            self._cond.notify_all()

        for job in drained:
            try:
                job.loop.call_soon_threadsafe(
                    _resolve_future_err,
                    job.future,
                    ScryptPoolSaturatedError("scrypt pool shut down"),
                )
            except RuntimeError:
                pass

        if wait:
            for thread in self._workers:
                thread.join()
