# backend/scripts/backfill_stock_names.py
"""Pure-stdlib offline maintenance tool for backfilling v3 SQLite/ZIP & PG stock names."""
from __future__ import annotations

import argparse
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
import csv
from dataclasses import asdict, dataclass
import hashlib
import io
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import stat
import subprocess
import sys
import tempfile
from typing import Literal
import unicodedata
import zipfile
import zlib

SCHEMA_VERSION = 3
MAX_STOCK_NAME_LEN = 50
PERIODS: tuple[str, ...] = (
    "monthly",
    "weekly",
    "daily",
    "60m",
    "30m",
    "15m",
    "5m",
    "3m",
    "1m",
)
_PERIOD_SET = frozenset(PERIODS)
ZIP_MODE = 0o644
DEFAULT_APP_NAME = "kline_backfill_apply"
_MAX_ZIP_BYTES = 64 * 1024 * 1024
_MAX_DB_UNCOMPRESSED_BYTES = 256 * 1024 * 1024
_STOCK_CODE_RE = re.compile(r"^\d+\.(?:SH|SZ|BJ)$")
_SAFE_ZIP_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$")
_WRAPPER_BIN_NAMES = frozenset(
    {
        "docker",
        "docker-compose",
        "docker.exe",
        "ssh",
        "sh",
        "bash",
        "zsh",
        "env",
        "sudo",
        "timeout",
    }
)
_ALLOWED_TARGET_SIDECAR_FILES = frozenset({".publish_import.lock"})
_CSV_COLUMNS = (
    "id",
    "stock_code",
    "start_datetime",
    "end_datetime",
    "schema_version",
    "file_path",
    "old_stock_name",
    "old_content_hash",
    "new_stock_name",
    "new_content_hash",
)


class BackfillError(RuntimeError):
    """Fail-closed operational or validation error during stock_name backfill."""


class BackfillApplyFailedError(BackfillError):
    """Raised when disk swap or PostgreSQL apply fails without blind auto-rollback."""


@dataclass(frozen=True)
class PgRow:
    """Snapshot of a single PostgreSQL ``public.training_sets`` row."""

    id: int
    stock_code: str
    stock_name: str
    start_datetime: int
    end_datetime: int
    schema_version: int
    file_path: str
    content_hash: str


@dataclass(frozen=True)
class RepackItem:
    """Metadata produced when repacking a single v3 training-set archive."""

    stock_code: str
    old_stock_name: str
    new_stock_name: str
    start_datetime: int
    end_datetime: int
    old_content_hash: str
    new_content_hash: str
    old_size_bytes: int
    new_size_bytes: int


def validate_stock_code(stock_code: object) -> str:
    """Validate canonical ``<digits>.<SH|SZ|BJ>`` stock code before path construction."""
    if not isinstance(stock_code, str) or not _STOCK_CODE_RE.fullmatch(stock_code):
        raise BackfillError(f"非法 stock_code: {stock_code!r}")
    return stock_code


def validate_zip_filename(stock_code: object, start_datetime: int, file_path: object) -> str:
    """Validate single-component relative v3 archive name (no traversal or separators)."""
    code = validate_stock_code(stock_code)
    if start_datetime <= 0:
        raise BackfillError(f"{code} 非法 start_datetime: {start_datetime}")
    expected_fp = f"{code}_{start_datetime}.zip"
    if (
        not isinstance(file_path, str)
        or file_path != expected_fp
        or ".." in file_path
        or "/" in file_path
        or "\\" in file_path
        or Path(file_path).name != file_path
        or len(file_path) > 255
        or not _SAFE_ZIP_RE.fullmatch(file_path)
    ):
        raise BackfillError(
            f"{code} file_path 不合法: 期望 {expected_fp}，实得 {file_path!r}"
        )
    return file_path


def validate_stock_name(stock_code: str, name: object) -> str:
    """Validate a stock display name using the same fail-closed rules as B2."""
    if not isinstance(name, str) or not name or not name.strip():
        raise BackfillError(f"{stock_code} 非法 stock_name: 为空或全空白")
    if len(name) > MAX_STOCK_NAME_LEN:
        raise BackfillError(
            f"{stock_code} 非法 stock_name: 长度 {len(name)} 超过上限 {MAX_STOCK_NAME_LEN}"
        )
    if any(unicodedata.category(ch) == "Cc" for ch in name):
        raise BackfillError(f"{stock_code} 非法 stock_name: 含控制字符 {name!r}")
    return name


def crc32_bytes(data: bytes) -> str:
    """Return lowercase 8-char CRC32 hex digest matching ``training_sets.content_hash``."""
    return f"{zlib.crc32(data) & 0xFFFFFFFF:08x}"


def sha256_bytes(data: bytes) -> str:
    """Return lowercase SHA-256 hex digest."""
    return hashlib.sha256(data).hexdigest()


def _read_regular_file_bytes(path: Path) -> bytes:
    """Read a regular non-symlink file bounded by ``_MAX_ZIP_BYTES``."""
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as exc:
        raise BackfillError(f"无法打开目标文件 {path}: {exc}") from exc
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise BackfillError(f"目标路径不是普通文件: {path}")
        if st.st_size > _MAX_ZIP_BYTES:
            raise BackfillError(f"ZIP 文件过大 ({st.st_size} bytes): {path}")
        with os.fdopen(fd, "rb") as fh:
            fd = -1
            return fh.read()
    finally:
        if fd >= 0:
            os.close(fd)


def fsync_dir(path: Path) -> None:
    """Durably ``fsync`` a directory using ``O_RDONLY | O_DIRECTORY | O_NOFOLLOW``."""
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as exc:
        raise BackfillError(f"无法打开目录进行 fsync ({path}): {exc}") from exc
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def _fsync_ancestor_chain(leaf: Path, ancestor: Path) -> None:
    """Fsync ``leaf`` and every parent up to and including ``ancestor`` bottom-up."""
    anc_real = Path(os.path.realpath(ancestor))
    leaf_real = Path(os.path.realpath(leaf))
    if leaf_real != anc_real and anc_real not in leaf_real.parents:
        raise BackfillError(f"目录 {leaf_real} 不在 ancestor {anc_real} 之下")
    chain = [anc_real]
    cur = anc_real
    for part in leaf_real.relative_to(anc_real).parts:
        cur = cur / part
        chain.append(cur)
    for directory in reversed(chain):
        fsync_dir(directory)


def ensure_durable_dir(path: Path, existing_ancestor: Path) -> None:
    """Create ``path`` under ``existing_ancestor`` and ``fsync`` parents after creation."""
    if not existing_ancestor.exists() or not existing_ancestor.is_dir():
        raise BackfillError(f"existing_ancestor 不存在或非目录: {existing_ancestor}")
    anc_real = Path(os.path.realpath(existing_ancestor))
    path_real = Path(os.path.realpath(path))
    if path_real != anc_real and anc_real not in path_real.parents:
        raise BackfillError(
            f"目标目录 {path_real} 不在 existing_ancestor {anc_real} 之下"
        )
    cur = anc_real
    for part in path_real.relative_to(anc_real).parts:
        cur = cur / part
        if cur.exists() and not cur.is_dir():
            raise BackfillError(f"路径已存在但不是目录: {cur}")
        cur.mkdir(exist_ok=True)
    _fsync_ancestor_chain(path_real, anc_real)


