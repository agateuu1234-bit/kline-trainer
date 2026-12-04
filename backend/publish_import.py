# backend/publish_import.py
"""Transactional, zero-overwrite, idempotent Publish Bundle importer.

Guarantees:
- Host ``--target-dir`` stores single-layer ``<stock_code>_<start_datetime>.zip``
  files matching PostgreSQL ``ck_training_sets_file_path_relative`` and
  ``app.routes.download_training_set``.
- Full ZIP / SQLite / iOS semantics validation under ``B2_GENERATION_LOCK_KEY``
  BEFORE placing final files or inserting DB rows.
- Zero-overwrite placement via ``os.link`` distinguishing ``newly_created_files``
  from ``adopted_orphans``.
- Rollback / unknown-``COMMIT`` abort paths NEVER unlink placed valid ZIPs in
  ``--target-dir`` (retaining them as adoptable orphans, while preflight conflict
  validation and uncommitted ``INSERT`` run before placement) and unknown
  ``COMMIT`` outcomes reconcile under ``B2_GENERATION_LOCK_KEY`` over ``new_items``.
"""
from __future__ import annotations

import argparse
import asyncio
from collections.abc import Awaitable, Callable
from contextlib import ExitStack, suppress
from dataclasses import dataclass
import os
from pathlib import Path
import sys
from typing import Any

from publish_import_stage import (
    INCOMING_DIR_NAME,
    BoundedReadStream as _BoundedReadStream,
    StageBudget,
    stage_bundle_under_target,
)
from publish_manifest import (
    MANIFEST_FORMAT_VERSION,
    MAX_BUNDLE_MEMBERS,
    MAX_BUNDLE_TOTAL_BYTES,
    MAX_MANIFEST_BYTES,
    TAR_STREAM_OVERHEAD_BYTES,
    ManifestItem,
    PublishConflictError,
    PublishImportError,
    PublishLockBusyError,
    PublishUnknownCommitError,
)
from publish_reconcile import (
    SELECT_DB_IDENTITY_SQL as _SELECT_DB_IDENTITY_SQL,
    SELECT_RECONCILE_AUTHORITY_SQL as _SELECT_RECONCILE_AUTHORITY_SQL,
    SELECT_TX_PROOF_SQL as _SELECT_TX_PROOF_SQL,
    CommitDetails,
    CommitPhaseError,
    ConnState,
    ImportExecContext,
    acquire_session_lock,
    assert_connection_idle,
    capture_tx_proof,
    connect_import_db,
    fetch_db_identity,
    finalize_import_conn,
    insert_all_new_items,
    parse_pg_lsn as _parse_pg_lsn,
    partition_replay_vs_new,
    reconcile_unknown_commit,
    release_session_lock,
)
from qmt_fsroot import (
    BoundaryError,
    CloseFd,
    LockDisciplineError,
    LockUnavailableError,
    PathDisciplineError,
    PathEscapeError,
    acquire_lock,
    assert_no_path_overlap,
    close_fd_or_note,
    full_fsync,
    normalize_abs_path,
    open_regular_probe,
    open_root,
)
from training_set_validate import TrainingSetValidationError, validate_training_set_zip

MANIFEST_VERSION = MANIFEST_FORMAT_VERSION
IMPORT_LOCK_FILENAME = ".publish_import.lock"
_MAX_TAR_MEMBERS = MAX_BUNDLE_MEMBERS
_MAX_TAR_TOTAL_BYTES = MAX_BUNDLE_TOTAL_BYTES
_MAX_MANIFEST_BYTES = MAX_MANIFEST_BYTES
_TAR_STREAM_OVERHEAD_BYTES = TAR_STREAM_OVERHEAD_BYTES

__all__ = [
    "IMPORT_LOCK_FILENAME",
    "INCOMING_DIR_NAME",
    "MANIFEST_VERSION",
    "ManifestItem",
    "PublishConflictError",
    "PublishImportError",
    "PublishImportResult",
    "PublishLockBusyError",
    "PublishUnknownCommitError",
    "_BoundedReadStream",
    "_SELECT_DB_IDENTITY_SQL",
    "_SELECT_RECONCILE_AUTHORITY_SQL",
    "_SELECT_TX_PROOF_SQL",
    "_parse_pg_lsn",
    "import_publish_bundle",
    "main",
]


@dataclass(frozen=True)
class PublishImportResult:
    """Summary of one ``import_publish_bundle`` execution."""

    bundle_id: str
    inserted: int
    replayed: int
    newly_created_files: tuple[str, ...]
    adopted_orphans: tuple[str, ...]
    reconciled_after_commit_error: bool = False


def _current_stage_budget() -> StageBudget:
    return StageBudget(
        max_tar_members=_MAX_TAR_MEMBERS,
        max_tar_total_bytes=_MAX_TAR_TOTAL_BYTES,
        max_manifest_bytes=_MAX_MANIFEST_BYTES,
        tar_stream_overhead_bytes=_TAR_STREAM_OVERHEAD_BYTES,
    )


