# backend/tests/p3_test_helpers.py
"""Shared offline fixtures and fake PG stores for P3 unit tests."""
from __future__ import annotations

from dataclasses import dataclass, field
import datetime as dt
import hashlib
from pathlib import Path
import sqlite3
import sys
from typing import Any
from uuid import uuid4
import zipfile
from zoneinfo import ZoneInfo

from generate_training_sets import (
    B2_GENERATION_LOCK_KEY,
    IMPORT_GEN_LOCK_KEY,
    SCHEMA_VERSION,
    crc32_hex,
    stock_lock_key,
)
from publish_manifest import PILOT_COMMIT_FILENAME, PILOT_LOCK_FILENAME
import qmt_fetch
from qmt_fsroot import encode_json
import qmt_pilot_db
from qmt_pilot_db import CONTRACT_VERSION, PILOT_SESSION_LOCK_KEY
import qmt_pool
import qmt_staging

from tests._qmt_fixtures import gen_valid_sources

DURABLE_FS = "ext4" if sys.platform.startswith("linux") else "apfs"


def durable_probe(_target: int | str) -> str:
    """Return a known durable FS type string for offline tests."""
    return DURABLE_FS


_INSERT_KLINE_SQL = (
    "INSERT INTO klines (period, datetime, open, high, low, close, volume, amount, "
    "ma66, boll_upper, boll_mid, boll_lower, macd_diff, macd_dea, macd_bar, "
    "global_index, end_global_index) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
)


def _populate_valid_kline_rows(conn: sqlite3.Connection) -> None:
    base_dt = 1756690260  # 2025-09-01 09:31:00 Asia/Shanghai (Monday)
    m1_dts = [base_dt + i * 60 for i in range(60)]  # 09:31..10:30 (60 bars, idx=0..59)
    for idx, dt_val in enumerate(m1_dts):
        conn.execute(
            _INSERT_KLINE_SQL,
            ("1m", dt_val, 10.0, 10.5, 9.5, 10.2, 100, 1000.0,
             10.1, 10.6, 10.1, 9.6, 0.1, 0.05, 0.1, idx, idx),
        )
    for step, per in ((3, "3m"), (5, "5m"), (15, "15m"), (30, "30m")):
        for end_gi in range(step - 1, 60, step):
            conn.execute(
                _INSERT_KLINE_SQL,
                (per, m1_dts[end_gi], 10.0, 10.5, 9.5, 10.2, 100 * step, 1000.0 * step,
                 None, None, None, None, None, None, None, None, end_gi),
            )
    conn.execute(
        _INSERT_KLINE_SQL,
        ("60m", m1_dts[59], 10.0, 10.5, 9.5, 10.2, 6000, 60000.0,
         None, None, None, None, None, None, None, None, 59),
    )
    day_open = 1756656000  # 2025-09-01 00:00:00 Asia/Shanghai (Monday)
    for per in ("daily", "weekly", "monthly"):
        conn.execute(
            _INSERT_KLINE_SQL,
            (per, day_open, 10.0, 10.5, 9.5, 10.2, 6000, 60000.0,
             None, None, None, None, None, None, None, None, 59),
        )


