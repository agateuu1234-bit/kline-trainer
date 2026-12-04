# backend/publish_reconcile.py
"""PostgreSQL lock, replay partition, insert, and unknown-COMMIT reconciliation."""
from __future__ import annotations

from collections.abc import Awaitable, Callable
from contextlib import suppress
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from generate_training_sets import B2_GENERATION_LOCK_KEY, SCHEMA_VERSION
from publish_manifest import (
    ManifestItem,
    PublishConflictError,
    PublishImportError,
    PublishLockBusyError,
    PublishUnknownCommitError,
)
from training_set_validate import TrainingSetValidationError, validate_training_set_zip

SELECT_DB_IDENTITY_SQL = """
SELECT
    (SELECT system_identifier::text FROM pg_catalog.pg_control_system())
    || ':' || (SELECT timeline_id::text FROM pg_catalog.pg_control_checkpoint())
    || ':' || pg_catalog.current_database()
    || ':' || (
        SELECT oid::text
        FROM pg_catalog.pg_database
        WHERE datname = pg_catalog.current_database()
    )
    || ':' || ('public.training_sets'::regclass::oid)::text
    || ':' || pg_catalog.pg_postmaster_start_time()::text
"""

SELECT_TX_PROOF_SQL = """
SELECT
    pg_catalog.pg_is_in_recovery() AS in_recovery,
    pg_catalog.pg_current_xact_id()::text AS tx_xid,
    CASE
        WHEN pg_catalog.pg_is_in_recovery() THEN NULL
        ELSE pg_catalog.pg_current_wal_lsn()::text
    END AS tx_lsn
"""

SELECT_RECONCILE_AUTHORITY_SQL = """
SELECT
    pg_catalog.pg_is_in_recovery() AS in_recovery,
    CASE
        WHEN pg_catalog.pg_is_in_recovery() THEN NULL
        ELSE pg_catalog.pg_current_wal_lsn()::text
    END AS current_lsn,
    pg_catalog.pg_xact_status(($1::text)::xid8) AS xact_status
"""

_SELECT_EXISTING_ROWS_SQL = """
SELECT stock_code, stock_name, start_datetime, end_datetime,
       schema_version, file_path, content_hash
FROM public.training_sets
WHERE stock_code = ANY($1::text[])
   OR file_path = ANY($2::text[])
"""

_SELECT_NEW_ITEMS_SQL = """
SELECT stock_code, stock_name, start_datetime, end_datetime,
       schema_version, file_path, content_hash
FROM public.training_sets
WHERE stock_code = ANY($1::text[])
"""

_INSERT_TRAINING_SET_SQL = """
INSERT INTO public.training_sets(
    stock_code, stock_name, start_datetime, end_datetime,
    schema_version, file_path, content_hash
)
VALUES($1, $2, $3, $4, $5, $6, $7)
"""


@dataclass(frozen=True)
class ImportExecContext:
    """Immutable per-run execution context for database import & reconciliation."""

    bundle_id: str
    items: list[ManifestItem]
    norm_target: str
    target_fd: int
    stage_fd: int
    resolved_dsn: str | None
    owns_conn: bool
    reconnect_factory: Callable[[], Awaitable[Any]] | None
    db_identity: str


@dataclass
class ConnState:
    """Mutable connection & advisory lock ownership flags."""

    locked: bool = False
    needs_close: bool = False


@dataclass(frozen=True)
class CommitDetails:
    """Captured write-transaction state passed into unknown-COMMIT reconciliation."""

    replay_items: list[ManifestItem]
    new_items: list[ManifestItem]
    newly_created: list[str]
    adopted_orphans: list[str]
    tx_xid: str
    tx_lsn: str


class CommitPhaseError(Exception):
    """Wrap an error raised by ``tx.commit()`` alongside captured proof details."""

    def __init__(self, original: BaseException, details: CommitDetails) -> None:
        super().__init__(str(original))
        self.original = original
        self.details = details