def _fsync_ancestor_chain(target_fd: int, rel_path: str) -> None:
    """Fsync parent directories of ``rel_path`` back up to ``target_fd``."""
    parts = [p for p in rel_path.split("/")[:-1] if p]
    if not parts:
        full_fsync(target_fd)
        return
    opened: list[int] = [target_fd]
    try:
        cur = target_fd
        for part in parts:
            nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur)
            opened.append(nxt)
            cur = nxt
        for fd in reversed(opened):
            full_fsync(fd)
    finally:
        for fd in opened[1:]:
            close_fd_or_note(fd, None)


def _preflight_target_conflicts(
    *, norm_target: str, target_fd: int, new_items: list[ManifestItem]
) -> None:
    target_path = Path(norm_target)
    for item in new_items:
        try:
            os.stat(item.relative_path, dir_fd=target_fd, follow_symlinks=False)
        except FileNotFoundError:
            continue
        try:
            validate_training_set_zip(
                target_path / item.relative_path,
                dir_fd=target_fd,
                expected=item.as_expected_spec(),
            )
        except TrainingSetValidationError as val_exc:
            raise PublishConflictError(
                f"目标文件 {item.relative_path!r} 已存在且内容不匹配，拒绝覆盖: {val_exc}"
            ) from val_exc


def _place_single_item(
    *,
    target_path: Path,
    target_fd: int,
    stage_fd: int,
    item: ManifestItem,
    newly_created: list[str],
    adopted_orphans: list[str],
) -> None:
    try:
        os.link(
            item.relative_path,
            item.relative_path,
            src_dir_fd=stage_fd,
            dst_dir_fd=target_fd,
        )
        newly_created.append(item.relative_path)
    except FileExistsError as exists_exc:
        try:
            validate_training_set_zip(
                target_path / item.relative_path,
                dir_fd=target_fd,
                expected=item.as_expected_spec(),
            )
        except TrainingSetValidationError as val_exc:
            raise PublishConflictError(
                f"目标文件 {item.relative_path!r} 已存在且内容不匹配，拒绝覆盖: {val_exc}"
            ) from exists_exc
        adopted_orphans.append(item.relative_path)

    probe_fd, _ = open_regular_probe(target_fd, item.relative_path, flags=os.O_RDONLY)
    with CloseFd(probe_fd):
        full_fsync(probe_fd)
    _fsync_ancestor_chain(target_fd, item.relative_path)


def _place_new_files_zero_overwrite(
    *,
    norm_target: str,
    target_fd: int,
    stage_fd: int,
    new_items: list[ManifestItem],
    newly_created: list[str],
) -> list[str]:
    adopted_orphans: list[str] = []
    target_path = Path(norm_target)

    for item in new_items:
        _place_single_item(
            target_path=target_path,
            target_fd=target_fd,
            stage_fd=stage_fd,
            item=item,
            newly_created=newly_created,
            adopted_orphans=adopted_orphans,
        )
    return adopted_orphans


async def _run_transactional_import(
    active_conn: Any, ctx: ImportExecContext
) -> PublishImportResult:
    tx = active_conn.transaction()
    await tx.start()
    newly_created: list[str] = []
    try:
        replay_items, new_items = await partition_replay_vs_new(
            active_conn,
            items=ctx.items,
            norm_target=ctx.norm_target,
            target_fd=ctx.target_fd,
        )
        if not new_items:
            await tx.rollback()
            return PublishImportResult(
                bundle_id=ctx.bundle_id,
                inserted=0,
                replayed=len(replay_items),
                newly_created_files=(),
                adopted_orphans=(),
            )
        _preflight_target_conflicts(
            norm_target=ctx.norm_target,
            target_fd=ctx.target_fd,
            new_items=new_items,
        )
        await insert_all_new_items(active_conn, new_items)
        adopted_orphans = _place_new_files_zero_overwrite(
            norm_target=ctx.norm_target,
            target_fd=ctx.target_fd,
            stage_fd=ctx.stage_fd,
            new_items=new_items,
            newly_created=newly_created,
        )
        tx_xid, tx_lsn = await capture_tx_proof(active_conn)
    except BaseException:
        with suppress(Exception):
            await tx.rollback()
        raise

    try:
        await tx.commit()
    except BaseException as exc:
        raise CommitPhaseError(
            exc,
            CommitDetails(
                replay_items=replay_items,
                new_items=new_items,
                newly_created=newly_created,
                adopted_orphans=adopted_orphans,
                tx_xid=tx_xid,
                tx_lsn=tx_lsn,
            ),
        ) from exc

    return PublishImportResult(
        bundle_id=ctx.bundle_id,
        inserted=len(new_items),
        replayed=len(replay_items),
        newly_created_files=tuple(newly_created),
        adopted_orphans=tuple(adopted_orphans),
    )


