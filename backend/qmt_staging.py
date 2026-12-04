# backend/qmt_staging.py
"""Facade and session lifecycle for SQLite-backed QMT staging.

Spec: docs/superpowers/specs/2026-12-03-qmt-pipeline-replacement-architecture.md (§6.1–§6.5).
"""
from __future__ import annotations

import contextlib
import json
import os
import sqlite3
import stat
from collections.abc import Callable
from dataclasses import dataclass

import qmt_fsroot
import qmt_ingest
import qmt_pool
import qmt_staging_fs
import qmt_staging_recovery
from qmt_smb import (
    check_smb_device,
    redact_device_for_diagnostic,
    redact_smb_credentials,
    sanitize_exception_text,
)
from qmt_staging_fs import (
    DARWIN_DURABLE_FS_WHITELIST,
    DEFAULT_MAX_BYTES,
    LINUX_DURABLE_FS_WHITELIST,
    TEST_EPHEMERAL_FS_ALLOWLIST,
    MaxBytesReached,
    PrecheckResult,
    StagingBoundaryError,
    StagingBudgetError,
    StagingError,
    StagingIntegrityError,
    StagingLockError,
    StagingOptions,
    assert_durable_fs,
    detect_fs_type,
    raise_sanitized,
    read_regular_file_digest,
    reject_raw_smb_path,
)
from qmt_staging_recovery import (
    ALLOWED_TOP_LEVEL_FIXED,
    BOOTSTRAP_MARKER_NAME,
    BOOTSTRAP_TMP_RE,
    COMMITTED_DIR_NAME,
    EXPORT_LOG_NAME,
    EXPORT_LOG_PART_NAME,
    LEGACY_4B_MARKERS,
    LOCK_FILE_NAME,
    SCHEMA_VERSION,
    SQLITE_DB_NAME,
    SQLITE_JOURNAL_NAME,
    TMP_DIR_NAME,
    TOOL_NAME,
)

__all__ = [
    "ALLOWED_TOP_LEVEL_FIXED",
    "BOOTSTRAP_MARKER_NAME",
    "BOOTSTRAP_TMP_RE",
    "COMMITTED_DIR_NAME",
    "CleanStagingSnapshot",
    "DARWIN_DURABLE_FS_WHITELIST",
    "DEFAULT_MAX_BYTES",
    "EXPORT_LOG_NAME",
    "EXPORT_LOG_PART_NAME",
    "LEGACY_4B_MARKERS",
    "LINUX_DURABLE_FS_WHITELIST",
    "LOCK_FILE_NAME",
    "MaxBytesReached",
    "PrecheckResult",
    "RunState",
    "SCHEMA_VERSION",
    "SQLITE_DB_NAME",
    "SQLITE_JOURNAL_NAME",
    "StagingBoundaryError",
    "StagingBudgetError",
    "StagingError",
    "StagingIntegrityError",
    "StagingLockError",
    "StagingOptions",
    "StagingSession",
    "StockRecord",
    "TEST_EPHEMERAL_FS_ALLOWLIST",
    "TMP_DIR_NAME",
    "TOOL_NAME",
    "assert_durable_fs",
    "check_smb_device",
    "detect_fs_type",
    "open_staging_session",
    "precheck_readonly",
    "raise_sanitized",
    "read_regular_file_digest",
    "redact_device_for_diagnostic",
    "redact_smb_credentials",
    "reject_raw_smb_path",
    "sanitize_exception_text",
    "stream_copy_with_budget",
    "verify_staging_clean",
]


def stream_copy_with_budget(
    src_dir_fd: int,
    src_rel: str,
    dst_dir_fd: int,
    dst_name: str,
    *,
    max_chunk_total: int,
    src_validator: Callable[[int, os.stat_result], None] | None = None,
) -> tuple[int, str]:
    """Stream-copy src_rel to new O_EXCL dst_name, never writing past max_chunk_total."""
    return qmt_staging_fs.stream_copy_with_budget(
        src_dir_fd,
        src_rel,
        dst_dir_fd,
        dst_name,
        max_chunk_total=max_chunk_total,
        src_validator=src_validator,
    )


@dataclass(frozen=True)
class RunState:
    """Snapshot of the single row in `runs`."""

    seed: str
    source_path_norm: str
    export_log_sha256: str
    export_log_bytes: int
    max_bytes: int
    cursor_sh: int
    cursor_sz: int
    cursor_bj: int
    source_verified: int
    status: str
    updated_at: str

    def cursor_map(self) -> dict[str, int]:
        return {"SH": self.cursor_sh, "SZ": self.cursor_sz, "BJ": self.cursor_bj}


@dataclass(frozen=True)
class StockRecord:
    """Snapshot of one row in `stocks`."""

    stock_code: str
    market: str
    universe_idx: int
    attempts: int
    prior_status: str
    rel_1m: str
    rel_daily: str
    bytes_1m: int
    bytes_daily: int
    sha256_1m: str
    sha256_daily: str
    status: str
    error_reason: str | None
    updated_at: str


@dataclass(frozen=True)
class CleanStagingSnapshot:
    """Verified read-only snapshot returned by `verify_staging_clean`."""

    staging_root: str
    run: RunState
    universe: dict[str, list[str]]
    committed_stocks: dict[str, StockRecord]