async def acquire_session_lock(conn: Any) -> None:
    """Acquire PG session advisory lock ``B2_GENERATION_LOCK_KEY`` without blocking."""
    locked = bool(
        await conn.fetchval(
            "SELECT pg_catalog.pg_try_advisory_lock($1)", B2_GENERATION_LOCK_KEY
        )
    )
    if not locked:
        raise PublishLockBusyError("B2_GENERATION_LOCK_KEY 正被其他写入方持有")


async def release_session_lock(conn: Any) -> None:
    """Release PG session advisory lock ``B2_GENERATION_LOCK_KEY``."""
    await conn.fetchval(
        "SELECT pg_catalog.pg_advisory_unlock($1)", B2_GENERATION_LOCK_KEY
    )


def assert_connection_idle(conn: Any) -> None:
    """Fail closed if connection is already inside an open transaction."""
    check = getattr(conn, "is_in_transaction", None)
    if callable(check) and check():
        raise PublishImportError(
            "数据库连接已处于未提交事务中，拒绝在嵌套保存点中执行发布导入"
        )


async def fetch_db_identity(conn: Any) -> str:
    """Return cluster+timeline+database+table identity string for primary verification."""
    identity = await conn.fetchval(SELECT_DB_IDENTITY_SQL)
    if not isinstance(identity, str) or not identity.strip():
        raise PublishImportError("无法获取目标 PostgreSQL 数据库身份标识")
    return identity


def parse_pg_lsn(raw: Any) -> tuple[int, int]:
    """Parse PostgreSQL ``hi/lo`` hex WAL LSN string into an ordered integer pair."""
    if not isinstance(raw, str) or "/" not in raw:
        raise PublishImportError(f"无效 PostgreSQL WAL LSN: {raw!r}")
    hi_s, lo_s = raw.split("/", 1)
    try:
        return int(hi_s, 16), int(lo_s, 16)
    except ValueError as exc:
        raise PublishImportError(f"无效 PostgreSQL WAL LSN: {raw!r}") from exc


async def capture_tx_proof(active_conn: Any) -> tuple[str, str]:
    """Capture non-recovery transaction XID and current WAL LSN before COMMIT."""
    row = await active_conn.fetchrow(SELECT_TX_PROOF_SQL)
    if row is None or bool(row["in_recovery"]):
        raise PublishImportError("目标 PostgreSQL 处于恢复模式或无法采集事务证明")
    tx_xid = str(row["tx_xid"] or "").strip()
    tx_lsn = str(row["tx_lsn"] or "").strip()
    if not tx_xid:
        raise PublishImportError("无法获取当前写入事务 XID")
    parse_pg_lsn(tx_lsn)
    return tx_xid, tx_lsn


def _row_matches_item(row: Any, item: ManifestItem) -> bool:
    return (
        str(row["stock_code"]) == item.stock_code
        and str(row["stock_name"]) == item.stock_name
        and int(row["start_datetime"]) == item.start_datetime
        and int(row["end_datetime"]) == item.end_datetime
        and int(row["schema_version"]) == SCHEMA_VERSION
        and str(row["file_path"]) == item.relative_path
        and str(row["content_hash"]) == item.crc32
    )


def _validate_existing_replay_item(
    item: ManifestItem,
    existing_row: Any,
    path_owners: list[Any],
    target_path: Path,
    target_fd: int,
) -> None:
    key = (item.stock_code, item.start_datetime)
    if not _row_matches_item(existing_row, item) or len(path_owners) != 1:
        raise PublishConflictError(
            f"PG 已存在 {key!r} 但元数据或 file_path 归属冲突，拒绝覆盖"
        )
    owner = path_owners[0]
    if (str(owner["stock_code"]), int(owner["start_datetime"])) != key:
        raise PublishConflictError(
            f"file_path {item.relative_path!r} 被其他键占用，拒绝覆盖"
        )
    try:
        validate_training_set_zip(
            target_path / item.relative_path,
            dir_fd=target_fd,
            expected=item.as_expected_spec(),
        )
    except TrainingSetValidationError as exc:
        raise PublishConflictError(
            f"重放校验失败: {item.relative_path!r} 缺失或不一致: {exc}"
        ) from exc


