# backend/tests/test_scheduler.py
"""B4 repo 扩展 + run_sweep + build_scheduler + adapter host 测试（本地跑）。"""
from __future__ import annotations

import asyncio
import errno
import os
from datetime import datetime, timedelta, timezone
from uuid import UUID

import pytest

from app.lease_logic import DEFAULT_TENANT_ID
from app.lease_repo import InMemoryLeaseRepository, MetaRow, UserLeaseState

NOW = datetime(2026, 5, 30, 12, 0, 0, tzinfo=timezone.utc)
PAST = NOW - timedelta(minutes=5)
FUTURE = NOW + timedelta(minutes=5)
LID = UUID("6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d")


def _meta(id, status="unsent", lease_id=None, exp=None, reserved_at=None):
    return MetaRow(id=id, stock_code="600519", stock_name="贵州茅台",
                   filename=f"{id}.zip", schema_version=1, content_hash="deadbeef",
                   status=status, lease_id=lease_id, lease_expires_at=exp,
                   file_path=f"/tmp/{id}.zip", reserved_at=reserved_at)


def _lease(user_id, ts_id, status, lease_id=LID, exp=FUTURE, leased_at=NOW):
    return UserLeaseState(
        user_id=user_id,
        training_set_id=ts_id,
        status=status,
        lease_id=lease_id,
        leased_at=leased_at,
        lease_expires_at=exp,
    )


def test_inmemory_count_unsent():
    repo = InMemoryLeaseRepository(
        rows=[_meta(1), _meta(2), _meta(3)],
        leases=[_lease(DEFAULT_TENANT_ID, 3, "reserved", LID, FUTURE, NOW)],
    )
    assert asyncio.run(repo.count_unsent(NOW)) == 2


def test_inmemory_rollback_expired_deletes_expired_user_leases():
    repo = InMemoryLeaseRepository(
        rows=[_meta(1), _meta(2)],
        leases=[
            _lease(DEFAULT_TENANT_ID, 1, "reserved", LID, PAST, NOW),
            _lease("user_b", 2, "reserved", LID, FUTURE, NOW),
        ],
    )
    rolled = asyncio.run(repo.rollback_expired(NOW))
    assert rolled == [1]
    assert repo.get_user_lease(1, user_id=DEFAULT_TENANT_ID) is None
    r2 = repo.get_user_lease(2, user_id="user_b")
    assert r2 is not None and r2.status == "reserved" and r2.lease_id == LID


def test_inmemory_rollback_five_expired():
    # 验收场景 A：跨租户 5 条过期 reserved → 全删除，count_unsent 恢复为 5
    repo = InMemoryLeaseRepository(
        rows=[_meta(i) for i in range(1, 6)],
        leases=[
            _lease(DEFAULT_TENANT_ID, 1, "reserved", LID, PAST, NOW),
            _lease(DEFAULT_TENANT_ID, 2, "reserved", LID, PAST, NOW),
            _lease("user_a", 3, "reserved", LID, PAST, NOW),
            _lease("user_b", 4, "reserved", LID, PAST, NOW),
            _lease("user_b", 5, "reserved", LID, PAST, NOW),
        ],
    )
    assert sorted(asyncio.run(repo.rollback_expired(NOW))) == [1, 2, 3, 4, 5]
    assert repo._leases == {}
    assert asyncio.run(repo.count_unsent(NOW)) == 5


def _spy_generate_batch():
    calls = []

    async def gen(n):
        calls.append(n)
        return n

    return gen, calls


def test_run_sweep_replenish_30_to_70():
    # 验收场景 B：unsent=30 (<=40) → 请求生成 70 → generated 70
    from app.scheduler import run_sweep
    repo = InMemoryLeaseRepository(rows=[_meta(i, "unsent") for i in range(1, 31)])
    gen, calls = _spy_generate_batch()
    result = asyncio.run(run_sweep(repo, NOW, gen))
    assert result.rolled_back == []
    assert result.deficit == 70
    assert result.generated == 70
    assert calls == [70]