def build_valid_training_set_zip(
    out_dir: Path,
    *,
    stock_code: str = "000001.SZ",
    stock_name: str = "平安银行",
    start_dt: int = 1756656000,
    end_dt: int = 1759161600,
) -> dict[str, Any]:
    """Build a minimal valid SQLite training-set ZIP satisfying full iOS semantics."""
    db_name = f"{stock_code}_{start_dt}.db"
    zip_name = f"{stock_code}_{start_dt}.zip"
    db_path = out_dir / f".tmp_{db_name}"
    zip_path = out_dir / zip_name

    conn = sqlite3.connect(db_path)
    try:
        conn.execute(f"PRAGMA user_version = {SCHEMA_VERSION}")
        conn.execute(
            "CREATE TABLE meta (stock_code TEXT NOT NULL, stock_name TEXT NOT NULL, "
            "start_datetime INTEGER NOT NULL, end_datetime INTEGER NOT NULL)"
        )
        conn.execute(
            "CREATE TABLE klines (id INTEGER PRIMARY KEY AUTOINCREMENT, period TEXT NOT NULL, "
            "datetime INTEGER NOT NULL, open REAL NOT NULL, high REAL NOT NULL, low REAL NOT NULL, "
            "close REAL NOT NULL, volume INTEGER NOT NULL, amount REAL, ma66 REAL, "
            "boll_upper REAL, boll_mid REAL, boll_lower REAL, macd_diff REAL, macd_dea REAL, "
            "macd_bar REAL, global_index INTEGER, end_global_index INTEGER NOT NULL)"
        )
        conn.execute(
            "INSERT INTO meta VALUES (?, ?, ?, ?)",
            (stock_code, stock_name, start_dt, end_dt),
        )
        _populate_valid_kline_rows(conn)
        conn.commit()
    finally:
        conn.close()

    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.write(db_path, arcname=db_name)
    db_path.unlink()

    raw = zip_path.read_bytes()
    return {
        "relative_path": zip_name,
        "stock_code": stock_code,
        "stock_name": stock_name,
        "start_datetime": start_dt,
        "end_datetime": end_dt,
        "size_bytes": len(raw),
        "sha256": hashlib.sha256(raw).hexdigest(),
        "crc32": crc32_hex(raw),
    }


def csv_from_df(df: Any, *, is_1m: bool) -> str:
    """Format a fixture DataFrame as raw QMT 1m/daily CSV text."""
    tz = ZoneInfo("Asia/Shanghai")
    lines = ["time,open,high,low,close,volume,amount"]
    fmt = "%Y%m%d%H%M%S" if is_1m else "%Y%m%d"
    for row in df.itertuples(index=False):
        t_str = dt.datetime.fromtimestamp(int(row.datetime), tz=tz).strftime(fmt)
        lines.append(
            f"{t_str},{row.open},{row.high},{row.low},{row.close},"
            f"{int(row.volume)},{row.amount}"
        )
    return "\n".join(lines) + "\n"


def _seed_source_files(
    src: Path, markets: dict[str, list[str]], *, real_qmt_csv: bool
) -> None:
    src_1m_dir, src_daily_dir = qmt_fetch.PERIOD_DIRS
    (src / src_1m_dir).mkdir(parents=True, exist_ok=True)
    (src / src_daily_dir).mkdir(parents=True, exist_ok=True)

    log_lines = ["stock,period,status,rows,first_time,last_time"]
    if real_qmt_csv:
        seed_code = markets["SH"][0] if markets.get("SH") else next(iter(markets.values()))[0]
        s1, sd, _, _ = gen_valid_sources(seed_code, n_years_daily=4, n_days_1m=250)
        raw_1m = csv_from_df(s1.df, is_1m=True)
        raw_d = csv_from_df(sd.df, is_1m=False)
        meta_1m = ("20200102093000", "20231231150000", len(s1.df))
        meta_d = ("20200102", "20231231", len(sd.df))
    else:
        raw_1m = (
            "time,open,high,low,close,volume,amount\n"
            "20250820150000,10,11,9,10,100,1000\n"
        )
        raw_d = "time,open,high,low,close,volume,amount\n20250820,10,11,9,10,100,1000\n"
        meta_1m = ("20250102093000", "20250820150000", 1)
        meta_d = ("20220601", "20250820", 1)

    for code in (c for codes in markets.values() for c in codes):
        log_lines.append(f"{code},1分钟K线,ok,{meta_1m[2]},{meta_1m[0]},{meta_1m[1]}")
        log_lines.append(f"{code},1d,ok,{meta_d[2]},{meta_d[0]},{meta_d[1]}")
        (src / src_1m_dir / f"{code}_测试股_1分钟K线_前复权.csv").write_text(
            raw_1m, encoding="utf-8"
        )
        (src / src_daily_dir / f"{code}_测试股_日K线_前复权.csv").write_text(
            raw_d, encoding="utf-8"
        )
    (src / qmt_staging.EXPORT_LOG_NAME).write_text(
        "\n".join(log_lines) + "\n", encoding="utf-8"
    )


