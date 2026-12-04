# backend/training_set_validate.py
"""Read-only training-set ZIP + SQLite + iOS period-semantics validator.

Shared by ``qmt_pilot``, ``publish_export``, and ``publish_import`` to enforce
bounded decompression, strict SQLite storage-class checks matching
``DefaultTrainingSetReader.swift``, and full ``TrainingSetPeriodSemantics`` checks.
"""
from __future__ import annotations

from bisect import bisect_left, bisect_right
from dataclasses import dataclass
import hashlib
import math
from pathlib import Path
import sqlite3
import tempfile

from generate_training_sets import PERIODS, SCHEMA_VERSION, crc32_hex, period_end
from training_set_zip import (
    MAX_DB_UNCOMPRESSED_BYTES,
    MAX_ZIP_BYTES,
    TrainingSetValidationError,
    extract_single_sqlite_member,
    parse_zip_filename,
    read_regular_file_bytes,
    read_regular_under_fd,
)

MANIFEST_FILENAME = "publish_manifest.json"
MANIFEST_FORMAT_VERSION = 1
PILOT_LOCK_FILENAME = ".pilot.lock"
PILOT_COMMIT_FILENAME = ".pilot_commit.json"
MAX_BUNDLE_MEMBERS = 10_000
MAX_BUNDLE_TOTAL_BYTES = 2 * 1024 * 1024 * 1024
MAX_MANIFEST_BYTES = 16 * 1024 * 1024
TAR_STREAM_OVERHEAD_BYTES = MAX_BUNDLE_MEMBERS * 1024 + 1024 * 1024
_ALLOWED_PERIODS = frozenset(PERIODS)
_CLOSE_LABELLED_PERIODS = frozenset({"3m", "15m", "60m"})

__all__ = [
    "MAX_BUNDLE_MEMBERS",
    "MAX_BUNDLE_TOTAL_BYTES",
    "MAX_DB_UNCOMPRESSED_BYTES",
    "MAX_MANIFEST_BYTES",
    "MAX_ZIP_BYTES",
    "MANIFEST_FILENAME",
    "MANIFEST_FORMAT_VERSION",
    "PILOT_COMMIT_FILENAME",
    "PILOT_LOCK_FILENAME",
    "TAR_STREAM_OVERHEAD_BYTES",
    "ExpectedTrainingSetSpec",
    "TrainingSetValidationError",
    "ValidatedTrainingSet",
    "parse_zip_filename",
    "read_regular_file_bytes",
    "read_regular_under_fd",
    "validate_training_set_bytes",
    "validate_training_set_zip",
]

_EXPECTED_KLINE_COLUMNS: tuple[str, ...] = (
    "id",
    "period",
    "datetime",
    "open",
    "high",
    "low",
    "close",
    "volume",
    "amount",
    "ma66",
    "boll_upper",
    "boll_mid",
    "boll_lower",
    "macd_diff",
    "macd_dea",
    "macd_bar",
    "global_index",
    "end_global_index",
)
_REQUIRED_FLOAT_COLS = ("open", "high", "low", "close")
_OPTIONAL_INDICATOR_COLS = (
    "ma66",
    "boll_upper",
    "boll_mid",
    "boll_lower",
    "macd_diff",
    "macd_dea",
    "macd_bar",
)


@dataclass(frozen=True)
class ExpectedTrainingSetSpec:
    """Optional expected metadata and digests checked during validation."""

    relative_path: str | None = None
    stock_code: str | None = None
    stock_name: str | None = None
    start_datetime: int | None = None
    end_datetime: int | None = None
    size_bytes: int | None = None
    sha256: str | None = None
    crc32: str | None = None


@dataclass(frozen=True)
class ValidatedTrainingSet:
    """Verified metadata and digests for a single training-set archive."""

    relative_path: str
    stock_code: str
    stock_name: str
    start_datetime: int
    end_datetime: int
    size_bytes: int
    sha256: str
    crc32: str
    kline_counts: dict[str, int]


def _check_sqlite_header(conn: sqlite3.Connection) -> None:
    try:
        integrity = conn.execute("PRAGMA integrity_check").fetchall()
        user_ver = conn.execute("PRAGMA user_version").fetchone()[0]
        tables = {
            row[0]
            for row in conn.execute(
                "SELECT name FROM sqlite_master WHERE type='table'"
            ).fetchall()
        }
    except sqlite3.DatabaseError as exc:
        raise TrainingSetValidationError(f"SQLite 损坏或不可读: {exc}") from exc

    if integrity != [("ok",)]:
        raise TrainingSetValidationError(f"SQLite integrity_check 失败: {integrity!r}")
    if int(user_ver) != SCHEMA_VERSION:
        raise TrainingSetValidationError(
            f"SQLite user_version 不匹配: 期望 {SCHEMA_VERSION}，实得 {user_ver}"
        )
    if not {"meta", "klines"}.issubset(tables):
        raise TrainingSetValidationError(f"SQLite 缺少必需表: {sorted(tables)}")