def _atomic_write_text(path: Path, text: str, mode: int = 0o644) -> None:
    """Write ``text`` atomically with ``fchmod`` before ``fsync`` + ``os.replace``."""
    raw = text.encode("utf-8")
    tmp = path.parent / f".write.{path.name}.{os.getpid()}.{secrets.token_hex(4)}.tmp"
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(tmp, flags, mode)
    try:
        try:
            view = memoryview(raw)
            written = 0
            while written < len(view):
                written += os.write(fd, view[written:])
            os.fchmod(fd, mode)
            os.fsync(fd)
        finally:
            os.close(fd)
        os.replace(tmp, path)
        fsync_dir(path.parent)
    except Exception:
        tmp.unlink(missing_ok=True)
        raise


def _pick_csv_col(fieldnames: list[str] | None, candidates: tuple[str, ...], csv_path: Path) -> str:
    """Locate a required CSV column name case-insensitively."""
    if not fieldnames:
        raise BackfillError(f"CSV 缺少表头: {csv_path}")
    lower_map = {col.strip().lower(): col for col in fieldnames}
    for cand in candidates:
        if cand in lower_map:
            return lower_map[cand]
    raise BackfillError(f"CSV 缺少列 {candidates} ({csv_path}): 实得 {fieldnames}")


def _read_qmt_csv_map(csv_path: Path, *, ok_only: bool) -> dict[str, str]:
    """Read ``stock_code -> stock_name`` mapping from a QMT CSV with conflict checks."""
    if not csv_path.is_file():
        raise BackfillError(f"QMT CSV 文件不存在: {csv_path}")
    mapping: dict[str, str] = {}
    with csv_path.open("r", encoding="utf-8-sig", newline="") as fh:
        reader = csv.DictReader(fh)
        code_col = _pick_csv_col(reader.fieldnames, ("stock", "stock_code", "code"), csv_path)
        name_col = _pick_csv_col(reader.fieldnames, ("name", "stock_name"), csv_path)
        status_col = _pick_csv_col(reader.fieldnames, ("status",), csv_path) if ok_only else None
        for row in reader:
            if ok_only and status_col is not None:
                if (row.get(status_col) or "").strip().lower() != "ok":
                    continue
            code = (row.get(code_col) or "").strip()
            if not code:
                raise BackfillError(f"{csv_path} 存在空股票代码行")
            code = validate_stock_code(code)
            name = validate_stock_name(code, row.get(name_col))
            prev = mapping.get(code)
            if prev is not None and prev != name:
                raise BackfillError(
                    f"{csv_path} 内股票 {code} 名称存在冲突: {prev!r} vs {name!r}"
                )
            mapping[code] = name
    return mapping


def load_authoritative_mapping(
    universe_csv: Path,
    export_log_csv: Path,
    expected_codes: set[str] | None = None,
) -> dict[str, str]:
    """Cross-verify ``stock_universe_with_name.csv`` and ``export_log.csv``."""
    univ_map = _read_qmt_csv_map(universe_csv, ok_only=False)
    log_map = _read_qmt_csv_map(export_log_csv, ok_only=True)

    if expected_codes is not None:
        codes_to_check = expected_codes
        missing_univ = sorted(c for c in codes_to_check if c not in univ_map)
        if missing_univ:
            raise BackfillError(
                f"{universe_csv.name} 缺失 {len(missing_univ)} 只股票: {missing_univ[:5]}"
            )
        missing_log = sorted(c for c in codes_to_check if c not in log_map)
        if missing_log:
            raise BackfillError(
                f"{export_log_csv.name} 缺失 {len(missing_log)} 只股票: {missing_log[:5]}"
            )
    else:
        codes_to_check = set(univ_map) & set(log_map)
        if not codes_to_check:
            raise BackfillError(
                f"{universe_csv.name} 与 {export_log_csv.name} 交集为空"
            )

    result: dict[str, str] = {}
    for code in sorted(codes_to_check):
        if univ_map[code] != log_map[code]:
            raise BackfillError(
                f"{code} 在两个 CSV 间名称不一致: {univ_map[code]!r} vs {log_map[code]!r}"
            )
        result[code] = univ_map[code]
    return result


def _extract_single_db_bytes(zip_path: Path, expected_db_name: str, expected_crc32: str | None) -> tuple[bytes, str, int]:
    """Read, CRC-check, and extract single SQLite member from a training-set ZIP."""
    raw_zip = _read_regular_file_bytes(zip_path)
    actual_crc = crc32_bytes(raw_zip)
    if expected_crc32 is not None and actual_crc != expected_crc32:
        raise BackfillError(
            f"{zip_path.name} CRC32 不匹配: 期望 {expected_crc32}，实得 {actual_crc}"
        )
    try:
        with zipfile.ZipFile(io.BytesIO(raw_zip), "r") as zf:
            infos = zf.infolist()
            if len(infos) != 1 or infos[0].filename != expected_db_name:
                names = [i.filename for i in infos]
                raise BackfillError(
                    f"{zip_path.name} ZIP 成员异常: 期望 [{expected_db_name}]，实得 {names}"
                )
            if infos[0].file_size > _MAX_DB_UNCOMPRESSED_BYTES:
                raise BackfillError(f"{zip_path.name} 解压体积超限: {infos[0].file_size}")
            db_bytes = zf.read(expected_db_name)
    except zipfile.BadZipFile as exc:
        raise BackfillError(f"{zip_path.name} ZIP 文件损坏: {exc}") from exc
    if len(db_bytes) > _MAX_DB_UNCOMPRESSED_BYTES:
        raise BackfillError(f"{zip_path.name} 解压后体积超限: {len(db_bytes)}")
    return db_bytes, actual_crc, len(raw_zip)


def _inspect_sqlite_db(
    db_path: Path,
    *,
    stock_code: str,
    expected_stock_name: str,
    expected_start_datetime: int,
    expected_end_datetime: int,
) -> dict[str, int]:
    """Read-only verification of SQLite header, ``meta`` row, and 9-period kline counts."""
    uri = f"{db_path.resolve().as_uri()}?mode=ro"
    try:
        conn = sqlite3.connect(uri, uri=True)
    except sqlite3.DatabaseError as exc:
        raise BackfillError(f"{db_path.name} 无法打开 SQLite: {exc}") from exc
    try:
        integrity = conn.execute("PRAGMA integrity_check").fetchall()
        if integrity != [("ok",)]:
            raise BackfillError(f"{db_path.name} SQLite integrity_check 失败: {integrity!r}")
        user_ver = int(conn.execute("PRAGMA user_version").fetchone()[0])
        if user_ver != SCHEMA_VERSION:
            raise BackfillError(
                f"{db_path.name} SQLite user_version 不匹配: 期望 {SCHEMA_VERSION}，实得 {user_ver}"
            )
        tables = {
            r[0]
            for r in conn.execute(
                "SELECT name FROM sqlite_master WHERE type='table'"
            ).fetchall()
        }
        if not {"meta", "klines"}.issubset(tables):
            raise BackfillError(f"{db_path.name} SQLite 缺少必需表: {sorted(tables)}")
        meta_rows = conn.execute(
            """
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   typeof(stock_code), typeof(stock_name),
                   typeof(start_datetime), typeof(end_datetime)
            FROM meta
            """
        ).fetchall()
        if len(meta_rows) != 1:
            raise BackfillError(f"{db_path.name} meta 表行数异常: 实得 {len(meta_rows)}")
        code, name, start_dt, end_dt, tc, tn, ts, te = meta_rows[0]
        if (tc, tn, ts, te) != ("text", "text", "integer", "integer"):
            raise BackfillError(
                f"{db_path.name} meta 列存储类型非法: {(tc, tn, ts, te)!r}"
            )
        if code != stock_code or name != expected_stock_name:
            raise BackfillError(
                f"{db_path.name} meta stock_code/stock_name 不匹配: {(code, name)!r}"
            )
        if start_dt != expected_start_datetime or end_dt != expected_end_datetime:
            raise BackfillError(
                f"{db_path.name} meta start/end_datetime 不匹配: {(start_dt, end_dt)!r}"
            )
        counts_rows = conn.execute(
            "SELECT period, COUNT(*) FROM klines GROUP BY period"
        ).fetchall()
        counts = {str(p): int(cnt) for p, cnt in counts_rows}
        if set(counts.keys()) != _PERIOD_SET or any(v <= 0 for v in counts.values()):
            raise BackfillError(
                f"{db_path.name} 9 周期 klines 不完整: {counts!r}"
            )
        return counts
    except sqlite3.DatabaseError as exc:
        raise BackfillError(f"{db_path.name} SQLite 查询失败: {exc}") from exc
    finally:
        conn.close()