def seed_qmt_source_and_staging(
    base: Path, *, markets: dict[str, list[str]], real_qmt_csv: bool = False
) -> tuple[Path, Path]:
    """Seed both a raw QMT source directory and sealed staging snapshot."""
    src = base / "source"
    stg = base / "staging"
    src_1m_dir, src_daily_dir = qmt_fetch.PERIOD_DIRS
    _seed_source_files(src, markets, real_qmt_csv=real_qmt_csv)

    opts = qmt_staging.StagingOptions(
        source=str(src),
        staging_root=str(stg),
        seed="seed-pilot-test",
        max_bytes=512 * 1024 * 1024,
        allow_ephemeral_fs_for_test=True,
        fs_type_probe=durable_probe,
    )
    with qmt_staging.open_staging_session(opts) as session:
        session.mark_running()
        for market, codes in session.load_universe().items():
            for idx, code in enumerate(codes):
                f1 = src / src_1m_dir / f"{code}_测试股_1分钟K线_前复权.csv"
                fd = src / src_daily_dir / f"{code}_测试股_日K线_前复权.csv"
                dst_dir = Path(session.norm_dest) / "committed" / code
                dst_dir.mkdir(parents=True, exist_ok=True)
                b1, bd = f1.read_bytes(), fd.read_bytes()
                (dst_dir / f1.name).write_bytes(b1)
                (dst_dir / fd.name).write_bytes(bd)
                slot = qmt_pool.Slot(code=code, market=market, universe_idx=idx)
                session.record_copying(
                    slot,
                    (f"{code}/{f1.name}", f"{code}/{fd.name}"),
                    (
                        len(b1),
                        hashlib.sha256(b1).hexdigest(),
                        len(bd),
                        hashlib.sha256(bd).hexdigest(),
                    ),
                    attempts=1,
                )
                session.commit_stock(slot)
        session.seal_run(status="completed", source_verified=1)
    return src, stg


@dataclass
class FakePilotStore:
    """In-memory backing state shared across fake Pilot PG connections."""

    meta: dict[str, str] = field(
        default_factory=lambda: {"role": "pilot", "tool": "qmt_pilot_db"}
    )
    meta_trusted: bool = True
    role_restricted: bool = True
    catalog_ok: bool = True
    session_lock_held: bool = False
    stock_locks_held: set[tuple[int, int]] = field(default_factory=set)
    training_sets: list[dict[str, Any]] = field(default_factory=list)
    provenance: dict[str, tuple[str, str]] = field(default_factory=dict)
    stocks_written: list[str] = field(default_factory=list)
    events: list[tuple[str, str]] = field(default_factory=list)
    lock_snapshots: list[tuple[str, str, bool]] = field(default_factory=list)


class FakeTx:
    """Async context manager stub for Pilot PG transactions."""

    def __init__(self, conn: FakePilotConn) -> None:
        self._conn = conn

    async def __aenter__(self) -> FakeTx:
        return self

    async def __aexit__(self, _exc_type: Any, _exc: Any, _tb: Any) -> bool:
        return False


