# backend/tests/test_scheduler_modes.py
"""B4 scheduler dual-mode (full vs reclaim_only) and fail-closed startup tests."""
from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
from uuid import UUID

import pytest

from app.lease_repo import InMemoryLeaseRepository, MetaRow, UserLeaseState

NOW = datetime(2026, 6, 1, 12, 0, 0, tzinfo=timezone.utc)
PAST = NOW - timedelta(minutes=5)
LID = UUID("6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d")


def _install_fake_asyncpg(
    monkeypatch,
    closed: dict,
    *,
    lock_result: bool = True,
    schema_ready: bool = True,
    missing_tables: tuple[str, ...] = (),
    create_calls: dict | None = None,
    unlock_calls: dict | None = None,
):
    import sys
    import types

    class _FakeTx:
        async def __aenter__(self):
            return self

        async def __aexit__(self, *a):
            return False

    class _FakeConn:
        def transaction(self):
            return _FakeTx()

        async def fetchval(self, q, *a):
            if "to_regclass" in q:
                if not schema_ready:
                    return False if "IS NOT NULL" in q else None
                for missing in missing_tables:
                    if missing in q:
                        return False if "IS NOT NULL" in q else None
                if "IS NOT NULL" in q:
                    return True
                return "public.user_training_sets"
            return lock_result

        async def fetch(self, q, *a):
            return []

        async def execute(self, q, *a):
            if unlock_calls is not None and "pg_advisory_unlock" in q:
                unlock_calls["n"] += 1
            return "OK"

    class _AcquireCtx:
        def __init__(self, conn):
            self._conn = conn

        async def _get(self):
            return self._conn

        def __await__(self):
            return self._get().__await__()

        async def __aenter__(self):
            return self._conn

        async def __aexit__(self, *a):
            return False

    class _FakePool:
        def acquire(self):
            return _AcquireCtx(_FakeConn())

        async def release(self, conn):
            return None

        async def close(self):
            closed["pool"] = True

    fake = types.ModuleType("asyncpg")

    async def create_pool(dsn):
        if create_calls is not None:
            create_calls["n"] += 1
        return _FakePool()

    fake.create_pool = create_pool
    monkeypatch.setitem(sys.modules, "asyncpg", fake)


def test_resolve_scheduler_settings_defaults_and_validation(monkeypatch):
    from app.scheduler_main import resolve_scheduler_settings

    monkeypatch.delenv("STORAGE_BACKEND", raising=False)
    monkeypatch.delenv("SCHEDULER_MODE", raising=False)
    monkeypatch.delenv("LEASE_RECLAIM_INTERVAL_SECONDS", raising=False)
    assert resolve_scheduler_settings() == ("local", "full", 60)

    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    assert resolve_scheduler_settings() == ("s3", "reclaim_only", 60)

    monkeypatch.setenv("STORAGE_BACKEND", "local")
    monkeypatch.setenv("SCHEDULER_MODE", "reclaim_only")
    monkeypatch.setenv("LEASE_RECLAIM_INTERVAL_SECONDS", "15")
    assert resolve_scheduler_settings() == ("local", "reclaim_only", 15)

    monkeypatch.setenv("STORAGE_BACKEND", "gcs")
    with pytest.raises(ValueError, match="STORAGE_BACKEND"):
        resolve_scheduler_settings()

    monkeypatch.setenv("STORAGE_BACKEND", "local")
    monkeypatch.setenv("SCHEDULER_MODE", "bogus")
    with pytest.raises(ValueError, match="SCHEDULER_MODE"):
        resolve_scheduler_settings()

    monkeypatch.setenv("SCHEDULER_MODE", "reclaim_only")
    monkeypatch.setenv("LEASE_RECLAIM_INTERVAL_SECONDS", "0")
    with pytest.raises(ValueError, match="LEASE_RECLAIM_INTERVAL_SECONDS"):
        resolve_scheduler_settings()