def _write_deterministic_zip(dst_zip: Path, db_name: str, db_bytes: bytes) -> tuple[str, int]:
    """Write single-member deterministic ZIP with ``fchmod(0o644)`` before ``fsync``."""
    tmp_zip = dst_zip.parent / f".repack.{dst_zip.name}.{os.getpid()}.{secrets.token_hex(4)}.tmp"
    zi = zipfile.ZipInfo(filename=db_name, date_time=(1980, 1, 1, 0, 0, 0))
    zi.compress_type = zipfile.ZIP_DEFLATED
    zi.external_attr = (stat.S_IFREG | ZIP_MODE) << 16
    flags = (
        os.O_RDWR
        | os.O_CREAT
        | os.O_EXCL
        | getattr(os, "O_NOFOLLOW", 0)
    )
    fd = os.open(tmp_zip, flags, ZIP_MODE)
    try:
        with os.fdopen(fd, "w+b") as raw_fh:
            fd = -1
            with zipfile.ZipFile(raw_fh, "w", compression=zipfile.ZIP_DEFLATED) as zf:
                zf.writestr(zi, db_bytes)
            raw_fh.flush()
            os.fchmod(raw_fh.fileno(), ZIP_MODE)
            os.fsync(raw_fh.fileno())
            raw_fh.seek(0)
            written_bytes = raw_fh.read()
        new_crc = crc32_bytes(written_bytes)
        new_size = len(written_bytes)
        os.replace(tmp_zip, dst_zip)
        fsync_dir(dst_zip.parent)
        return new_crc, new_size
    except Exception:
        if fd >= 0:
            os.close(fd)
        tmp_zip.unlink(missing_ok=True)
        raise


def _verify_zip_sqlite(
    zip_path: Path,
    *,
    stock_code: str,
    expected_stock_name: str,
    expected_start_datetime: int,
    expected_end_datetime: int,
    expected_crc32: str,
) -> dict[str, int]:
    """Extract and verify a packed ZIP's CRC32, SQLite header, ``meta``, and 9-period klines."""
    db_name = f"{stock_code}_{expected_start_datetime}.db"
    verify_bytes, _, _ = _extract_single_db_bytes(zip_path, db_name, expected_crc32)
    with tempfile.TemporaryDirectory(prefix="verify_db_") as tmpdir:
        db_path = Path(tmpdir) / db_name
        db_path.write_bytes(verify_bytes)
        return _inspect_sqlite_db(
            db_path,
            stock_code=stock_code,
            expected_stock_name=expected_stock_name,
            expected_start_datetime=expected_start_datetime,
            expected_end_datetime=expected_end_datetime,
        )


def repack_one_zip(
    src_zip: Path,
    dst_zip: Path,
    *,
    stock_code: str,
    new_stock_name: str,
    expected_old_crc32: str,
    expected_old_stock_name: str,
    expected_start_datetime: int,
    expected_end_datetime: int,
) -> RepackItem:
    """Update ``meta.stock_name`` inside one v3 training-set ZIP deterministically."""
    code = validate_stock_code(stock_code)
    if expected_start_datetime <= 0 or expected_end_datetime < expected_start_datetime:
        raise BackfillError(
            f"{code} 时间窗非法: start={expected_start_datetime}, end={expected_end_datetime}"
        )
    validated_name = validate_stock_name(code, new_stock_name)
    db_name = f"{code}_{expected_start_datetime}.db"
    old_db_bytes, old_crc, old_size = _extract_single_db_bytes(
        src_zip, db_name, expected_old_crc32
    )

    with tempfile.TemporaryDirectory(prefix="repack_db_") as tmpdir:
        db_path = Path(tmpdir) / db_name
        db_path.write_bytes(old_db_bytes)
        counts_before = _inspect_sqlite_db(
            db_path,
            stock_code=code,
            expected_stock_name=expected_old_stock_name,
            expected_start_datetime=expected_start_datetime,
            expected_end_datetime=expected_end_datetime,
        )
        conn = sqlite3.connect(db_path)
        try:
            conn.execute("PRAGMA journal_mode = DELETE")
            cur = conn.execute(
                "UPDATE meta SET stock_name = ? WHERE stock_code = ?",
                (validated_name, code),
            )
            if cur.rowcount != 1:
                raise BackfillError(f"{db_name} 更新 meta.stock_name 行数异常: {cur.rowcount}")
            conn.commit()
        finally:
            conn.close()

        for suffix in ("-wal", "-shm", "-journal"):
            if (Path(tmpdir) / f"{db_name}{suffix}").exists():
                raise BackfillError(f"{db_name} 存在残留 SQLite sidecar 文件: {suffix}")

        counts_after = _inspect_sqlite_db(
            db_path,
            stock_code=code,
            expected_stock_name=validated_name,
            expected_start_datetime=expected_start_datetime,
            expected_end_datetime=expected_end_datetime,
        )
        if counts_after != counts_before:
            raise BackfillError(f"{db_name} 回填前后 klines 行数不一致")
        new_db_bytes = db_path.read_bytes()

    new_crc, new_size = _write_deterministic_zip(dst_zip, db_name, new_db_bytes)
    try:
        _verify_zip_sqlite(
            dst_zip,
            stock_code=code,
            expected_stock_name=validated_name,
            expected_start_datetime=expected_start_datetime,
            expected_end_datetime=expected_end_datetime,
            expected_crc32=new_crc,
        )
    except Exception:
        dst_zip.unlink(missing_ok=True)
        raise

    return RepackItem(
        stock_code=code,
        old_stock_name=expected_old_stock_name,
        new_stock_name=validated_name,
        start_datetime=expected_start_datetime,
        end_datetime=expected_end_datetime,
        old_content_hash=old_crc,
        new_content_hash=new_crc,
        old_size_bytes=old_size,
        new_size_bytes=new_size,
    )