async def partition_replay_vs_new(
    conn: Any,
    *,
    items: list[ManifestItem],
    norm_target: str,
    target_fd: int,
) -> tuple[list[ManifestItem], list[ManifestItem]]:
    """Classify manifest items into verified idempotent replays vs new insertions."""
    stock_codes = sorted({item.stock_code for item in items})
    rel_paths = [item.relative_path for item in items]
    rows = await conn.fetch(_SELECT_EXISTING_ROWS_SQL, stock_codes, rel_paths)
    by_key = {(str(r["stock_code"]), int(r["start_datetime"])): r for r in rows}
    by_path: dict[str, list[Any]] = {}
    for row in rows:
        by_path.setdefault(str(row["file_path"]), []).append(row)

    replay_items: list[ManifestItem] = []
    new_items: list[ManifestItem] = []
    target_path = Path(norm_target)

    for item in items:
        key = (item.stock_code, item.start_datetime)
        path_owners = by_path.get(item.relative_path, [])
        existing_row = by_key.get(key)
        if existing_row is not None:
            _validate_existing_replay_item(
                item, existing_row, path_owners, target_path, target_fd
            )
            replay_items.append(item)
            continue
        if path_owners:
            raise PublishConflictError(
                f"file_path {item.relative_path!r} 已被其他 training_sets 行占用，拒绝覆盖"
            )
        new_items.append(item)

    return replay_items, new_items


async def insert_all_new_items(
    active_conn: Any, new_items: list[ManifestItem]
) -> None:
    """Insert metadata rows for all new bundle items inside the active transaction."""
    for item in new_items:
        await active_conn.execute(
            _INSERT_TRAINING_SET_SQL,
            item.stock_code,
            item.stock_name,
            item.start_datetime,
            item.end_datetime,
            SCHEMA_VERSION,
            item.relative_path,
            item.crc32,
        )


async def _open_reconcile_conn(
    dsn: str | None, reconnect_factory: Callable[[], Awaitable[Any]] | None
) -> Any:
    if reconnect_factory is not None:
        return await reconnect_factory()
    if not dsn:
        raise RuntimeError("缺少用于对账重连的 DSN")
    import asyncpg

    return await asyncpg.connect(dsn)


def _count_committed_new_items(rows: list[Any], new_items: list[ManifestItem]) -> int:
    by_key = {(str(r["stock_code"]), int(r["start_datetime"])): r for r in rows}
    matched = 0
    for item in new_items:
        row = by_key.get((item.stock_code, item.start_datetime))
        if row is None:
            continue
        if not _row_matches_item(row, item):
            raise PublishUnknownCommitError(
                f"COMMIT 后对账发现 {item.stock_code}_{item.start_datetime} 元数据不匹配"
            )
        matched += 1
    return matched


async def _verify_reconcile_authority(
    recon_conn: Any,
    *,
    expected_db_identity: str,
    tx_xid: str,
    tx_lsn: str,
    newly_created_count: int,
) -> str:
    recon_identity = await fetch_db_identity(recon_conn)
    if recon_identity != expected_db_identity:
        raise PublishUnknownCommitError(
            f"COMMIT 后对账连接目标数据库身份不匹配 "
            f"({recon_identity!r} != {expected_db_identity!r})；"
            f"已保留 {newly_created_count} 个新文件"
        )
    auth = await recon_conn.fetchrow(SELECT_RECONCILE_AUTHORITY_SQL, tx_xid)
    if auth is None or bool(auth["in_recovery"]):
        raise PublishUnknownCommitError(
            f"COMMIT 后对账连接落在只读恢复备库（非主库）；"
            f"已保留 {newly_created_count} 个新文件"
        )
    if parse_pg_lsn(auth["current_lsn"]) < parse_pg_lsn(tx_lsn):
        raise PublishUnknownCommitError(
            f"COMMIT 后对账连接 WAL LSN 落后于原事务位置；"
            f"已保留 {newly_created_count} 个新文件"
        )
    xact_status = auth["xact_status"]
    if xact_status not in ("committed", "aborted"):
        raise PublishUnknownCommitError(
            f"COMMIT 后对账事务状态未决 ({xact_status!r})；"
            f"已保留 {newly_created_count} 个新文件"
        )
    return str(xact_status)