class FakePilotConn:
    """In-memory stand-in for Pilot PG enforcing DB sentinel/lock/provenance contracts."""

    def __init__(self, store: FakePilotStore) -> None:
        self.store = store
        self.owns_session_lock = False
        self.in_run_writes = False
        self._owned_lock_depths: dict[tuple[int, int], int] = {}

    def transaction(self, *, isolation: Any = None, readonly: bool = False) -> FakeTx:
        del isolation, readonly
        return FakeTx(self)

    def _try_acquire_key(self, lk: tuple[int, int]) -> bool:
        if lk in self.store.stock_locks_held and self._owned_lock_depths.get(lk, 0) == 0:
            return False
        self.store.stock_locks_held.add(lk)
        self._owned_lock_depths[lk] = self._owned_lock_depths.get(lk, 0) + 1
        return True

    def _release_key(self, lk: tuple[int, int]) -> bool:
        depth = self._owned_lock_depths.get(lk, 0)
        if depth <= 1:
            self._owned_lock_depths.pop(lk, None)
            self.store.stock_locks_held.discard(lk)
        else:
            self._owned_lock_depths[lk] = depth - 1
        return True

    def _toggle_session_lock(self, *, acquiring: bool) -> bool:
        if acquiring:
            if self.store.session_lock_held:
                return False
            self.store.session_lock_held = True
            self.owns_session_lock = True
            return True
        self.store.session_lock_held = False
        self.owns_session_lock = False
        return True

    async def execute(self, sql: str, *args: Any) -> str:
        if "pilot_stock_source" in sql and "INSERT" in sql:
            code, s1, sd = str(args[0]), str(args[1]), str(args[2])
            self.store.provenance[code] = (s1, sd)
            self.store.events.append(("provenance_upsert", code))
            held = (IMPORT_GEN_LOCK_KEY, stock_lock_key(code)) in self.store.stock_locks_held
            self.store.lock_snapshots.append(("provenance_upsert", code, held))
        return "OK"

    async def fetch(self, sql: str, *args: Any) -> list[dict[str, Any]]:
        if "FROM ONLY public.pilot_meta" in sql:
            keys = set(args[0])
            return [{"key": k, "value": v} for k, v in self.store.meta.items() if k in keys]
        if "FROM pg_catalog.pg_class c" in sql and "relkind = 'r'" in sql:
            return [{"relname": t} for t in qmt_pilot_db.PILOT_REQUIRED_TABLES]
        if "FROM public.training_sets" in sql:
            return sorted(
                self.store.training_sets, key=lambda r: (r["stock_code"], r["start_datetime"])
            )
        if "FROM public.pilot_stock_source" in sql:
            return [
                {"stock_code": c, "sha_1m": s1, "sha_daily": sd}
                for c, (s1, sd) in self.store.provenance.items()
            ]
        return []

    async def fetchrow(self, sql: str, *_args: Any) -> dict[str, Any] | None:
        if "AS owner_is_db_owner" in sql:
            return {
                "relkind": "r",
                "owner_is_db_owner": self.store.meta_trusted,
                "meta_has_non_owner_write_acl": False,
                "meta_has_col_write_acl": False,
                "public_can_create_schema": False,
                "meta_has_inheritance": False,
            }
        if "FROM pg_catalog.pg_roles" in sql:
            return {
                "rolsuper": False,
                "rolcreatedb": not self.store.role_restricted,
                "rolcreaterole": False,
                "can_create_any_schema": not self.store.role_restricted,
                "can_create_in_db": False,
                "can_temp_db": False,
                "can_write_meta": False,
            }
        return None

    async def fetchval(self, sql: str, *args: Any) -> Any:
        if "has_table_privilege" in sql:
            return 0 if self.store.role_restricted else 1
        acquiring = "pg_try_advisory_lock" in sql
        unlocking = "pg_advisory_unlock" in sql
        if not (acquiring or unlocking):
            return None
        if len(args) == 1 and int(args[0]) == PILOT_SESSION_LOCK_KEY:
            return self._toggle_session_lock(acquiring=acquiring)
        lk = _advisory_lock_tuple(args)
        if lk is None:
            return None
        return self._try_acquire_key(lk) if acquiring else self._release_key(lk)


def _advisory_lock_tuple(args: tuple[Any, ...]) -> tuple[int, int] | None:
    if len(args) == 1 and int(args[0]) == B2_GENERATION_LOCK_KEY:
        return (int(args[0]), 0)
    if len(args) == 2 and args[0] in (IMPORT_GEN_LOCK_KEY, B2_GENERATION_LOCK_KEY):
        return (int(args[0]), int(args[1]))
    return None


