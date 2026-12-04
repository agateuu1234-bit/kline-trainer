# backend/qmt_pilot.py
"""Thin QMT Pilot orchestrator following Spec §§7.1 and 7.3.

Enforces the strict 12-verdict closure, dual lock acquisition
(``PILOT_SESSION_LOCK_KEY`` + ``.staging.lock`` ``LOCK_SH|LOCK_NB``),
``RUNNING`` stale-success invalidation barrier, reuse of already-valid stocks
without triggering ``ReimportBlockedError``, provenance persistence before
training-set generation, and full iOS compatibility validation.
"""
from __future__ import annotations

import argparse
import asyncio
from collections.abc import AsyncIterator, Callable
from contextlib import ExitStack, asynccontextmanager
from dataclasses import dataclass, field
from pathlib import Path
import random
import sys
from typing import Any
from uuid import uuid4

from generate_training_sets import (
    IMPORT_GEN_LOCK_KEY,
    GenerateSkipException,
    generate_one_training_set,
    stock_lock_key,
)
from import_csv import (
    InvalidImportBundleError,
    ReimportBlockedError,
    SchemaDriftError,
    import_qmt_stock,
)
from qmt_fsroot import (
    BoundaryError,
    LockDisciplineError,
    LockFileMissingError,
    LockUnavailableError,
    PathDisciplineError,
    PathEscapeError,
    assert_distinct_inodes,
    atomic_write_bytes,
    close_fd_or_note,
    open_root,
)
from qmt_ingest import QmtIngestRejected
from qmt_normalize import QmtSchemaError
from qmt_pilot_audit import (
    audit_existing_rows,
    consume_two_phase_pool,
    prepare_staging_and_source,
    read_staging_pair_hashes,
    validate_generated_artifact,
    verify_source_pair,
    verify_target_and_floors,
)
import qmt_pilot_db
from qmt_pilot_db import PilotDbBoundaryError
from qmt_pilot_report import (
    DEFAULT_FLOORS,
    DEFAULT_TARGET,
    MARKET_ORDER,
    REPORT_FILENAME,
    VERDICT_EXIT_CODES,
    PilotOptions as _ReportPilotOptions,
    PilotRunResult,
    PilotSession,
    PilotVerdictError,
    acquire_pilot_output_lock,
    parse_floors_arg,
    prelock_fail,
    resolve_success_verdict,
    utc_now_iso,
    validate_options,
    write_report_result,
    write_running_barrier,
)
from qmt_staging import (
    COMMITTED_DIR_NAME,
    EXPORT_LOG_NAME,
    LOCK_FILE_NAME,
    StagingError,
    StagingIntegrityError,
    StockRecord,
    redact_smb_credentials,
    sanitize_exception_text,
)
import qmt_staging_fs

__all__ = [
    "DEFAULT_FLOORS",
    "DEFAULT_TARGET",
    "MARKET_ORDER",
    "REPORT_FILENAME",
    "VERDICT_EXIT_CODES",
    "PilotOptions",
    "PilotRunResult",
    "PilotVerdictError",
    "main",
    "parse_floors_arg",
    "run_pilot",
]

_UPSERT_PROVENANCE_SQL = """
INSERT INTO public.pilot_stock_source(stock_code, sha_1m, sha_daily)
VALUES($1, $2, $3)
ON CONFLICT(stock_code) DO UPDATE SET
    sha_1m = EXCLUDED.sha_1m,
    sha_daily = EXCLUDED.sha_daily
"""

_STAGING_ACQUIRE_ERRORS = (
    StagingError,
    LockUnavailableError,
    LockFileMissingError,
    LockDisciplineError,
    BoundaryError,
    PathDisciplineError,
    PathEscapeError,
    OSError,
)