def test_s3_plus_full_fails_closed_at_startup(monkeypatch):
    import app.scheduler_main as sm

    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.setenv("SCHEDULER_MODE", "full")
    monkeypatch.setenv("TRAINING_SETS_DIR", "/tmp/ts")

    closed = {"pool": False}
    create_calls = {"n": 0}
    _install_fake_asyncpg(monkeypatch, closed, create_calls=create_calls)

    with pytest.raises(SystemExit, match="reclaim_only"):
        sm.main()
    assert create_calls["n"] == 0

    with pytest.raises(RuntimeError, match="reclaim_only"):
        asyncio.run(sm.run_scheduler_process("postgres://x", "/tmp/ts"))
    assert create_calls["n"] == 0


def test_reclaim_only_runs_without_training_sets_dir_or_generate_batch(monkeypatch):
    pytest.importorskip("apscheduler")
    import app.scheduler as sched_mod
    import app.scheduler_main as sm

    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.delenv("SCHEDULER_MODE", raising=False)
    monkeypatch.delenv("TRAINING_SETS_DIR", raising=False)
    monkeypatch.setenv("LEASE_RECLAIM_INTERVAL_SECONDS", "30")

    closed = {"pool": False}
    _install_fake_asyncpg(monkeypatch, closed)

    gen_calls = {"n": 0}
    full_calls = {"n": 0}
    reclaim_calls: list[int] = []

    def _forbidden_generate_batch(*a, **k):
        gen_calls["n"] += 1
        raise AssertionError("build_generate_batch must never run in reclaim_only mode")

    def _forbidden_full_scheduler(*a, **k):
        full_calls["n"] += 1
        raise AssertionError("start_b4_scheduler must never run in reclaim_only mode")

    orig_start_reclaim = sched_mod.start_reclaim_scheduler

    def _spy_start_reclaim(repo, *, interval_seconds):
        reclaim_calls.append(interval_seconds)
        return orig_start_reclaim(repo, interval_seconds=interval_seconds)

    monkeypatch.setattr(sched_mod, "build_generate_batch", _forbidden_generate_batch)
    monkeypatch.setattr(sched_mod, "start_b4_scheduler", _forbidden_full_scheduler)
    monkeypatch.setattr(sched_mod, "start_reclaim_scheduler", _spy_start_reclaim)

    async def block():
        return

    # 即使不传 output_dir 且不设 TRAINING_SETS_DIR，reclaim_only 仍正常启动与退出
    asyncio.run(sm.run_scheduler_process("postgres://x", None, block=block))
    assert reclaim_calls == [30]
    assert gen_calls["n"] == 0
    assert full_calls["n"] == 0
    assert closed["pool"] is True

    # main() 也必须放行无 TRAINING_SETS_DIR（甚至含相对路径）且走 reclaim_only
    monkeypatch.setenv("TRAINING_SETS_DIR", "relative/ignored")
    ran = {"called": False}

    async def fake_run(dsn, output_dir, **kwargs):
        ran["called"] = True
        assert dsn == "postgres://x"
        assert output_dir is None

    monkeypatch.setattr(sm, "run_scheduler_process", fake_run)
    sm.main()
    assert ran["called"] is True


def test_build_reclaim_scheduler_triggers_rollback_without_count_unsent(caplog):
    pytest.importorskip("apscheduler")
    import logging

    from app.scheduler import build_reclaim_scheduler

    class _ReclaimSpyRepo:
        def __init__(self):
            self.rollback_calls = 0

        async def rollback_expired(self, now):
            self.rollback_calls += 1
            return [1, 2]

        async def count_unsent(self, *a, **k):
            raise AssertionError("count_unsent must not be called in reclaim_only")

    repo = _ReclaimSpyRepo()
    sched = build_reclaim_scheduler(repo, interval_seconds=45)
    job = sched.get_job("b4_reclaim_sweep")
    assert job is not None
    assert "interval" in repr(job.trigger).lower()
    assert job.max_instances == 1
    assert job.coalesce is True
    assert job.next_run_time is not None

    asyncio.run(job.func())
    assert repo.rollback_calls == 1

    class _BoomReclaimRepo:
        async def rollback_expired(self, now):
            raise RuntimeError("transient error")

    boom_sched = build_reclaim_scheduler(_BoomReclaimRepo(), interval_seconds=45)
    boom_job = boom_sched.get_job("b4_reclaim_sweep")
    with caplog.at_level(logging.ERROR, logger="app.scheduler"):
        asyncio.run(boom_job.func())
    assert "reclaim_only sweep failed" in caplog.text