def _verify_meta_bounds_and_expected(
    meta: tuple[str, str, int, int],
    *,
    filename_code: str,
    filename_start: int,
    expected: ExpectedTrainingSetSpec,
) -> None:
    code, name, start_dt, end_dt = meta
    if code != filename_code or start_dt != filename_start:
        raise TrainingSetValidationError(
            f"meta ({code}, {start_dt}) 与文件名 ({filename_code}, {filename_start}) 不一致"
        )
    if start_dt <= 0 or end_dt < start_dt:
        raise TrainingSetValidationError(
            f"meta 时间窗非法: start={start_dt}, end={end_dt}"
        )
    if expected.stock_name is not None and name != expected.stock_name:
        raise TrainingSetValidationError(
            f"meta.stock_name 不匹配: 期望 {expected.stock_name!r}，实得 {name!r}"
        )
    if expected.end_datetime is not None and end_dt != expected.end_datetime:
        raise TrainingSetValidationError(
            f"meta.end_datetime 不匹配: 期望 {expected.end_datetime}，实得 {end_dt}"
        )


def _read_and_verify_meta(
    conn: sqlite3.Connection,
    *,
    filename_code: str,
    filename_start: int,
    expected: ExpectedTrainingSetSpec,
) -> tuple[str, str, int, int]:
    rows = conn.execute(
        """
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               typeof(stock_code), typeof(stock_name),
               typeof(start_datetime), typeof(end_datetime)
        FROM meta
        """
    ).fetchall()
    if len(rows) != 1:
        raise TrainingSetValidationError(f"meta 表必须恰有 1 行，实得 {len(rows)}")
    code, name, start_dt, end_dt, t_code, t_name, t_start, t_end = rows[0]
    if (t_code, t_name, t_start, t_end) != ("text", "text", "integer", "integer"):
        raise TrainingSetValidationError(
            f"meta 列存储类型非法: {(t_code, t_name, t_start, t_end)!r}"
        )
    if not code or not name:
        raise TrainingSetValidationError("meta.stock_code / stock_name 不能为空")
    meta = (str(code), str(name), int(start_dt), int(end_dt))
    _verify_meta_bounds_and_expected(
        meta,
        filename_code=filename_code,
        filename_start=filename_start,
        expected=expected,
    )
    return meta


def _verify_kline_schema_and_fetch(conn: sqlite3.Connection) -> list[sqlite3.Row]:
    col_names = tuple(
        row[1] for row in conn.execute("PRAGMA table_info(klines)").fetchall()
    )
    if col_names != _EXPECTED_KLINE_COLUMNS:
        raise TrainingSetValidationError(
            f"klines 列结构不匹配: 期望 {_EXPECTED_KLINE_COLUMNS!r}，实得 {col_names!r}"
        )
    conn.row_factory = sqlite3.Row
    return conn.execute(
        """
        SELECT period, datetime, open, high, low, close, volume,
               amount, ma66, boll_upper, boll_mid, boll_lower,
               macd_diff, macd_dea, macd_bar, global_index, end_global_index,
               typeof(period) AS t_period,
               typeof(datetime) AS t_datetime,
               typeof(open) AS t_open,
               typeof(high) AS t_high,
               typeof(low) AS t_low,
               typeof(close) AS t_close,
               typeof(volume) AS t_volume,
               typeof(amount) AS t_amount,
               typeof(ma66) AS t_ma66,
               typeof(boll_upper) AS t_boll_upper,
               typeof(boll_mid) AS t_boll_mid,
               typeof(boll_lower) AS t_boll_lower,
               typeof(macd_diff) AS t_macd_diff,
               typeof(macd_dea) AS t_macd_dea,
               typeof(macd_bar) AS t_macd_bar,
               typeof(global_index) AS t_global_index,
               typeof(end_global_index) AS t_end_global_index
        FROM klines
        ORDER BY period, end_global_index, datetime
        """
    ).fetchall()


def _is_numeric_type(sql_type: str) -> bool:
    return sql_type in ("real", "integer")