def test_run_sweep_rollback_then_deficit_combined():
    # D4：30 unsent + 5 过期 reserved → 回滚后 35 (<=40) → deficit 65
    from app.scheduler import run_sweep
    rows = [_meta(i, "unsent") for i in range(1, 31)]
    rows += [_meta(i, "reserved", LID, PAST, NOW) for i in range(31, 36)]
    repo = InMemoryLeaseRepository(rows=rows)
    gen, calls = _spy_generate_batch()
    result = asyncio.run(run_sweep(repo, NOW, gen))
    assert result.rolled_back == [31, 32, 33, 34, 35]
    assert result.deficit == 65
    assert result.generated == 65
    assert calls == [65]


def test_run_sweep_rollback_pushes_over_threshold_skips_generate():
    # D4 后果：38 unsent + 5 过期 → 回滚后 43 (>40) → 不补
    from app.scheduler import run_sweep
    rows = [_meta(i, "unsent") for i in range(1, 39)]
    rows += [_meta(i, "reserved", LID, PAST, NOW) for i in range(39, 44)]
    repo = InMemoryLeaseRepository(rows=rows)
    gen, calls = _spy_generate_batch()
    result = asyncio.run(run_sweep(repo, NOW, gen))
    assert len(result.rolled_back) == 5
    assert result.deficit == 0
    assert result.generated == 0
    assert calls == []


def test_run_sweep_generated_can_be_less_than_deficit():
    from app.scheduler import run_sweep
    repo = InMemoryLeaseRepository(rows=[_meta(i, "unsent") for i in range(1, 31)])

    async def short_gen(n):
        return n - 10

    result = asyncio.run(run_sweep(repo, NOW, short_gen))
    assert result.deficit == 70
    assert result.generated == 60


def test_run_sweep_until_target_retries_partial():
    # D16：首轮只补一半 → 仍 degraded → 同进程重试补剩余 → 达标
    from app.scheduler import run_sweep_until_target
    repo = InMemoryLeaseRepository(rows=[_meta(i, "unsent") for i in range(1, 31)])  # 30 unsent
    calls = []

    async def gen(n):
        calls.append(n)
        added = n // 2 if len(calls) == 1 else n     # 首轮只补一半（模拟 skip）
        base = max((r.id for r in repo._rows), default=0)
        for k in range(added):
            repo._rows.append(_meta(base + 1 + k, "unsent"))
        return added

    result = asyncio.run(run_sweep_until_target(repo, NOW, gen))
    assert calls[0] == 70                       # 首轮请求 100-30
    assert len(calls) >= 2                       # 触发重试
    assert asyncio.run(repo.count_unsent(NOW)) == 100
    assert result.deficit == 0                   # 最终库存达 target（基于实际 count）
    assert result.generated == 70                # 累计实际生成


def test_run_sweep_until_target_exhausts_attempts():
    # D16：B2 始终生成不出（skip 耗尽）→ 重试耗尽仍 degraded
    from app.scheduler import run_sweep_until_target, sweep_is_degraded
    repo = InMemoryLeaseRepository(rows=[_meta(i, "unsent") for i in range(1, 31)])

    async def gen(n):
        return 0

    result = asyncio.run(run_sweep_until_target(repo, NOW, gen, max_attempts=3))
    assert sweep_is_degraded(result) is True
    assert result.deficit == 70                  # 最终仍缺 70（基于实际 count）
    assert result.generated == 0


