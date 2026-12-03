# backend/qmt_staging.py
"""SQLite-backed QMT staging store, ownership recovery, FS whitelist, and SMB redaction.

Spec: docs/superpowers/specs/2026-12-03-qmt-pipeline-replacement-architecture.md (§6.1–§6.5).
"""
from __future__ import annotations

import contextlib
import ctypes
import errno
import fcntl
import hashlib
import json
import os
import posixpath
import re
import sqlite3
import stat
import sys
import unicodedata
from collections.abc import Callable
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import NoReturn
from urllib.parse import quote

import qmt_fsroot
import qmt_ingest
import qmt_pool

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

DEFAULT_MAX_BYTES = 3 * 1024 * 1024 * 1024  # 3 GiB
_READ_CHUNK_BYTES = 65536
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

LINUX_DURABLE_FS_WHITELIST = frozenset({"ext2", "ext3", "ext4", "xfs", "btrfs", "zfs"})
DARWIN_DURABLE_FS_WHITELIST = frozenset({"apfs", "hfs"})
TEST_EPHEMERAL_FS_ALLOWLIST = frozenset({"tmpfs", "overlay"})

_LINUX_FS_MAGIC: dict[int, str] = {
    0xEF53: "ext4",
    0x58465342: "xfs",
    0x9123683E: "btrfs",
    0x2FC12FC1: "zfs",
    0x01021994: "tmpfs",
    0x794C7630: "overlay",
    0x858458F6: "ramfs",
    0xFF534D42: "cifs",
    0xFE534D42: "smb2",
    0x0000517B: "smbfs",
    0x00006969: "nfs",
    0x65735546: "fuse",
}

_SMB_UNC_START_RE = re.compile(r"(?i)(?:\b(?:smbs?|cifs)://|(?<![A-Za-z0-9_:])//|\\\\)")
_BARE_CRED_HOST_RE = re.compile(
    r"(?<![A-Za-z0-9_@])[^\s/\\<>:@]+:[^\s/\\]+@([^\s/\\\"'<>]+)"
)
_SAFE_HOST_RE = re.compile(r"^(?:[A-Za-z0-9._-]+|\[[0-9A-Fa-f:.]+\])(?::[0-9]{1,5})?\Z")
_RAW_SMB_PREFIX_RE = re.compile(r"(?i)^(?:(?:smbs?|cifs)://|//|\\\\)")
_INLINE_CRED_RE = re.compile(
    r"(?i)\b(password|passwd|pwd|pass|secret|token|username|user)\s*=\s*([^\s,;\"'&]+)"
)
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


# ---------------------------------------------------------------------------
# Exceptions & SMB/UNC Credential Redaction
# ---------------------------------------------------------------------------


def _redact_authority_token(
    raw: str,
    *,
    prefix: str,
    sep: str,
    invalid_token: str,
) -> str:
    """Redact credentials in SMB URI or UNC authority while preserving safe host/share."""
    body = raw[len(prefix) :]
    split_pos = body.find(sep)
    authority = body if split_pos < 0 else body[:split_pos]
    rest = "" if split_pos < 0 else body[split_pos:]
    if not authority:
        return invalid_token
    if "@" in authority:
        _, host_part = authority.rsplit("@", 1)
        host_clean = host_part.split("?", 1)[0].split("#", 1)[0]
        if not host_clean or _SAFE_HOST_RE.match(host_clean) is None:
            return invalid_token
        rest_clean = rest.split("?", 1)[0].split("#", 1)[0]
        if any(ord(ch) < 32 or ord(ch) == 127 for ch in host_clean + rest_clean):
            return invalid_token
        return f"{prefix}<redacted>@{host_clean}{rest_clean}"
    if (
        ":" in authority
        or not rest
        or _SAFE_HOST_RE.match(authority) is None
        or any(ch.isspace() for ch in rest)
    ):
        return invalid_token
    return raw


def reject_raw_smb_path(raw: object, *, label: str) -> None:
    """Reject direct SMB URI / UNC inputs without ever echoing them."""
    if isinstance(raw, str) and _RAW_SMB_PREFIX_RE.match(raw) is not None:
        raise StagingBoundaryError(
            f"{label} 禁止直接传入 SMB/UNC 路径，请先提供宿主机持久本地挂载路径"
        )


def _consume_nonspace(text: str, pos: int, limit: int, *, stop_gt: bool) -> int:
    while pos < limit and not text[pos].isspace() and not (stop_gt and text[pos] == ">"):
        pos += 1
    return pos


def _has_cred_across_space(authority: str) -> bool:
    if "@" in authority:
        return True
    for ch in authority:
        if ch == ":":
            return True
        if ch.isspace():
            return False
    return False


def _find_smb_scan_end(text: str, body_start: int) -> int:
    line_end = len(text)
    for nl in ("\n", "\r"):
        idx = text.find(nl, body_start)
        if idx >= 0:
            line_end = min(line_end, idx)
    for m in _SMB_UNC_START_RE.finditer(text, body_start, line_end):
        if m.start() > body_start and text[m.start() - 1].isspace():
            return m.start()
    return line_end


def _is_clean_authority(authority: str) -> bool:
    if not authority or any(ch.isspace() for ch in authority):
        return False
    if "@" in authority:
        host_part = authority.rsplit("@", 1)[1].split("?", 1)[0].split("#", 1)[0]
        return bool(host_part) and _SAFE_HOST_RE.match(host_part) is not None
    return ":" not in authority and _SAFE_HOST_RE.match(authority) is not None


def _extend_embedded_sep(
    text: str,
    body_start: int,
    first_end: int,
    scan_end: int,
    *,
    sep: str,
    stop_gt: bool,
) -> int:
    head = text[body_start:first_end]
    if ":" not in head:
        return first_end
    next_sep = text.find(sep, first_end, scan_end)
    if next_sep < 0:
        return first_end
    unbalanced = head.count('"') % 2 == 1 or head.count("'") % 2 == 1
    double_sep = (sep * 2) in head or "<" in head
    between = text[first_end:next_sep].lstrip()
    attached_word = bool(between) and not any(ch.isspace() for ch in between)
    if unbalanced or double_sep or attached_word:
        return _consume_nonspace(text, next_sep, scan_end, stop_gt=stop_gt)
    return first_end


def _find_smb_token_end(text: str, start: int, body_start: int, sep: str) -> int:
    scan_end = _find_smb_scan_end(text, body_start)
    stop_gt = start > 0 and text[start - 1] == "<"
    seg = text[body_start:scan_end]
    sep_idx = seg.find(sep)
    if sep_idx >= 0 and _is_clean_authority(seg[:sep_idx]):
        return _consume_nonspace(text, body_start + sep_idx, scan_end, stop_gt=stop_gt)
    at_idx = seg.rfind("@")
    if at_idx >= 0:
        if sep_idx > at_idx:
            anchor = sep_idx
        else:
            post_sep = seg.find(sep, at_idx + 1)
            anchor = post_sep if post_sep >= 0 else at_idx + 1
        return _consume_nonspace(text, body_start + anchor, scan_end, stop_gt=stop_gt)
    if sep_idx >= 0:
        authority = seg[:sep_idx]
        if not any(ch.isspace() for ch in authority):
            first_end = _consume_nonspace(text, body_start + sep_idx, scan_end, stop_gt=stop_gt)
            return _extend_embedded_sep(
                text, body_start, first_end, scan_end, sep=sep, stop_gt=stop_gt
            )
        if _has_cred_across_space(authority):
            return _consume_nonspace(text, body_start + sep_idx, scan_end, stop_gt=stop_gt)
    return _consume_nonspace(text, body_start, scan_end, stop_gt=stop_gt)