def _validate_row_prices(row: sqlite3.Row, period: str) -> None:
    prices: list[float] = []
    for col in _REQUIRED_FLOAT_COLS:
        if not _is_numeric_type(row[f"t_{col}"]):
            raise TrainingSetValidationError(f"{period} 价格列 {col} 类型非法")
        val = float(row[col])
        if not math.isfinite(val) or val <= 0:
            raise TrainingSetValidationError(f"{period} 价格列 {col}={val} 非正或非有限")
        prices.append(val)
    op, hi, lo, cl = prices
    if hi < max(op, cl, lo) or lo > min(op, cl, hi):
        raise TrainingSetValidationError(f"{period} OHLC 高低关系不自洽")


def _validate_row_optionals(row: sqlite3.Row, period: str) -> None:
    amt_type = row["t_amount"]
    if amt_type != "null":
        if not _is_numeric_type(amt_type):
            raise TrainingSetValidationError(f"{period} amount 类型非法")
        amt = float(row["amount"])
        if not math.isfinite(amt) or amt < 0:
            raise TrainingSetValidationError(f"{period} amount={amt} 非法")

    for col in _OPTIONAL_INDICATOR_COLS:
        t_col = row[f"t_{col}"]
        if t_col == "null":
            continue
        if not _is_numeric_type(t_col) or not math.isfinite(float(row[col])):
            raise TrainingSetValidationError(f"{period} 指标 {col} 类型或值非法")


def _validate_row_storage_and_values(row: sqlite3.Row) -> str:
    period = row["period"]
    if row["t_period"] != "text" or period not in _ALLOWED_PERIODS:
        raise TrainingSetValidationError(f"非法 period: {period!r}")
    if (row["t_datetime"], row["t_volume"], row["t_end_global_index"]) != (
        "integer",
        "integer",
        "integer",
    ):
        raise TrainingSetValidationError(f"{period} 整数列存储类型非法")
    if row["volume"] < 0 or row["end_global_index"] < 0:
        raise TrainingSetValidationError(f"{period} volume/end_global_index 不能为负")
    expected_gi_type = "integer" if period == "3m" else "null"
    if row["t_global_index"] != expected_gi_type:
        raise TrainingSetValidationError(
            f"{period} global_index 存储类型应为 {expected_gi_type}，"
            f"实得 {row['t_global_index']}"
        )
    _validate_row_prices(row, period)
    _validate_row_optionals(row, period)
    return period


def _validate_m3_series(m3_rows: list[sqlite3.Row]) -> list[int]:
    m3_dts: list[int] = []
    prev_dt: int | None = None
    for idx, row in enumerate(m3_rows):
        dt = int(row["datetime"])
        if prev_dt is not None and dt <= prev_dt:
            raise TrainingSetValidationError("3m datetime 非严格递增")
        if int(row["global_index"]) != idx or int(row["end_global_index"]) != idx:
            raise TrainingSetValidationError(f"3m index 在位置 {idx} 不连续")
        m3_dts.append(dt)
        prev_dt = dt
    return m3_dts


def _coverage_lower_bound(
    *, is_close: bool, idx: int, dt: int, rows: list[sqlite3.Row], m3_dts: list[int]
) -> int:
    if is_close:
        return 0 if idx == 0 else bisect_right(m3_dts, int(rows[idx - 1]["datetime"]))
    return bisect_left(m3_dts, dt)


def _validate_non_m3_series(
    period: str, rows: list[sqlite3.Row], m3_dts: list[int]
) -> None:
    m3_max = len(m3_dts) - 1
    prev_dt: int | None = None
    prev_pe: int | None = None
    is_close = period in _CLOSE_LABELLED_PERIODS
    for idx, row in enumerate(rows):
        dt = int(row["datetime"])
        if prev_dt is not None and dt <= prev_dt:
            raise TrainingSetValidationError(f"{period} datetime 非严格递增")
        try:
            pe = period_end(dt, period)
        except (OverflowError, ValueError, OSError) as exc:
            raise TrainingSetValidationError(
                f"{period}[{idx}] period_end 计算失败 ({dt}): {exc}"
            ) from exc
        if prev_pe is not None and pe <= prev_pe:
            raise TrainingSetValidationError(f"{period} period_end 非严格递增")
        expected_end = min(max(bisect_right(m3_dts, pe) - 1, 0), m3_max)
        end_gi = int(row["end_global_index"])
        if end_gi != expected_end:
            raise TrainingSetValidationError(
                f"{period}[{idx}] end_global_index 失配: 期望 {expected_end}，实得 {end_gi}"
            )
        lower = _coverage_lower_bound(
            is_close=is_close, idx=idx, dt=dt, rows=rows, m3_dts=m3_dts
        )
        if lower > end_gi:
            raise TrainingSetValidationError(
                f"{period}[{idx}] 覆盖下界越界: lower={lower} > end_global_index={end_gi}"
            )
        prev_dt = dt
        prev_pe = pe