@asynccontextmanager
async def _stock_session_lock(conn: Any, code: str) -> AsyncIterator[None]:
    sk = stock_lock_key(code)
    locked = bool(
        await conn.fetchval(
            "SELECT pg_catalog.pg_try_advisory_lock($1, $2)",
            IMPORT_GEN_LOCK_KEY,
            sk,
        )
    )
    if not locked:
        raise PilotVerdictError("FAIL_DB_BOUNDARY", f"无法获取 {code} 按股导入会话锁")
    try:
        yield
    finally:
        await conn.fetchval(
            "SELECT pg_catalog.pg_advisory_unlock($1, $2)",
            IMPORT_GEN_LOCK_KEY,
            sk,
        )


async def _import_locked_stock(session: PilotSession, code: str) -> str | None:
    committed_root = Path(session.norm_staging) / COMMITTED_DIR_NAME
    try:
        await import_qmt_stock(
            session.conn,
            staging_dir=committed_root / code,
            stock_code=code,
            export_log_path=committed_root / EXPORT_LOG_NAME,
        )
        return None
    except (QmtIngestRejected, InvalidImportBundleError, QmtSchemaError) as exc:
        return f"import_rejected: {exc}"
    except ReimportBlockedError as exc:
        raise PilotVerdictError(
            "FAIL_SET_CARDINALITY", f"{code} 触发重导入阻断: {exc}"
        ) from exc
    except (SchemaDriftError, PilotDbBoundaryError) as exc:
        raise PilotVerdictError(
            "FAIL_DB_BOUNDARY", f"{code} 导入触发数据库边界错误: {exc}"
        ) from exc


async def _process_candidate_stock(
    session: PilotSession, code: str, rec: StockRecord
) -> Any:
    sha_1m, sha_daily = read_staging_pair_hashes(session.committed_fd, rec)
    verify_source_pair(session.src_fd, rec, sha_1m, sha_daily)

    async with _stock_session_lock(session.conn, code):
        skip_reason = await _import_locked_stock(session, code)
        if skip_reason is not None:
            return skip_reason

        async with session.conn.transaction():
            await session.conn.execute(_UPSERT_PROVENANCE_SQL, code, sha_1m, sha_daily)

        try:
            gts = await generate_one_training_set(
                session.conn,
                code,
                Path(session.norm_out),
                rng=random.Random(f"{session.options.seed}:{code}"),
                output_dir_fd=session.out_fd,
            )
        except GenerateSkipException as exc:
            return f"generate_skipped: {exc}"

    return validate_generated_artifact(session.norm_out, session.out_fd, code, gts)


def _facade_default_floors() -> dict[str, int]:
    return dict(DEFAULT_FLOORS)


@dataclass(frozen=True)
class PilotOptions(_ReportPilotOptions):
    """Facade ``PilotOptions`` resolving omitted ``floors`` from ``qmt_pilot.DEFAULT_FLOORS``."""

    floors: dict[str, int] = field(default_factory=_facade_default_floors)
    fs_type_probe: Callable[[int | str], str] | None = None


def _open_or_create_out_dir(norm_out: str, stg_fd: int) -> int:
    try:
        out_fd = open_root(norm_out, create_leaf=False)
    except FileNotFoundError:
        out_fd = open_root(norm_out, create_leaf=True)
    assert_distinct_inodes({"staging": stg_fd, "out": out_fd})
    return out_fd


def _acquire_staging_and_out_fds(
    norm_staging: str, norm_out: str, stack: ExitStack
) -> tuple[int, int]:
    stg_fd = open_root(norm_staging, create_leaf=False)
    stack.callback(close_fd_or_note, stg_fd, None)
    stg_lock_fd, _ = qmt_staging_fs.acquire_staging_lock(
        stg_fd, LOCK_FILE_NAME, exclusive=False, create=False
    )
    stack.callback(close_fd_or_note, stg_lock_fd, None)
    out_fd = _open_or_create_out_dir(norm_out, stg_fd)
    stack.callback(close_fd_or_note, out_fd, None)
    return stg_fd, out_fd


