# backend/app/scheduler_main.py
# B4 独立单例调度器进程入口（python -m app.scheduler_main）。
# 与 web 进程分离（D12/D13）：web (uvicorn app.main) 可多 worker 不起调度器；
# 本进程单独部署，DB 层 advisory lock 强制单例（D14），并按 STORAGE_BACKEND/SCHEDULER_MODE 分工：
#   - local -> 默认 full（需绝对路径 TRAINING_SETS_DIR，执行回滚 + 补货）
#   - s3    -> 默认并强制 reclaim_only（跳过 TRAINING_SETS_DIR 与 B2 产题，仅定期回收过期租约）
from __future__ import annotations

import asyncio
import logging
import os
from typing import Awaitable, Callable, Optional

from app.apple_auth import AppleAuthService
from app.apple_outbox import run_apple_outbox_worker
from app.auth_repo import AsyncpgAuthRepository
from app.config import load_apple_settings_from_env
from app.lease_logic import DEFAULT_TENANT_ID
from app.scheduler import DEFAULT_RECLAIM_INTERVAL_SECONDS

logger = logging.getLogger(__name__)

# 进程级单例 advisory lock key（D14；任意固定 bigint，B4 scheduler 专用）
SCHEDULER_LOCK_KEY = 0x42345CED

VALID_STORAGE_BACKENDS = ("local", "s3")
VALID_SCHEDULER_MODES = ("full", "reclaim_only")


def resolve_scheduler_settings(
    storage_backend: Optional[str] = None,
    scheduler_mode: Optional[str] = None,
    reclaim_interval: Optional[int | str] = None,
) -> tuple[str, str, int]:
    """解析并 fail-closed 校验 B4 调度器模式配置。"""
    raw_backend = os.environ.get("STORAGE_BACKEND") if storage_backend is None else storage_backend
    backend = (raw_backend or "local").strip().lower()
    if backend not in VALID_STORAGE_BACKENDS:
        raise ValueError(
            f"Unsupported STORAGE_BACKEND={backend!r}; expected one of {VALID_STORAGE_BACKENDS}"
        )

    raw_mode = os.environ.get("SCHEDULER_MODE") if scheduler_mode is None else scheduler_mode
    if raw_mode is None or raw_mode.strip() == "":
        mode = "reclaim_only" if backend == "s3" else "full"
    else:
        mode = raw_mode.strip().lower()
    if mode not in VALID_SCHEDULER_MODES:
        raise ValueError(
            f"Unsupported SCHEDULER_MODE={mode!r}; expected one of {VALID_SCHEDULER_MODES}"
        )
    if backend == "s3" and mode == "full":
        raise RuntimeError(
            "SCHEDULER_MODE=full is forbidden when STORAGE_BACKEND=s3; "
            "S3 mode must use SCHEDULER_MODE=reclaim_only"
        )

    raw_interval = (
        os.environ.get("LEASE_RECLAIM_INTERVAL_SECONDS")
        if reclaim_interval is None
        else str(reclaim_interval)
    )
    if raw_interval is None or raw_interval.strip() == "":
        interval = DEFAULT_RECLAIM_INTERVAL_SECONDS
    else:
        try:
            interval = int(raw_interval.strip())
        except ValueError as exc:
            raise ValueError(
                f"Invalid LEASE_RECLAIM_INTERVAL_SECONDS={raw_interval!r}: must be an integer >= 1"
            ) from exc
    if interval < 1:
        raise ValueError(
            f"Invalid LEASE_RECLAIM_INTERVAL_SECONDS={interval}: must be >= 1"
        )

    return backend, mode, interval