def _validate_period_semantics(by_period: dict[str, list[sqlite3.Row]]) -> dict[str, int]:
    if set(by_period.keys()) != _ALLOWED_PERIODS:
        missing = sorted(_ALLOWED_PERIODS - set(by_period.keys()))
        raise TrainingSetValidationError(f"训练组缺少周期: {missing}")

    m3_dts = _validate_m3_series(by_period["3m"])
    for period in PERIODS:
        if period != "3m":
            _validate_non_m3_series(period, by_period[period], m3_dts)
    return {period: len(by_period[period]) for period in PERIODS}


def _check_expected_digests(
    actual: dict[str, str | int], expected: ExpectedTrainingSetSpec
) -> None:
    checks = (
        ("文件名", actual["relative_path"], expected.relative_path),
        ("stock_code", actual["stock_code"], expected.stock_code),
        ("start_datetime", actual["start_datetime"], expected.start_datetime),
        ("文件字节数", actual["size_bytes"], expected.size_bytes),
        ("SHA-256", actual["sha256"], expected.sha256),
        ("CRC32", actual["crc32"], expected.crc32),
    )
    for label, val, exp in checks:
        if exp is not None and val != exp:
            raise TrainingSetValidationError(
                f"{label} 不匹配: 期望 {exp!r}，实得 {val!r}"
            )


def validate_training_set_bytes(
    raw: bytes,
    filename: str,
    *,
    expected: ExpectedTrainingSetSpec | None = None,
) -> ValidatedTrainingSet:
    """Validate raw ZIP bytes for a single training-set archive."""
    spec = expected or ExpectedTrainingSetSpec()
    if len(raw) > MAX_ZIP_BYTES:
        raise TrainingSetValidationError(
            f"training_set_zip 体积超限: {len(raw)} > {MAX_ZIP_BYTES}"
        )
    filename_code, filename_start = parse_zip_filename(filename)
    size_bytes = len(raw)
    sha256_hex = hashlib.sha256(raw).hexdigest()
    crc_hex = crc32_hex(raw)

    _check_expected_digests(
        {
            "relative_path": filename,
            "stock_code": filename_code,
            "start_datetime": filename_start,
            "size_bytes": size_bytes,
            "sha256": sha256_hex,
            "crc32": crc_hex,
        },
        spec,
    )

    expected_db_name = f"{filename_code}_{filename_start}.db"
    with tempfile.TemporaryDirectory(prefix="ts_validate_") as tmpdir:
        db_path = extract_single_sqlite_member(
            raw,
            expected_db_name,
            Path(tmpdir),
            max_uncompressed_bytes=MAX_DB_UNCOMPRESSED_BYTES,
        )
        uri = f"file:{db_path}?mode=ro"
        conn = sqlite3.connect(uri, uri=True)
        try:
            _check_sqlite_header(conn)
            code, name, start_dt, end_dt = _read_and_verify_meta(
                conn,
                filename_code=filename_code,
                filename_start=filename_start,
                expected=spec,
            )
            rows = _verify_kline_schema_and_fetch(conn)
        except sqlite3.DatabaseError as exc:
            raise TrainingSetValidationError(f"读取 SQLite 失败: {exc}") from exc
        finally:
            conn.close()

    if not rows:
        raise TrainingSetValidationError("klines 表不能为空")
    by_period: dict[str, list[sqlite3.Row]] = {}
    for row in rows:
        period = _validate_row_storage_and_values(row)
        by_period.setdefault(period, []).append(row)
    counts = _validate_period_semantics(by_period)

    return ValidatedTrainingSet(
        relative_path=filename,
        stock_code=code,
        stock_name=name,
        start_datetime=start_dt,
        end_datetime=end_dt,
        size_bytes=size_bytes,
        sha256=sha256_hex,
        crc32=crc_hex,
        kline_counts=counts,
    )


def validate_training_set_zip(
    zip_path: Path,
    *,
    dir_fd: int | None = None,
    expected: ExpectedTrainingSetSpec | None = None,
    return_bytes: bool = False,
) -> ValidatedTrainingSet | tuple[ValidatedTrainingSet, bytes]:
    """Validate a single training-set ZIP and its contained SQLite database."""
    path = Path(zip_path)
    parse_zip_filename(path.name)
    if dir_fd is not None:
        raw = read_regular_under_fd(
            dir_fd, path.name, max_bytes=MAX_ZIP_BYTES, label="training_set_zip"
        )
    else:
        raw = read_regular_file_bytes(
            path, max_bytes=MAX_ZIP_BYTES, label="training_set_zip"
        )
    result = validate_training_set_bytes(raw, path.name, expected=expected)
    return (result, raw) if return_bytes else result
