# backend/qmt_staging_recovery.py
"""Staging layout validation, SQLite PRAGMA/tx helpers, 6-branch classification, and recovery."""
from __future__ import annotations

import contextlib
import json
import os
import posixpath
import re
import sqlite3
import stat
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from datetime import UTC, datetime
from urllib.parse import quote

import qmt_fsroot
import qmt_staging_fs
from qmt_staging_fs import (
    PrecheckResult,
    StagingBoundaryError,
    StagingBudgetError,
    StagingIntegrityError,
    StagingOptions,
    raise_sanitized,
)

TOOL_NAME = "qmt_staging"
SCHEMA_VERSION = 1

BOOTSTRAP_MARKER_NAME = ".staging_bootstrap.json"
LOCK_FILE_NAME = ".staging.lock"
SQLITE_DB_NAME = "staging.sqlite3"
SQLITE_JOURNAL_NAME = "staging.sqlite3-journal"
TMP_DIR_NAME = "tmp"
COMMITTED_DIR_NAME = "committed"
EXPORT_LOG_NAME = "export_log.csv"
EXPORT_LOG_PART_NAME = "export_log.csv.part"

_MARKER_MAX_BYTES = 64 * 1024

LEGACY_4B_MARKERS = frozenset({
    "fetch_manifest.json",
    ".inflight.json",
    ".staging_owner.json",
})

BOOTSTRAP_TMP_RE = re.compile(
    r"^\.staging_bootstrap\.json\.[0-9]+\.[0-9a-f]{12}\.tmp\Z"
)

ALLOWED_TOP_LEVEL_FIXED = frozenset({
    LOCK_FILE_NAME,
    BOOTSTRAP_MARKER_NAME,
    SQLITE_DB_NAME,
    SQLITE_JOURNAL_NAME,
    TMP_DIR_NAME,
    COMMITTED_DIR_NAME,
})

_REQUIRED_STAGING_TABLES = frozenset({"staging_meta", "run_universe", "runs", "stocks"})
_STAGING_META_COLUMNS = frozenset({"id", "tool", "schema_version", "created_at"})

_SCHEMA_STATEMENTS: tuple[str, ...] = (
    """
    CREATE TABLE IF NOT EXISTS staging_meta (
        id              INTEGER PRIMARY KEY CHECK (id = 1),
        tool            TEXT NOT NULL CHECK (tool = 'qmt_staging'),
        schema_version  INTEGER NOT NULL CHECK (schema_version = 1),
        created_at      TEXT NOT NULL
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS run_universe (
        run_id          INTEGER PRIMARY KEY CHECK (run_id = 1),
        universe_json   TEXT NOT NULL
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS runs (
        run_id              INTEGER PRIMARY KEY CHECK (run_id = 1),
        seed                TEXT NOT NULL,
        source_path_norm    TEXT NOT NULL,
        export_log_sha256   TEXT NOT NULL,
        export_log_bytes    INTEGER NOT NULL CHECK (export_log_bytes >= 0),
        max_bytes           INTEGER NOT NULL CHECK (max_bytes > 0),
        cursor_sh           INTEGER NOT NULL CHECK (cursor_sh >= 0),
        cursor_sz           INTEGER NOT NULL CHECK (cursor_sz >= 0),
        cursor_bj           INTEGER NOT NULL CHECK (cursor_bj >= 0),
        source_verified     INTEGER NOT NULL DEFAULT 0 CHECK (source_verified IN (0, 1)),
        status              TEXT NOT NULL CHECK (
                                status IN ('running', 'completed', 'stopped_cap', 'failed')
                            ),
        updated_at          TEXT NOT NULL
    )
    """,
    """
    CREATE TABLE IF NOT EXISTS stocks (
        stock_code          TEXT PRIMARY KEY,
        market              TEXT NOT NULL CHECK (market IN ('SH', 'SZ', 'BJ')),
        universe_idx        INTEGER NOT NULL CHECK (universe_idx >= 0),
        attempts            INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
        prior_status        TEXT NOT NULL DEFAULT 'new' CHECK (prior_status IN ('new', 'failed')),
        rel_1m              TEXT NOT NULL,
        rel_daily           TEXT NOT NULL,
        bytes_1m            INTEGER NOT NULL CHECK (bytes_1m >= 0),
        bytes_daily         INTEGER NOT NULL CHECK (bytes_daily >= 0),
        sha256_1m           TEXT NOT NULL,
        sha256_daily        TEXT NOT NULL,
        status              TEXT NOT NULL CHECK (status IN ('copying', 'committed', 'failed')),
        error_reason        TEXT,
        updated_at          TEXT NOT NULL
    )
    """,
)