def _validate_pg_rows_and_mapping(pg_rows: list[PgRow], mapping: dict[str, str]) -> None:
    """Validate PG row uniqueness, v3 contract invariants, and mapping coverage."""
    if not pg_rows:
        raise BackfillError("pg_rows 不能为空")
    seen_ids: set[int] = set()
    seen_codes: set[str] = set()
    seen_paths: set[str] = set()
    for row in pg_rows:
        code = validate_stock_code(row.stock_code)
        if row.id in seen_ids:
            raise BackfillError(f"pg_rows 存在重复 id: {row.id}")
        seen_ids.add(row.id)
        if code in seen_codes:
            raise BackfillError(f"pg_rows 存在重复 stock_code: {code}")
        seen_codes.add(code)
        if row.schema_version != SCHEMA_VERSION:
            raise BackfillError(
                f"{code} schema_version 必须为 {SCHEMA_VERSION}，实得 {row.schema_version}"
            )
        if row.start_datetime <= 0 or row.end_datetime < row.start_datetime:
            raise BackfillError(
                f"{code} 时间窗非法: start={row.start_datetime}, end={row.end_datetime}"
            )
        fp = validate_zip_filename(code, row.start_datetime, row.file_path)
        if fp in seen_paths:
            raise BackfillError(f"pg_rows 存在重复 file_path: {fp}")
        seen_paths.add(fp)
        if code not in mapping:
            raise BackfillError(f"映射中缺失股票: {code}")
        validate_stock_name(code, mapping[code])


def _is_same_or_nested(a: Path, b: Path) -> bool:
    return a == b or a in b.parents or b in a.parents


def _validate_prepare_dirs(
    *,
    existing_ancestor: Path,
    target_dir: Path,
    run_dir: Path,
    staging_dir: Path,
    backup_dir: Path,
) -> None:
    """Validate distinctness, non-nesting, and non-existence of fresh run/backup dirs."""
    if not target_dir.exists() or not target_dir.is_dir() or target_dir.is_symlink():
        raise BackfillError(f"target_dir 不存在或非法: {target_dir}")
    if not existing_ancestor.exists() or not existing_ancestor.is_dir():
        raise BackfillError(f"existing_ancestor 不存在或非法: {existing_ancestor}")
    if run_dir.exists():
        raise BackfillError(f"run_dir 已存在，拒绝复用: {run_dir}")
    if backup_dir.exists():
        raise BackfillError(f"backup_dir 已存在，拒绝复用: {backup_dir}")

    t_real = Path(os.path.realpath(target_dir))
    r_real = Path(os.path.realpath(run_dir))
    s_real = Path(os.path.realpath(staging_dir))
    b_real = Path(os.path.realpath(backup_dir))
    if len({t_real, r_real, s_real, b_real}) != 4:
        raise BackfillError("target_dir / run_dir / staging_dir / backup_dir 路径冲突")
    if _is_same_or_nested(t_real, r_real) or _is_same_or_nested(t_real, b_real):
        raise BackfillError("run_dir 或 backup_dir 不能与 target_dir 重合或嵌套")
    if _is_same_or_nested(r_real, b_real):
        raise BackfillError("run_dir 与 backup_dir 不能重合或嵌套")


def _render_pg_update_csv(items: list[dict]) -> str:
    """Serialize repacked items to deterministic UTF-8 CSV matching ``_CSV_COLUMNS``."""
    buf = io.StringIO()
    writer = csv.DictWriter(buf, fieldnames=list(_CSV_COLUMNS), lineterminator="\n")
    writer.writeheader()
    for item in items:
        writer.writerow({col: item[col] for col in _CSV_COLUMNS})
    return buf.getvalue()


def prepare_backfill(
    *,
    existing_ancestor: Path,
    target_dir: Path,
    run_dir: Path,
    backup_dir: Path,
    pg_rows: list[PgRow],
    mapping: dict[str, str],
    workers: int = 4,
) -> dict:
    """Stage hardlink backups, repack all v3 ZIPs, and write manifest + CSV durably."""
    if workers < 1:
        raise BackfillError(f"workers 必须 >= 1，实得 {workers}")
    staging_dir = run_dir / "repacked"
    _validate_pg_rows_and_mapping(pg_rows, mapping)
    _validate_prepare_dirs(
        existing_ancestor=existing_ancestor,
        target_dir=target_dir,
        run_dir=run_dir,
        staging_dir=staging_dir,
        backup_dir=backup_dir,
    )

    ensure_durable_dir(backup_dir, existing_ancestor)
    ensure_durable_dir(staging_dir, existing_ancestor)

    t_stat = os.lstat(target_dir)
    r_stat = os.lstat(run_dir)
    s_stat = os.lstat(staging_dir)
    b_stat = os.lstat(backup_dir)
    for label, p, st in (
        ("target_dir", target_dir, t_stat),
        ("run_dir", run_dir, r_stat),
        ("staging_dir", staging_dir, s_stat),
        ("backup_dir", backup_dir, b_stat),
    ):
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
            raise BackfillError(f"{label} 非法（禁止软链接或非目录）: {p}")
    if len({t_stat.st_dev, r_stat.st_dev, s_stat.st_dev, b_stat.st_dev}) != 1:
        raise BackfillError("target_dir / run_dir / staging_dir / backup_dir 必须位于同一挂载文件系统")
    if len({(t_stat.st_dev, t_stat.st_ino), (s_stat.st_dev, s_stat.st_ino), (b_stat.st_dev, b_stat.st_ino)}) != 3:
        raise BackfillError("target_dir / staging_dir / backup_dir 目录身份不能相同")

    for row in pg_rows:
        src_zip = target_dir / row.file_path
        if not src_zip.is_file() or src_zip.is_symlink():
            raise BackfillError(f"target_dir 缺少普通文件: {src_zip}")
        os.link(src_zip, backup_dir / row.file_path)
    fsync_dir(backup_dir)

    def _run_one(row: PgRow) -> dict:
        repacked = repack_one_zip(
            backup_dir / row.file_path,
            staging_dir / row.file_path,
            stock_code=row.stock_code,
            new_stock_name=mapping[row.stock_code],
            expected_old_crc32=row.content_hash,
            expected_old_stock_name=row.stock_name,
            expected_start_datetime=row.start_datetime,
            expected_end_datetime=row.end_datetime,
        )
        return {
            "id": row.id,
            "schema_version": row.schema_version,
            "file_path": row.file_path,
            **asdict(repacked),
        }

    ordered_rows = sorted(pg_rows, key=lambda r: r.id)
    if workers == 1:
        items = [_run_one(r) for r in ordered_rows]
    else:
        with ThreadPoolExecutor(max_workers=workers) as pool:
            items = list(pool.map(_run_one, ordered_rows))
    fsync_dir(staging_dir)

    csv_path = run_dir / "pg_update.csv"
    csv_text = _render_pg_update_csv(items)
    _atomic_write_text(csv_path, csv_text, mode=0o644)

    manifest = {
        "run_id": run_dir.name,
        "schema_version": SCHEMA_VERSION,
        "target_dir": os.path.realpath(target_dir),
        "target_st_dev": t_stat.st_dev,
        "target_st_ino": t_stat.st_ino,
        "backup_dir": os.path.realpath(backup_dir),
        "backup_st_dev": b_stat.st_dev,
        "backup_st_ino": b_stat.st_ino,
        "staging_dir": os.path.realpath(staging_dir),
        "staging_st_dev": s_stat.st_dev,
        "staging_st_ino": s_stat.st_ino,
        "csv_path": os.path.realpath(csv_path),
        "csv_sha256": sha256_bytes(csv_text.encode("utf-8")),
        "expected_count": len(items),
        "items": items,
    }
    manifest_path = run_dir / "backfill_manifest.json"
    _atomic_write_text(
        manifest_path,
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        mode=0o644,
    )
    _fsync_ancestor_chain(run_dir, existing_ancestor)
    _fsync_ancestor_chain(backup_dir, existing_ancestor)
    return manifest