def _redact_smb_unc_spans(text: str) -> str:
    out: list[str] = []
    pos = 0
    while True:
        match = _SMB_UNC_START_RE.search(text, pos)
        if match is None:
            out.append(text[pos:])
            return "".join(out)
        start = match.start()
        prefix = match.group(0)
        sep = "\\" if prefix == "\\\\" else "/"
        end = _find_smb_token_end(text, start, match.end(), sep)
        out.append(text[pos:start])
        tok = text[start:end]
        if "://" in prefix:
            out.append(
                _redact_authority_token(
                    tok, prefix=prefix, sep="/", invalid_token="<redacted-smb-uri>"
                )
            )
        else:
            body = tok[2:]
            authority = body.split(sep, 1)[0]
            has_cred = (
                "@" in authority
                or ":" in authority
                or any(ch.isspace() for ch in body)
                or (_SAFE_HOST_RE.match(authority) is None and "@" in body)
            )
            out.append(
                _redact_authority_token(
                    tok, prefix=prefix, sep=sep, invalid_token="<redacted-smb-unc>"
                )
                if has_cred
                else tok
            )
        pos = end


def redact_smb_credentials(text: str) -> str:
    """Strip all well-formed and malformed SMB/UNC credentials from diagnostic text."""
    if not isinstance(text, str) or not text:
        return "" if isinstance(text, str) else str(text)
    out = _redact_smb_unc_spans(text)
    out = _BARE_CRED_HOST_RE.sub(r"<redacted>@\1", out)
    return _INLINE_CRED_RE.sub(lambda m: f"{m.group(1)}=<redacted>", out)


def sanitize_exception_text(exc: BaseException) -> str:
    """Render an exception chain (message, notes, cause, context) with credentials redacted."""
    parts: list[str] = []
    seen: set[int] = set()
    cur: BaseException | None = exc
    while cur is not None and id(cur) not in seen:
        seen.add(id(cur))
        parts.append(redact_smb_credentials(str(cur)))
        notes = getattr(cur, "__notes__", ()) or ()
        for note in notes:
            parts.append(redact_smb_credentials(str(note)))
        cur = cur.__cause__ if cur.__cause__ is not None else cur.__context__
    return " | ".join(p for p in parts if p)


class StagingError(Exception):
    """Base error for staging boundary, lock, budget, or integrity failures."""

    def __init__(self, detail: str) -> None:
        super().__init__(redact_smb_credentials(str(detail)))


class StagingBoundaryError(StagingError):
    """Directory ownership, FS whitelist, symlink, or path discipline failure."""


class StagingLockError(StagingError):
    """Staging lock cannot be acquired or lock discipline is violated."""


class StagingIntegrityError(StagingError):
    """SQLite state, export_log.csv, or committed CSV pair integrity mismatch."""


class StagingBudgetError(StagingError):
    """Requested --max-bytes violates bootstrap or resume committed payload bounds."""


class MaxBytesReached(StagingError):
    """Per-stock streaming write hit the remaining CSV payload byte ceiling."""


def raise_sanitized(
    exc_cls: type[StagingError],
    message: str,
    *,
    notes: tuple[str, ...] = (),
) -> NoReturn:
    """Raise a sanitized staging error with no raw OS cause/context chain attached."""
    err = exc_cls(redact_smb_credentials(message))
    for note in notes:
        clean_note = redact_smb_credentials(note)
        if clean_note:
            err.add_note(clean_note)
    raise err from None


def _check_smb_userinfo(userinfo: str, label: str) -> str | None:
    if not userinfo or ":" in userinfo:
        return f"{label} 凭据格式非法或包含密码"
    if ";" in userinfo:
        parts = userinfo.split(";")
        if len(parts) != 2 or not parts[0] or not parts[1]:
            return f"{label} 的 domain;user 段格式非法"
    return None


def _check_smb_authority(authority: str, label: str) -> tuple[str | None, str | None]:
    err: str | None = None
    host = authority
    if not authority:
        err = f"{label} 缺少主机名"
    elif any(ch.isspace() for ch in authority):
        err = f"{label} 的主机/凭据段不得包含空白字符"
    elif authority.count("@") > 1:
        err = f"{label} 的主机/凭据段不得包含多个 '@'"
    elif "@" in authority:
        userinfo, host = authority.split("@", 1)
        err = _check_smb_userinfo(userinfo, label)
    if err is not None:
        return None, err
    if not host or host in (".", "..") or ":" in host:
        return None, f"{label} 的主机名不合法"
    return host.lower(), None


def _check_smb_raw_chars(raw_device: object, label: str) -> str | None:
    if not isinstance(raw_device, str):
        return f"{label} 必须是字符串（实际类型 {type(raw_device).__name__}）"
    if not raw_device:
        return f"{label} 不能为空"
    if any(
        ord(ch) < 32 or ord(ch) == 127 or unicodedata.category(ch) in ("Cc", "Zl", "Zp")
        for ch in raw_device
    ):
        return f"{label} 不得包含控制字符"
    if "?" in raw_device or "#" in raw_device or "\\" in raw_device:
        return f"{label} 不得包含 '?'、'#' 或 '\\\\'"
    if not raw_device.startswith("//"):
        return f"{label} 必须是无协议前缀的 //<server>/<share> 形式"
    return None


def check_smb_device(
    raw_device: object,
    *,
    label: str = "smb_device",
) -> tuple[str | None, str | None]:
    """Validate passwordless //server/share UNC strings without ever echoing input."""
    raw_err = _check_smb_raw_chars(raw_device, label)
    if raw_err is not None:
        return None, raw_err
    assert isinstance(raw_device, str)
    rest = raw_device[2:]
    if "/" not in rest:
        return None, f"{label} 必须包含共享路径 //<server>/<share>"
    authority, raw_share = rest.split("/", 1)
    host_lower, err = _check_smb_authority(authority, label)
    if host_lower is None:
        return None, err
    share_path = raw_share.rstrip("/")
    if not share_path or any(part in ("", ".", "..") for part in share_path.split("/")):
        return None, f"{label} 的共享路径不合法"
    return f"//{host_lower}/{share_path}", None


def redact_device_for_diagnostic(raw_device: object) -> str:
    """Return //redacted@host/share for valid passwordless UNC, else a fixed placeholder."""
    canonical, _ = check_smb_device(raw_device)
    if canonical is None:
        return "<redacted-invalid-device>"
    return f"//<redacted>@{canonical[2:]}"


# ---------------------------------------------------------------------------
# Durable Local Filesystem Whitelist (statfs / fstatfs)
# ---------------------------------------------------------------------------


class _DarwinStatfs64(ctypes.Structure):
    _fields_ = [
        ("f_bsize", ctypes.c_uint32),
        ("f_iosize", ctypes.c_int32),
        ("f_blocks", ctypes.c_uint64),
        ("f_bfree", ctypes.c_uint64),
        ("f_bavail", ctypes.c_uint64),
        ("f_files", ctypes.c_uint64),
        ("f_ffree", ctypes.c_uint64),
        ("f_fsid", ctypes.c_int32 * 2),
        ("f_owner", ctypes.c_uint32),
        ("f_type", ctypes.c_uint32),
        ("f_flags", ctypes.c_uint32),
        ("f_fssubtype", ctypes.c_uint32),
        ("f_fstypename", ctypes.c_char * 16),
        ("f_mntonname", ctypes.c_char * 1024),
        ("f_mntfromname", ctypes.c_char * 1024),
        ("f_flags_ext", ctypes.c_uint32),
        ("f_reserved", ctypes.c_uint32 * 7),
    ]


def _call_statfs_darwin(target: int | str) -> str:
    libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
    buf = _DarwinStatfs64()
    if isinstance(target, int):
        fn = getattr(libc, "fstatfs$INODE64", None) or libc.fstatfs
        rc = fn(target, ctypes.byref(buf))
    else:
        fn = getattr(libc, "statfs$INODE64", None) or libc.statfs
        rc = fn(os.fsencode(target), ctypes.byref(buf))
    if rc != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))
    return buf.f_fstypename.decode("ascii", errors="replace").rstrip("\x00").lower()


def _call_statfs_linux(target: int | str) -> str:
    libc = ctypes.CDLL("libc.so.6", use_errno=True)
    buf = (ctypes.c_byte * 256)()
    if isinstance(target, int):
        rc = libc.fstatfs(target, ctypes.byref(buf))
    else:
        rc = libc.statfs(os.fsencode(target), ctypes.byref(buf))
    if rc != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))
    f_type = ctypes.c_ulong.from_buffer(buf, 0).value
    return _LINUX_FS_MAGIC.get(f_type, f"unknown_0x{f_type:x}")