def test_run_sweep_until_target_rechecks_actual_count_not_generated():
    # codex branch-diff R2-F1：并发 /meta reserve 偷走生成的 unsent 时，按实际 count 继续补，
    # 不因 generated 累计已 >= 初始 deficit 就早退（旧逻辑会停在 65 不到 100）
    from app.scheduler import run_sweep_until_target
    repo = InMemoryLeaseRepository(rows=[_meta(i, "unsent") for i in range(1, 31)])  # 30 unsent
    state = {"steal": True}
    calls = []

    async def gen(n):
        calls.append(n)
        base = max((r.id for r in repo._rows), default=0)
        for k in range(n):
            repo._rows.append(_meta(base + 1 + k, "unsent"))
        if state["steal"]:                       # 首轮生成后模拟并发 reserve 偷走一半
            state["steal"] = False
            await repo.reserve_meta(n // 2, LID, FUTURE, NOW, user_id="concurrent_user")
        return n

    result = asyncio.run(run_sweep_until_target(repo, NOW, gen, max_attempts=5))
    assert len(calls) >= 2                        # 首轮 generated=70>=deficit70 但被偷走 → 仍按实际 count 重试
    assert asyncio.run(repo.count_unsent(NOW)) >= 100
    assert result.deficit == 0                    # 最终按实际库存达 target


def test_build_scheduler_cron_and_reentrancy_guard():
    pytest.importorskip("apscheduler")
    from app.scheduler import build_scheduler
    repo = InMemoryLeaseRepository()

    async def gen(n):
        return 0

    # build_scheduler 返回未 start 的 scheduler；未 start 无需 shutdown
    # （codex R3-F2：APScheduler 3.x 对未启动 scheduler shutdown 抛 SchedulerNotRunningError）。
    # 未 start 时 add_job 进 _pending_jobs，get_job/get_jobs 仍可读到 pending job 及其属性。
    sched = build_scheduler(repo, gen)
    job = sched.get_job("b4_daily_sweep")
    assert job is not None
    r = repr(job.trigger)
    assert "hour='5'" in r and "minute='0'" in r and "Asia/Shanghai" in r
    # D11 同进程重入保护 + misfire 宽限（codex R7-F3）
    assert job.max_instances == 1
    assert job.coalesce is True
    assert job.misfire_grace_time == 3600
    assert job.next_run_time is not None   # codex branch-diff R2-F2：启动即首跑一次已配置


def test_sweep_is_degraded_flags_partial():
    # codex R4-F2 / branch-diff R2-F1：基于剩余缺口（deficit>0 = 最终仍未达 target）判 degraded
    from app.scheduler import SweepResult, sweep_is_degraded
    assert sweep_is_degraded(SweepResult([], 10, 60)) is True    # 剩余缺口 10 → degraded
    assert sweep_is_degraded(SweepResult([], 0, 70)) is False    # 剩余 0 → 达标
    assert sweep_is_degraded(SweepResult([], 0, 0)) is False     # 未触发补足 → 达标


def _fake_pool(lock_ok: bool = True):
    class _FakeConn:
        # Plan 2b：_gen 现在先抢 B2_GENERATION_LOCK_KEY（codex PF2-R5-F2）
        async def fetchval(self, q, *a):
            assert "pg_try_advisory_lock" in q
            return lock_ok

        async def execute(self, q, *a):
            return "ok"

    class _FakeAcq:
        async def __aenter__(self):
            return _FakeConn()

        async def __aexit__(self, *a):
            return False

    class _FakePool:
        def acquire(self):
            return _FakeAcq()

    return _FakePool()


def test_build_generate_batch_adapts_b2_to_count(monkeypatch, tmp_path):
    # D5：把 B2 generate_batch(conn,target_count,output_dir,rng)->list 适配成 (n)->int
    import generate_training_sets as gts

    async def fake_gb(conn, target_count, output_dir, rng):
        return [object()] * target_count          # 模拟生成 target_count 个

    monkeypatch.setattr(gts, "generate_batch", fake_gb)
    from app.scheduler import build_generate_batch
    gen = build_generate_batch(_fake_pool(), str(tmp_path / "ts_out"))
    assert asyncio.run(gen(70)) == 70


def test_build_generate_batch_creates_output_dir(monkeypatch, tmp_path):
    # F1：首次部署输出目录不存在时，adapter 必须先建目录
    import generate_training_sets as gts

    async def fake_gb(conn, target_count, output_dir, rng):
        assert output_dir.exists()
        return [object()] * target_count

    monkeypatch.setattr(gts, "generate_batch", fake_gb)
    target = tmp_path / "nested" / "ts_out"
    assert not target.exists()
    from app.scheduler import build_generate_batch
    gen = build_generate_batch(_fake_pool(), str(target))
    assert target.exists()              # build 时即创建
    assert asyncio.run(gen(3)) == 3


def test_build_generate_batch_returns_zero_when_b2_lock_held(caplog, tmp_path):
    # Plan 2b（codex PF2-R5-F2）：取代原 fail-closed 测（NotImplementedError 捕获已随重接移除）。
    import logging

    from app.scheduler import build_generate_batch
    gen = build_generate_batch(_fake_pool(lock_ok=False), str(tmp_path / "ts_out"))
    with caplog.at_level(logging.WARNING, logger="app.scheduler"):
        assert asyncio.run(gen(5)) == 0
    assert "B2 生成锁" in caplog.text


def test_start_b4_scheduler_starts_running():
    pytest.importorskip("apscheduler")
    from app.scheduler import start_b4_scheduler

    async def run():
        repo = InMemoryLeaseRepository()

        async def gen(n):
            return 0

        sched = start_b4_scheduler(repo, gen)
        try:
            assert sched.running is True
            assert sched.get_job("b4_daily_sweep") is not None
        finally:
            sched.shutdown(wait=False)

    asyncio.run(run())


def _set_legacy_compat_env(monkeypatch) -> None:
    monkeypatch.setenv("AUTH_MODE", "legacy_compat")
    monkeypatch.setenv("LEGACY_COMPAT_ACKNOWLEDGED", "true")
    monkeypatch.setenv("ALLOW_LEGACY_GET_META", "true")
    monkeypatch.setenv("ALLOW_LEGACY_LEASELESS_DOWNLOAD", "true")
    monkeypatch.delenv("STORAGE_BACKEND", raising=False)
    monkeypatch.delenv("RATE_LIMIT_ENABLED", raising=False)


def test_main_app_startup_without_dsn_keeps_inmemory(monkeypatch):
    # lifespan 无 DATABASE_URL 分支 no-op，不破坏现有 /health + InMemory 默认
    _set_legacy_compat_env(monkeypatch)
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.delenv("TRAINING_SETS_DIR", raising=False)
    from fastapi.testclient import TestClient
    import app.main as main
    with TestClient(main.app) as client:
        assert client.get("/health").json() == {"status": "ok", "repository": "inmemory"}


def _install_fake_asyncpg(
    monkeypatch,
    closed,
    *,
    lock_result=True,
    schema_ready=True,
    close_raises=False,
    create_calls=None,
):
    import sys
    import types

    class _FakeConn:
        async def fetchval(self, q, *a):
            if "to_regclass" in q:
                if "IS NOT NULL" in q:
                    return schema_ready
                return "public.user_training_sets" if schema_ready else None
            if "COUNT(" in q.upper():
                return 100
            return lock_result          # pg_try_advisory_lock 结果

        async def fetch(self, q, *a):
            return []

        async def execute(self, q, *a):
            if "DELETE" in q.upper():
                return "DELETE 0"
            return "ok"                 # pg_advisory_unlock

    class _FakeAcquire:
        async def _get(self):
            return _FakeConn()

        def __await__(self):
            return self._get().__await__()

        async def __aenter__(self):
            return _FakeConn()

        async def __aexit__(self, *a):
            return False

    class _FakePool:
        def acquire(self):
            return _FakeAcquire()
        async def release(self, conn):
            return None
        async def close(self):
            closed["pool"] = True
            if close_raises:                # codex R3 档：关 pool 自己抛错
                raise RuntimeError("pool close failed")

    fake = types.ModuleType("asyncpg")

    async def create_pool(dsn):
        if create_calls is not None:
            create_calls["n"] += 1
        return _FakePool()

    fake.create_pool = create_pool
    monkeypatch.setitem(sys.modules, "asyncpg", fake)


def test_main_lifespan_dsn_swaps_repo_only(monkeypatch, tmp_path):
    # D12：有 DSN → lifespan swap 成 Asyncpg repo + 校验 TRAINING_SETS_DIR + 退出关 pool
    import app.main as main
    import app.routes as routes
    from app.lease_repo import AsyncpgLeaseRepository, InMemoryLeaseRepository
    from fastapi.testclient import TestClient

    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    st = os.stat(ts_dir)
    _set_legacy_compat_env(monkeypatch)
    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))
    closed = {"pool": False}
    _install_fake_asyncpg(monkeypatch, closed)
    try:
        with TestClient(main.app):
            assert isinstance(routes._default_repo, AsyncpgLeaseRepository)
            assert routes._default_training_sets_dir == str(ts_dir)
            assert routes._default_training_sets_root_identity == (st.st_dev, st.st_ino)
        assert closed["pool"] is True
        assert routes._default_training_sets_dir is None
        assert routes._default_training_sets_root_identity is None
    finally:
        routes.set_default_repo(InMemoryLeaseRepository())   # 复原全局，避免污染后续测试
        routes.set_default_training_sets_dir(None)