def write_pilot_success_dir(
    pilot_dir: Path,
    *,
    codes: tuple[tuple[str, str], ...] = (
        ("000001.SZ", "平安银行"),
        ("600000.SH", "浦发银行"),
    ),
    write_commit_marker: bool = True,
    report_overrides: dict[str, Any] | None = None,
) -> list[dict[str, Any]]:
    """Create a synthetic ``pilot_out`` directory with report, lock, and commit marker."""
    pilot_dir.mkdir(parents=True, exist_ok=True)
    items = [
        build_valid_training_set_zip(
            pilot_dir, stock_code=code, stock_name=name, start_dt=1756656000
        )
        for code, name in codes
    ]
    report: dict[str, Any] = {
        "contract_version": CONTRACT_VERSION,
        "run_id": "run-p3-001",
        "verdict": "SUCCESS",
        "exit_code": 0,
        "ship_eligible": True,
        "threshold_override": False,
        "source_verification": "full",
        "items": items,
    }
    if report_overrides:
        report.update(report_overrides)
        if "verdict" in report_overrides and "exit_code" not in report_overrides:
            report["exit_code"] = 0 if report["verdict"] == "SUCCESS" else 1
    report_bytes = encode_json(report)
    (pilot_dir / "pilot_report.json").write_bytes(report_bytes)
    (pilot_dir / PILOT_LOCK_FILENAME).write_bytes(b"")
    if write_commit_marker:
        commit_obj = {
            "run_id": report["run_id"],
            "report_sha256": hashlib.sha256(report_bytes).hexdigest(),
        }
        (pilot_dir / PILOT_COMMIT_FILENAME).write_bytes(encode_json(commit_obj))
    return items


class FakeProdTx:
    """Simulated production PG write transaction supporting unknown-COMMIT modes."""

    def __init__(self, conn: FakeProdConn, tx_id: int) -> None:
        self._conn = conn
        self.tx_id = tx_id
        self.tx_xid = ""
        self._staged: dict[tuple[str, int], dict[str, Any]] = {}
        self.rolled_back = False
        self.committed = False

    async def start(self) -> None:
        if self._conn.store.fail_on_begin:
            raise RuntimeError("simulated DB BEGIN error")
        self._conn.in_tx = True
        self._conn.store.wal_lsn_seq += 1
        self.tx_xid = str(1000 + self._conn.store.wal_lsn_seq)
        self._conn.store.xact_statuses[self.tx_xid] = "in progress"
        self._staged = {}

    async def rollback(self) -> None:
        if self._conn.dropped:
            raise ConnectionResetError("connection already lost")
        self._staged.clear()
        self._conn.in_tx = False
        if self.tx_xid:
            self._conn.store.xact_statuses[self.tx_xid] = "aborted"
        self.rolled_back = True

    async def commit(self) -> None:
        mode = self._conn.store.commit_mode
        self._conn.in_tx = False
        self._conn.store.wal_lsn_seq += 10
        if mode == "committed_then_err":
            self._conn.store.rows.update(self._staged)
            self._staged.clear()
            self._conn.store.xact_statuses[self.tx_xid] = "committed"
            raise ConnectionResetError("connection lost after server COMMIT")
        if mode == "partial_then_err":
            items = list(self._staged.items())
            if items:
                first_k, first_v = items[0]
                self._conn.store.rows[first_k] = first_v
            self._staged.clear()
            self._conn.store.xact_statuses[self.tx_xid] = "committed"
            raise ConnectionResetError("connection lost with partial COMMIT")
        if mode == "dropped_then_err":
            self._staged.clear()
            self._conn.store.xact_statuses[self.tx_xid] = "aborted"
            raise ConnectionResetError("connection lost before server COMMIT")
        self._conn.store.rows.update(self._staged)
        self._staged.clear()
        self._conn.store.xact_statuses[self.tx_xid] = "committed"
        self.committed = True