async def run_scheduler_process(
    dsn: str,
    output_dir: Optional[str] = None,
    *,
    storage_backend: Optional[str] = None,
    scheduler_mode: Optional[str] = None,
    reclaim_interval_seconds: Optional[int] = None,
    include_default_tenant: bool = False,
    default_tenant_id: str = DEFAULT_TENANT_ID,
    block: Optional[Callable[[], Awaitable[None]]] = None,
) -> None:
    """校验模式 → 建 pool → 抢进程级 advisory lock（D14）→ 校验 0007 表存在 →
    按 mode 启动 full 或 reclaim_only 调度器并常驻；退出时 unlock + shutdown + 关 pool。"""
    import asyncpg

    from app import scheduler as scheduler_mod
    from app.lease_repo import AsyncpgLeaseRepository

    _backend, mode, interval = resolve_scheduler_settings(
        storage_backend=storage_backend,
        scheduler_mode=scheduler_mode,
        reclaim_interval=reclaim_interval_seconds,
    )
    if mode == "full":
        if not output_dir or not os.path.isabs(output_dir):
            raise ValueError("TRAINING_SETS_DIR must be set to an absolute shared path in full mode")

    apple_settings = load_apple_settings_from_env(database_url=dsn)
    apple_auth_service = (
        AppleAuthService.from_settings(apple_settings)
        if apple_settings.apple_auth_enabled
        else None
    )

    pool = await asyncpg.create_pool(dsn)
    lock_conn = None
    sched = None
    outbox_task: Optional[asyncio.Task[None]] = None
    try:
        lock_conn = await pool.acquire()
        locked = await lock_conn.fetchval("SELECT pg_try_advisory_lock($1)", SCHEDULER_LOCK_KEY)
        if not locked:
            logger.error("another B4 scheduler holds singleton lock %s; exiting", SCHEDULER_LOCK_KEY)
            return

        schema_ready = await lock_conn.fetchval(
            """
            SELECT to_regclass('public.user_training_sets') IS NOT NULL
               AND to_regclass('public.apple_auth_challenges') IS NOT NULL
               AND to_regclass('public.apple_revocation_outbox') IS NOT NULL
            """
        )
        if not schema_ready:
            raise RuntimeError(
                "Schema migration 0007/0009 required: "
                "public.user_training_sets, public.apple_auth_challenges, "
                "and public.apple_revocation_outbox must exist"
            )

        repo = AsyncpgLeaseRepository(pool)
        auth_repo = AsyncpgAuthRepository(pool)
        if mode == "reclaim_only":
            sched = scheduler_mod.start_reclaim_scheduler(repo, interval_seconds=interval)
        else:
            assert output_dir is not None
            gen = scheduler_mod.build_generate_batch(pool, output_dir)
            sched = scheduler_mod.start_b4_scheduler(
                repo,
                gen,
                include_default_tenant=include_default_tenant,
                default_tenant_id=default_tenant_id,
            )

        outbox_task = asyncio.create_task(
            run_apple_outbox_worker(
                auth_repo,
                apple_auth_service,
                enabled=apple_settings.apple_auth_enabled,
                poll_interval_seconds=apple_settings.apple_revocation_poll_interval_seconds,
                lease_seconds=apple_settings.apple_revocation_lease_seconds,
                max_attempts=apple_settings.apple_revocation_max_attempts,
            )
        )
        wait_task = asyncio.create_task(
            asyncio.Event().wait() if block is None else block()
        )
        done, _pending = await asyncio.wait(
            {wait_task, outbox_task},
            return_when=asyncio.FIRST_COMPLETED,
        )
        if outbox_task in done:
            if not wait_task.done():
                wait_task.cancel()
                await asyncio.gather(wait_task, return_exceptions=True)
            exc = outbox_task.exception()
            if exc is not None:
                raise exc
            raise RuntimeError("Apple revocation outbox worker exited unexpectedly")
        await wait_task
    finally:
        try:
            if outbox_task is not None and not outbox_task.done():
                outbox_task.cancel()
                try:
                    await asyncio.wait_for(
                        asyncio.gather(outbox_task, return_exceptions=True),
                        timeout=float(apple_settings.apple_http_timeout_seconds + 2),
                    )
                except asyncio.TimeoutError:
                    logger.warning(
                        "Timed out waiting %ss for Apple outbox worker drain",
                        apple_settings.apple_http_timeout_seconds + 2,
                    )
        finally:
            try:
                if sched is not None:
                    sched.shutdown(wait=False)
            finally:
                try:
                    if lock_conn is not None:
                        try:
                            await lock_conn.execute("SELECT pg_advisory_unlock($1)", SCHEDULER_LOCK_KEY)
                        finally:
                            await pool.release(lock_conn)
                finally:
                    await pool.close()


def main() -> None:
    dsn = os.environ.get("DATABASE_URL")
    if not dsn:
        raise SystemExit("DATABASE_URL required for B4 scheduler process")
    try:
        backend, mode, interval = resolve_scheduler_settings()
    except (RuntimeError, ValueError) as exc:
        raise SystemExit(str(exc)) from exc

    output_dir: Optional[str] = None
    if mode == "full":
        # D15：scheduler 与 web 分进程，training_sets.file_path 登记规范相对文件名；
        # 两进程各通过本侧 TRAINING_SETS_DIR 绝对路径定位同一目录
        output_dir = os.environ.get("TRAINING_SETS_DIR")
        if not output_dir or not os.path.isabs(output_dir):
            raise SystemExit("TRAINING_SETS_DIR must be set to an absolute shared path")

    try:
        asyncio.run(
            run_scheduler_process(
                dsn,
                output_dir,
                storage_backend=backend,
                scheduler_mode=mode,
                reclaim_interval_seconds=interval,
            )
        )
    except (RuntimeError, ValueError) as exc:
        raise SystemExit(str(exc)) from exc


if __name__ == "__main__":
    main()