def _write_report(
    session: PilotSession,
    *,
    verdict: str,
    ship_eligible: bool,
    error: str | None = None,
) -> PilotRunResult:
    return write_report_result(
        session,
        verdict=verdict,
        ship_eligible=ship_eligible,
        error=error,
        write_bytes_fn=atomic_write_bytes,
    )


async def _run_inside_locks(session: PilotSession, stack: ExitStack) -> PilotRunResult:
    try:
        pilot_lock_fd = acquire_pilot_output_lock(session.out_fd)
        stack.callback(close_fd_or_note, pilot_lock_fd, None)
    except (LockUnavailableError, LockDisciplineError, OSError):
        return prelock_fail("FAIL_STAGING_INTEGRITY")

    try:
        async with session.conn.transaction(readonly=True):
            await qmt_pilot_db.assert_pilot_db(session.conn)
    except Exception as exc:
        return _write_report(
            session,
            verdict="FAIL_DB_BOUNDARY",
            ship_eligible=False,
            error=sanitize_exception_text(exc),
        )

    try:
        write_running_barrier(session)
    except OSError:
        return prelock_fail("FAIL_STAGING_INTEGRITY")

    try:
        prepare_staging_and_source(session, stack)
        await audit_existing_rows(session)
        session.reused_count = len(session.active)
        await consume_two_phase_pool(session, process_candidate=_process_candidate_stock)
        await audit_existing_rows(session)
        session.audit_completed = True
        session.source_verified_complete = session.norm_source is not None
        verify_target_and_floors(session)
    except PilotVerdictError as exc:
        return _write_report(
            session, verdict=exc.verdict, ship_eligible=False, error=exc.detail
        )
    except Exception as exc:
        verdict = (
            "FAIL_STAGING_INTEGRITY"
            if isinstance(exc, StagingIntegrityError)
            else "FAIL_DB_BOUNDARY"
        )
        return _write_report(
            session,
            verdict=verdict,
            ship_eligible=False,
            error=f"执行期异常: {type(exc).__name__}: {sanitize_exception_text(exc)}",
        )

    verdict, ship_eligible = resolve_success_verdict(session)
    return _write_report(session, verdict=verdict, ship_eligible=ship_eligible)


async def _connect_and_precheck_db(
    options: PilotOptions, *, injected_conn: Any
) -> tuple[Any, bool]:
    owns_conn = injected_conn is None
    pilot_conn = injected_conn
    if owns_conn:
        dsn = qmt_pilot_db.resolve_pilot_dsn(options.pilot_dsn)
        import asyncpg

        pilot_conn = await asyncpg.connect(dsn)
    try:
        async with pilot_conn.transaction(readonly=True):
            await qmt_pilot_db.assert_pilot_db(pilot_conn)
            await qmt_pilot_db.assert_pilot_role_restricted(pilot_conn)
            await qmt_pilot_db.verify_business_catalog_fingerprint(pilot_conn)
        return pilot_conn, owns_conn
    except BaseException as exc:
        if owns_conn and pilot_conn is not None:
            try:
                await pilot_conn.close()
            except Exception as close_exc:
                exc.add_note(f"关闭预检失败连接出错: {close_exc}")
        raise


async def _close_owned_pilot_conn(
    pilot_conn: Any, owns_conn: bool, pending: BaseException | None
) -> None:
    if not owns_conn or pilot_conn is None:
        return
    try:
        await pilot_conn.close()
    except Exception as close_exc:
        if pending is None:
            raise
        pending.add_note(f"关闭 Pilot DB 连接失败: {close_exc}")


async def _run_locked_session(
    session_fields: dict[str, Any], stack: ExitStack
) -> PilotRunResult:
    try:
        stg_fd, out_fd = _acquire_staging_and_out_fds(
            session_fields["norm_staging"], session_fields["norm_out"], stack
        )
    except _STAGING_ACQUIRE_ERRORS:
        return prelock_fail("FAIL_STAGING_INTEGRITY")
    session = PilotSession(
        **session_fields,
        stg_fd=stg_fd,
        out_fd=out_fd,
        default_target=DEFAULT_TARGET,
        default_floors=dict(DEFAULT_FLOORS),
    )
    return await _run_inside_locks(session, stack)