async def _execute_locked_import(
    active_conn: Any, ctx: ImportExecContext, conn_state: ConnState
) -> PublishImportResult:
    """Run partition, placement, insert, and unknown-COMMIT reconciliation under lock."""
    try:
        return await _run_transactional_import(active_conn, ctx)
    except CommitPhaseError as wrapper:
        conn_state.locked = False
        conn_state.needs_close = False
        with suppress(Exception):
            await release_session_lock(active_conn)
        if ctx.owns_conn:
            with suppress(Exception):
                await active_conn.close()
        details = wrapper.details
        reconciled = await reconcile_unknown_commit(
            commit_exc=wrapper.original,
            ctx=ctx,
            details=details,
        )
        return PublishImportResult(
            bundle_id=ctx.bundle_id,
            inserted=len(details.new_items),
            replayed=len(details.replay_items),
            newly_created_files=tuple(details.newly_created),
            adopted_orphans=tuple(details.adopted_orphans),
            reconciled_after_commit_error=reconciled,
        )


def _acquire_target_import_lock(target_fd: int) -> int:
    try:
        return acquire_lock(
            target_fd, IMPORT_LOCK_FILENAME, exclusive=True, create=True
        )
    except LockUnavailableError as exc:
        raise PublishLockBusyError(
            f"目标目录发布锁 {IMPORT_LOCK_FILENAME!r} 正被其他导入进程持有"
        ) from exc
    except (LockDisciplineError, OSError) as exc:
        raise PublishImportError(
            f"无法获取目标目录发布锁 {IMPORT_LOCK_FILENAME!r}: {exc}"
        ) from exc


def _open_and_lock_target(stack: ExitStack, norm_target: str) -> int:
    try:
        target_fd = open_root(norm_target, create_leaf=False)
        stack.callback(close_fd_or_note, target_fd, None)
    except (OSError, BoundaryError, PathDisciplineError, PathEscapeError) as exc:
        raise PublishImportError(f"无法打开 target_dir {norm_target}: {exc}") from exc
    import_lock_fd = _acquire_target_import_lock(target_fd)
    stack.callback(close_fd_or_note, import_lock_fd, None)
    return target_fd


async def import_publish_bundle(
    bundle_path: str | Path,
    target_dir: str | Path,
    *,
    dsn: str | None = None,
    conn: Any = None,
    reconnect_factory: Callable[[], Awaitable[Any]] | None = None,
) -> PublishImportResult:
    """Import an immutable Publish Bundle into PostgreSQL and host ``target_dir``."""
    try:
        norm_bundle = normalize_abs_path(str(bundle_path))
        norm_target = normalize_abs_path(str(target_dir))
        assert_no_path_overlap({"bundle": norm_bundle, "target_dir": norm_target})
    except (BoundaryError, PathDisciplineError) as exc:
        raise PublishImportError(f"路径边界校验失败: {exc}") from exc

    if conn is not None:
        assert_connection_idle(conn)
        active_dsn = None
        reconcile_dsn = dsn
    else:
        active_dsn = dsn if dsn is not None else os.environ.get("DATABASE_URL")
        reconcile_dsn = active_dsn

    with ExitStack() as stack:
        target_fd = _open_and_lock_target(stack, norm_target)
        active_conn, owns_conn = await connect_import_db(active_dsn, conn)
        conn_state = ConnState(locked=False, needs_close=owns_conn)
        pending: BaseException | None = None
        try:
            await acquire_session_lock(active_conn)
            conn_state.locked = True
            db_identity = await fetch_db_identity(active_conn)
            bundle_id, items, stage_fd = stage_bundle_under_target(
                stack,
                target_fd,
                norm_target,
                norm_bundle,
                budget=_current_stage_budget(),
            )
            ctx = ImportExecContext(
                bundle_id=bundle_id,
                items=items,
                norm_target=norm_target,
                target_fd=target_fd,
                stage_fd=stage_fd,
                resolved_dsn=reconcile_dsn,
                owns_conn=owns_conn,
                reconnect_factory=reconnect_factory,
                db_identity=db_identity,
            )
            return await _execute_locked_import(active_conn, ctx, conn_state)
        except BaseException as exc:
            pending = exc
            raise
        finally:
            await finalize_import_conn(active_conn, conn_state, pending)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="导入 Publish Bundle 到生产数据库与目标目录")
    parser.add_argument(
        "--bundle", required=True, help="Publish Bundle 路径（绝对路径，目录或 .tar.gz）"
    )
    parser.add_argument(
        "--target-dir", required=True, help="宿主机可写 TRAINING_SETS_DIR（绝对路径）"
    )
    parser.add_argument(
        "--dsn",
        default=None,
        help="目标 PostgreSQL DSN（默认读取 DATABASE_URL）",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    """CLI entrypoint for Publish Bundle import."""
    parser = _build_parser()
    args = parser.parse_args(argv)
    try:
        res = asyncio.run(
            import_publish_bundle(args.bundle, args.target_dir, dsn=args.dsn)
        )
    except PublishImportError as exc:
        print(f"导入失败: {exc}", file=sys.stderr)
        return 1
    print(
        f"imported bundle_id={res.bundle_id} inserted={res.inserted} "
        f"replayed={res.replayed} orphans_adopted={len(res.adopted_orphans)}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