def detect_fs_type(target: int | str, *, platform_name: str | None = None) -> str:
    """Detect filesystem type via OS statfs/fstatfs without invoking shell tools."""
    plat = (platform_name or sys.platform).lower()
    if plat == "darwin":
        return _call_statfs_darwin(target)
    if plat.startswith("linux"):
        return _call_statfs_linux(target)
    raise StagingBoundaryError(f"不支持的平台文件系统检查：{plat}")


def assert_durable_fs(
    target: int | str,
    *,
    label: str,
    allow_ephemeral_fs_for_test: bool = False,
    fs_type_probe: Callable[[int | str], str] | None = None,
    platform_name: str | None = None,
) -> str:
    """Enforce the positive durable local filesystem whitelist for staging paths/fds."""
    plat = (platform_name or sys.platform).lower()
    if plat == "darwin":
        allowed = set(DARWIN_DURABLE_FS_WHITELIST)
    elif plat.startswith("linux"):
        allowed = set(LINUX_DURABLE_FS_WHITELIST)
        if allow_ephemeral_fs_for_test:
            allowed.update(TEST_EPHEMERAL_FS_ALLOWLIST)
    else:
        raise StagingBoundaryError(f"不支持的运行平台：{plat}")

    err_msg: str | None = None
    fs_raw = ""
    try:
        fs_raw = (
            fs_type_probe(target)
            if fs_type_probe is not None
            else detect_fs_type(target, platform_name=plat)
        )
    except OSError as exc:
        err_msg = f"{label} 文件系统探测失败：{exc}"
    if err_msg is not None:
        raise_sanitized(StagingBoundaryError, err_msg)

    fs_norm = str(fs_raw).strip().lower()
    if fs_norm not in allowed:
        raise StagingBoundaryError(
            f"{label} 所在文件系统 {fs_norm!r} 不在持久本地白名单 {sorted(allowed)} 内"
        )
    return fs_norm


# ---------------------------------------------------------------------------
# Dataclasses & Helpers
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class StagingOptions:
    """Configuration for opening or initializing a SQLite staging session."""

    source: str
    staging_root: str
    seed: str
    max_bytes: int = DEFAULT_MAX_BYTES
    verify_existing: bool = True
    allow_ephemeral_fs_for_test: bool = False
    fs_type_probe: Callable[[int | str], str] | None = None
    source_fd_validator: Callable[[int, int, os.stat_result], None] | None = None


@dataclass(frozen=True)
class PrecheckResult:
    """Read-only precheck result gathered strictly before any staging write."""

    norm_src: str
    norm_dest: str
    export_log_bytes: int
    export_log_sha256: str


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


@dataclass
class _TopLevelSnapshot:
    """Top-level entries under `staging_root` inspected without following symlinks."""

    empty: bool
    symlinks: list[str]
    fixed_types: dict[str, str]
    bootstrap_tmps: list[str]
    unknown: list[str]
    lock_size: int | None


def _utc_now_iso() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _file_kind_from_stat(st: os.stat_result) -> str:
    if stat.S_ISLNK(st.st_mode):
        return "symlink"
    if stat.S_ISREG(st.st_mode):
        return "file"
    if stat.S_ISDIR(st.st_mode):
        return "dir"
    return "other"


def _hash_and_size_regular_fd(fd: int) -> tuple[int, str]:
    hasher = hashlib.sha256()
    total = 0
    while True:
        chunk = os.read(fd, _READ_CHUNK_BYTES)
        if not chunk:
            break
        total += len(chunk)
        hasher.update(chunk)
    return total, hasher.hexdigest()


def _open_regular_probe_rel(dir_fd: int, relpath: str) -> tuple[int, os.stat_result]:
    if "/" not in relpath:
        return qmt_fsroot._open_regular_probe(dir_fd, relpath, flags=os.O_RDONLY)
    pfd, leaf = qmt_fsroot.parent_fd_under(dir_fd, relpath)
    try:
        return qmt_fsroot._open_regular_probe(pfd, leaf, flags=os.O_RDONLY)
    finally:
        qmt_fsroot.close_fd_or_note(pfd, None)


def read_regular_file_digest(
    dir_fd: int,
    relpath: str,
    *,
    fd_validator: Callable[[int, os.stat_result], None] | None = None,
) -> tuple[int, str]:
    """Open relpath with O_NOFOLLOW|O_NONBLOCK, verify S_ISREG, return (size, sha256)."""
    fd = -1
    err_msg: str | None = None
    try:
        fd, st = _open_regular_probe_rel(dir_fd, relpath)
        if not stat.S_ISREG(st.st_mode):
            err_msg = f"{relpath!r} 不是普通文件"
        else:
            if fd_validator is not None:
                fd_validator(fd, st)
            return _hash_and_size_regular_fd(fd)
    except (OSError, qmt_fsroot.BoundaryError, qmt_fsroot.PathEscapeError) as exc:
        err_msg = f"读取 {relpath!r} 失败：{exc}"
    finally:
        if fd >= 0:
            qmt_fsroot.close_fd_or_note(fd, None)
    raise_sanitized(StagingIntegrityError, err_msg or f"读取 {relpath!r} 失败")


def _inspect_top_level(stg_fd: int) -> _TopLevelSnapshot:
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

    return _TopLevelSnapshot(
        empty=len(entries) == 0,
        symlinks=symlinks,
        fixed_types=fixed_types,
        bootstrap_tmps=bootstrap_tmps,
        unknown=unknown,
        lock_size=lock_size,
    )


def _fixed_types_valid(fixed_types: dict[str, str]) -> bool:
    file_keys = {LOCK_FILE_NAME, BOOTSTRAP_MARKER_NAME, SQLITE_DB_NAME, SQLITE_JOURNAL_NAME}
    dir_keys = {TMP_DIR_NAME, COMMITTED_DIR_NAME}
    for name, kind in fixed_types.items():
        if name in file_keys and kind != "file":
            return False
        if name in dir_keys and kind != "dir":
            return False
    return True


def _is_valid_bootstrap_marker(stg_fd: int) -> bool:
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


def _write_bootstrap_marker(stg_fd: int) -> None:
    payload = {"tool": TOOL_NAME, "schema_version": SCHEMA_VERSION}
    raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    qmt_fsroot.atomic_write_bytes(stg_fd, BOOTSTRAP_MARKER_NAME, raw, full_sync=True)


def _validate_single_entry_subdir(
    stg_fd: int, subdir: str, allowed_file: str | None
) -> bool:
    sub_fd = -1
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
        for entry in entries:
            st = entry.stat(follow_symlinks=False)
            if not stat.S_ISREG(st.st_mode):
                return False
            if allowed_file is None or entry.name != allowed_file:
                return False
        return len(entries) <= 1
    finally:
        qmt_fsroot.close_fd_or_note(sub_fd, None)


def _validate_branch_c_subdirs(stg_fd: int) -> bool:
    return _validate_single_entry_subdir(
        stg_fd, TMP_DIR_NAME, EXPORT_LOG_PART_NAME
    ) and _validate_single_entry_subdir(stg_fd, COMMITTED_DIR_NAME, EXPORT_LOG_NAME)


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


def _inspect_staging_meta_conn(conn: sqlite3.Connection) -> str:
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


def _check_staging_meta_ro(db_path: str) -> str:
    """Return 'valid', 'absent', or 'invalid' using SQLite immutable read-only open."""
    uri = f"file:{quote(db_path)}?mode=ro&immutable=1"
    conn: sqlite3.Connection | None = None
    try:
        conn = sqlite3.connect(uri, uri=True, isolation_level=None)
        return _inspect_staging_meta_conn(conn)
    except sqlite3.DatabaseError:
        return "invalid"
    finally:
        if conn is not None:
            conn.close()


# ---------------------------------------------------------------------------
# Read-only Precheck (Step 1 of §6.2 — ZERO disk writes on failure)
# ---------------------------------------------------------------------------