@dataclass
class TopLevelSnapshot:
    """Top-level entries under `staging_root` inspected without following symlinks."""

    empty: bool
    symlinks: list[str]
    fixed_types: dict[str, str]
    bootstrap_tmps: list[str]
    unknown: list[str]
    lock_size: int | None


def utc_now_iso() -> str:
    """Return current UTC timestamp in ISO-8601 second precision."""
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


@contextlib.contextmanager
def durable_tx(conn: sqlite3.Connection, stg_fd: int) -> Iterator[None]:
    """Execute one BEGIN IMMEDIATE transaction, committing and full_fsyncing stg_fd."""
    conn.execute("BEGIN IMMEDIATE")
    try:
        yield
        if conn.in_transaction:
            conn.execute("COMMIT")
            qmt_fsroot.full_fsync(stg_fd)
    except BaseException:
        if conn.in_transaction:
            conn.execute("ROLLBACK")
        raise


def _file_kind_from_stat(st: os.stat_result) -> str:
    if stat.S_ISLNK(st.st_mode):
        return "symlink"
    if stat.S_ISREG(st.st_mode):
        return "file"
    if stat.S_ISDIR(st.st_mode):
        return "dir"
    return "other"


def inspect_top_level(stg_fd: int) -> TopLevelSnapshot:
    """Classify top-level directory entries under stg_fd without following symlinks."""
    symlinks: list[str] = []
    fixed_types: dict[str, str] = {}
    bootstrap_tmps: list[str] = []
    unknown: list[str] = []
    lock_size: int | None = None

    with os.scandir(stg_fd) as it:
        entries = sorted(it, key=lambda e: e.name)

    for entry in entries:
        st = entry.stat(follow_symlinks=False)
        kind = _file_kind_from_stat(st)
        name = entry.name
        if kind == "symlink":
            symlinks.append(name)
        elif name in ALLOWED_TOP_LEVEL_FIXED:
            fixed_types[name] = kind
            if name == LOCK_FILE_NAME and kind == "file":
                lock_size = st.st_size
        elif BOOTSTRAP_TMP_RE.match(name) is not None and kind == "file":
            bootstrap_tmps.append(name)
        else:
            unknown.append(name)

    return TopLevelSnapshot(
        empty=len(entries) == 0,
        symlinks=symlinks,
        fixed_types=fixed_types,
        bootstrap_tmps=bootstrap_tmps,
        unknown=unknown,
        lock_size=lock_size,
    )


def fixed_types_valid(fixed_types: dict[str, str]) -> bool:
    """Verify fixed top-level staging entries have their expected file/dir inode kinds."""
    file_keys = {LOCK_FILE_NAME, BOOTSTRAP_MARKER_NAME, SQLITE_DB_NAME, SQLITE_JOURNAL_NAME}
    dir_keys = {TMP_DIR_NAME, COMMITTED_DIR_NAME}
    for name, kind in fixed_types.items():
        expected = "file" if name in file_keys else ("dir" if name in dir_keys else kind)
        if kind != expected:
            return False
    return True


def is_valid_bootstrap_marker(stg_fd: int) -> bool:
    """Read .staging_bootstrap.json without following symlinks and verify identity."""
    fd = -1
    try:
        fd, st = qmt_fsroot._open_regular_probe(
            stg_fd, BOOTSTRAP_MARKER_NAME, flags=os.O_RDONLY
        )
        if not stat.S_ISREG(st.st_mode) or st.st_size > _MARKER_MAX_BYTES:
            return False
        raw = os.read(fd, _MARKER_MAX_BYTES + 1)
        if len(raw) > _MARKER_MAX_BYTES:
            return False
        data = json.loads(raw.decode("utf-8"))
    except (OSError, ValueError, UnicodeDecodeError, qmt_fsroot.BoundaryError):
        return False
    finally:
        if fd >= 0:
            qmt_fsroot.close_fd_or_note(fd, None)
    return (
        isinstance(data, dict)
        and data.get("tool") == TOOL_NAME
        and data.get("schema_version") == SCHEMA_VERSION
        and not isinstance(data.get("schema_version"), bool)
    )