def test_health_identity_not_stale_after_dsn_lifespan_exits(monkeypatch, tmp_path):
    """codex R2 回归档：DSN lifespan 退出后，生产代码自己必须把全局还原。

    不还原的话，一个「底下 pool 已关」的 Asyncpg repo 会活到下一次 lifespan ——
    无 DSN 分支不做任何赋值 —— 于是数据路径必然失败而 /health 照报 "asyncpg"。
    ⚠️ 本测试**刻意不写 finally 兜底复原**：判据就是「生产代码自己会还原」，
       在这里加兜底会让它对该行为零判别力。
    """
    import app.main as main
    import app.routes as routes
    from app.lease_repo import AsyncpgLeaseRepository
    from fastapi.testclient import TestClient

    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    _set_legacy_compat_env(monkeypatch)
    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))
    closed = {"pool": False}
    _install_fake_asyncpg(monkeypatch, closed)
    with TestClient(main.app) as client:
        assert client.get("/health").json()["repository"] == "asyncpg"
    assert closed["pool"] is True
    # pool 已关 → 全局不得仍指向它，且根目录状态同步还原
    assert not isinstance(routes._default_repo, AsyncpgLeaseRepository)
    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None

    # 第二次 lifespan，这次没有 DSN 与 TRAINING_SETS_DIR
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.delenv("TRAINING_SETS_DIR", raising=False)
    with TestClient(main.app) as client:
        assert client.get("/health").json() == {"status": "ok", "repository": "inmemory"}
    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None