def _collect_existing_ancestor_ids(
    norm_path: str, *, label: str
) -> tuple[bool, str, list[tuple[int, int]]]:
    """Open existing directory components with O_NOFOLLOW; return (exists, deepest, ids)."""
    parts = qmt_fsroot.split_components(norm_path)
    cur_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    deepest = "/"
    ids: list[tuple[int, int]] = []
    err_msg: str | None = None
    try:
        root_st = os.fstat(cur_fd)
        ids.append((root_st.st_dev, root_st.st_ino))
        for comp in parts:
            nxt_fd = -1
            try:
                nxt_fd = os.open(
                    comp, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur_fd
                )
            except FileNotFoundError:
                return False, deepest, ids
            except OSError as exc:
                if exc.errno == errno.ELOOP:
                    err_msg = f"{label} 路径包含符号链接分量：{comp!r}"
                elif exc.errno == errno.ENOTDIR:
                    err_msg = f"{label} 路径分量不是目录（或为符号链接）：{comp!r}"
                else:
                    err_msg = f"检查 {label} 路径失败：{exc}"
                break
            qmt_fsroot.close_fd_or_note(cur_fd, None)
            cur_fd = nxt_fd
            st = os.fstat(cur_fd)
            ids.append((st.st_dev, st.st_ino))
            deepest = posixpath.join(deepest, comp)
        if err_msg is None:
            return True, deepest, ids
    finally:
        qmt_fsroot.close_fd_or_note(cur_fd, None)
    raise_sanitized(StagingBoundaryError, err_msg)