def write_bootstrap_marker(stg_fd: int) -> None:
    """Atomically persist the permanent .staging_bootstrap.json ownership marker."""
    payload = {"tool": TOOL_NAME, "schema_version": SCHEMA_VERSION}
    raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    qmt_fsroot.atomic_write_bytes(stg_fd, BOOTSTRAP_MARKER_NAME, raw, full_sync=True)


def validate_single_entry_subdir(stg_fd: int, subdir: str, allowed_file: str | None) -> bool:
    """Return True if subdir does not exist or contains at most allowed_file."""
    try:
        sub_fd = os.open(
            subdir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=stg_fd
        )
    except FileNotFoundError:
        return True
    except OSError:
        return False
    try:
        with os.scandir(sub_fd) as it:
            entries = list(it)
        if len(entries) > 1:
            return False
        for entry in entries:
            st = entry.stat(follow_symlinks=False)
            if not stat.S_ISREG(st.st_mode) or entry.name != allowed_file:
                return False
        return True
    finally:
        qmt_fsroot.close_fd_or_note(sub_fd, None)


def validate_branch_c_subdirs(stg_fd: int) -> bool:
    """Verify Branch C directories hold at most initial export_log bootstrap files."""
    return validate_single_entry_subdir(
        stg_fd, TMP_DIR_NAME, EXPORT_LOG_PART_NAME
    ) and validate_single_entry_subdir(stg_fd, COMMITTED_DIR_NAME, EXPORT_LOG_NAME)


def _classify_staging_meta_state(
    table_names: set[str], cols: set[str], rows: list[tuple]
) -> str:
    if not _STAGING_META_COLUMNS.issubset(cols):
        return "invalid"
    if not rows:
        return "absent" if table_names == {"staging_meta"} else "invalid"
    if len(rows) != 1:
        return "invalid"
    row_id, tool, schema_ver, created_at = rows[0]
    valid_meta = (
        row_id == 1
        and tool == TOOL_NAME
        and schema_ver == SCHEMA_VERSION
        and isinstance(created_at, str)
        and bool(created_at.strip())
    )
    if valid_meta and _REQUIRED_STAGING_TABLES.issubset(table_names):
        return "valid"
    return "invalid"