def _enter_dsn_lifespan(monkeypatch, closed, training_sets_dir, **fake_kwargs):
    """装好假 asyncpg、设上 DSN 与 TRAINING_SETS_DIR，返回一个**已 startup** 的 lifespan 上下文管理器。

    两条异常路径档共用。刻意直接驱动 `main.lifespan(...)` 而不经 TestClient：
    codex R3 说的是「异常被抛在 yield 这一点上」，只有 `__aexit__(exc_type, ...)`
    能精确复刻它；TestClient 的 body 异常走的是另一条路径，测不到这件事。
    """
    import app.main as main

    _set_legacy_compat_env(monkeypatch)
    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.setenv("TRAINING_SETS_DIR", str(training_sets_dir))
    _install_fake_asyncpg(monkeypatch, closed, **fake_kwargs)
    return main.lifespan(main.app)


def test_repo_restored_when_lifespan_body_raises(monkeypatch, tmp_path):
    """codex R3 档一：lifespan body 抛异常 → pool 仍要关、全局仍要还原。

    裸 `yield` 后接清理的写法在这条路径上**整段不执行**，坏状态会活下来。
    """
    import app.routes as routes
    from app.lease_repo import AsyncpgLeaseRepository

    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    closed = {"pool": False}
    cm = _enter_dsn_lifespan(monkeypatch, closed, ts_dir)

    async def _drive():
        await cm.__aenter__()
        assert isinstance(routes._default_repo, AsyncpgLeaseRepository)
        assert routes._default_training_sets_dir == str(ts_dir)
        boom = RuntimeError("lifespan body failed")
        # @asynccontextmanager 把异常抛在 yield 处；未被吞掉时 __aexit__ 返回 False
        suppressed = await cm.__aexit__(type(boom), boom, boom.__traceback__)
        assert suppressed is False, "异常不该被 lifespan 吞掉"

    asyncio.run(_drive())
    assert closed["pool"] is True
    assert not isinstance(routes._default_repo, AsyncpgLeaseRepository)
    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None