def _check_existing_dest_precheck(
    norm_dest: str, src_fd: int, options: StagingOptions
) -> None:
    stg_fd = -1
    err_msg: str | None = None
    try:
        stg_fd = qmt_fsroot.open_root(norm_dest, create_leaf=False)
        qmt_staging_fs.assert_durable_fs(
            stg_fd,
            label="staging_root",
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
        qmt_fsroot.assert_distinct_inodes({"source": src_fd, "staging": stg_fd})
        with os.scandir(stg_fd) as it:
            for entry in it:
                if entry.name in LEGACY_4B_MARKERS:
                    err_msg = f"检测到旧版 4b 残留标记 {entry.name!r}，拒绝复用该目录"
                    break
    except StagingError:
        raise
    except (OSError, qmt_fsroot.BoundaryError, qmt_fsroot.PathEscapeError) as exc:
        err_msg = f"staging 目录只读预检失败：{exc}"
    finally:
        if stg_fd >= 0:
            qmt_fsroot.close_fd_or_note(stg_fd, None)
    if err_msg is not None:
        raise_sanitized(StagingBoundaryError, err_msg)


def _precheck_source_and_dest(
    norm_src: str,
    norm_dest: str,
    dest_walk: tuple[bool, str, list[tuple[int, int]]],
    options: StagingOptions,
) -> tuple[int, str]:
    dest_exists, existing_anchor, dest_ids = dest_walk
    src_fd = -1
    err_msg: str | None = None
    try:
        src_fd = qmt_fsroot.open_root(norm_src, create_leaf=False)
        qmt_staging_fs.assert_no_inode_overlap(norm_src, src_fd, dest_exists, dest_ids)
        if dest_exists:
            _check_existing_dest_precheck(norm_dest, src_fd, options)
        else:
            qmt_staging_fs.assert_durable_fs(
                existing_anchor,
                label="staging_ancestor",
                allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
                fs_type_probe=options.fs_type_probe,
            )
        fd_validator = (
            (lambda fd, st: options.source_fd_validator(src_fd, fd, st))
            if options.source_fd_validator is not None
            else None
        )
        return qmt_staging_fs.read_regular_file_digest(
            src_fd, EXPORT_LOG_NAME, fd_validator=fd_validator
        )
    except StagingError:
        raise
    except (OSError, qmt_fsroot.BoundaryError, qmt_fsroot.PathEscapeError) as exc:
        err_msg = f"源目录只读预检失败：{exc}"
    finally:
        if src_fd >= 0:
            qmt_fsroot.close_fd_or_note(src_fd, None)
    return raise_sanitized(StagingBoundaryError, err_msg or "源目录只读预检失败")


def precheck_readonly(options: StagingOptions) -> PrecheckResult:
    """Run strictly read-only prechecks prior to any directory/lock creation."""
    if not isinstance(options.seed, str) or not options.seed:
        raise StagingBoundaryError("--seed 必须是非空字符串")
    if (
        isinstance(options.max_bytes, bool)
        or not isinstance(options.max_bytes, int)
        or options.max_bytes <= 0
    ):
        raise StagingBudgetError("--max-bytes 必须是正整数")
    reject_raw_smb_path(options.source, label="--source")
    reject_raw_smb_path(options.staging_root, label="--dest")

    err_msg: str | None = None
    norm_src = ""
    norm_dest = ""
    try:
        norm_src = qmt_fsroot.normalize_abs_path(options.source)
        norm_dest = qmt_fsroot.normalize_abs_path(options.staging_root)
        qmt_fsroot.assert_no_path_overlap({"source": norm_src, "staging": norm_dest})
    except (qmt_fsroot.PathDisciplineError, qmt_fsroot.BoundaryError, ValueError) as exc:
        err_msg = f"源或目标路径非法：{exc}"
    if err_msg is not None:
        raise_sanitized(StagingBoundaryError, err_msg)

    dest_walk = qmt_staging_fs.collect_existing_ancestor_ids(norm_dest, label="staging")
    exp_bytes, exp_sha = _precheck_source_and_dest(norm_src, norm_dest, dest_walk, options)
    if options.max_bytes < exp_bytes:
        raise StagingBudgetError(
            f"--max-bytes ({options.max_bytes}) 小于 export_log.csv 字节数 ({exp_bytes})"
        )
    return PrecheckResult(
        norm_src=norm_src,
        norm_dest=norm_dest,
        export_log_bytes=exp_bytes,
        export_log_sha256=exp_sha,
    )


def _bootstrap_initial_run(
    conn: sqlite3.Connection,
    src_fd: int,
    fds: tuple[int, int, int],
    options: StagingOptions,
    precheck: PrecheckResult,
) -> None:
    stg_fd, tmp_fd, committed_fd = fds
    if not qmt_staging_recovery.validate_single_entry_subdir(
        stg_fd, COMMITTED_DIR_NAME, EXPORT_LOG_NAME
    ):
        raise StagingBoundaryError("committed/ 包含非法或非引导期条目，拒绝初始化 runs")
    src_validator = (
        (lambda fd, st: options.source_fd_validator(src_fd, fd, st))
        if options.source_fd_validator is not None
        else None
    )
    exp_bytes, exp_sha = qmt_staging_recovery.copy_or_adopt_export_log(
        src_fd,
        tmp_fd,
        committed_fd,
        precheck,
        options.max_bytes,
        src_validator=src_validator,
    )
    log_fd = -1
    try:
        log_fd, _ = qmt_fsroot._open_regular_probe(
            committed_fd, EXPORT_LOG_NAME, flags=os.O_RDONLY
        )
        with os.fdopen(log_fd, "rb", closefd=False) as fh:
            entries = qmt_ingest.parse_export_log(fh)
    finally:
        if log_fd >= 0:
            qmt_fsroot.close_fd_or_note(log_fd, None)

    codes, _stats = qmt_pool.prefilter(entries)
    universe = qmt_pool.freeze_universe(codes, seed=options.seed)
    universe_json = json.dumps(universe, ensure_ascii=False, separators=(",", ":"))
    now = qmt_staging_recovery.utc_now_iso()

    with qmt_staging_recovery.durable_tx(conn, stg_fd):
        conn.execute(
            "INSERT INTO run_universe(run_id, universe_json) VALUES (1, ?)",
            (universe_json,),
        )
        conn.execute(
            """
            INSERT INTO runs(
                run_id, seed, source_path_norm, export_log_sha256, export_log_bytes,
                max_bytes, cursor_sh, cursor_sz, cursor_bj, source_verified, status, updated_at
            ) VALUES (1, ?, ?, ?, ?, ?, 0, 0, 0, 0, 'running', ?)
            """,
            (options.seed, precheck.norm_src, exp_sha, exp_bytes, options.max_bytes, now),
        )


def _row_to_run_state(row: tuple) -> RunState:
    return RunState(
        seed=row[0],
        source_path_norm=row[1],
        export_log_sha256=row[2],
        export_log_bytes=row[3],
        max_bytes=row[4],
        cursor_sh=row[5],
        cursor_sz=row[6],
        cursor_bj=row[7],
        source_verified=row[8],
        status=row[9],
        updated_at=row[10],
    )


def _row_to_stock_record(row: tuple) -> StockRecord:
    return StockRecord(
        stock_code=row[0],
        market=row[1],
        universe_idx=row[2],
        attempts=row[3],
        prior_status=row[4],
        rel_1m=row[5],
        rel_daily=row[6],
        bytes_1m=row[7],
        bytes_daily=row[8],
        sha256_1m=row[9],
        sha256_daily=row[10],
        status=row[11],
        error_reason=row[12],
        updated_at=row[13],
    )


def _load_run_state_raw(conn: sqlite3.Connection) -> RunState | None:
    row = conn.execute(
        """
        SELECT seed, source_path_norm, export_log_sha256, export_log_bytes, max_bytes,
               cursor_sh, cursor_sz, cursor_bj, source_verified, status, updated_at
        FROM runs WHERE run_id = 1
        """
    ).fetchone()
    return None if row is None else _row_to_run_state(row)


def _verify_one_committed_entry(
    stock_fd: int,
    stock_code: str,
    entry: os.DirEntry[str],
    expected: dict[str, tuple[int, str]],
    *,
    verify_sha: bool,
    fsync_files: bool,
) -> None:
    st = entry.stat(follow_symlinks=False)
    if not stat.S_ISREG(st.st_mode):
        raise StagingIntegrityError(f"committed/{stock_code}/{entry.name} 不是普通文件")
    exp_size, exp_sha = expected[entry.name]
    if verify_sha:
        actual_size, actual_sha = qmt_staging_fs.read_regular_file_digest(stock_fd, entry.name)
        if (actual_size, actual_sha) != (exp_size, exp_sha):
            raise StagingIntegrityError(
                f"committed/{stock_code}/{entry.name} 字节或 SHA-256 失配"
            )
    elif st.st_size != exp_size:
        raise StagingIntegrityError(
            f"committed/{stock_code}/{entry.name} 字节数失配"
        )
    if fsync_files:
        ffd, _ = qmt_fsroot._open_regular_probe(stock_fd, entry.name, flags=os.O_RDONLY)
        try:
            qmt_fsroot.full_fsync(ffd)
        finally:
            qmt_fsroot.close_fd_or_note(ffd, None)


def _validate_stock_record_paths(rec: StockRecord) -> tuple[str, str]:
    """Validate stored stock_code and relative CSV paths before opening directories."""
    if not isinstance(rec.stock_code, str) or qmt_pool.STOCK_CODE_RE.match(rec.stock_code) is None:
        raise StagingIntegrityError(f"stocks.stock_code 非法：{rec.stock_code!r}")
    if not rec.stock_code.endswith("." + rec.market):
        raise StagingIntegrityError(
            f"stocks.stock_code {rec.stock_code!r} 与 market {rec.market!r} 不匹配"
        )
    leaves: list[str] = []
    for rel in (rec.rel_1m, rec.rel_daily):
        rel_err: str | None = None
        try:
            parts = qmt_fsroot.split_relative_components(rel)
        except (qmt_fsroot.PathDisciplineError, qmt_fsroot.PathEscapeError, ValueError) as exc:
            rel_err = f"stocks 相对路径非法 ({rec.stock_code}: {rel!r}): {exc}"
        if rel_err is not None:
            raise_sanitized(StagingIntegrityError, rel_err)
        if len(parts) != 2 or parts[0] != rec.stock_code or rel != f"{rec.stock_code}/{parts[1]}":
            raise StagingIntegrityError(
                f"stocks 相对路径越界或格式不符：{rec.stock_code!r} -> {rel!r}"
            )
        leaves.append(parts[1])
    if leaves[0] == leaves[1]:
        raise StagingIntegrityError(f"stocks {rec.stock_code} 的 1m 与 daily 文件名冲突")
    return leaves[0], leaves[1]


def _verify_stock_pair_in_committed(
    committed_fd: int, rec: StockRecord, *, verify_sha: bool, fsync_files: bool
) -> bool:
    """Verify committed/<stock_code> pair; return False if directory does not exist."""
    leaf_1m, leaf_daily = _validate_stock_record_paths(rec)
    err_msg: str | None = None
    stock_fd = -1
    try:
        stock_fd = os.open(
            rec.stock_code,
            os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
            dir_fd=committed_fd,
        )
    except FileNotFoundError:
        return False
    except OSError as exc:
        err_msg = f"打开 committed/{rec.stock_code} 失败：{exc}"
    if err_msg is not None:
        raise_sanitized(StagingIntegrityError, err_msg)

    expected = {
        leaf_1m: (rec.bytes_1m, rec.sha256_1m),
        leaf_daily: (rec.bytes_daily, rec.sha256_daily),
    }
    try:
        with os.scandir(stock_fd) as it:
            entries = sorted(it, key=lambda e: e.name)
        names = [e.name for e in entries]
        if set(names) != set(expected) or len(names) != 2:
            raise StagingIntegrityError(
                f"committed/{rec.stock_code} 文件集合异常：{names!r}"
            )
        for entry in entries:
            _verify_one_committed_entry(
                stock_fd,
                rec.stock_code,
                entry,
                expected,
                verify_sha=verify_sha,
                fsync_files=fsync_files,
            )
        if fsync_files:
            qmt_fsroot.full_fsync(stock_fd)
    finally:
        qmt_fsroot.close_fd_or_note(stock_fd, None)
    return True


def _assert_copying_record_in_universe(
    rec: StockRecord, universe: dict[str, list[str]]
) -> None:
    layer = universe.get(rec.market)
    if (
        layer is None
        or isinstance(rec.universe_idx, bool)
        or not isinstance(rec.universe_idx, int)
        or rec.universe_idx < 0
        or rec.universe_idx >= len(layer)
        or layer[rec.universe_idx] != rec.stock_code
    ):
        raise StagingIntegrityError(
            f"copying 记录与 run_universe 不一致：{rec.stock_code!r} idx={rec.universe_idx}"
        )


def _reconcile_copying_rows(
    conn: sqlite3.Connection,
    stg_fd: int,
    tmp_fd: int,
    committed_fd: int,
    universe: dict[str, list[str]],
) -> None:
    rows = conn.execute(
        """
        SELECT stock_code, market, universe_idx, attempts, prior_status,
               rel_1m, rel_daily, bytes_1m, bytes_daily, sha256_1m, sha256_daily,
               status, error_reason, updated_at
        FROM stocks WHERE status = 'copying'
        """
    ).fetchall()
    for raw in rows:
        rec = _row_to_stock_record(raw)
        _assert_copying_record_in_universe(rec, universe)
        exists = _verify_stock_pair_in_committed(
            committed_fd, rec, verify_sha=True, fsync_files=True
        )
        now = qmt_staging_recovery.utc_now_iso()
        with qmt_staging_recovery.durable_tx(conn, stg_fd):
            if exists:
                qmt_fsroot.full_fsync(committed_fd)
                qmt_fsroot.full_fsync(tmp_fd)
                cursor_col = f"cursor_{rec.market.lower()}"
                conn.execute(
                    "UPDATE stocks SET status='committed', prior_status='new', "
                    "error_reason=NULL, updated_at=? WHERE stock_code=?",
                    (now, rec.stock_code),
                )
                conn.execute(
                    f"UPDATE runs SET {cursor_col} = MAX({cursor_col}, ?), updated_at=? "
                    "WHERE run_id = 1",
                    (rec.universe_idx + 1, now),
                )
            elif rec.prior_status == "failed":
                conn.execute(
                    "UPDATE stocks SET status='failed', attempts=MAX(0, attempts - 1), "
                    "updated_at=? WHERE stock_code=?",
                    (now, rec.stock_code),
                )
            else:
                conn.execute("DELETE FROM stocks WHERE stock_code=?", (rec.stock_code,))


def _check_committed_inventory(
    conn: sqlite3.Connection, committed_fd: int, *, verify_existing: bool
) -> dict[str, StockRecord]:
    rows = conn.execute(
        """
        SELECT stock_code, market, universe_idx, attempts, prior_status,
               rel_1m, rel_daily, bytes_1m, bytes_daily, sha256_1m, sha256_daily,
               status, error_reason, updated_at
        FROM stocks WHERE status = 'committed'
        """
    ).fetchall()
    committed_map = {r[0]: _row_to_stock_record(r) for r in rows}

    with os.scandir(committed_fd) as it:
        disk_entries = list(it)
    expected_names = {EXPORT_LOG_NAME} | set(committed_map.keys())
    for entry in disk_entries:
        st = entry.stat(follow_symlinks=False)
        if stat.S_ISLNK(st.st_mode):
            raise StagingIntegrityError(f"committed/ 下存在符号链接：{entry.name!r}")
        if entry.name not in expected_names:
            raise StagingIntegrityError(f"committed/ 下存在未登记条目：{entry.name!r}")

    for rec in committed_map.values():
        if not _verify_stock_pair_in_committed(
            committed_fd, rec, verify_sha=verify_existing, fsync_files=False
        ):
            raise StagingIntegrityError(
                f"已提交股票 {rec.stock_code} 在 committed/ 中缺失"
            )
    return committed_map


def _parse_and_validate_universe(raw_json: str) -> dict[str, list[str]]:
    err_msg: str | None = None
    try:
        data = json.loads(raw_json)
        return qmt_pool.require_universe(data)
    except (json.JSONDecodeError, ValueError, TypeError) as exc:
        err_msg = f"run_universe 数据损坏：{exc}"
    if err_msg is not None:
        raise_sanitized(StagingIntegrityError, err_msg)
    return {}


def _validate_resume_run_identity(
    conn: sqlite3.Connection,
    run: RunState,
    options: StagingOptions,
    precheck: PrecheckResult,
) -> tuple[bool, dict[str, list[str]]]:
    uni_row = conn.execute("SELECT universe_json FROM run_universe WHERE run_id = 1").fetchone()
    if uni_row is None:
        raise StagingIntegrityError("run_universe 缺失")
    universe = _parse_and_validate_universe(uni_row[0])
    if run.seed != options.seed:
        raise StagingIntegrityError(
            f"seed 不匹配：staging={run.seed!r}, requested={options.seed!r}"
        )
    if run.source_path_norm != precheck.norm_src:
        raise StagingIntegrityError(
            "请求源路径与既有 staging 记录不一致，拒绝混源续传："
            f"staging={run.source_path_norm!r}, requested={precheck.norm_src!r}"
        )
    drifted = (precheck.export_log_bytes, precheck.export_log_sha256) != (
        run.export_log_bytes,
        run.export_log_sha256,
    )
    allow_drift_to_seal = run.status == "running" or (
        run.source_verified == 0 and run.status != "failed"
    )
    if drifted and not allow_drift_to_seal:
        raise StagingIntegrityError("源 export_log.csv 与既有 staging 记录不一致，拒绝混源续传")
    return drifted, universe


def _reconcile_existing_run(
    conn: sqlite3.Connection,
    fds: tuple[int, int, int],
    run: RunState,
    universe: dict[str, list[str]],
    options: StagingOptions,
) -> None:
    stg_fd, tmp_fd, committed_fd = fds
    c_bytes, c_sha = qmt_staging_fs.read_regular_file_digest(committed_fd, EXPORT_LOG_NAME)
    if (c_bytes, c_sha) != (run.export_log_bytes, run.export_log_sha256):
        raise StagingIntegrityError("committed/export_log.csv 与 runs 记录不一致")

    _reconcile_copying_rows(conn, stg_fd, tmp_fd, committed_fd, universe)
    committed_map = _check_committed_inventory(
        conn, committed_fd, verify_existing=options.verify_existing
    )
    committed_payload_bytes = run.export_log_bytes + sum(
        r.bytes_1m + r.bytes_daily for r in committed_map.values()
    )

    if options.max_bytes < committed_payload_bytes:
        raise StagingBudgetError(
            f"续传 --max-bytes ({options.max_bytes}) 小于已提交载荷字节 "
            f"({committed_payload_bytes})，拒绝降额并保留现有状态"
        )
    if run.status == "failed":
        raise StagingIntegrityError("staging 处于 failed 状态，拒绝静默续跑")

    if options.max_bytes != run.max_bytes:
        with qmt_staging_recovery.durable_tx(conn, stg_fd):
            conn.execute(
                "UPDATE runs SET max_bytes = ?, updated_at = ? WHERE run_id = 1",
                (options.max_bytes, qmt_staging_recovery.utc_now_iso()),
            )


class StagingSession:
    """Exclusive write-locked staging session with atomic per-stock and run transitions."""

    def __init__(
        self,
        *,
        norm_dest: str,
        fds: tuple[int, int, int, int],
        conn: sqlite3.Connection,
        source_log_drifted: bool = False,
    ) -> None:
        self.norm_dest = norm_dest
        self.stg_fd, self.lock_fd, self.tmp_fd, self.committed_fd = fds
        self.conn = conn
        self.source_log_drifted = source_log_drifted
        self._closed = False

    def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        try:
            self.conn.close()
        finally:
            for fd in (self.committed_fd, self.tmp_fd, self.lock_fd, self.stg_fd):
                qmt_fsroot.close_fd_or_note(fd, None)

    def __enter__(self) -> StagingSession:
        return self

    def __exit__(self, _exc_type, exc, _tb) -> bool:
        del exc
        self.close()
        return False

    def load_run_state(self) -> RunState:
        run = _load_run_state_raw(self.conn)
        if run is None:
            raise StagingIntegrityError("runs 表为空")
        return run

    def load_universe(self) -> dict[str, list[str]]:
        row = self.conn.execute(
            "SELECT universe_json FROM run_universe WHERE run_id = 1"
        ).fetchone()
        if row is None:
            raise StagingIntegrityError("run_universe 表为空")
        return _parse_and_validate_universe(row[0])

    def load_failed_records(self) -> list[dict]:
        rows = self.conn.execute(
            """
            SELECT stock_code, market, universe_idx, attempts, error_reason
            FROM stocks WHERE status = 'failed'
            ORDER BY CASE market WHEN 'SH' THEN 0 WHEN 'SZ' THEN 1 ELSE 2 END, universe_idx
            """
        ).fetchall()
        return [
            {
                "stock_code": r[0],
                "market": r[1],
                "universe_idx": r[2],
                "attempts": r[3],
                "reason": r[4] or "",
            }
            for r in rows
        ]

    def get_stock_record(self, stock_code: str) -> StockRecord | None:
        row = self.conn.execute(
            """
            SELECT stock_code, market, universe_idx, attempts, prior_status,
                   rel_1m, rel_daily, bytes_1m, bytes_daily, sha256_1m, sha256_daily,
                   status, error_reason, updated_at
            FROM stocks WHERE stock_code = ?
            """,
            (stock_code,),
        ).fetchone()
        return None if row is None else _row_to_stock_record(row)

    def committed_payload_bytes(self) -> int:
        run = self.load_run_state()
        row = self.conn.execute(
            "SELECT COALESCE(SUM(bytes_1m + bytes_daily), 0) "
            "FROM stocks WHERE status = 'committed'"
        ).fetchone()
        stock_bytes = 0 if row is None else int(row[0])
        return run.export_log_bytes + stock_bytes

    def remaining_bytes(self) -> int:
        run = self.load_run_state()
        return max(0, run.max_bytes - self.committed_payload_bytes())

    def mark_running(self) -> None:
        with qmt_staging_recovery.durable_tx(self.conn, self.stg_fd):
            self.conn.execute(
                "UPDATE runs SET status='running', source_verified=0, updated_at=? "
                "WHERE run_id = 1",
                (qmt_staging_recovery.utc_now_iso(),),
            )

    def record_copying(
        self,
        slot: qmt_pool.Slot,
        pair: tuple[str, str],
        sizes_and_shas: tuple[int, str, int, str],
        attempts: int,
    ) -> None:
        """Txn 1: persist status='copying' before renaming tmp/<stock> to committed/<stock>."""
        rel_1m, rel_daily = pair
        b_1m, s_1m, b_daily, s_daily = sizes_and_shas
        existing = self.get_stock_record(slot.code)
        prior_status = "failed" if (existing and existing.status == "failed") else "new"
        with qmt_staging_recovery.durable_tx(self.conn, self.stg_fd):
            self.conn.execute(
                """
                INSERT INTO stocks(
                    stock_code, market, universe_idx, attempts, prior_status,
                    rel_1m, rel_daily, bytes_1m, bytes_daily, sha256_1m, sha256_daily,
                    status, error_reason, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'copying', NULL, ?)
                ON CONFLICT(stock_code) DO UPDATE SET
                    attempts = excluded.attempts,
                    prior_status = excluded.prior_status,
                    rel_1m = excluded.rel_1m,
                    rel_daily = excluded.rel_daily,
                    bytes_1m = excluded.bytes_1m,
                    bytes_daily = excluded.bytes_daily,
                    sha256_1m = excluded.sha256_1m,
                    sha256_daily = excluded.sha256_daily,
                    status = 'copying',
                    error_reason = NULL,
                    updated_at = excluded.updated_at
                """,
                (
                    slot.code,
                    slot.market,
                    slot.universe_idx,
                    attempts,
                    prior_status,
                    rel_1m,
                    rel_daily,
                    b_1m,
                    b_daily,
                    s_1m,
                    s_daily,
                    qmt_staging_recovery.utc_now_iso(),
                ),
            )

    def commit_stock(self, slot: qmt_pool.Slot) -> None:
        """Txn 2: mark stock committed and advance market cursor."""
        now = qmt_staging_recovery.utc_now_iso()
        cursor_col = f"cursor_{slot.market.lower()}"
        with qmt_staging_recovery.durable_tx(self.conn, self.stg_fd):
            self.conn.execute(
                "UPDATE stocks SET status='committed', prior_status='new', "
                "error_reason=NULL, updated_at=? WHERE stock_code=?",
                (now, slot.code),
            )
            self.conn.execute(
                f"UPDATE runs SET {cursor_col} = MAX({cursor_col}, ?), updated_at=? "
                "WHERE run_id = 1",
                (slot.universe_idx + 1, now),
            )

    def record_stock_failure(
        self, slot: qmt_pool.Slot, *, attempts: int, reason: str
    ) -> None:
        """Record a retryable or exhausted stock failure and advance cursor."""
        safe_reason = redact_smb_credentials(reason)
        now = qmt_staging_recovery.utc_now_iso()
        cursor_col = f"cursor_{slot.market.lower()}"
        with qmt_staging_recovery.durable_tx(self.conn, self.stg_fd):
            self.conn.execute(
                """
                INSERT INTO stocks(
                    stock_code, market, universe_idx, attempts, prior_status,
                    rel_1m, rel_daily, bytes_1m, bytes_daily, sha256_1m, sha256_daily,
                    status, error_reason, updated_at
                ) VALUES (?, ?, ?, ?, 'failed', '', '', 0, 0, '', '', 'failed', ?, ?)
                ON CONFLICT(stock_code) DO UPDATE SET
                    attempts = excluded.attempts,
                    prior_status = 'failed',
                    status = 'failed',
                    error_reason = excluded.error_reason,
                    updated_at = excluded.updated_at
                """,
                (slot.code, slot.market, slot.universe_idx, attempts, safe_reason, now),
            )
            self.conn.execute(
                f"UPDATE runs SET {cursor_col} = MAX({cursor_col}, ?), updated_at=? "
                "WHERE run_id = 1",
                (slot.universe_idx + 1, now),
            )

    def seal_run(self, *, status: str, source_verified: int) -> None:
        if status not in ("completed", "stopped_cap", "failed"):
            raise ValueError(f"非法封签状态：{status!r}")
        if source_verified not in (0, 1):
            raise ValueError(f"非法 source_verified：{source_verified!r}")
        with qmt_staging_recovery.durable_tx(self.conn, self.stg_fd):
            self.conn.execute(
                "UPDATE runs SET status=?, source_verified=?, updated_at=? WHERE run_id = 1",
                (status, source_verified, qmt_staging_recovery.utc_now_iso()),
            )


def _open_checked_subdir(
    stg_fd: int, name: str, *, stg_dev: int, options: StagingOptions
) -> int:
    fd = qmt_staging_fs.ensure_subdir(stg_fd, name, options)
    try:
        qmt_staging_fs.assert_child_dir_same_dev((stg_fd, fd), label=name, expected_dev=stg_dev)
    except BaseException:
        qmt_fsroot.close_fd_or_note(fd, None)
        raise
    return fd


def open_staging_session(options: StagingOptions) -> StagingSession:
    """Perform read-only precheck, 6-branch recovery, layout setup, and reconcile/bootstrap."""
    precheck = precheck_readonly(options)
    with contextlib.ExitStack() as stack:
        stg_fd, branch = qmt_staging_recovery.open_or_create_staging_root(
            precheck.norm_dest, options
        )
        stack.callback(qmt_fsroot.close_fd_or_note, stg_fd, None)
        stg_dev = os.fstat(stg_fd).st_dev

        lock_fd, conn = qmt_staging_recovery.open_branch_connection(
            stg_fd, precheck.norm_dest, branch, options
        )
        # Register lock_fd before conn so LIFO unwind closes SQLite before releasing flock.
        stack.callback(qmt_fsroot.close_fd_or_note, lock_fd, None)
        stack.callback(conn.close)

        tmp_fd = _open_checked_subdir(stg_fd, TMP_DIR_NAME, stg_dev=stg_dev, options=options)
        stack.callback(qmt_fsroot.close_fd_or_note, tmp_fd, None)
        committed_fd = _open_checked_subdir(
            stg_fd, COMMITTED_DIR_NAME, stg_dev=stg_dev, options=options
        )
        stack.callback(qmt_fsroot.close_fd_or_note, committed_fd, None)

        run = _load_run_state_raw(conn)
        source_log_drifted = False
        if run is None:
            qmt_staging_fs.clean_dir_contents(tmp_fd, label=TMP_DIR_NAME, expected_dev=stg_dev)
            src_fd = qmt_fsroot.open_root(precheck.norm_src, create_leaf=False)
            try:
                _bootstrap_initial_run(
                    conn, src_fd, (stg_fd, tmp_fd, committed_fd), options, precheck
                )
            finally:
                qmt_fsroot.close_fd_or_note(src_fd, None)
        else:
            source_log_drifted, universe = _validate_resume_run_identity(
                conn, run, options, precheck
            )
            qmt_staging_fs.clean_dir_contents(tmp_fd, label=TMP_DIR_NAME, expected_dev=stg_dev)
            _reconcile_existing_run(
                conn, (stg_fd, tmp_fd, committed_fd), run, universe, options
            )

        # Ownership of session fds and conn transfers to StagingSession only on success.
        session = StagingSession(
            norm_dest=precheck.norm_dest,
            fds=(stg_fd, lock_fd, tmp_fd, committed_fd),
            conn=conn,
            source_log_drifted=source_log_drifted,
        )
        stack.pop_all()
        return session


def _open_verified_ro_subdir(
    stg_fd: int,
    name: str,
    *,
    stg_dev: int,
    allow_ephemeral_fs_for_test: bool,
    fs_type_probe: Callable[[int | str], str] | None,
) -> int:
    fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=stg_fd)
    try:
        qmt_staging_fs.assert_child_dir_same_dev((stg_fd, fd), label=name, expected_dev=stg_dev)
        qmt_staging_fs.assert_durable_fs(
            fd,
            label=name,
            allow_ephemeral_fs_for_test=allow_ephemeral_fs_for_test,
            fs_type_probe=fs_type_probe,
        )
    except BaseException:
        qmt_fsroot.close_fd_or_note(fd, None)
        raise
    return fd