def _verify_bound_dir(
    path: Path,
    *,
    expected_real: str,
    expected_dev: int,
    expected_ino: int,
    label: str,
) -> tuple[int, int]:
    """Verify a directory exists, is not a symlink, and matches bound ``(realpath, dev, ino)``."""
    try:
        st = os.lstat(path)
    except OSError as exc:
        raise BackfillError(f"{label} 绑定校验失败 ({path}): {exc}") from exc
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise BackfillError(f"{label} 非法（禁止软链接或非目录）: {path}")
    actual_real = os.path.realpath(path)
    if (
        actual_real != expected_real
        or st.st_dev != expected_dev
        or st.st_ino != expected_ino
    ):
        raise BackfillError(
            f"{label} 与 manifest 不匹配: 实得 {(actual_real, st.st_dev, st.st_ino)}"
        )
    return st.st_dev, st.st_ino


def _validate_manifest_items(manifest: dict) -> None:
    """Revalidate all paths, stock codes, windows, and names stored in manifest items."""
    items = manifest.get("items")
    if not isinstance(items, list) or not items:
        raise BackfillError("manifest items 不能为空")
    for item in items:
        code = validate_stock_code(item.get("stock_code"))
        start_dt = int(item["start_datetime"])
        end_dt = int(item["end_datetime"])
        if start_dt <= 0 or end_dt < start_dt:
            raise BackfillError(f"{code} manifest 时间窗非法: start={start_dt}, end={end_dt}")
        if int(item["schema_version"]) != SCHEMA_VERSION:
            raise BackfillError(f"{code} manifest schema_version 非法: {item['schema_version']}")
        validate_zip_filename(code, start_dt, item.get("file_path"))
        validate_stock_name(code, item.get("new_stock_name"))