def test_repo_restored_when_pool_close_raises(monkeypatch, tmp_path):
    """codex R3 档二：pool.close() 自己抛错 → 全局**仍然**要还原。

    还原若写在 close() 之后（非最内层 finally），这条会红。
    """
    import app.routes as routes
    from app.lease_repo import AsyncpgLeaseRepository

    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    closed = {"pool": False}
    cm = _enter_dsn_lifespan(monkeypatch, closed, ts_dir, close_raises=True)

    async def _drive():
        await cm.__aenter__()
        assert isinstance(routes._default_repo, AsyncpgLeaseRepository)
        assert routes._default_training_sets_dir == str(ts_dir)
        with pytest.raises(RuntimeError, match="pool close failed"):
            await cm.__aexit__(None, None, None)

    asyncio.run(_drive())
    assert closed["pool"] is True
    assert not isinstance(routes._default_repo, AsyncpgLeaseRepository)
    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None


@pytest.mark.parametrize("mode", ["missing", "empty"])
def test_main_lifespan_dsn_missing_or_empty_training_sets_dir_fails_closed(monkeypatch, mode):
    import app.main as main
    import app.routes as routes
    from fastapi.testclient import TestClient

    _set_legacy_compat_env(monkeypatch)
    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    if mode == "missing":
        monkeypatch.delenv("TRAINING_SETS_DIR", raising=False)
    else:
        monkeypatch.setenv("TRAINING_SETS_DIR", "")

    closed = {"pool": False}
    create_calls = {"n": 0}
    _install_fake_asyncpg(monkeypatch, closed, create_calls=create_calls)

    with pytest.raises(RuntimeError, match="TRAINING_SETS_DIR"):
        with TestClient(main.app):
            pass

    assert create_calls["n"] == 0
    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None


@pytest.mark.parametrize("kind", ["relative", "missing_dir", "symlink", "regular_file"])
def test_main_lifespan_dsn_invalid_training_sets_dir_fails_closed(monkeypatch, tmp_path, kind):
    import app.main as main
    import app.routes as routes
    from app.training_set_paths import (
        InvalidTrainingSetRootError,
        TrainingSetRootAccessError,
    )
    from fastapi.testclient import TestClient

    parent = tmp_path.resolve()
    if kind == "relative":
        ts_val = "relative/training_sets"
        expected_exc = InvalidTrainingSetRootError
    elif kind == "missing_dir":
        ts_val = str(parent / "does-not-exist")
        expected_exc = TrainingSetRootAccessError
    elif kind == "symlink":
        target = parent / "real-target"
        target.mkdir()
        link = parent / "ts-symlink"
        link.symlink_to(target)
        ts_val = str(link)
        expected_exc = TrainingSetRootAccessError
    else:
        reg = parent / "not-a-dir"
        reg.write_bytes(b"file")
        ts_val = str(reg)
        expected_exc = TrainingSetRootAccessError

    _set_legacy_compat_env(monkeypatch)
    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.setenv("TRAINING_SETS_DIR", ts_val)

    closed = {"pool": False}
    create_calls = {"n": 0}
    _install_fake_asyncpg(monkeypatch, closed, create_calls=create_calls)

    with pytest.raises(expected_exc):
        with TestClient(main.app):
            pass

    assert create_calls["n"] == 0
    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None


def test_main_lifespan_dsn_fstat_oserror_fails_closed_and_closes_root_fd_once(
    monkeypatch, tmp_path
):
    import app.main as main
    import app.routes as routes
    import app.training_set_paths as tsp
    from fastapi.testclient import TestClient

    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    _set_legacy_compat_env(monkeypatch)
    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))

    closed = {"pool": False}
    create_calls = {"n": 0}
    _install_fake_asyncpg(monkeypatch, closed, create_calls=create_calls)

    real_open = tsp.open_training_sets_root
    real_fstat = os.fstat
    real_close = os.close
    opened_fds: list[int] = []
    close_counts: dict[int, int] = {}

    def _tracked_open(root_dir: str) -> int:
        fd = real_open(root_dir)
        opened_fds.append(fd)
        return fd

    def _failing_fstat(fd: int):
        if fd in opened_fds:
            raise OSError(errno.EIO, "fstat failed")
        return real_fstat(fd)

    def _tracked_close(fd: int) -> None:
        if fd in opened_fds:
            close_counts[fd] = close_counts.get(fd, 0) + 1
        real_close(fd)

    monkeypatch.setattr(tsp, "open_training_sets_root", _tracked_open)
    monkeypatch.setattr(tsp.os, "fstat", _failing_fstat)
    monkeypatch.setattr(tsp.os, "close", _tracked_close)

    with pytest.raises(OSError, match="fstat failed"):
        with TestClient(main.app):
            pass

    assert len(opened_fds) == 1
    assert close_counts.get(opened_fds[0]) == 1
    assert create_calls["n"] == 0
    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None