def test_start_reclaim_scheduler_runs_startup_and_periodic_rollback():
    pytest.importorskip("apscheduler")
    from app.scheduler import start_reclaim_scheduler

    repo = InMemoryLeaseRepository(
        rows=[
            MetaRow(
                id=1,
                stock_code="600519",
                stock_name="贵州茅台",
                filename="1.zip",
                schema_version=3,
                content_hash="deadbeef",
                status="unsent",
                lease_id=None,
                lease_expires_at=None,
                file_path="1.zip",
            )
        ],
        leases=[
            UserLeaseState(
                user_id="user_a",
                training_set_id=1,
                status="reserved",
                lease_id=LID,
                leased_at=PAST - timedelta(minutes=10),
                lease_expires_at=PAST,
            )
        ],
    )

    async def _run():
        sched = start_reclaim_scheduler(repo, interval_seconds=1)
        try:
            assert sched.running is True
            for _ in range(40):
                if repo.get_user_lease(1, user_id="user_a") is None:
                    break
                await asyncio.sleep(0.05)
            assert repo.get_user_lease(1, user_id="user_a") is None
        finally:
            sched.shutdown(wait=False)

    asyncio.run(_run())


def test_reclaim_only_fails_closed_when_0007_schema_missing(monkeypatch):
    import app.scheduler_main as sm

    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.delenv("SCHEDULER_MODE", raising=False)
    closed = {"pool": False}
    _install_fake_asyncpg(monkeypatch, closed, schema_ready=False)

    with pytest.raises(RuntimeError, match="user_training_sets"):
        asyncio.run(sm.run_scheduler_process("postgres://x", None))
    assert closed["pool"] is True


@pytest.mark.parametrize(
    "missing_table",
    ["apple_auth_challenges", "apple_revocation_outbox"],
)
def test_scheduler_fails_closed_when_0009_apple_tables_missing(monkeypatch, missing_table):
    import app.scheduler_main as sm

    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.delenv("SCHEDULER_MODE", raising=False)
    closed = {"pool": False}
    unlock_calls = {"n": 0}
    _install_fake_asyncpg(
        monkeypatch,
        closed,
        missing_tables=(missing_table,),
        unlock_calls=unlock_calls,
    )

    async def _quick_block():
        return

    with pytest.raises(RuntimeError, match=missing_table):
        asyncio.run(sm.run_scheduler_process("postgres://x", None, block=_quick_block))
    assert unlock_calls["n"] == 1
    assert closed["pool"] is True


@pytest.mark.parametrize("mode", ["full", "reclaim_only"])
def test_scheduler_spawns_supervised_outbox_worker_in_both_modes(monkeypatch, tmp_path, mode):
    pytest.importorskip("apscheduler")
    import app.scheduler as sched_mod
    import app.scheduler_main as sm

    monkeypatch.setenv("STORAGE_BACKEND", "local")
    monkeypatch.setenv("SCHEDULER_MODE", mode)
    monkeypatch.delenv("APPLE_AUTH_ENABLED", raising=False)

    closed = {"pool": False}
    unlock_calls = {"n": 0}
    _install_fake_asyncpg(monkeypatch, closed, unlock_calls=unlock_calls)

    worker_started = {"called": False, "enabled": None}

    class _FakeSched:
        def shutdown(self, wait=False):
            return None

    monkeypatch.setattr(sched_mod, "build_generate_batch", lambda *a, **k: None)
    monkeypatch.setattr(sched_mod, "start_b4_scheduler", lambda *a, **k: _FakeSched())
    monkeypatch.setattr(sched_mod, "start_reclaim_scheduler", lambda *a, **k: _FakeSched())

    async def _fake_worker(repo, service, **kwargs):
        worker_started["called"] = True
        worker_started["enabled"] = kwargs.get("enabled")
        await asyncio.sleep(5)

    monkeypatch.setattr(sm, "run_apple_outbox_worker", _fake_worker, raising=False)

    async def _block():
        for _ in range(40):
            if worker_started["called"]:
                return
            await asyncio.sleep(0.01)

    output_dir = str(tmp_path) if mode == "full" else None
    asyncio.run(sm.run_scheduler_process("postgres://x", output_dir, block=_block))
    assert worker_started["called"] is True
    assert worker_started["enabled"] is False
    assert unlock_calls["n"] == 1
    assert closed["pool"] is True