def _verify_clean_dirs_and_fs(
    stg_fd: int,
    stack: contextlib.ExitStack,
    *,
    allow_ephemeral_fs_for_test: bool,
    fs_type_probe: Callable[[int | str], str] | None,
) -> int:
    snap = qmt_staging_recovery.inspect_top_level(stg_fd)
    if (
        snap.symlinks
        or snap.unknown
        or SQLITE_JOURNAL_NAME in snap.fixed_types
        or not qmt_staging_recovery.fixed_types_valid(snap.fixed_types)
        or not qmt_staging_recovery.is_valid_bootstrap_marker(stg_fd)
        or SQLITE_DB_NAME not in snap.fixed_types
        or COMMITTED_DIR_NAME not in snap.fixed_types
    ):
        raise StagingIntegrityError("staging 目录状态不洁净或缺少关键文件")

    stg_dev = os.fstat(stg_fd).st_dev
    qmt_staging_recovery.assert_db_durable_fs(
        stg_fd,
        expected_dev=stg_dev,
        allow_ephemeral_fs_for_test=allow_ephemeral_fs_for_test,
        fs_type_probe=fs_type_probe,
    )
    committed_fd = _open_verified_ro_subdir(
        stg_fd,
        COMMITTED_DIR_NAME,
        stg_dev=stg_dev,
        allow_ephemeral_fs_for_test=allow_ephemeral_fs_for_test,
        fs_type_probe=fs_type_probe,
    )
    stack.callback(qmt_fsroot.close_fd_or_note, committed_fd, None)
    if TMP_DIR_NAME in snap.fixed_types:
        tmp_fd = _open_verified_ro_subdir(
            stg_fd,
            TMP_DIR_NAME,
            stg_dev=stg_dev,
            allow_ephemeral_fs_for_test=allow_ephemeral_fs_for_test,
            fs_type_probe=fs_type_probe,
        )
        stack.callback(qmt_fsroot.close_fd_or_note, tmp_fd, None)
    return committed_fd