def test_main_lifespan_no_dsn_and_no_training_sets_dir_download_returns_500(monkeypatch):
    import app.main as main
    import app.routes as routes
    from fastapi.testclient import TestClient

    _set_legacy_compat_env(monkeypatch)
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.delenv("TRAINING_SETS_DIR", raising=False)
    row = _meta(101, "unsent")
    row.file_path = "x.zip"
    main.app.dependency_overrides[routes.get_repository] = lambda: InMemoryLeaseRepository([row])
    try:
        with TestClient(main.app) as client:
            assert client.get("/health").json() == {"status": "ok", "repository": "inmemory"}
            r_known = client.get("/training-set/101/download")
            assert r_known.status_code == 500
            assert r_known.json() == {"error": "internal_error"}
            r_unknown = client.get("/training-set/999/download")
            assert r_unknown.status_code == 404
            assert r_unknown.json() == {"error": "not_found"}
    finally:
        main.app.dependency_overrides.clear()
        assert routes._default_training_sets_dir is None
        assert routes._default_training_sets_root_identity is None


def test_main_lifespan_no_dsn_with_valid_training_sets_dir_sets_and_resets(monkeypatch, tmp_path):
    import app.main as main
    import app.routes as routes
    from fastapi.testclient import TestClient

    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    st = os.stat(ts_dir)
    _set_legacy_compat_env(monkeypatch)
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))

    with TestClient(main.app) as client:
        assert client.get("/health").json() == {"status": "ok", "repository": "inmemory"}
        assert routes._default_training_sets_dir == str(ts_dir)
        assert routes._default_training_sets_root_identity == (st.st_dev, st.st_ino)

    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None


@pytest.mark.parametrize("kind", ["relative", "symlink", "missing_dir"])
def test_main_lifespan_no_dsn_with_invalid_training_sets_dir_fails_closed(
    monkeypatch, tmp_path, kind
):
    import app.main as main
    import app.routes as routes
    from app.training_set_paths import TrainingSetRootError
    from fastapi.testclient import TestClient

    parent = tmp_path.resolve()
    if kind == "relative":
        ts_val = "relative/ts"
    elif kind == "symlink":
        target = parent / "real-target"
        target.mkdir()
        link = parent / "ts-symlink"
        link.symlink_to(target)
        ts_val = str(link)
    else:
        ts_val = str(parent / "missing")

    _set_legacy_compat_env(monkeypatch)
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.setenv("TRAINING_SETS_DIR", ts_val)

    with pytest.raises(TrainingSetRootError):
        with TestClient(main.app):
            pass

    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None


def test_main_lifespan_fails_closed_when_0007_schema_missing(monkeypatch, tmp_path):
    import app.main as main
    import app.routes as routes
    from app.lease_repo import AsyncpgLeaseRepository
    from fastapi.testclient import TestClient

    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    _set_legacy_compat_env(monkeypatch)
    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))
    closed = {"pool": False}
    _install_fake_asyncpg(monkeypatch, closed, schema_ready=False)

    with pytest.raises(RuntimeError, match="user_training_sets"):
        with TestClient(main.app):
            pass

    assert closed["pool"] is True
    assert not isinstance(routes._default_repo, AsyncpgLeaseRepository)
    assert routes._default_training_sets_dir is None
    assert routes._default_training_sets_root_identity is None