def test_scheduler_surfaces_outbox_worker_crash_and_cleans_up(monkeypatch):
    pytest.importorskip("apscheduler")
    import app.scheduler as sched_mod
    import app.scheduler_main as sm

    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.delenv("SCHEDULER_MODE", raising=False)
    closed = {"pool": False}
    unlock_calls = {"n": 0}
    shut_down = {"n": 0}
    _install_fake_asyncpg(monkeypatch, closed, unlock_calls=unlock_calls)

    class _SpySched:
        def shutdown(self, wait=False):
            shut_down["n"] += 1

    monkeypatch.setattr(sched_mod, "start_reclaim_scheduler", lambda *a, **k: _SpySched())

    async def _crashing_worker(*a, **k):
        await asyncio.sleep(0.01)
        raise RuntimeError("boom outbox worker")

    monkeypatch.setattr(sm, "run_apple_outbox_worker", _crashing_worker, raising=False)

    async def _bounded_wait():
        # Bounded ceiling avoids hanging if supervision is broken while remaining >> 0.01s crash delay
        await asyncio.sleep(1.5)

    with pytest.raises(RuntimeError, match="boom outbox worker"):
        asyncio.run(sm.run_scheduler_process("postgres://x", None, block=_bounded_wait))

    assert shut_down["n"] == 1
    assert unlock_calls["n"] == 1
    assert closed["pool"] is True


def test_scheduler_bounds_outbox_worker_drain_timeout_and_still_closes_pool(monkeypatch):
    pytest.importorskip("apscheduler")
    import app.scheduler as sched_mod
    import app.scheduler_main as sm

    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.setenv("APPLE_HTTP_TIMEOUT_SECONDS", "1")
    monkeypatch.setenv("APPLE_REVOCATION_LEASE_SECONDS", "15")

    closed = {"pool": False}
    unlock_calls = {"n": 0}
    _install_fake_asyncpg(monkeypatch, closed, unlock_calls=unlock_calls)

    class _DummySched:
        def shutdown(self, wait=False):
            return None

    monkeypatch.setattr(sched_mod, "start_reclaim_scheduler", lambda *a, **k: _DummySched())

    async def _unresponsive_worker(*a, **k):
        while True:
            try:
                await asyncio.sleep(10)
            except asyncio.CancelledError:
                # Simulate misbehaving cleanup that tries to hang briefly beyond drain budget
                await asyncio.sleep(10)

    monkeypatch.setattr(sm, "run_apple_outbox_worker", _unresponsive_worker, raising=False)

    drain_waits: list[float] = []
    orig_wait_for = asyncio.wait_for

    async def _spy_wait_for(aw, timeout):
        drain_waits.append(timeout)
        # Shrink actual test sleep timeout to keep unit suite fast while verifying passed timeout
        return await orig_wait_for(aw, timeout=0.05)

    monkeypatch.setattr(sm.asyncio, "wait_for", _spy_wait_for)

    async def _quick_block():
        await asyncio.sleep(0.01)

    asyncio.run(sm.run_scheduler_process("postgres://x", None, block=_quick_block))
    assert drain_waits == [3.0]
    assert unlock_calls["n"] == 1
    assert closed["pool"] is True