def _check_existing_dest_precheck(
    norm_dest: str, src_fd: int, options: StagingOptions
) -> None:
    stg_fd = -1
    err_msg: str | None = None
    try:
        stg_fd = qmt_fsroot.open_root(norm_dest, create_leaf=False)
        assert_durable_fs(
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


def _assert_no_inode_overlap(
    norm_src: str, src_fd: int, dest_exists: bool, dest_ids: list[tuple[int, int]]
) -> None:
    src_exists, _src_deepest, src_ids = _collect_existing_ancestor_ids(norm_src, label="source")
    src_st = os.fstat(src_fd)
    src_leaf = (src_st.st_dev, src_st.st_ino)
    if not src_exists:
        raise StagingBoundaryError("源目录不存在或无法解析")
    if src_leaf in dest_ids:
        raise StagingBoundaryError("源与目标目录存在节点重叠（staging 落在 source 目录树之内）")
    if dest_exists and dest_ids and dest_ids[-1] in src_ids:
        raise StagingBoundaryError("源与目标目录存在节点重叠（source 落在 staging 目录树之内）")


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
        _assert_no_inode_overlap(norm_src, src_fd, dest_exists, dest_ids)
        if dest_exists:
            _check_existing_dest_precheck(norm_dest, src_fd, options)
        else:
            assert_durable_fs(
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
        return read_regular_file_digest(src_fd, EXPORT_LOG_NAME, fd_validator=fd_validator)
    except StagingError:
        raise
    except (OSError, qmt_fsroot.BoundaryError, qmt_fsroot.PathEscapeError) as exc:
        err_msg = f"源目录只读预检失败：{exc}"
    finally:
        if src_fd >= 0:
            qmt_fsroot.close_fd_or_note(src_fd, None)
    raise_sanitized(StagingBoundaryError, err_msg or "源目录只读预检失败")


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

    dest_walk = _collect_existing_ancestor_ids(norm_dest, label="staging")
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


# ---------------------------------------------------------------------------
# Locking, SQLite PRAGMAs, and 6-Branch Ownership Recovery (Step 2 of §6.2)
# ---------------------------------------------------------------------------


def _open_lock_fd(stg_fd: int, *, flags: int, create: bool) -> tuple[int, os.stat_result, bool]:
    open_err: str | None = None
    try:
        lock_fd, st = qmt_fsroot._open_regular_probe(stg_fd, LOCK_FILE_NAME, flags=flags)
        return lock_fd, st, False
    except FileNotFoundError:
        if not create:
            open_err = "staging 缺少 .staging.lock，拒绝只读消费"
    except (OSError, qmt_fsroot.NotARegularFileError, qmt_fsroot.PathEscapeError) as exc:
        open_err = f"打开 .staging.lock 失败：{exc}"
    if open_err is not None:
        raise_sanitized(StagingLockError, open_err)

    try:
        lock_fd, st = qmt_fsroot._open_regular_probe(
            stg_fd, LOCK_FILE_NAME, flags=flags | os.O_CREAT | os.O_EXCL, mode=0o600
        )
        return lock_fd, st, True
    except (OSError, qmt_fsroot.NotARegularFileError, qmt_fsroot.PathEscapeError) as exc:
        open_err = f"创建 .staging.lock 失败：{exc}"
    raise_sanitized(StagingLockError, open_err or "创建 .staging.lock 失败")


def _flock_and_recheck(stg_fd: int, lock_fd: int, st: os.stat_result, mode: int) -> None:
    flock_err: str | None = None
    try:
        fcntl.flock(lock_fd, mode)
    except OSError as exc:
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        flock_err = (
            ".staging.lock 已被其他进程持有"
            if exc.errno in (errno.EAGAIN, errno.EWOULDBLOCK, errno.EACCES)
            else f"获取 .staging.lock 失败：{exc}"
        )
    if flock_err is not None:
        raise_sanitized(StagingLockError, flock_err)

    stat_err: str | None = None
    try:
        cur_st = os.stat(LOCK_FILE_NAME, dir_fd=stg_fd, follow_symlinks=False)
    except OSError as exc:
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        stat_err = f"复核 .staging.lock 失败：{exc}"
    if stat_err is not None:
        raise_sanitized(StagingLockError, stat_err)

    if (cur_st.st_dev, cur_st.st_ino) != (st.st_dev, st.st_ino) or not stat.S_ISREG(
        cur_st.st_mode
    ):
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        raise StagingLockError(".staging.lock 在加锁期间发生变化")


def _acquire_staging_lock(
    stg_fd: int, *, exclusive: bool, create: bool
) -> tuple[int, bool]:
    """Acquire non-blocking flock on 0-byte .staging.lock without following symlinks."""
    flags = os.O_RDWR if exclusive else os.O_RDONLY
    lock_fd, st, created = _open_lock_fd(stg_fd, flags=flags, create=create)
    if not stat.S_ISREG(st.st_mode):
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        raise StagingLockError(".staging.lock 不是普通文件")
    mode = (fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH) | fcntl.LOCK_NB
    _flock_and_recheck(stg_fd, lock_fd, st, mode)
    if created:
        qmt_fsroot.full_fsync(stg_fd)
    return lock_fd, created


def _classify_existing_dir(stg_fd: int, norm_dest: str) -> tuple[str, _TopLevelSnapshot]:
    snap = _inspect_top_level(stg_fd)
    branch = "D"
    if snap.empty:
        branch = "B"
    elif snap.symlinks or snap.unknown or not _fixed_types_valid(snap.fixed_types):
        branch = "D"
    elif set(snap.fixed_types) == {LOCK_FILE_NAME} and snap.lock_size == 0:
        branch = "L"
    else:
        fixed = snap.fixed_types
        has_marker = BOOTSTRAP_MARKER_NAME in fixed
        marker_ok = has_marker and _is_valid_bootstrap_marker(stg_fd)
        if has_marker and not marker_ok:
            branch = "D"
        elif SQLITE_DB_NAME in fixed and SQLITE_JOURNAL_NAME in fixed:
            branch = "A-journal" if marker_ok else "D"
        elif SQLITE_DB_NAME in fixed:
            meta_state = _check_staging_meta_ro(posixpath.join(norm_dest, SQLITE_DB_NAME))
            if meta_state == "valid":
                branch = "A"
            elif meta_state == "absent" and marker_ok and _validate_branch_c_subdirs(stg_fd):
                branch = "C"
        elif marker_ok and _validate_branch_c_subdirs(stg_fd):
            branch = "C"
    return branch, snap


def _open_sqlite_rw(db_path: str) -> sqlite3.Connection:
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


def _init_sqlite_schema(conn: sqlite3.Connection, stg_fd: int) -> None:
    conn.execute("BEGIN IMMEDIATE")
    try:
        for stmt in _SCHEMA_STATEMENTS:
            conn.execute(stmt)
        conn.execute(
            "INSERT OR IGNORE INTO staging_meta(id, tool, schema_version, created_at) "
            "VALUES (1, ?, ?, ?)",
            (TOOL_NAME, SCHEMA_VERSION, _utc_now_iso()),
        )
        if conn.in_transaction:
            conn.execute("COMMIT")
            qmt_fsroot.full_fsync(stg_fd)
    except BaseException:
        if conn.in_transaction:
            conn.execute("ROLLBACK")
        raise


def _unlink_bootstrap_tmps(stg_fd: int, names: list[str]) -> None:
    for name in names:
        try:
            st = os.stat(name, dir_fd=stg_fd, follow_symlinks=False)
            if stat.S_ISREG(st.st_mode):
                os.unlink(name, dir_fd=stg_fd)
        except FileNotFoundError:
            pass
    if names:
        qmt_fsroot.full_fsync(stg_fd)


def _cleanup_cold_journal(
    stg_fd: int, conn: sqlite3.Connection, *, had_journal: bool = True
) -> None:
    """Deterministically remove a cold/empty-header rollback journal after hot recovery."""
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


def _check_sqlite_integrity(conn: sqlite3.Connection) -> None:
    row = conn.execute("PRAGMA integrity_check").fetchone()
    if row != ("ok",):
        raise StagingIntegrityError(f"SQLite integrity_check 失败：{row!r}")


def _assert_db_durable_fs(
    stg_fd: int, options: StagingOptions, *, expected_dev: int | None = None
) -> None:
    db_fd = -1
    try:
        db_fd, st = qmt_fsroot._open_regular_probe(
            stg_fd, SQLITE_DB_NAME, flags=os.O_RDONLY
        )
        if not stat.S_ISREG(st.st_mode):
            raise StagingBoundaryError("staging.sqlite3 不是普通文件")
        if expected_dev is not None and st.st_dev != expected_dev:
            raise StagingBoundaryError("staging.sqlite3 跨越了文件系统挂载边界")
        assert_durable_fs(
            db_fd,
            label="staging.sqlite3",
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
    finally:
        if db_fd >= 0:
            qmt_fsroot.close_fd_or_note(db_fd, None)


def _recover_branch_a_journal(
    stg_fd: int, norm_dest: str, options: StagingOptions
) -> tuple[int, sqlite3.Connection]:
    lock_fd, _ = _acquire_staging_lock(stg_fd, exclusive=True, create=True)
    conn: sqlite3.Connection | None = None
    try:
        snap = _inspect_top_level(stg_fd)
        if (
            snap.symlinks
            or snap.unknown
            or not _fixed_types_valid(snap.fixed_types)
            or not _is_valid_bootstrap_marker(stg_fd)
            or SQLITE_DB_NAME not in snap.fixed_types
        ):
            raise StagingBoundaryError("A-journal 锁内目录核验失败")
        assert_durable_fs(
            stg_fd,
            label="staging_root",
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
        stg_dev = os.fstat(stg_fd).st_dev
        _assert_db_durable_fs(stg_fd, options, expected_dev=stg_dev)
        conn = _open_sqlite_rw(posixpath.join(norm_dest, SQLITE_DB_NAME))

        meta_state = _query_staging_meta_in_rw(conn)
        if meta_state == "valid":
            _check_sqlite_integrity(conn)
            _cleanup_cold_journal(stg_fd, conn)
            _unlink_bootstrap_tmps(stg_fd, snap.bootstrap_tmps)
            return lock_fd, conn
        if meta_state == "absent":
            if not _validate_branch_c_subdirs(stg_fd):
                raise StagingBoundaryError("未建表 staging 的 tmp/committed 含非引导条目")
            _check_sqlite_integrity(conn)
            _cleanup_cold_journal(stg_fd, conn)
            _init_sqlite_schema(conn, stg_fd)
            _unlink_bootstrap_tmps(stg_fd, snap.bootstrap_tmps)
            return lock_fd, conn
        raise StagingIntegrityError("staging_meta 元数据标识不匹配或结构损坏")
    except BaseException:
        if conn is not None:
            conn.close()
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        raise


def _query_staging_meta_in_rw(conn: sqlite3.Connection) -> str:
    err_msg: str | None = None
    try:
        return _inspect_staging_meta_conn(conn)
    except sqlite3.DatabaseError as exc:
        err_msg = f"SQLite 恢复查询失败：{exc}"
    if err_msg is not None:
        raise_sanitized(StagingIntegrityError, err_msg)
    return "invalid"


def _recover_branch_b_or_l(
    stg_fd: int, norm_dest: str, branch: str, options: StagingOptions
) -> tuple[int, sqlite3.Connection]:
    lock_fd, _ = _acquire_staging_lock(stg_fd, exclusive=True, create=True)
    conn: sqlite3.Connection | None = None
    try:
        snap = _inspect_top_level(stg_fd)
        allowed_fixed = set(snap.fixed_types) <= {LOCK_FILE_NAME}
        if branch == "B":
            if snap.symlinks or snap.unknown or snap.bootstrap_tmps or not allowed_fixed:
                raise StagingBoundaryError("Branch B 锁内目录核验失败")
        elif (
            snap.symlinks
            or snap.unknown
            or not _fixed_types_valid(snap.fixed_types)
            or set(snap.fixed_types) != {LOCK_FILE_NAME}
            or snap.lock_size != 0
        ):
            raise StagingBoundaryError("Branch L 锁内目录核验失败")

        assert_durable_fs(
            stg_fd,
            label="staging_root",
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
        stg_dev = os.fstat(stg_fd).st_dev
        _write_bootstrap_marker(stg_fd)
        conn = _open_sqlite_rw(posixpath.join(norm_dest, SQLITE_DB_NAME))
        _assert_db_durable_fs(stg_fd, options, expected_dev=stg_dev)
        _init_sqlite_schema(conn, stg_fd)
        if branch == "L":
            _unlink_bootstrap_tmps(stg_fd, snap.bootstrap_tmps)
        return lock_fd, conn
    except BaseException:
        if conn is not None:
            conn.close()
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        raise


def _validate_branch_a_c_preopen(
    stg_fd: int, branch: str, snap: _TopLevelSnapshot, options: StagingOptions
) -> int:
    if snap.symlinks or snap.unknown or not _fixed_types_valid(snap.fixed_types):
        raise StagingBoundaryError(f"Branch {branch} 锁内目录核验失败")
    assert_durable_fs(
        stg_fd,
        label="staging_root",
        allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
        fs_type_probe=options.fs_type_probe,
    )
    stg_dev = os.fstat(stg_fd).st_dev
    if SQLITE_DB_NAME in snap.fixed_types:
        _assert_db_durable_fs(stg_fd, options, expected_dev=stg_dev)
    if branch == "C" and (
        not _is_valid_bootstrap_marker(stg_fd) or not _validate_branch_c_subdirs(stg_fd)
    ):
        raise StagingBoundaryError("Branch C 锁内子目录核验失败")
    if branch == "A":
        if BOOTSTRAP_MARKER_NAME not in snap.fixed_types:
            _write_bootstrap_marker(stg_fd)
        elif not _is_valid_bootstrap_marker(stg_fd):
            raise StagingBoundaryError("Branch A 存在损坏的 .staging_bootstrap.json")
    return stg_dev


def _recover_branch_a_or_c(
    stg_fd: int, norm_dest: str, branch: str, options: StagingOptions
) -> tuple[int, sqlite3.Connection]:
    lock_fd, _ = _acquire_staging_lock(stg_fd, exclusive=True, create=True)
    conn: sqlite3.Connection | None = None
    try:
        snap = _inspect_top_level(stg_fd)
        stg_dev = _validate_branch_a_c_preopen(stg_fd, branch, snap, options)
        conn = _open_sqlite_rw(posixpath.join(norm_dest, SQLITE_DB_NAME))
        if SQLITE_DB_NAME not in snap.fixed_types:
            _assert_db_durable_fs(stg_fd, options, expected_dev=stg_dev)
        if branch == "C":
            _cleanup_cold_journal(
                stg_fd, conn, had_journal=(SQLITE_JOURNAL_NAME in snap.fixed_types)
            )
            _init_sqlite_schema(conn, stg_fd)
        else:
            if _query_staging_meta_in_rw(conn) != "valid":
                raise StagingIntegrityError("Branch A staging_meta 校验失败")
        _check_sqlite_integrity(conn)
        _unlink_bootstrap_tmps(stg_fd, snap.bootstrap_tmps)
        return lock_fd, conn
    except BaseException:
        if conn is not None:
            conn.close()
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        raise


def _open_or_create_staging_root(norm_dest: str, options: StagingOptions) -> tuple[int, str]:
    try:
        stg_fd = qmt_fsroot.open_root(norm_dest, create_leaf=False)
        branch, _ = _classify_existing_dir(stg_fd, norm_dest)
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
        assert_durable_fs(
            stg_fd,
            label="staging_root",
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
    except BaseException:
        qmt_fsroot.close_fd_or_note(stg_fd, None)
        raise
    return stg_fd, branch


# ---------------------------------------------------------------------------
# Layout Completion, Bootstrap, Reconcile & Budget Enforcement
# ---------------------------------------------------------------------------


def _ensure_subdir(stg_fd: int, name: str, options: StagingOptions) -> int:
    created = False
    err_msg: str | None = None
    fd = -1
    stg_dev = os.fstat(stg_fd).st_dev
    try:
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=stg_fd)
    except FileNotFoundError:
        os.mkdir(name, mode=0o755, dir_fd=stg_fd)
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=stg_fd)
        created = True
    except OSError as exc:
        err_msg = f"打开子目录 {name!r} 失败：{exc}"
    if err_msg is not None:
        raise_sanitized(StagingBoundaryError, err_msg)
    try:
        if os.fstat(fd).st_dev != stg_dev:
            raise StagingBoundaryError(f"子目录 {name!r} 跨越文件系统挂载边界")
        assert_durable_fs(
            fd,
            label=name,
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
    except BaseException:
        qmt_fsroot.close_fd_or_note(fd, None)
        raise
    if created:
        qmt_fsroot.full_fsync(stg_fd)
    return fd


def _read_fd_mount_id(fd: int) -> str | None:
    """Return Linux /proc/self/fdinfo/<fd> mnt_id when available."""
    if not sys.platform.startswith("linux"):
        return None
    try:
        with open(f"/proc/self/fdinfo/{fd}", encoding="utf-8") as fp:
            for line in fp:
                if line.startswith("mnt_id:"):
                    return line.split(":", 1)[1].strip()
    except OSError:
        return None
    return None


def _resolve_required_mount_id(
    fd: int, *, label: str, reader: Callable[[int], str | None], required: bool
) -> str | None:
    mid = reader(fd)
    if required and not mid:
        raise StagingBoundaryError(f"{label} 无法确认 Linux 挂载点 mount_id，拒绝操作")
    return mid


def _assert_child_dir_same_mount(
    fds: tuple[int, int],
    *,
    label: str,
    expected_dev: int,
    expected_mount_id: str | None = None,
    mount_id_reader: Callable[[int], str | None] | None = None,
) -> None:
    """Verify child_fd is on expected_dev/mount and its '..' matches parent_fd."""
    parent_fd, child_fd = fds
    parent_st = os.fstat(parent_fd)
    child_st = os.fstat(child_fd)
    if parent_st.st_dev != expected_dev or child_st.st_dev != expected_dev:
        raise StagingBoundaryError(f"{label} 跨越文件系统挂载边界，拒绝操作")
    dotdot_fd = -1
    try:
        dotdot_fd = os.open(
            "..", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=child_fd
        )
        dotdot_st = os.fstat(dotdot_fd)
    finally:
        if dotdot_fd >= 0:
            qmt_fsroot.close_fd_or_note(dotdot_fd, None)
    if (dotdot_st.st_dev, dotdot_st.st_ino) != (parent_st.st_dev, parent_st.st_ino):
        raise StagingBoundaryError(f"{label} 跨越绑定挂载边界（父目录不匹配），拒绝操作")
    required = sys.platform.startswith("linux") or (mount_id_reader is not None)
    if required or expected_mount_id is not None:
        reader = mount_id_reader or _read_fd_mount_id
        child_mid = _resolve_required_mount_id(
            child_fd, label=label, reader=reader, required=True
        )
        if expected_mount_id is None or child_mid != expected_mount_id:
            raise StagingBoundaryError(f"{label} 跨越绑定挂载边界（mount_id 不匹配），拒绝操作")


def _clean_dir_contents(
    dir_fd: int,
    *,
    label: str,
    expected_dev: int,
    expected_mount_id: str | None = None,
    mount_id_reader: Callable[[int], str | None] | None = None,
) -> None:
    """Safely remove all entries inside tmp/ without crossing mounts or symlinks."""
    if os.fstat(dir_fd).st_dev != expected_dev:
        raise StagingBoundaryError(f"{label} 跨越文件系统挂载边界，拒绝清理")
    reader = mount_id_reader or _read_fd_mount_id
    required = sys.platform.startswith("linux") or (mount_id_reader is not None)
    cur_mid = _resolve_required_mount_id(
        dir_fd, label=label, reader=reader, required=required
    )
    if expected_mount_id is not None and cur_mid != expected_mount_id:
        raise StagingBoundaryError(f"{label} 跨越绑定挂载边界，拒绝清理")
    with os.scandir(dir_fd) as it:
        entries = list(it)
    for entry in entries:
        st = entry.stat(follow_symlinks=False)
        if st.st_dev != expected_dev:
            raise StagingBoundaryError(f"{label}/{entry.name} 跨越文件系统挂载边界，拒绝清理")
        if stat.S_ISLNK(st.st_mode):
            raise StagingBoundaryError(f"{label} 下发现符号链接：{entry.name!r}")
        if stat.S_ISDIR(st.st_mode):
            sub_fd = os.open(
                entry.name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=dir_fd
            )
            try:
                _assert_child_dir_same_mount(
                    (dir_fd, sub_fd),
                    label=f"{label}/{entry.name}",
                    expected_dev=expected_dev,
                    expected_mount_id=cur_mid,
                    mount_id_reader=reader if required else None,
                )
                _clean_dir_contents(
                    sub_fd,
                    label=f"{label}/{entry.name}",
                    expected_dev=expected_dev,
                    expected_mount_id=cur_mid,
                    mount_id_reader=reader if required else None,
                )
            finally:
                qmt_fsroot.close_fd_or_note(sub_fd, None)
            os.rmdir(entry.name, dir_fd=dir_fd)
        else:
            os.unlink(entry.name, dir_fd=dir_fd)
    if entries:
        qmt_fsroot.full_fsync(dir_fd)


def _stream_copy_with_budget(
    src_dir_fd: int,
    src_rel: str,
    dst_dir_fd: int,
    dst_name: str,
    *,
    max_chunk_total: int,
    src_validator: Callable[[int, os.stat_result], None] | None = None,
) -> tuple[int, str]:
    """Stream-copy src_rel to new O_EXCL dst_name, never writing past max_chunk_total."""
    src_fd = -1
    dst_fd = -1
    written = 0
    hasher = hashlib.sha256()
    try:
        src_fd, src_st = _open_regular_probe_rel(src_dir_fd, src_rel)
        if not stat.S_ISREG(src_st.st_mode):
            raise StagingBoundaryError(f"源文件 {src_rel!r} 不是普通文件")
        if src_validator is not None:
            src_validator(src_fd, src_st)

        dst_fd = qmt_fsroot.open_under(
            dst_dir_fd,
            dst_name,
            flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY,
            mode=0o600,
        )
        while True:
            chunk = os.read(src_fd, _READ_CHUNK_BYTES)
            if not chunk:
                break
            if written + len(chunk) > max_chunk_total:
                raise MaxBytesReached(
                    f"写入 {dst_name!r} 超出剩余 CSV 载荷预算（{max_chunk_total} bytes）"
                )
            qmt_fsroot._write_all(dst_fd, chunk)
            written += len(chunk)
            hasher.update(chunk)
        qmt_fsroot.full_fsync(dst_fd)
        return written, hasher.hexdigest()
    except BaseException:
        if dst_fd >= 0:
            qmt_fsroot.close_fd_or_note(dst_fd, None)
            dst_fd = -1
            with contextlib.suppress(FileNotFoundError):
                os.unlink(dst_name, dir_fd=dst_dir_fd)
            qmt_fsroot.full_fsync(dst_dir_fd)
        raise
    finally:
        if dst_fd >= 0:
            qmt_fsroot.close_fd_or_note(dst_fd, None)
        if src_fd >= 0:
            qmt_fsroot.close_fd_or_note(src_fd, None)


def _copy_or_adopt_export_log(
    src_fd: int,
    tmp_fd: int,
    committed_fd: int,
    precheck: PrecheckResult,
    max_bytes: int,
    *,
    src_validator: Callable[[int, os.stat_result], None] | None = None,
) -> tuple[int, str]:
    try:
        st = os.stat(EXPORT_LOG_NAME, dir_fd=committed_fd, follow_symlinks=False)
    except FileNotFoundError:
        st = None

    if st is not None:
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            raise StagingBoundaryError("committed/export_log.csv 不是普通文件")
        c_bytes, c_sha = read_regular_file_digest(committed_fd, EXPORT_LOG_NAME)
        if (c_bytes, c_sha) != (precheck.export_log_bytes, precheck.export_log_sha256):
            raise StagingIntegrityError(
                "既有 committed/export_log.csv 与源不一致，拒绝接管"
            )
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
        c_bytes, c_sha = _stream_copy_with_budget(
            src_fd,
            EXPORT_LOG_NAME,
            tmp_fd,
            EXPORT_LOG_PART_NAME,
            max_chunk_total=max_bytes,
            src_validator=src_validator,
        )
    except MaxBytesReached as exc:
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


def _bootstrap_initial_run(
    conn: sqlite3.Connection,
    src_fd: int,
    fds: tuple[int, int, int],
    options: StagingOptions,
    precheck: PrecheckResult,
) -> None:
    stg_fd, tmp_fd, committed_fd = fds
    if not _validate_single_entry_subdir(stg_fd, COMMITTED_DIR_NAME, EXPORT_LOG_NAME):
        raise StagingBoundaryError("committed/ 包含非法或非引导期条目，拒绝初始化 runs")
    src_validator = (
        (lambda fd, st: options.source_fd_validator(src_fd, fd, st))
        if options.source_fd_validator is not None
        else None
    )
    exp_bytes, exp_sha = _copy_or_adopt_export_log(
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
    now = _utc_now_iso()

    conn.execute("BEGIN IMMEDIATE")
    try:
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
        conn.execute("COMMIT")
        qmt_fsroot.full_fsync(stg_fd)
    except BaseException:
        if conn.in_transaction:
            conn.execute("ROLLBACK")
        raise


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
        actual_size, actual_sha = read_regular_file_digest(stock_fd, entry.name)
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
        now = _utc_now_iso()
        conn.execute("BEGIN IMMEDIATE")
        try:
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
            conn.execute("COMMIT")
            qmt_fsroot.full_fsync(stg_fd)
        except BaseException:
            if conn.in_transaction:
                conn.execute("ROLLBACK")
            raise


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
        return qmt_pool._require_universe(data)
    except (json.JSONDecodeError, ValueError, TypeError) as exc:
        err_msg = f"run_universe 数据损坏：{exc}"
    if err_msg is not None:
        raise_sanitized(StagingIntegrityError, err_msg)
    return {}


def _validate_resume_run_identity(
    conn: sqlite3.Connection, options: StagingOptions, precheck: PrecheckResult
) -> tuple[RunState, bool, dict[str, list[str]]]:
    run = _load_run_state_raw(conn)
    if run is None:
        raise StagingIntegrityError("runs 缺失")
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
    return run, drifted, universe


def _reconcile_existing_run(
    conn: sqlite3.Connection,
    fds: tuple[int, int, int],
    options: StagingOptions,
    precheck: PrecheckResult,
) -> RunState:
    stg_fd, tmp_fd, committed_fd = fds
    run, _, universe = _validate_resume_run_identity(conn, options, precheck)

    c_bytes, c_sha = read_regular_file_digest(committed_fd, EXPORT_LOG_NAME)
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
        conn.execute("BEGIN IMMEDIATE")
        try:
            conn.execute(
                "UPDATE runs SET max_bytes = ?, updated_at = ? WHERE run_id = 1",
                (options.max_bytes, _utc_now_iso()),
            )
            conn.execute("COMMIT")
            qmt_fsroot.full_fsync(stg_fd)
        except BaseException:
            if conn.in_transaction:
                conn.execute("ROLLBACK")
            raise
    return _load_run_state_raw(conn)  # type: ignore[return-value]


# ---------------------------------------------------------------------------
# Staging Session (Exclusive RW Handle for qmt_fetch)
# ---------------------------------------------------------------------------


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

    def __exit__(self, exc_type, exc, tb) -> bool:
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
        self.conn.execute("BEGIN IMMEDIATE")
        try:
            self.conn.execute(
                "UPDATE runs SET status='running', source_verified=0, updated_at=? "
                "WHERE run_id = 1",
                (_utc_now_iso(),),
            )
            self.conn.execute("COMMIT")
            qmt_fsroot.full_fsync(self.stg_fd)
        except BaseException:
            if self.conn.in_transaction:
                self.conn.execute("ROLLBACK")
            raise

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
        self.conn.execute("BEGIN IMMEDIATE")
        try:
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
                    _utc_now_iso(),
                ),
            )
            self.conn.execute("COMMIT")
            qmt_fsroot.full_fsync(self.stg_fd)
        except BaseException:
            if self.conn.in_transaction:
                self.conn.execute("ROLLBACK")
            raise

    def commit_stock(self, slot: qmt_pool.Slot) -> None:
        """Txn 2: mark stock committed and advance market cursor."""
        now = _utc_now_iso()
        cursor_col = f"cursor_{slot.market.lower()}"
        self.conn.execute("BEGIN IMMEDIATE")
        try:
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
            self.conn.execute("COMMIT")
            qmt_fsroot.full_fsync(self.stg_fd)
        except BaseException:
            if self.conn.in_transaction:
                self.conn.execute("ROLLBACK")
            raise

    def record_stock_failure(
        self, slot: qmt_pool.Slot, *, attempts: int, reason: str
    ) -> None:
        """Record a retryable or exhausted stock failure and advance cursor."""
        safe_reason = redact_smb_credentials(reason)
        now = _utc_now_iso()
        cursor_col = f"cursor_{slot.market.lower()}"
        self.conn.execute("BEGIN IMMEDIATE")
        try:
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
            self.conn.execute("COMMIT")
            qmt_fsroot.full_fsync(self.stg_fd)
        except BaseException:
            if self.conn.in_transaction:
                self.conn.execute("ROLLBACK")
            raise

    def seal_run(self, *, status: str, source_verified: int) -> None:
        if status not in ("completed", "stopped_cap", "failed"):
            raise ValueError(f"非法封签状态：{status!r}")
        if source_verified not in (0, 1):
            raise ValueError(f"非法 source_verified：{source_verified!r}")
        self.conn.execute("BEGIN IMMEDIATE")
        try:
            self.conn.execute(
                "UPDATE runs SET status=?, source_verified=?, updated_at=? WHERE run_id = 1",
                (status, source_verified, _utc_now_iso()),
            )
            self.conn.execute("COMMIT")
            qmt_fsroot.full_fsync(self.stg_fd)
        except BaseException:
            if self.conn.in_transaction:
                self.conn.execute("ROLLBACK")
            raise


def _open_branch_connection(
    stg_fd: int, norm_dest: str, branch: str, options: StagingOptions
) -> tuple[int, sqlite3.Connection]:
    if branch in ("B", "L"):
        return _recover_branch_b_or_l(stg_fd, norm_dest, branch, options)
    if branch == "A-journal":
        return _recover_branch_a_journal(stg_fd, norm_dest, options)
    if branch in ("A", "C"):
        return _recover_branch_a_or_c(stg_fd, norm_dest, branch, options)
    raise StagingBoundaryError(
        "目标目录未通过 qmt_staging 所有权认证（Branch D），拒绝打开或删除任何文件"
    )


def open_staging_session(options: StagingOptions) -> StagingSession:
    """Perform read-only precheck, 6-branch recovery, layout setup, and reconcile/bootstrap."""
    precheck = precheck_readonly(options)
    stg_fd, branch = _open_or_create_staging_root(precheck.norm_dest, options)

    stg_dev = -1
    stg_mid: str | None = None
    lock_fd = -1
    conn: sqlite3.Connection | None = None
    try:
        stg_dev = os.fstat(stg_fd).st_dev
        stg_mid = _resolve_required_mount_id(
            stg_fd,
            label="staging_root",
            reader=_read_fd_mount_id,
            required=sys.platform.startswith("linux"),
        )
        lock_fd, conn = _open_branch_connection(stg_fd, precheck.norm_dest, branch, options)
    except BaseException:
        if conn is not None:
            conn.close()
        if lock_fd >= 0:
            qmt_fsroot.close_fd_or_note(lock_fd, None)
        qmt_fsroot.close_fd_or_note(stg_fd, None)
        raise

    tmp_fd = -1
    committed_fd = -1
    src_fd = -1
    source_log_drifted = False
    try:
        tmp_fd = _ensure_subdir(stg_fd, TMP_DIR_NAME, options)
        _assert_child_dir_same_mount(
            (stg_fd, tmp_fd),
            label=TMP_DIR_NAME,
            expected_dev=stg_dev,
            expected_mount_id=stg_mid,
        )
        committed_fd = _ensure_subdir(stg_fd, COMMITTED_DIR_NAME, options)
        _assert_child_dir_same_mount(
            (stg_fd, committed_fd),
            label=COMMITTED_DIR_NAME,
            expected_dev=stg_dev,
            expected_mount_id=stg_mid,
        )

        run = _load_run_state_raw(conn)
        if run is None:
            _clean_dir_contents(
                tmp_fd, label=TMP_DIR_NAME, expected_dev=stg_dev, expected_mount_id=stg_mid
            )
            src_fd = qmt_fsroot.open_root(precheck.norm_src, create_leaf=False)
            _bootstrap_initial_run(
                conn, src_fd, (stg_fd, tmp_fd, committed_fd), options, precheck
            )
        else:
            _, source_log_drifted, _ = _validate_resume_run_identity(conn, options, precheck)
            _clean_dir_contents(
                tmp_fd, label=TMP_DIR_NAME, expected_dev=stg_dev, expected_mount_id=stg_mid
            )
            _reconcile_existing_run(conn, (stg_fd, tmp_fd, committed_fd), options, precheck)
    except BaseException:
        if src_fd >= 0:
            qmt_fsroot.close_fd_or_note(src_fd, None)
        for fd in (committed_fd, tmp_fd, lock_fd, stg_fd):
            if fd >= 0:
                qmt_fsroot.close_fd_or_note(fd, None)
        conn.close()
        raise

    if src_fd >= 0:
        qmt_fsroot.close_fd_or_note(src_fd, None)
    return StagingSession(
        norm_dest=precheck.norm_dest,
        fds=(stg_fd, lock_fd, tmp_fd, committed_fd),
        conn=conn,
        source_log_drifted=source_log_drifted,
    )


# ---------------------------------------------------------------------------
# Downstream Consumer Gate (`verify_staging_clean` under LOCK_SH | LOCK_NB)
# ---------------------------------------------------------------------------


def _open_sqlite_ro_verified(norm_dest: str) -> sqlite3.Connection:
    uri = f"file:{quote(posixpath.join(norm_dest, SQLITE_DB_NAME))}?mode=ro&immutable=1"
    conn = sqlite3.connect(uri, uri=True, isolation_level=None)
    row = conn.execute("PRAGMA integrity_check").fetchone()
    if row != ("ok",):
        conn.close()
        raise StagingIntegrityError(f"SQLite integrity_check 失败：{row!r}")
    return conn


def _verify_clean_dirs_and_fs(
    stg_fd: int, opts: StagingOptions
) -> tuple[int, int]:
    snap = _inspect_top_level(stg_fd)
    if (
        snap.symlinks
        or snap.unknown
        or SQLITE_JOURNAL_NAME in snap.fixed_types
        or not _fixed_types_valid(snap.fixed_types)
        or not _is_valid_bootstrap_marker(stg_fd)
        or SQLITE_DB_NAME not in snap.fixed_types
        or COMMITTED_DIR_NAME not in snap.fixed_types
    ):
        raise StagingIntegrityError("staging 目录状态不洁净或缺少关键文件")
    stg_dev = os.fstat(stg_fd).st_dev
    stg_mid = _resolve_required_mount_id(
        stg_fd,
        label="staging_root",
        reader=_read_fd_mount_id,
        required=sys.platform.startswith("linux"),
    )
    _assert_db_durable_fs(stg_fd, opts, expected_dev=stg_dev)
    committed_fd = os.open(
        COMMITTED_DIR_NAME,
        os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
        dir_fd=stg_fd,
    )
    tmp_fd = -1
    try:
        _assert_child_dir_same_mount(
            (stg_fd, committed_fd),
            label=COMMITTED_DIR_NAME,
            expected_dev=stg_dev,
            expected_mount_id=stg_mid,
        )
        assert_durable_fs(
            committed_fd,
            label=COMMITTED_DIR_NAME,
            allow_ephemeral_fs_for_test=opts.allow_ephemeral_fs_for_test,
            fs_type_probe=opts.fs_type_probe,
        )
        if TMP_DIR_NAME in snap.fixed_types:
            tmp_fd = os.open(
                TMP_DIR_NAME, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=stg_fd
            )
            _assert_child_dir_same_mount(
                (stg_fd, tmp_fd),
                label=TMP_DIR_NAME,
                expected_dev=stg_dev,
                expected_mount_id=stg_mid,
            )
            assert_durable_fs(
                tmp_fd,
                label=TMP_DIR_NAME,
                allow_ephemeral_fs_for_test=opts.allow_ephemeral_fs_for_test,
                fs_type_probe=opts.fs_type_probe,
            )
        return committed_fd, tmp_fd
    except BaseException:
        for fd in (tmp_fd, committed_fd):
            if fd >= 0:
                qmt_fsroot.close_fd_or_note(fd, None)
        raise


def _verify_clean_sqlite_and_files(
    norm_dest: str, committed_fd: int
) -> CleanStagingSnapshot:
    conn = _open_sqlite_ro_verified(norm_dest)
    try:
        if _query_staging_meta_in_rw(conn) != "valid":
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
        c_bytes, c_sha = read_regular_file_digest(committed_fd, EXPORT_LOG_NAME)
        if (c_bytes, c_sha) != (run.export_log_bytes, run.export_log_sha256):
            raise StagingIntegrityError("committed/export_log.csv 与 runs 记录不一致")
        uni_row = conn.execute(
            "SELECT universe_json FROM run_universe WHERE run_id = 1"
        ).fetchone()
        if uni_row is None:
            raise StagingIntegrityError("run_universe 缺失")
        committed_stocks = _check_committed_inventory(
            conn, committed_fd, verify_existing=True
        )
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

    stg_fd = lock_fd = committed_fd = tmp_fd = -1
    err_msg: str | None = None
    try:
        stg_fd = qmt_fsroot.open_root(norm_dest, create_leaf=False)
        opts = StagingOptions(
            source=norm_dest,
            staging_root=norm_dest,
            seed="ro",
            allow_ephemeral_fs_for_test=allow_ephemeral_fs_for_test,
            fs_type_probe=fs_type_probe,
        )
        assert_durable_fs(
            stg_fd,
            label="staging_root",
            allow_ephemeral_fs_for_test=allow_ephemeral_fs_for_test,
            fs_type_probe=fs_type_probe,
        )
        lock_fd, _ = _acquire_staging_lock(stg_fd, exclusive=False, create=False)
        committed_fd, tmp_fd = _verify_clean_dirs_and_fs(stg_fd, opts)
        return _verify_clean_sqlite_and_files(norm_dest, committed_fd)
    except StagingError:
        raise
    except (OSError, sqlite3.DatabaseError, ValueError, qmt_fsroot.BoundaryError) as exc:
        err_msg = f"verify_staging_clean 失败：{exc}"
    finally:
        for fd in (tmp_fd, committed_fd, lock_fd, stg_fd):
            if fd >= 0:
                qmt_fsroot.close_fd_or_note(fd, None)
    raise_sanitized(StagingIntegrityError, err_msg or "verify_staging_clean 失败")