def _verify_clean_sqlite_and_files(norm_dest: str, committed_fd: int) -> CleanStagingSnapshot:
    conn = qmt_staging_recovery.open_sqlite_ro_verified(norm_dest)
    try:
        if qmt_staging_recovery.inspect_staging_meta_conn(conn) != "valid":
            raise StagingIntegrityError("staging_meta 无效")
        run = _load_run_state_raw(conn)
        if run is None or run.source_verified != 1 or run.status not in (
            "completed",
            "stopped_cap",
        ):
            raise StagingIntegrityError("staging 尚未通过批尾校验并封签")
        copying_count = conn.execute(
            "SELECT COUNT(*) FROM stocks WHERE status = 'copying'"
        ).fetchone()[0]
        if copying_count != 0:
            raise StagingIntegrityError(f"staging 仍存在 {copying_count} 条 copying 记录")
        c_bytes, c_sha = qmt_staging_fs.read_regular_file_digest(committed_fd, EXPORT_LOG_NAME)
        if (c_bytes, c_sha) != (run.export_log_bytes, run.export_log_sha256):
            raise StagingIntegrityError("committed/export_log.csv 与 runs 记录不一致")
        uni_row = conn.execute(
            "SELECT universe_json FROM run_universe WHERE run_id = 1"
        ).fetchone()
        if uni_row is None:
            raise StagingIntegrityError("run_universe 缺失")
        committed_stocks = _check_committed_inventory(conn, committed_fd, verify_existing=True)
        return CleanStagingSnapshot(
            staging_root=norm_dest,
            run=run,
            universe=_parse_and_validate_universe(uni_row[0]),
            committed_stocks=committed_stocks,
        )
    finally:
        conn.close()