@dataclass
class FakeProdStore:
    """In-memory production PG store for publish_import tests."""

    rows: dict[tuple[str, int], dict[str, Any]] = field(default_factory=dict)
    lock_held: bool = False
    fail_on_begin: bool = False
    fail_on_insert: bool = False
    commit_mode: str = "ok"
    extra_rows: list[dict[str, Any]] = field(default_factory=list)
    db_identity: str = field(default_factory=lambda: f"fake-pg:{uuid4().hex}")
    in_recovery: bool = False
    wal_lsn_seq: int = 100
    xact_statuses: dict[str, str | None] = field(default_factory=dict)
    on_tx_proof: Any = None
    on_after_fetch: Any = None

    def current_lsn(self) -> str:
        return f"0/{self.wal_lsn_seq:08X}"


class FakeProdConn:
    """In-memory stand-in for production PG connection in publish_import tests."""

    def __init__(self, store: FakeProdStore, *, in_tx: bool = False) -> None:
        self.store = store
        self.active_tx: FakeProdTx | None = None
        self.closed = False
        self.dropped = False
        self.in_tx = in_tx
        self._tx_seq = 0
        self.fetch_tx_ids: list[int | None] = []
        self.execute_tx_ids: list[int | None] = []

    def is_in_transaction(self) -> bool:
        return self.in_tx

    def transaction(self) -> FakeProdTx:
        self._tx_seq += 1
        self.active_tx = FakeProdTx(self, self._tx_seq)
        return self.active_tx

    async def close(self) -> None:
        self.closed = True

    async def fetchval(self, sql: str, *args: Any) -> Any:
        if self.dropped:
            raise ConnectionResetError("connection dropped")
        if "pg_control_system" in sql:
            return self.store.db_identity
        if "pg_try_advisory_lock" in sql and args[0] == B2_GENERATION_LOCK_KEY:
            if self.store.lock_held:
                return False
            self.store.lock_held = True
            return True
        if "pg_advisory_unlock" in sql and args[0] == B2_GENERATION_LOCK_KEY:
            self.store.lock_held = False
            return True
        return None

    async def fetchrow(self, sql: str, *args: Any) -> dict[str, Any] | None:
        if "pg_current_xact_id" in sql:
            assert self.active_tx is not None and self.in_tx
            if self.store.on_tx_proof is not None:
                await self.store.on_tx_proof(self)
            self.store.wal_lsn_seq += 1
            return {
                "in_recovery": self.store.in_recovery,
                "tx_xid": self.active_tx.tx_xid,
                "tx_lsn": None if self.store.in_recovery else self.store.current_lsn(),
            }
        if "pg_xact_status" in sql:
            xid = str(args[0])
            return {
                "in_recovery": self.store.in_recovery,
                "current_lsn": None if self.store.in_recovery else self.store.current_lsn(),
                "xact_status": self.store.xact_statuses.get(xid),
            }
        return None

    async def fetch(self, sql: str, *args: Any) -> list[dict[str, Any]]:
        tx_id = self.active_tx.tx_id if (self.in_tx and self.active_tx is not None) else None
        self.fetch_tx_ids.append(tx_id)
        codes = set(args[0])
        paths = set(args[1]) if len(args) > 1 else set()
        all_rows = [*self.store.rows.values(), *self.store.extra_rows]
        rows = [r for r in all_rows if r["stock_code"] in codes or r["file_path"] in paths]
        if self.store.on_after_fetch is not None:
            await self.store.on_after_fetch(self, sql, rows)
        return rows

    async def execute(self, sql: str, *args: Any) -> str:
        tx_id = self.active_tx.tx_id if (self.in_tx and self.active_tx is not None) else None
        self.execute_tx_ids.append(tx_id)
        if "INSERT INTO public.training_sets" in sql:
            if self.store.fail_on_insert:
                raise RuntimeError("simulated DB insert error before commit")
            assert self.active_tx is not None and self.in_tx
            key = (str(args[0]), int(args[2]))
            if key in self.store.rows or key in self.active_tx._staged:
                raise RuntimeError(f"duplicate key {key}")
            self.active_tx._staged[key] = {
                "stock_code": args[0],
                "stock_name": args[1],
                "start_datetime": int(args[2]),
                "end_datetime": int(args[3]),
                "schema_version": int(args[4]),
                "file_path": args[5],
                "content_hash": args[6],
            }
        return "INSERT 0 1"