async def _query_reconcile_outcome(
    recon_conn: Any,
    recon_state: ConnState,
    *,
    ctx: ImportExecContext,
    details: CommitDetails,
) -> tuple[str, int]:
    assert_connection_idle(recon_conn)
    xact_status = await _verify_reconcile_authority(
        recon_conn,
        expected_db_identity=ctx.db_identity,
        tx_xid=details.tx_xid,
        tx_lsn=details.tx_lsn,
        newly_created_count=len(details.newly_created),
    )
    await acquire_session_lock(recon_conn)
    recon_state.locked = True
    codes = sorted({item.stock_code for item in details.new_items})
    rows = await recon_conn.fetch(_SELECT_NEW_ITEMS_SQL, codes)
    return xact_status, _count_committed_new_items(rows, details.new_items)


async def _close_reconcile_conn(recon_conn: Any, locked: bool) -> None:
    if recon_conn is None:
        return
    if locked:
        with suppress(Exception):
            await release_session_lock(recon_conn)
    with suppress(Exception):
        await recon_conn.close()


async def reconcile_unknown_commit(
    *,
    commit_exc: BaseException,
    ctx: ImportExecContext,
    details: CommitDetails,
) -> bool:
    """Verify whether COMMIT landed after an error on ``tx.commit()``."""
    recon_conn: Any = None
    recon_state = ConnState()
    try:
        try:
            recon_conn = await _open_reconcile_conn(
                ctx.resolved_dsn, ctx.reconnect_factory
            )
            xact_status, matched = await _query_reconcile_outcome(
                recon_conn, recon_state, ctx=ctx, details=details
            )
        except PublishUnknownCommitError:
            raise
        except Exception as recon_exc:
            raise PublishUnknownCommitError(
                f"COMMIT 失败 ({commit_exc}) 且对账失败 ({recon_exc})；"
                f"已保留 {len(details.newly_created)} 个新文件"
            ) from recon_exc

        if xact_status == "committed" and matched == len(details.new_items):
            return True
        if xact_status == "aborted" and matched == 0:
            raise commit_exc
        raise PublishUnknownCommitError(
            "COMMIT 对账状态冲突 "
            f"(xact_status={xact_status!r}, matched={matched}/{len(details.new_items)})；"
            "保留已落地文件以防破坏数据"
        )
    finally:
        await _close_reconcile_conn(recon_conn, recon_state.locked)


async def connect_import_db(dsn: str | None, injected_conn: Any) -> tuple[Any, bool]:
    """Use caller connection or open a fresh ``asyncpg`` connection."""
    if injected_conn is not None:
        assert_connection_idle(injected_conn)
        return injected_conn, False
    if not dsn:
        raise PublishImportError("必须传入 --dsn 或设置 DATABASE_URL 才能导入发布包")
    import asyncpg

    conn = await asyncpg.connect(dsn)
    assert_connection_idle(conn)
    return conn, True


async def finalize_import_conn(
    active_conn: Any, conn_state: ConnState, pending: BaseException | None
) -> None:
    """Release advisory lock and close owned DB connection without losing exceptions."""
    if conn_state.locked:
        with suppress(Exception):
            await release_session_lock(active_conn)
    if not conn_state.needs_close:
        return
    try:
        await active_conn.close()
    except Exception as close_exc:
        if pending is None:
            raise
        pending.add_note(f"关闭数据库连接失败: {close_exc}")