def verify_staging_clean(
    staging_root: str,
    *,
    allow_ephemeral_fs_for_test: bool = False,
    fs_type_probe: Callable[[int | str], str] | None = None,
) -> CleanStagingSnapshot:
    """Verify sealed staging under shared lock (LOCK_SH|LOCK_NB) with full SHA-256 check."""
    reject_raw_smb_path(staging_root, label="staging_root")
    norm_err: str | None = None
    norm_dest = ""
    try:
        norm_dest = qmt_fsroot.normalize_abs_path(staging_root)
    except qmt_fsroot.PathDisciplineError as exc:
        norm_err = f"staging 路径不合法：{exc}"
    if norm_err is not None:
        raise_sanitized(StagingBoundaryError, norm_err)

    err_msg: str | None = None
    with contextlib.ExitStack() as stack:
        try:
            stg_fd = qmt_fsroot.open_root(norm_dest, create_leaf=False)
            stack.callback(qmt_fsroot.close_fd_or_note, stg_fd, None)
            qmt_staging_fs.assert_durable_fs(
                stg_fd,
                label="staging_root",
                allow_ephemeral_fs_for_test=allow_ephemeral_fs_for_test,
                fs_type_probe=fs_type_probe,
            )
            lock_fd, _ = qmt_staging_fs.acquire_staging_lock(
                stg_fd, LOCK_FILE_NAME, exclusive=False, create=False
            )
            stack.callback(qmt_fsroot.close_fd_or_note, lock_fd, None)
            committed_fd = _verify_clean_dirs_and_fs(
                stg_fd,
                stack,
                allow_ephemeral_fs_for_test=allow_ephemeral_fs_for_test,
                fs_type_probe=fs_type_probe,
            )
            return _verify_clean_sqlite_and_files(norm_dest, committed_fd)
        except StagingError:
            raise
        except (OSError, sqlite3.DatabaseError, ValueError, qmt_fsroot.BoundaryError) as exc:
            err_msg = f"verify_staging_clean 失败：{exc}"
    return raise_sanitized(StagingIntegrityError, err_msg or "verify_staging_clean 失败")