def test_scheduler_main_run_wires_and_cleans_up(monkeypatch, tmp_path):
    # D12：独立进程接线——默认 local -> full 建 pool/repo/adapter/start，block 立即返回后清理（关 pool）
    pytest.importorskip("apscheduler")
    import generate_training_sets as gts

    async def fake_gb(conn, target_count, output_dir, rng):
        return []

    monkeypatch.delenv("STORAGE_BACKEND", raising=False)
    monkeypatch.delenv("SCHEDULER_MODE", raising=False)
    monkeypatch.setattr(gts, "generate_batch", fake_gb)
    closed = {"pool": False}
    _install_fake_asyncpg(monkeypatch, closed)

    from app.scheduler_main import run_scheduler_process

    async def block():
        return  # 立即返回，模拟收到停止信号

    asyncio.run(run_scheduler_process("postgres://x", str(tmp_path / "ts"), block=block))
    assert closed["pool"] is True


def test_scheduler_main_exits_when_lock_held(monkeypatch, tmp_path):
    # D14：拿不到 advisory lock（已有 scheduler 持锁）→ 直接返回，不 start 调度器
    import app.scheduler as scheduler_mod
    monkeypatch.delenv("STORAGE_BACKEND", raising=False)
    monkeypatch.delenv("SCHEDULER_MODE", raising=False)
    closed = {"pool": False}
    _install_fake_asyncpg(monkeypatch, closed, lock_result=False)
    started = {"n": 0}
    monkeypatch.setattr(scheduler_mod, "start_b4_scheduler",
                        lambda *a, **k: started.__setitem__("n", started["n"] + 1))

    from app.scheduler_main import run_scheduler_process

    asyncio.run(run_scheduler_process("postgres://x", str(tmp_path / "ts")))
    assert started["n"] == 0          # 未拿到锁 → 未起调度器
    assert closed["pool"] is True     # 仍清理 pool


def test_scheduler_main_fails_closed_when_0007_schema_missing(monkeypatch, tmp_path):
    import app.scheduler as scheduler_mod
    monkeypatch.delenv("STORAGE_BACKEND", raising=False)
    monkeypatch.delenv("SCHEDULER_MODE", raising=False)
    closed = {"pool": False}
    _install_fake_asyncpg(monkeypatch, closed, schema_ready=False)
    started = {"n": 0}
    monkeypatch.setattr(scheduler_mod, "start_b4_scheduler",
                        lambda *a, **k: started.__setitem__("n", started["n"] + 1))

    from app.scheduler_main import run_scheduler_process

    with pytest.raises(RuntimeError, match="user_training_sets"):
        asyncio.run(run_scheduler_process("postgres://x", str(tmp_path / "ts")))
    assert started["n"] == 0
    assert closed["pool"] is True


def test_scheduler_main_requires_absolute_training_sets_dir(monkeypatch):
    # D15：full 模式下 TRAINING_SETS_DIR 缺失或相对路径 → SystemExit（防 scheduler/web 路径不一致 404）
    import app.scheduler_main as sm
    monkeypatch.delenv("STORAGE_BACKEND", raising=False)
    monkeypatch.delenv("SCHEDULER_MODE", raising=False)
    monkeypatch.setenv("DATABASE_URL", "postgres://x")
    monkeypatch.delenv("TRAINING_SETS_DIR", raising=False)
    with pytest.raises(SystemExit):
        sm.main()
    monkeypatch.setenv("TRAINING_SETS_DIR", "relative/path")
    with pytest.raises(SystemExit):
        sm.main()


def test_build_scheduler_job_swallows_sweep_exception(caplog):
    # codex branch-diff F2：sweep 抛异常时 _job 不传播（记录后等次日 cron），不崩调度器
    import logging

    pytest.importorskip("apscheduler")
    from app.scheduler import build_scheduler

    class _BoomRepo:
        async def rollback_expired(self, now):
            raise RuntimeError("db down")

        async def count_unsent(self, now=None):
            return 0

    async def gen(n):
        return 0

    sched = build_scheduler(_BoomRepo(), gen)
    job = sched.get_job("b4_daily_sweep")
    # _job 不应把异常传播出来（未 start 的 scheduler 不需 shutdown）
    with caplog.at_level(logging.ERROR, logger="app.scheduler"):
        asyncio.run(job.func())
    assert "B4 sweep failed" in caplog.text