async def _run_under_pilot_lock(
    pilot_conn: Any, session_fields: dict[str, Any], stack: ExitStack
) -> PilotRunResult:
    try:
        async with qmt_pilot_db.pilot_session_lock(pilot_conn):
            return await _run_locked_session(session_fields, stack)
    except PilotDbBoundaryError:
        return prelock_fail("FAIL_DB_BOUNDARY")


async def run_pilot(options: PilotOptions, *, conn: Any = None) -> PilotRunResult:
    """Execute one QMT Pilot run enforcing §7.1 and §7.3 guarantees."""
    norm_staging, norm_out, norm_source, floors = validate_options(options)
    run_id = options.run_id or f"pilot-{uuid4().hex[:12]}"
    started_at = utc_now_iso()

    with ExitStack() as stack:
        pilot_conn = None
        owns_conn = conn is None
        pending: BaseException | None = None
        try:
            try:
                pilot_conn, owns_conn = await _connect_and_precheck_db(
                    options, injected_conn=conn
                )
            except (PilotDbBoundaryError, OSError, Exception):
                return prelock_fail("FAIL_DB_BOUNDARY")
            return await _run_under_pilot_lock(
                pilot_conn,
                {
                    "conn": pilot_conn,
                    "options": options,
                    "run_id": run_id,
                    "started_at": started_at,
                    "norm_staging": norm_staging,
                    "norm_out": norm_out,
                    "norm_source": norm_source,
                    "floors": floors,
                },
                stack,
            )
        except BaseException as exc:
            pending = exc
            raise
        finally:
            await _close_owned_pilot_conn(pilot_conn, owns_conn, pending)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="QMT Pilot 编排与出货评估")
    parser.add_argument("--staging-dir", required=True, help="已封签 staging 根目录（绝对路径）")
    parser.add_argument("--out-dir", required=True, help="Pilot 输出目录（绝对路径）")
    parser.add_argument(
        "--pilot-dsn",
        default=None,
        help="受限 Pilot PG DSN（未传时读取 PILOT_DATABASE_URL，绝不回落 DATABASE_URL）",
    )
    parser.add_argument("--source", default=None, help="可选原始 QMT 快照源目录，用于三方哈希核验")
    parser.add_argument("--target", type=int, default=DEFAULT_TARGET, help="目标训练组数量")
    parser.add_argument(
        "--floors",
        default="SH:30,SZ:40,BJ:8",
        help="分市场下限（默认 SH:30,SZ:40,BJ:8）",
    )
    parser.add_argument("--seed", default="42", help="逐股确定性随机种子前缀")
    parser.add_argument("--run-id", default=None, help="可选运行 ID")
    return parser


def main(argv: list[str] | None = None) -> int:
    """CLI entrypoint for QMT Pilot orchestration."""
    parser = _build_parser()
    args = parser.parse_args(argv)
    try:
        floors = parse_floors_arg(args.floors)
        opts = PilotOptions(
            staging_dir=args.staging_dir,
            out_dir=args.out_dir,
            pilot_dsn=args.pilot_dsn,
            source_dir=args.source,
            target=args.target,
            floors=floors,
            seed=args.seed,
            run_id=args.run_id,
        )
        validate_options(opts)
    except (StagingError, ValueError, BoundaryError, PathDisciplineError) as exc:
        print(redact_smb_credentials(f"参数或路径边界错误: {exc}"), file=sys.stderr)
        return 1

    res = asyncio.run(run_pilot(opts))
    print(f"verdict={res.verdict} ship_eligible={res.ship_eligible} exit_code={res.exit_code}")
    return res.exit_code


if __name__ == "__main__":
    raise SystemExit(main())