def inspect_staging_meta_conn(conn: sqlite3.Connection) -> str:
    """Inspect `staging_meta` strictly; distinguish absent DDL from missing columns."""
    try:
        table_names = {
            row[0]
            for row in conn.execute(
                "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            ).fetchall()
        }
        if "staging_meta" not in table_names:
            return "absent" if not table_names else "invalid"
        col_names = {
            row[1] for row in conn.execute("PRAGMA table_info(staging_meta)").fetchall()
        }
        rows = conn.execute(
            "SELECT id, tool, schema_version, created_at FROM staging_meta"
        ).fetchall()
    except sqlite3.DatabaseError:
        return "invalid"
    return _classify_staging_meta_state(table_names, col_names, rows)


def check_staging_meta_ro(db_path: str) -> str:
    """Return 'valid', 'absent', or 'invalid' using SQLite immutable read-only open."""
    uri = f"file:{quote(db_path)}?mode=ro&immutable=1"
    conn: sqlite3.Connection | None = None
    try:
        conn = sqlite3.connect(uri, uri=True, isolation_level=None)
        return inspect_staging_meta_conn(conn)
    except sqlite3.DatabaseError:
        return "invalid"
    finally:
        if conn is not None:
            conn.close()


def _classify_sqlite_or_c_dir(
    stg_fd: int, norm_dest: str, fixed: dict[str, str], *, marker_ok: bool
) -> str:
    if SQLITE_DB_NAME in fixed and SQLITE_JOURNAL_NAME in fixed:
        return "A-journal" if marker_ok else "D"
    if SQLITE_DB_NAME in fixed:
        meta_state = check_staging_meta_ro(posixpath.join(norm_dest, SQLITE_DB_NAME))
        if meta_state == "valid":
            return "A"
        if meta_state == "absent" and marker_ok and validate_branch_c_subdirs(stg_fd):
            return "C"
        return "D"
    if marker_ok and validate_branch_c_subdirs(stg_fd):
        return "C"
    return "D"


def classify_existing_dir(stg_fd: int, norm_dest: str) -> tuple[str, TopLevelSnapshot]:
    """Classify an existing staging directory into A, A-journal, B, L, C, or D."""
    snap = inspect_top_level(stg_fd)
    if snap.empty:
        return "B", snap
    if snap.symlinks or snap.unknown or not fixed_types_valid(snap.fixed_types):
        return "D", snap
    fixed = snap.fixed_types
    if set(fixed) == {LOCK_FILE_NAME} and snap.lock_size == 0:
        return "L", snap
    has_marker = BOOTSTRAP_MARKER_NAME in fixed
    marker_ok = has_marker and is_valid_bootstrap_marker(stg_fd)
    if has_marker and not marker_ok:
        return "D", snap
    branch = _classify_sqlite_or_c_dir(stg_fd, norm_dest, fixed, marker_ok=marker_ok)
    return branch, snap


def open_sqlite_rw(db_path: str) -> sqlite3.Connection:
    """Open staging SQLite database in durable DELETE rollback-journal mode."""
    conn = sqlite3.connect(db_path, isolation_level=None)
    err_msg: str | None = None
    try:
        conn.execute("PRAGMA page_size = 4096")
        mode = conn.execute("PRAGMA journal_mode = DELETE").fetchone()
        conn.execute("PRAGMA synchronous = FULL")
        conn.execute("PRAGMA fullfsync = ON")
        conn.execute("PRAGMA temp_store = MEMORY")
        if mode is None or str(mode[0]).lower() != "delete":
            err_msg = f"SQLite journal_mode 非 DELETE：{mode!r}"
    except sqlite3.DatabaseError as exc:
        err_msg = f"SQLite PRAGMA 初始化失败：{exc}"
    if err_msg is not None:
        conn.close()
        raise_sanitized(StagingIntegrityError, err_msg)
    return conn


def open_sqlite_ro_verified(norm_dest: str) -> sqlite3.Connection:
    """Open staging SQLite with ?mode=ro&immutable=1 and verify PRAGMA integrity_check."""
    uri = f"file:{quote(posixpath.join(norm_dest, SQLITE_DB_NAME))}?mode=ro&immutable=1"
    conn = sqlite3.connect(uri, uri=True, isolation_level=None)
    row = conn.execute("PRAGMA integrity_check").fetchone()
    if row != ("ok",):
        conn.close()
        raise StagingIntegrityError(f"SQLite integrity_check 失败：{row!r}")
    return conn


def init_sqlite_schema(conn: sqlite3.Connection, stg_fd: int) -> None:
    """Create P1 tables and insert staging_meta in one durable transaction."""
    with durable_tx(conn, stg_fd):
        for stmt in _SCHEMA_STATEMENTS:
            conn.execute(stmt)
        conn.execute(
            "INSERT OR IGNORE INTO staging_meta(id, tool, schema_version, created_at) "
            "VALUES (1, ?, ?, ?)",
            (TOOL_NAME, SCHEMA_VERSION, utc_now_iso()),
        )


def check_sqlite_integrity(conn: sqlite3.Connection) -> None:
    """Verify SQLite PRAGMA integrity_check == ('ok',)."""
    row = conn.execute("PRAGMA integrity_check").fetchone()
    if row != ("ok",):
        raise StagingIntegrityError(f"SQLite integrity_check 失败：{row!r}")


def query_staging_meta_in_rw(conn: sqlite3.Connection) -> str:
    """Inspect staging_meta inside an open connection, sanitizing DatabaseError."""
    err_msg: str | None = None
    try:
        return inspect_staging_meta_conn(conn)
    except sqlite3.DatabaseError as exc:
        err_msg = f"SQLite 恢复查询失败：{exc}"
    if err_msg is not None:
        raise_sanitized(StagingIntegrityError, err_msg)
    return "invalid"


def assert_db_durable_fs(
    stg_fd: int,
    *,
    expected_dev: int | None = None,
    allow_ephemeral_fs_for_test: bool = False,
    fs_type_probe: Callable[[int | str], str] | None = None,
) -> None:
    """Verify staging.sqlite3 is a regular file on the same durable filesystem."""
    db_fd = -1
    try:
        db_fd, st = qmt_fsroot._open_regular_probe(
            stg_fd, SQLITE_DB_NAME, flags=os.O_RDONLY
        )
        if not stat.S_ISREG(st.st_mode):
            raise StagingBoundaryError("staging.sqlite3 不是普通文件")
        if expected_dev is not None and st.st_dev != expected_dev:
            raise StagingBoundaryError("staging.sqlite3 跨越了文件系统挂载边界")
        qmt_staging_fs.assert_durable_fs(
            db_fd,
            label="staging.sqlite3",
            allow_ephemeral_fs_for_test=allow_ephemeral_fs_for_test,
            fs_type_probe=fs_type_probe,
        )
    finally:
        if db_fd >= 0:
            qmt_fsroot.close_fd_or_note(db_fd, None)


def unlink_bootstrap_tmps(stg_fd: int, names: list[str]) -> None:
    """Remove stale .staging_bootstrap.json.<pid>.<hex>.tmp files and fsync stg_fd."""
    for name in names:
        try:
            st = os.stat(name, dir_fd=stg_fd, follow_symlinks=False)
            if stat.S_ISREG(st.st_mode):
                os.unlink(name, dir_fd=stg_fd)
        except FileNotFoundError:
            pass
    if names:
        qmt_fsroot.full_fsync(stg_fd)


def cleanup_cold_journal(
    stg_fd: int, conn: sqlite3.Connection, *, had_journal: bool = True
) -> None:
    """Deterministically remove a cold/empty-header rollback journal after hot recovery."""
    # Deliberately runs a bare BEGIN IMMEDIATE; COMMIT probe (NOT durable_tx) so SQLite
    # either consumes or leaves an inert cold journal we can stat and unlink safely.
    try:
        st = os.stat(SQLITE_JOURNAL_NAME, dir_fd=stg_fd, follow_symlinks=False)
    except FileNotFoundError:
        if had_journal:
            qmt_fsroot.full_fsync(stg_fd)
        return
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise StagingIntegrityError("staging.sqlite3-journal 不是常规文件")

    conn.execute("BEGIN IMMEDIATE")
    conn.execute("COMMIT")

    try:
        st_after = os.stat(SQLITE_JOURNAL_NAME, dir_fd=stg_fd, follow_symlinks=False)
    except FileNotFoundError:
        qmt_fsroot.full_fsync(stg_fd)
        return
    if conn.in_transaction:
        raise StagingIntegrityError("存在未完成事务，无法清理回滚日志")
    if stat.S_ISREG(st_after.st_mode):
        os.unlink(SQLITE_JOURNAL_NAME, dir_fd=stg_fd)
    qmt_fsroot.full_fsync(stg_fd)


def _complete_branch_b_or_l(
    stg_fd: int,
    norm_dest: str,
    branch: str,
    snap: TopLevelSnapshot,
    options: StagingOptions,
) -> sqlite3.Connection:
    allowed_fixed = set(snap.fixed_types) <= {LOCK_FILE_NAME}
    if branch == "B" and (snap.bootstrap_tmps or not allowed_fixed):
        raise StagingBoundaryError("Branch B 锁内目录核验失败")
    if branch == "L" and (set(snap.fixed_types) != {LOCK_FILE_NAME} or snap.lock_size != 0):
        raise StagingBoundaryError("Branch L 锁内目录核验失败")
    stg_dev = os.fstat(stg_fd).st_dev
    write_bootstrap_marker(stg_fd)
    conn = open_sqlite_rw(posixpath.join(norm_dest, SQLITE_DB_NAME))
    try:
        assert_db_durable_fs(
            stg_fd,
            expected_dev=stg_dev,
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
        init_sqlite_schema(conn, stg_fd)
        if branch == "L":
            unlink_bootstrap_tmps(stg_fd, snap.bootstrap_tmps)
    except BaseException:
        conn.close()
        raise
    return conn


def _complete_branch_a_journal(
    stg_fd: int, norm_dest: str, snap: TopLevelSnapshot, options: StagingOptions
) -> sqlite3.Connection:
    if not is_valid_bootstrap_marker(stg_fd) or SQLITE_DB_NAME not in snap.fixed_types:
        raise StagingBoundaryError("A-journal 锁内目录核验失败")
    stg_dev = os.fstat(stg_fd).st_dev
    assert_db_durable_fs(
        stg_fd,
        expected_dev=stg_dev,
        allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
        fs_type_probe=options.fs_type_probe,
    )
    conn = open_sqlite_rw(posixpath.join(norm_dest, SQLITE_DB_NAME))
    try:
        meta_state = query_staging_meta_in_rw(conn)
        if meta_state not in ("valid", "absent"):
            raise StagingIntegrityError("staging_meta 元数据标识不匹配或结构损坏")
        if meta_state == "absent" and not validate_branch_c_subdirs(stg_fd):
            raise StagingBoundaryError("未建表 staging 的 tmp/committed 含非引导条目")
        check_sqlite_integrity(conn)
        cleanup_cold_journal(stg_fd, conn)
        if meta_state == "absent":
            init_sqlite_schema(conn, stg_fd)
        unlink_bootstrap_tmps(stg_fd, snap.bootstrap_tmps)
    except BaseException:
        conn.close()
        raise
    return conn


def _complete_branch_a_or_c(
    stg_fd: int,
    norm_dest: str,
    branch: str,
    snap: TopLevelSnapshot,
    options: StagingOptions,
) -> sqlite3.Connection:
    stg_dev = os.fstat(stg_fd).st_dev
    if SQLITE_DB_NAME in snap.fixed_types:
        assert_db_durable_fs(
            stg_fd,
            expected_dev=stg_dev,
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
    if branch == "C" and (
        not is_valid_bootstrap_marker(stg_fd) or not validate_branch_c_subdirs(stg_fd)
    ):
        raise StagingBoundaryError("Branch C 锁内子目录核验失败")
    if branch == "A":
        if BOOTSTRAP_MARKER_NAME not in snap.fixed_types:
            write_bootstrap_marker(stg_fd)
        elif not is_valid_bootstrap_marker(stg_fd):
            raise StagingBoundaryError("Branch A 存在损坏的 .staging_bootstrap.json")

    conn = open_sqlite_rw(posixpath.join(norm_dest, SQLITE_DB_NAME))
    try:
        if SQLITE_DB_NAME not in snap.fixed_types:
            assert_db_durable_fs(
                stg_fd,
                expected_dev=stg_dev,
                allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
                fs_type_probe=options.fs_type_probe,
            )
        if branch == "C":
            cleanup_cold_journal(
                stg_fd, conn, had_journal=(SQLITE_JOURNAL_NAME in snap.fixed_types)
            )
            init_sqlite_schema(conn, stg_fd)
        elif query_staging_meta_in_rw(conn) != "valid":
            raise StagingIntegrityError("Branch A staging_meta 校验失败")
        check_sqlite_integrity(conn)
        unlink_bootstrap_tmps(stg_fd, snap.bootstrap_tmps)
    except BaseException:
        conn.close()
        raise
    return conn


def open_branch_connection(
    stg_fd: int, norm_dest: str, branch: str, options: StagingOptions
) -> tuple[int, sqlite3.Connection]:
    """Acquire staging lock, re-inspect under lock, and open/recover SQLite by branch."""
    if branch not in ("B", "L", "A-journal", "A", "C"):
        raise StagingBoundaryError(
            "目标目录未通过 qmt_staging 所有权认证（Branch D），拒绝打开或删除任何文件"
        )
    lock_fd, _ = qmt_staging_fs.acquire_staging_lock(
        stg_fd, LOCK_FILE_NAME, exclusive=True, create=True
    )
    try:
        snap = inspect_top_level(stg_fd)
        if snap.symlinks or snap.unknown or not fixed_types_valid(snap.fixed_types):
            raise StagingBoundaryError(f"Branch {branch} 锁内目录核验失败")
        qmt_staging_fs.assert_durable_fs(
            stg_fd,
            label="staging_root",
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
        if branch in ("B", "L"):
            conn = _complete_branch_b_or_l(stg_fd, norm_dest, branch, snap, options)
        elif branch == "A-journal":
            conn = _complete_branch_a_journal(stg_fd, norm_dest, snap, options)
        else:
            conn = _complete_branch_a_or_c(stg_fd, norm_dest, branch, snap, options)
        return lock_fd, conn
    except BaseException:
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        raise


def open_or_create_staging_root(norm_dest: str, options: StagingOptions) -> tuple[int, str]:
    """Open existing staging_root and classify it, or create it cleanly (Branch B)."""
    try:
        stg_fd = qmt_fsroot.open_root(norm_dest, create_leaf=False)
        branch, _ = classify_existing_dir(stg_fd, norm_dest)
    except FileNotFoundError:
        stg_fd = qmt_fsroot.open_root(norm_dest, create_leaf=True)
        parent = posixpath.dirname(norm_dest)
        pfd = qmt_fsroot.open_root(parent, create_leaf=False)
        try:
            qmt_fsroot.full_fsync(pfd)
        finally:
            qmt_fsroot.close_fd_or_note(pfd, None)
        branch = "B"
    try:
        qmt_staging_fs.assert_durable_fs(
            stg_fd,
            label="staging_root",
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
    except BaseException:
        qmt_fsroot.close_fd_or_note(stg_fd, None)
        raise
    return stg_fd, branch


def copy_or_adopt_export_log(
    src_fd: int,
    tmp_fd: int,
    committed_fd: int,
    precheck: PrecheckResult,
    max_bytes: int,
    *,
    src_validator: Callable[[int, os.stat_result], None] | None = None,
) -> tuple[int, str]:
    """Adopt matching committed/export_log.csv or stream-copy it within max_bytes."""
    try:
        st = os.stat(EXPORT_LOG_NAME, dir_fd=committed_fd, follow_symlinks=False)
    except FileNotFoundError:
        st = None

    if st is not None:
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            raise StagingBoundaryError("committed/export_log.csv 不是普通文件")
        c_bytes, c_sha = qmt_staging_fs.read_regular_file_digest(committed_fd, EXPORT_LOG_NAME)
        if (c_bytes, c_sha) != (precheck.export_log_bytes, precheck.export_log_sha256):
            raise StagingIntegrityError("既有 committed/export_log.csv 与源不一致，拒绝接管")
        if max_bytes < c_bytes:
            raise StagingBudgetError(
                f"--max-bytes ({max_bytes}) 小于既有 export_log.csv 字节数 ({c_bytes})"
            )
        fd, _ = qmt_fsroot._open_regular_probe(
            committed_fd, EXPORT_LOG_NAME, flags=os.O_RDONLY
        )
        try:
            qmt_fsroot.full_fsync(fd)
        finally:
            qmt_fsroot.close_fd_or_note(fd, None)
        qmt_fsroot.full_fsync(committed_fd)
        return c_bytes, c_sha

    budget_err: str | None = None
    c_bytes = 0
    c_sha = ""
    try:
        c_bytes, c_sha = qmt_staging_fs.stream_copy_with_budget(
            src_fd,
            EXPORT_LOG_NAME,
            tmp_fd,
            EXPORT_LOG_PART_NAME,
            max_chunk_total=max_bytes,
            src_validator=src_validator,
        )
    except qmt_staging_fs.MaxBytesReached as exc:
        budget_err = str(exc)
    if budget_err is not None:
        raise StagingBudgetError(budget_err)
    os.rename(
        EXPORT_LOG_PART_NAME,
        EXPORT_LOG_NAME,
        src_dir_fd=tmp_fd,
        dst_dir_fd=committed_fd,
    )
    qmt_fsroot.full_fsync(committed_fd)
    qmt_fsroot.full_fsync(tmp_fd)
    return c_bytes, c_sha