def _load_and_verify_manifest(
    target_dir: Path, run_dir: Path, *, require_staging: bool = True
) -> tuple[dict, str]:
    """Load ``backfill_manifest.json`` and verify bound dirs, items, and ``pg_update.csv``."""
    manifest_path = run_dir / "backfill_manifest.json"
    if not manifest_path.is_file() or manifest_path.is_symlink():
        raise BackfillError(f"缺少 backfill_manifest.json: {manifest_path}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    _validate_manifest_items(manifest)

    t_id = _verify_bound_dir(
        target_dir,
        expected_real=manifest["target_dir"],
        expected_dev=manifest["target_st_dev"],
        expected_ino=manifest["target_st_ino"],
        label="target_dir",
    )
    backup_dir = Path(manifest["backup_dir"])
    b_id = _verify_bound_dir(
        backup_dir,
        expected_real=manifest["backup_dir"],
        expected_dev=manifest["backup_st_dev"],
        expected_ino=manifest["backup_st_ino"],
        label="backup_dir",
    )
    if t_id == b_id or t_id[0] != b_id[0]:
        raise BackfillError("backup_dir 与 target_dir 身份冲突或跨文件系统")

    if require_staging:
        staging_dir = Path(manifest["staging_dir"])
        s_id = _verify_bound_dir(
            staging_dir,
            expected_real=manifest["staging_dir"],
            expected_dev=manifest["staging_st_dev"],
            expected_ino=manifest["staging_st_ino"],
            label="staging_dir",
        )
        if len({t_id, b_id, s_id}) != 3 or s_id[0] != t_id[0]:
            raise BackfillError("staging_dir 与 target_dir/backup_dir 身份冲突或跨文件系统")

    csv_path = run_dir / "pg_update.csv"
    if not csv_path.is_file() or csv_path.is_symlink():
        raise BackfillError(f"缺少 pg_update.csv: {csv_path}")
    csv_bytes = csv_path.read_bytes()
    actual_sha = sha256_bytes(csv_bytes)
    if actual_sha != manifest["csv_sha256"]:
        raise BackfillError(
            f"pg_update.csv csv_sha256 校验失败: 期望 {manifest['csv_sha256']}，实得 {actual_sha}"
        )
    csv_text = csv_bytes.decode("utf-8")
    parsed_rows = list(csv.DictReader(io.StringIO(csv_text)))
    if len(parsed_rows) != manifest["expected_count"] or len(parsed_rows) != len(manifest["items"]):
        raise BackfillError("pg_update.csv 行数与 manifest expected_count 不一致")
    for row, item in zip(parsed_rows, manifest["items"], strict=True):
        for col in _CSV_COLUMNS:
            if row.get(col) != str(item[col]):
                raise BackfillError(f"pg_update.csv 内容与 manifest 不一致 (id={item['id']}, col={col})")
    return manifest, csv_text


def classify_pg_state(pg_rows: list[dict], manifest: dict) -> Literal["all_old", "all_new", "mixed"]:
    """Classify current ``public.training_sets`` state relative to ``manifest``."""
    expected = {int(it["id"]): it for it in manifest["items"]}
    if len(pg_rows) != len(expected):
        return "mixed"
    observed: dict[int, tuple[str, str]] = {}
    for row in pg_rows:
        observed[int(row["id"])] = (str(row["stock_name"]), str(row["content_hash"]))
    if set(observed.keys()) != set(expected.keys()):
        return "mixed"

    old_hits = 0
    new_hits = 0
    for row_id, item in expected.items():
        cur = observed[row_id]
        is_old = cur == (item["old_stock_name"], item["old_content_hash"])
        is_new = cur == (item["new_stock_name"], item["new_content_hash"])
        if not is_old and not is_new:
            return "mixed"
        if is_old:
            old_hits += 1
        if is_new:
            new_hits += 1
    total = len(expected)
    if old_hits == total and new_hits < total:
        return "all_old"
    if new_hits == total:
        return "all_new"
    return "mixed"


def build_check_activity_sql() -> str:
    """Return SQL checking any active/idle-in-tx session tagged ``kline_backfill_apply``."""
    return (
        "SELECT count(*) FROM pg_stat_activity "
        f"WHERE application_name = '{DEFAULT_APP_NAME}' AND pid <> pg_backend_pid();"
    )


def build_apply_sql(csv_text: str, expected_count: int) -> str:
    """Build single-transaction PostgreSQL ``\\copy`` + guarded ``UPDATE`` script."""
    body = csv_text.rstrip("\r\n")
    return (
        "BEGIN;\n"
        "CREATE TEMP TABLE _backfill_stage (\n"
        "    id INTEGER NOT NULL,\n"
        "    stock_code VARCHAR(10) NOT NULL,\n"
        "    start_datetime BIGINT NOT NULL,\n"
        "    end_datetime BIGINT NOT NULL,\n"
        "    schema_version INTEGER NOT NULL,\n"
        "    file_path TEXT NOT NULL,\n"
        "    old_stock_name VARCHAR(50) NOT NULL,\n"
        "    old_content_hash CHAR(8) NOT NULL,\n"
        "    new_stock_name VARCHAR(50) NOT NULL,\n"
        "    new_content_hash CHAR(8) NOT NULL\n"
        ") ON COMMIT DROP;\n"
        "\\copy _backfill_stage FROM STDIN WITH (FORMAT csv, HEADER true)\n"
        f"{body}\n"
        "\\.\n"
        "DO $$\n"
        "DECLARE\n"
        "    v_expected INTEGER;\n"
        "    v_updated INTEGER;\n"
        "BEGIN\n"
        "    SELECT count(*) INTO v_expected FROM _backfill_stage;\n"
        f"    IF v_expected <> {expected_count} THEN\n"
        f"        RAISE EXCEPTION 'stage count mismatch: expected {expected_count}, got %', v_expected;\n"
        "    END IF;\n"
        "    UPDATE public.training_sets AS ts\n"
        "       SET stock_name = s.new_stock_name,\n"
        "           content_hash = s.new_content_hash\n"
        "      FROM _backfill_stage AS s\n"
        "     WHERE ts.id = s.id\n"
        "       AND ts.stock_code = s.stock_code\n"
        "       AND ts.start_datetime = s.start_datetime\n"
        "       AND ts.end_datetime = s.end_datetime\n"
        "       AND ts.schema_version = s.schema_version\n"
        f"       AND ts.schema_version = {SCHEMA_VERSION}\n"
        "       AND ts.file_path = s.file_path\n"
        "       AND ts.stock_name = s.old_stock_name\n"
        "       AND ts.content_hash = s.old_content_hash;\n"
        "    GET DIAGNOSTICS v_updated = ROW_COUNT;\n"
        f"    IF v_updated <> {expected_count} THEN\n"
        f"        RAISE EXCEPTION 'updated row count mismatch: expected {expected_count}, updated %', v_updated;\n"
        "    END IF;\n"
        "END $$;\n"
        "COMMIT;\n"
    )


def _run_psql_raw(
    *,
    psql_bin: Path,
    pg_host: str,
    pg_port: int,
    pg_user: str,
    pg_db: str,
    sql: str,
    timeout_s: int = 120,
    extra_env: dict[str, str] | None = None,
    tuples_only: bool = False,
) -> str:
    """Invoke host ``psql`` directly (never via wrapper binaries) with stdin SQL."""
    bin_name = psql_bin.name.lower()
    if bin_name in _WRAPPER_BIN_NAMES or "docker" in bin_name:
        raise BackfillError(f"禁止使用包装器 {psql_bin.name}，必须直接调用宿主 psql")
    env = os.environ.copy()
    env["PGAPPNAME"] = DEFAULT_APP_NAME
    if extra_env:
        env.update(extra_env)
    cmd = [
        str(psql_bin),
        "-X",
        "-h",
        pg_host,
        "-p",
        str(pg_port),
        "-U",
        pg_user,
        "-d",
        pg_db,
        "-v",
        "ON_ERROR_STOP=1",
    ]
    if tuples_only:
        cmd.extend(["-A", "-t"])
    else:
        cmd.append("-q")
    proc = subprocess.run(
        cmd,
        input=sql,
        text=True,
        capture_output=True,
        env=env,
        timeout=timeout_s,
        check=False,
    )
    if proc.returncode != 0:
        raise BackfillError(f"psql 执行失败 (rc={proc.returncode}): {proc.stderr.strip()}")
    return proc.stdout


def run_psql_apply(
    *,
    psql_bin: Path,
    pg_host: str,
    pg_port: int,
    pg_user: str,
    pg_db: str,
    sql: str,
    timeout_s: int = 120,
    extra_env: dict[str, str] | None = None,
) -> None:
    """Execute transactional apply SQL via direct host ``psql``."""
    _run_psql_raw(
        psql_bin=psql_bin,
        pg_host=pg_host,
        pg_port=pg_port,
        pg_user=pg_user,
        pg_db=pg_db,
        sql=sql,
        timeout_s=timeout_s,
        extra_env=extra_env,
        tuples_only=False,
    )


def _list_target_entries_for_check(target_dir: Path) -> list[str]:
    """List ``target_dir`` package filenames while rejecting ``.tmp`` and preserving known lockfiles."""
    names: list[str] = []
    for entry in target_dir.iterdir():
        if entry.name.endswith(".tmp"):
            raise BackfillError(f"target_dir 存在未清理的 .tmp 文件: {entry.name}")
        if entry.name in _ALLOWED_TARGET_SIDECAR_FILES:
            if not entry.is_file() or entry.is_symlink():
                raise BackfillError(
                    f"target_dir 允许的旁路文件 {entry.name} 必须是普通文件而非软链接/目录"
                )
            continue
        names.append(entry.name)
    return sorted(names)


def _check_apply_preflight_files(
    target_dir: Path, manifest: dict, staging_dir: Path, backup_dir: Path
) -> None:
    """Verify no stray ``.tmp``, exact target set, and CRC32 integrity of backup & staged ZIPs."""
    expected_names = sorted(it["file_path"] for it in manifest["items"])
    actual_names = _list_target_entries_for_check(target_dir)
    if actual_names != expected_names:
        raise BackfillError(
            f"target_dir 文件集合与 manifest 不一致 (实际={len(actual_names)}, 期望={len(expected_names)})"
        )

    t_dev = target_dir.stat().st_dev
    if staging_dir.stat().st_dev != t_dev or backup_dir.stat().st_dev != t_dev:
        raise BackfillError("staging_dir / backup_dir 与 target_dir 不在同一文件系统")

    for item in manifest["items"]:
        fn = item["file_path"]
        bak_crc = crc32_bytes(_read_regular_file_bytes(backup_dir / fn))
        if bak_crc != item["old_content_hash"]:
            raise BackfillError(
                f"backup ZIP CRC32 校验失败 ({fn}): 期望 {item['old_content_hash']}，实得 {bak_crc}"
            )
        staged_path = staging_dir / fn
        staged_bytes = _read_regular_file_bytes(staged_path)
        if (staged_path.stat().st_mode & 0o444) != 0o444:
            raise BackfillError(f"staged ZIP 权限不足 0o444: {staged_path}")
        staged_crc = crc32_bytes(staged_bytes)
        if staged_crc != item["new_content_hash"]:
            raise BackfillError(
                f"staged ZIP CRC32 校验失败 ({fn}): 期望 {item['new_content_hash']}，实得 {staged_crc}"
            )
        target_crc = crc32_bytes(_read_regular_file_bytes(target_dir / fn))
        if target_crc != item["old_content_hash"]:
            raise BackfillError(
                f"target ZIP CRC32 与旧哈希不一致 ({fn}): 期望 {item['old_content_hash']}，实得 {target_crc}"
            )


def _hardlink_swap_dir(src_dir: Path, target_dir: Path, filenames: list[str], prefix: str) -> None:
    """Atomically replace each ``target_dir / fn`` with hardlink from ``src_dir / fn``."""
    for fn in filenames:
        tmp = target_dir / f".{prefix}.{fn}.{os.getpid()}.{secrets.token_hex(4)}.tmp"
        try:
            os.link(src_dir / fn, tmp)
            os.replace(tmp, target_dir / fn)
        finally:
            tmp.unlink(missing_ok=True)
    fsync_dir(target_dir)


def apply_backfill(
    *,
    target_dir: Path,
    run_dir: Path,
    pg_query_state_fn: Callable[[], list[dict]],
    pg_exec_fn: Callable[[str], None],
) -> str:
    """Validate preflight, swap staged ZIPs into ``target_dir``, and update PostgreSQL."""
    manifest, csv_text = _load_and_verify_manifest(target_dir, run_dir)
    staging_dir = Path(manifest["staging_dir"])
    backup_dir = Path(manifest["backup_dir"])

    state = classify_pg_state(pg_query_state_fn(), manifest)
    if state != "all_old":
        raise BackfillError(f"PG 状态不是 all_old ({state})，拒绝执行 apply")

    _check_apply_preflight_files(target_dir, manifest, staging_dir, backup_dir)

    filenames = [it["file_path"] for it in manifest["items"]]
    try:
        _hardlink_swap_dir(staging_dir, target_dir, filenames, prefix="apply")
    except Exception as exc:
        raise BackfillApplyFailedError(
            "磁盘替换半途失败；已拒绝自动盲回滚。请保持 api 停止，使用 check-pg-state 检查并人工恢复或清理。"
            f" 原因: {exc}"
        ) from exc

    sql = build_apply_sql(csv_text, int(manifest["expected_count"]))
    try:
        pg_exec_fn(sql)
    except Exception as exc:
        raise BackfillApplyFailedError(
            "SQL 提交失败；已拒绝自动盲回滚。请保持 api 停止，先用 check-pg-state 检查 PG 状态并确认无 "
            f"application_name='{DEFAULT_APP_NAME}' 残留会话后再决定继续或恢复。原因: {exc}"
        ) from exc

    return "applied"


def verify_disk_backfill(
    *,
    target_dir: Path,
    expected_rows: list[dict],
    workers: int = 4,
) -> dict:
    """Verify every ZIP in ``target_dir`` against ``expected_rows``, permissions, and SQLite v3."""
    if workers < 1:
        raise BackfillError(f"workers 必须 >= 1，实得 {workers}")
    if not expected_rows:
        raise BackfillError("expected_rows 不能为空")

    for r in expected_rows:
        code = validate_stock_code(r.get("stock_code"))
        start_dt = int(r["start_datetime"])
        end_dt = int(r["end_datetime"])
        if start_dt <= 0 or end_dt < start_dt:
            raise BackfillError(f"{code} 时间窗非法: start={start_dt}, end={end_dt}")
        validate_zip_filename(code, start_dt, r.get("file_path"))
        validate_stock_name(code, r.get("stock_name"))

    expected_names = sorted(r["file_path"] for r in expected_rows)
    actual_entries = _list_target_entries_for_check(target_dir)
    if actual_entries != expected_names:
        raise BackfillError(
            f"target_dir 文件集合或残留临时文件异常: 实得 {len(actual_entries)} 个，期望 {len(expected_names)} 个"
        )

    def _verify_one(row: dict) -> None:
        fn = row["file_path"]
        zip_path = target_dir / fn
        if not zip_path.is_file() or zip_path.is_symlink():
            raise BackfillError(f"非普通文件: {zip_path}")
        st = zip_path.stat()
        if (st.st_mode & 0o444) != 0o444:
            raise BackfillError(
                f"文件权限不足 0o444 ({oct(stat.S_IMODE(st.st_mode))}): {zip_path}"
            )
        _verify_zip_sqlite(
            zip_path,
            stock_code=row["stock_code"],
            expected_stock_name=row["stock_name"],
            expected_start_datetime=int(row["start_datetime"]),
            expected_end_datetime=int(row["end_datetime"]),
            expected_crc32=row["content_hash"],
        )

    if workers == 1:
        for r in expected_rows:
            _verify_one(r)
    else:
        with ThreadPoolExecutor(max_workers=workers) as pool:
            list(pool.map(_verify_one, expected_rows))

    return {"verified_count": len(expected_rows)}


def restore_backup(
    *,
    target_dir: Path,
    run_dir: Path,
    confirm_pg_is_old: bool,
    pg_query_activity_fn: Callable[[], int],
    pg_query_state_fn: Callable[[], list[dict]],
    workers: int = 4,
) -> dict:
    """Idempotently restore ``target_dir`` from hardlink ``backup_dir`` after session and ``all_old`` checks."""
    if not confirm_pg_is_old:
        raise BackfillError("必须传 confirm_pg_is_old=True 才允许从 backup_dir 恢复")

    manifest, _ = _load_and_verify_manifest(target_dir, run_dir, require_staging=False)
    backup_dir = Path(manifest["backup_dir"])

    active = pg_query_activity_fn()
    if isinstance(active, bool) or not isinstance(active, int) or active != 0:
        raise BackfillError(
            f"检测到残留 {DEFAULT_APP_NAME} 会话 ({active})，拒绝从 backup_dir 恢复"
        )

    state = classify_pg_state(pg_query_state_fn(), manifest)
    if state != "all_old":
        raise BackfillError(f"PG 状态不是 all_old ({state})，拒绝从 backup_dir 恢复")

    for item in manifest["items"]:
        fn = item["file_path"]
        bak_crc = crc32_bytes(_read_regular_file_bytes(backup_dir / fn))
        if bak_crc != item["old_content_hash"]:
            raise BackfillError(
                f"backup ZIP CRC32 校验失败 ({fn}): 期望 {item['old_content_hash']}，实得 {bak_crc}"
            )

    for entry in list(target_dir.iterdir()):
        if entry.name.startswith((".apply.", ".restore.")) and entry.name.endswith(".tmp"):
            entry.unlink()

    filenames = [it["file_path"] for it in manifest["items"]]
    _hardlink_swap_dir(backup_dir, target_dir, filenames, prefix="restore")

    _verify_bound_dir(
        target_dir,
        expected_real=manifest["target_dir"],
        expected_dev=manifest["target_st_dev"],
        expected_ino=manifest["target_st_ino"],
        label="target_dir",
    )

    expected_old = [
        {
            "file_path": it["file_path"],
            "stock_code": it["stock_code"],
            "stock_name": it["old_stock_name"],
            "start_datetime": it["start_datetime"],
            "end_datetime": it["end_datetime"],
            "content_hash": it["old_content_hash"],
        }
        for it in manifest["items"]
    ]
    return verify_disk_backfill(
        target_dir=target_dir, expected_rows=expected_old, workers=workers
    )


def _read_pgpassword_from_env_file(env_file: Path | None) -> dict[str, str]:
    """Read ``POSTGRES_PASSWORD`` into memory only without logging or exporting."""
    if env_file is None:
        return {}
    if not env_file.is_file():
        raise BackfillError(f"env 文件不存在: {env_file}")
    for raw_line in env_file.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        if line.startswith("export "):
            line = line[len("export "):].strip()
        key, val = line.split("=", 1)
        if key.strip() == "POSTGRES_PASSWORD":
            cleaned = val.strip()
            if len(cleaned) >= 2 and cleaned[0] == cleaned[-1] and cleaned[0] in ("'", '"'):
                cleaned = cleaned[1:-1]
            return {"PGPASSWORD": cleaned}
    raise BackfillError(f"env 文件中未找到 POSTGRES_PASSWORD: {env_file}")


def _query_psql_json_rows(
    args: argparse.Namespace,
    extra_env: dict[str, str],
    sql: str,
) -> list[dict]:
    out = _run_psql_raw(
        psql_bin=Path(args.psql_bin),
        pg_host=args.pg_host,
        pg_port=args.pg_port,
        pg_user=args.pg_user,
        pg_db=args.pg_db,
        sql=sql,
        extra_env=extra_env,
        tuples_only=True,
    )
    rows: list[dict] = []
    for line in out.split("\n"):
        raw = line.rstrip("\r").strip()
        if not raw:
            continue
        rows.append(json.loads(raw))
    return rows


def _query_active_sessions_cli(
    args: argparse.Namespace,
    extra_env: dict[str, str],
) -> int:
    act_out = _run_psql_raw(
        psql_bin=Path(args.psql_bin),
        pg_host=args.pg_host,
        pg_port=args.pg_port,
        pg_user=args.pg_user,
        pg_db=args.pg_db,
        sql=build_check_activity_sql(),
        extra_env=extra_env,
        tuples_only=True,
    ).strip()
    return int(act_out or "0")


def _query_pg_rows_cli(args: argparse.Namespace, extra_env: dict[str, str]) -> list[PgRow]:
    sql = (
        "SELECT row_to_json(t) FROM ("
        "SELECT id, stock_code, stock_name, start_datetime, end_datetime, "
        "schema_version, file_path, content_hash "
        "FROM public.training_sets ORDER BY id"
        ") t;"
    )
    return [
        PgRow(
            id=int(item["id"]),
            stock_code=str(item["stock_code"]),
            stock_name=str(item["stock_name"]),
            start_datetime=int(item["start_datetime"]),
            end_datetime=int(item["end_datetime"]),
            schema_version=int(item["schema_version"]),
            file_path=str(item["file_path"]),
            content_hash=str(item["content_hash"]),
        )
        for item in _query_psql_json_rows(args, extra_env, sql)
    ]


def _query_pg_state_dicts_cli(args: argparse.Namespace, extra_env: dict[str, str]) -> list[dict]:
    sql = (
        "SELECT row_to_json(t) FROM ("
        "SELECT id, stock_name, content_hash FROM public.training_sets ORDER BY id"
        ") t;"
    )
    return [
        {
            "id": int(item["id"]),
            "stock_name": str(item["stock_name"]),
            "content_hash": str(item["content_hash"]),
        }
        for item in _query_psql_json_rows(args, extra_env, sql)
    ]


def _add_pg_args(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--psql-bin", default="/usr/bin/psql")
    parser.add_argument("--pg-host", default="127.0.0.1")
    parser.add_argument("--pg-port", type=int, default=5433)
    parser.add_argument("--pg-user", default="kline")
    parser.add_argument("--pg-db", default="kline_trainer")
    parser.add_argument("--env-file", type=Path, default=None)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Offline stock_name backfill tool for v3 training sets.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_exp = sub.add_parser("export-mapping")
    p_exp.add_argument("--universe-csv", type=Path, required=True)
    p_exp.add_argument("--export-log-csv", type=Path, required=True)
    p_exp.add_argument("--out-json", type=Path, required=True)

    p_prep = sub.add_parser("prepare")
    p_prep.add_argument("--existing-ancestor", type=Path, required=True)
    p_prep.add_argument("--target-dir", type=Path, required=True)
    p_prep.add_argument("--run-dir", type=Path, required=True)
    p_prep.add_argument("--backup-dir", type=Path, required=True)
    p_prep.add_argument("--mapping-json", type=Path, required=True)
    p_prep.add_argument("--pg-rows-json", type=Path, default=None)
    p_prep.add_argument("--workers", type=int, default=4)
    _add_pg_args(p_prep)

    p_apply = sub.add_parser("apply")
    p_apply.add_argument("--target-dir", type=Path, required=True)
    p_apply.add_argument("--run-dir", type=Path, required=True)
    p_apply.add_argument("--timeout-s", type=int, default=120)
    _add_pg_args(p_apply)

    p_chk = sub.add_parser("check-pg-state")
    p_chk.add_argument("--run-dir", type=Path, required=True)
    _add_pg_args(p_chk)

    p_rst = sub.add_parser("restore-backup")
    p_rst.add_argument("--target-dir", type=Path, required=True)
    p_rst.add_argument("--run-dir", type=Path, required=True)
    p_rst.add_argument("--confirm-pg-is-old", action="store_true")
    p_rst.add_argument("--workers", type=int, default=4)
    _add_pg_args(p_rst)

    p_ver = sub.add_parser("verify-disk")
    p_ver.add_argument("--target-dir", type=Path, required=True)
    p_ver.add_argument("--run-dir", type=Path, required=True)
    p_ver.add_argument("--workers", type=int, default=4)
    return parser


def _cmd_check_pg_state(args: argparse.Namespace) -> None:
    extra_env = _read_pgpassword_from_env_file(args.env_file)
    manifest = json.loads((args.run_dir / "backfill_manifest.json").read_text(encoding="utf-8"))
    active = _query_active_sessions_cli(args, extra_env)
    rows = _query_pg_state_dicts_cli(args, extra_env)
    state = classify_pg_state(rows, manifest)
    print(
        json.dumps(
            {
                "active_backfill_sessions": active,
                "state": state,
                "pg_rows": len(rows),
                "safe_to_restore": (active == 0 and state == "all_old"),
            },
            ensure_ascii=False,
        )
    )


def main(argv: list[str] | None = None) -> int:
    """CLI entrypoint for offline backfill operations."""
    args = _build_parser().parse_args(argv)
    if args.cmd == "export-mapping":
        mapping = load_authoritative_mapping(args.universe_csv, args.export_log_csv)
        args.out_json.parent.mkdir(parents=True, exist_ok=True)
        _atomic_write_text(args.out_json, json.dumps(mapping, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps({"mapped_stocks": len(mapping)}))
        return 0
    if args.cmd == "prepare":
        mapping = json.loads(args.mapping_json.read_text(encoding="utf-8"))
        if args.pg_rows_json is not None:
            pg_rows = [PgRow(**item) for item in json.loads(args.pg_rows_json.read_text(encoding="utf-8"))]
        else:
            pg_rows = _query_pg_rows_cli(args, _read_pgpassword_from_env_file(args.env_file))
        manifest = prepare_backfill(
            existing_ancestor=args.existing_ancestor,
            target_dir=args.target_dir,
            run_dir=args.run_dir,
            backup_dir=args.backup_dir,
            pg_rows=pg_rows,
            mapping=mapping,
            workers=args.workers,
        )
        print(json.dumps({"run_id": manifest["run_id"], "expected_count": manifest["expected_count"]}))
        return 0
    if args.cmd == "apply":
        extra_env = _read_pgpassword_from_env_file(args.env_file)
        active = _query_active_sessions_cli(args, extra_env)
        if active != 0:
            raise BackfillError(f"检测到残留 {DEFAULT_APP_NAME} 会话 ({active})，拒绝 apply")
        status = apply_backfill(
            target_dir=args.target_dir,
            run_dir=args.run_dir,
            pg_query_state_fn=lambda: _query_pg_state_dicts_cli(args, extra_env),
            pg_exec_fn=lambda sql: run_psql_apply(
                psql_bin=Path(args.psql_bin),
                pg_host=args.pg_host,
                pg_port=args.pg_port,
                pg_user=args.pg_user,
                pg_db=args.pg_db,
                sql=sql,
                timeout_s=args.timeout_s,
                extra_env=extra_env,
            ),
        )
        print(json.dumps({"status": status}))
        return 0
    if args.cmd == "check-pg-state":
        _cmd_check_pg_state(args)
        return 0
    if args.cmd == "restore-backup":
        extra_env = _read_pgpassword_from_env_file(args.env_file)
        rep = restore_backup(
            target_dir=args.target_dir,
            run_dir=args.run_dir,
            confirm_pg_is_old=args.confirm_pg_is_old,
            pg_query_activity_fn=lambda: _query_active_sessions_cli(args, extra_env),
            pg_query_state_fn=lambda: _query_pg_state_dicts_cli(args, extra_env),
            workers=args.workers,
        )
        print(json.dumps(rep))
        return 0
    if args.cmd == "verify-disk":
        manifest = json.loads((args.run_dir / "backfill_manifest.json").read_text(encoding="utf-8"))
        expected = [
            {
                "file_path": it["file_path"],
                "stock_code": it["stock_code"],
                "stock_name": it["new_stock_name"],
                "start_datetime": it["start_datetime"],
                "end_datetime": it["end_datetime"],
                "content_hash": it["new_content_hash"],
            }
            for it in manifest["items"]
        ]
        print(json.dumps(verify_disk_backfill(target_dir=args.target_dir, expected_rows=expected, workers=args.workers)))
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
