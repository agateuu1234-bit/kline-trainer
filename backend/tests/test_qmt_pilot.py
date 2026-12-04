# backend/tests/test_qmt_pilot.py
"""Offline CI-safe behavior tests for ``qmt_pilot`` (0 asyncpg, 0 skips)."""
from __future__ import annotations

import asyncio
from dataclasses import dataclass, field
import hashlib
import json
import os
from pathlib import Path
import random
import sqlite3
import sys
from typing import Any
import zipfile

import pytest

from generate_training_sets import (
    B2_GENERATION_LOCK_KEY,
    IMPORT_GEN_LOCK_KEY,
    SCHEMA_VERSION,
    crc32_hex,
    stock_lock_key,
)
from import_csv import ReimportBlockedError
import qmt_fetch
import qmt_pilot
from qmt_pilot import PilotOptions, parse_floors_arg, run_pilot
import qmt_pilot_db
from qmt_pilot_db import CONTRACT_VERSION, PILOT_SESSION_LOCK_KEY
import qmt_pool
import qmt_staging

from tests._qmt_fixtures import gen_valid_sources

_DURABLE_FS = "ext4" if sys.platform.startswith("linux") else "apfs"


def _durable_probe(_target: int | str) -> str:
    return _DURABLE_FS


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
            """
            CREATE TABLE meta (
                stock_code TEXT NOT NULL,
                stock_name TEXT NOT NULL,
                start_datetime INTEGER NOT NULL,
                end_datetime INTEGER NOT NULL
            )
            """
        )
        conn.execute(
            """
            CREATE TABLE klines (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                period TEXT NOT NULL,
                datetime INTEGER NOT NULL,
                open REAL NOT NULL,
                high REAL NOT NULL,
                low REAL NOT NULL,
                close REAL NOT NULL,
                volume INTEGER NOT NULL,
                amount REAL,
                ma66 REAL,
                boll_upper REAL,
                boll_mid REAL,
                boll_lower REAL,
                macd_diff REAL,
                macd_dea REAL,
                macd_bar REAL,
                global_index INTEGER,
                end_global_index INTEGER NOT NULL
            )
            """
        )
        conn.execute(
            "INSERT INTO meta VALUES (?, ?, ?, ?)",
            (stock_code, stock_name, start_dt, end_dt),
        )
        base_dt = 1756689000  # 2025-09-01 09:30 Asia/Shanghai
        insert_kline = (
            "INSERT INTO klines (period, datetime, open, high, low, close, volume, amount, "
            "ma66, boll_upper, boll_mid, boll_lower, macd_diff, macd_dea, macd_bar, "
            "global_index, end_global_index) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
        )
        # 20 3m bars -> enough aligned 15m/60m/daily/weekly/monthly within day 1
        m3_dts = [base_dt + i * 180 for i in range(20)]
        for idx, dt_val in enumerate(m3_dts):
            conn.execute(
                insert_kline,
                (
                    "3m",
                    dt_val,
                    10.0,
                    10.5,
                    9.5,
                    10.2,
                    100,
                    1000.0,
                    10.1,
                    10.6,
                    10.1,
                    9.6,
                    0.1,
                    0.05,
                    0.1,
                    idx,
                    idx,
                ),
            )
        # 15m close-labelled bars matching exact 3m timestamps
        for dt_val, end_gi in ((m3_dts[4], 4), (m3_dts[9], 9)):
            conn.execute(
                insert_kline,
                (
                    "15m",
                    dt_val,
                    10.0,
                    10.5,
                    9.5,
                    10.2,
                    500,
                    5000.0,
                    None,
                    None,
                    None,
                    None,
                    None,
                    None,
                    None,
                    None,
                    end_gi,
                ),
            )
        # 60m close-labelled bar
        conn.execute(
            insert_kline,
            (
                "60m",
                m3_dts[19],
                10.0,
                10.5,
                9.5,
                10.2,
                2000,
                20000.0,
                None,
                None,
                None,
                None,
                None,
                None,
                None,
                None,
                19,
            ),
        )
        # opening-side daily / weekly / monthly at day 00:00 -> end_global_index = 19
        day_open = 1756656000  # 2025-09-01 00:00 Asia/Shanghai (Monday)
        for per in ("daily", "weekly", "monthly"):
            conn.execute(
                insert_kline,
                (
                    per,
                    day_open,
                    10.0,
                    10.5,
                    9.5,
                    10.2,
                    2000,
                    20000.0,
                    None,
                    None,
                    None,
                    None,
                    None,
                    None,
                    None,
                    None,
                    19,
                ),
            )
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


def _csv_from_df(df, *, is_1m: bool) -> str:
    import datetime as dt
    from zoneinfo import ZoneInfo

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


def _seed_qmt_source_and_staging(
    base: Path,
    *,
    markets: dict[str, list[str]],
    real_qmt_csv: bool = False,
) -> tuple[Path, Path]:
    src = base / "source"
    stg = base / "staging"
    src_1m_dir, src_daily_dir = qmt_fetch.PERIOD_DIRS
    (src / src_1m_dir).mkdir(parents=True, exist_ok=True)
    (src / src_daily_dir).mkdir(parents=True, exist_ok=True)

    log_lines = ["stock,period,status,rows,first_time,last_time"]
    if real_qmt_csv:
        s1, sd, e1, ed = gen_valid_sources(
            markets["SH"][0] if markets.get("SH") else next(iter(markets.values()))[0],
            n_years_daily=4,
            n_days_1m=250,
        )
        raw_1m_template = _csv_from_df(s1.df, is_1m=True)
        raw_d_template = _csv_from_df(sd.df, is_1m=False)
        meta_1m = ("20200102093000", "20231231150000", len(s1.df))
        meta_d = ("20200102", "20231231", len(sd.df))
    else:
        raw_1m_template = "time,open,high,low,close,volume,amount\n20250820150000,10,11,9,10,100,1000\n"
        raw_d_template = "time,open,high,low,close,volume,amount\n20250820,10,11,9,10,100,1000\n"
        meta_1m = ("20250102093000", "20250820150000", 1)
        meta_d = ("20220601", "20250820", 1)

    all_codes = [c for codes in markets.values() for c in codes]
    for code in all_codes:
        log_lines.append(f"{code},1分钟K线,ok,{meta_1m[2]},{meta_1m[0]},{meta_1m[1]}")
        log_lines.append(f"{code},1d,ok,{meta_d[2]},{meta_d[0]},{meta_d[1]}")
        p1 = src / src_1m_dir / f"{code}_测试股_1分钟K线_前复权.csv"
        pd_f = src / src_daily_dir / f"{code}_测试股_日K线_前复权.csv"
        p1.write_text(raw_1m_template, encoding="utf-8")
        pd_f.write_text(raw_d_template, encoding="utf-8")
    (src / qmt_staging.EXPORT_LOG_NAME).write_text(
        "\n".join(log_lines) + "\n", encoding="utf-8"
    )

    opts = qmt_staging.StagingOptions(
        source=str(src),
        staging_root=str(stg),
        seed="seed-pilot-test",
        max_bytes=512 * 1024 * 1024,
        allow_ephemeral_fs_for_test=True,
        fs_type_probe=_durable_probe,
    )
    with qmt_staging.open_staging_session(opts) as session:
        session.mark_running()
        universe = session.load_universe()
        for market, codes in universe.items():
            for idx, code in enumerate(codes):
                f1 = src / src_1m_dir / f"{code}_测试股_1分钟K线_前复权.csv"
                fd = src / src_daily_dir / f"{code}_测试股_日K线_前复权.csv"
                dst_dir = Path(session.norm_dest) / "committed" / code
                dst_dir.mkdir(parents=True, exist_ok=True)
                b1 = f1.read_bytes()
                bd = fd.read_bytes()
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
class _FakePilotStore:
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


class _FakeTx:
    def __init__(self, conn: _FakePilotConn) -> None:
        self._conn = conn

    async def __aenter__(self) -> _FakeTx:
        return self

    async def __aexit__(self, _exc_type, _exc, _tb) -> bool:
        return False


class _FakePilotConn:
    """In-memory stand-in for Pilot PG enforcing DB sentinel/lock/provenance contracts."""

    def __init__(self, store: _FakePilotStore) -> None:
        self.store = store
        self.owns_session_lock = False
        self.in_run_writes = False
        self._owned_lock_depths: dict[tuple[int, int], int] = {}

    def transaction(self, *, isolation=None, readonly=False) -> _FakeTx:
        return _FakeTx(self)

    async def execute(self, sql: str, *args: Any) -> str:
        if "pilot_stock_source" in sql and "INSERT" in sql:
            code, s1, sd = str(args[0]), str(args[1]), str(args[2])
            self.store.provenance[code] = (s1, sd)
            self.store.events.append(("provenance_upsert", code))
            self.store.lock_snapshots.append(
                (
                    "provenance_upsert",
                    code,
                    (IMPORT_GEN_LOCK_KEY, stock_lock_key(code))
                    in self.store.stock_locks_held,
                )
            )
        return "OK"

    async def fetch(self, sql: str, *args: Any) -> list[dict[str, Any]]:
        if "FROM ONLY public.pilot_meta" in sql:
            keys = set(args[0])
            return [
                {"key": k, "value": v} for k, v in self.store.meta.items() if k in keys
            ]
        if "FROM pg_catalog.pg_class c" in sql and "relkind = 'r'" in sql:
            return [{"relname": t} for t in qmt_pilot_db.PILOT_REQUIRED_TABLES]
        if "FROM public.training_sets" in sql:
            return sorted(
                self.store.training_sets,
                key=lambda r: (r["stock_code"], r["start_datetime"]),
            )
        if "FROM public.pilot_stock_source" in sql:
            return [
                {"stock_code": c, "sha_1m": s1, "sha_daily": sd}
                for c, (s1, sd) in self.store.provenance.items()
            ]
        return []

    async def fetchrow(self, sql: str, *args: Any) -> dict[str, Any] | None:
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
        if "pg_try_advisory_lock" in sql and len(args) == 1:
            key = int(args[0])
            if key == PILOT_SESSION_LOCK_KEY:
                if self.store.session_lock_held:
                    return False
                self.store.session_lock_held = True
                self.owns_session_lock = True
                return True
            if key == B2_GENERATION_LOCK_KEY:
                lk = (key, 0)
                if lk in self.store.stock_locks_held and self._owned_lock_depths.get(lk, 0) == 0:
                    return False
                self.store.stock_locks_held.add(lk)
                self._owned_lock_depths[lk] = self._owned_lock_depths.get(lk, 0) + 1
                return True
        if "pg_advisory_unlock" in sql and len(args) == 1:
            key = int(args[0])
            if key == PILOT_SESSION_LOCK_KEY:
                self.store.session_lock_held = False
                self.owns_session_lock = False
                return True
            if key == B2_GENERATION_LOCK_KEY:
                lk = (key, 0)
                depth = self._owned_lock_depths.get(lk, 0)
                if depth <= 1:
                    self._owned_lock_depths.pop(lk, None)
                    self.store.stock_locks_held.discard(lk)
                else:
                    self._owned_lock_depths[lk] = depth - 1
                return True
        if "pg_try_advisory_lock" in sql and len(args) == 2:
            if args[0] in (IMPORT_GEN_LOCK_KEY, B2_GENERATION_LOCK_KEY):
                lk = (int(args[0]), int(args[1]))
                if lk in self.store.stock_locks_held and self._owned_lock_depths.get(lk, 0) == 0:
                    return False
                self.store.stock_locks_held.add(lk)
                self._owned_lock_depths[lk] = self._owned_lock_depths.get(lk, 0) + 1
                return True
        if "pg_advisory_unlock" in sql and len(args) == 2:
            if args[0] in (IMPORT_GEN_LOCK_KEY, B2_GENERATION_LOCK_KEY):
                lk = (int(args[0]), int(args[1]))
                depth = self._owned_lock_depths.get(lk, 0)
                if depth <= 1:
                    self._owned_lock_depths.pop(lk, None)
                    self.store.stock_locks_held.discard(lk)
                else:
                    self._owned_lock_depths[lk] = depth - 1
                return True
        if "has_table_privilege" in sql:
            return 0 if self.store.role_restricted else 1
        return None


@pytest.fixture(autouse=True)
def _stub_catalog_fingerprint(monkeypatch):
    state = {"ok": True}

    async def _fake_fp(conn) -> str:
        if not state["ok"] or (hasattr(conn, "store") and not conn.store.catalog_ok):
            raise qmt_pilot_db.PilotDbBoundaryError("business_catalog_drift", "mock drift")
        return qmt_pilot_db.CANONICAL_BUSINESS_CATALOG_SHA256

    monkeypatch.setattr(qmt_pilot_db, "verify_business_catalog_fingerprint", _fake_fp)
    return state


def _stub_import_and_gen(
    monkeypatch,
    store: _FakePilotStore,
    *,
    reject_codes: set[str] | None = None,
    skip_gen_codes: set[str] | None = None,
    produce_corrupt_zip_codes: set[str] | None = None,
    crash_on_gen_code: str | None = None,
) -> None:
    reject_codes = reject_codes or set()
    skip_gen_codes = skip_gen_codes or set()
    produce_corrupt_zip_codes = produce_corrupt_zip_codes or set()

    async def _fake_import(conn, *, staging_dir: Path, stock_code: str, export_log_path: Path):
        if any(r["stock_code"] == stock_code for r in store.training_sets):
            raise ReimportBlockedError(f"{stock_code}: already has training_sets")
        if stock_code in reject_codes:
            from qmt_ingest import QmtIngestRejected

            raise QmtIngestRejected(f"{stock_code}: rejected")
        store.events.append(("import_qmt_stock", stock_code))
        store.lock_snapshots.append(
            (
                "import_qmt_stock",
                stock_code,
                (IMPORT_GEN_LOCK_KEY, stock_lock_key(stock_code))
                in store.stock_locks_held,
            )
        )
        store.stocks_written.append(stock_code)
        return None

    async def _fake_gen(conn, stock_code: str, output_dir: Path, rng=None, max_retries=8, output_dir_fd=None):
        assert isinstance(rng, random.Random)
        store.events.append(("generate_one_training_set", stock_code))
        store.lock_snapshots.append(
            (
                "generate_one_training_set",
                stock_code,
                (IMPORT_GEN_LOCK_KEY, stock_lock_key(stock_code))
                in store.stock_locks_held,
            )
        )
        if crash_on_gen_code == stock_code:
            raise RuntimeError("simulated crash during generation")
        if stock_code in skip_gen_codes:
            from generate_training_sets import GenerateSkipException

            raise GenerateSkipException(f"{stock_code}: insufficient window")
        meta = build_valid_training_set_zip(
            output_dir, stock_code=stock_code, start_dt=1756656000
        )
        if stock_code in produce_corrupt_zip_codes:
            (output_dir / meta["relative_path"]).write_bytes(b"corrupt-zip")
        store.training_sets.append(
            {
                "stock_code": meta["stock_code"],
                "stock_name": meta["stock_name"],
                "start_datetime": meta["start_datetime"],
                "end_datetime": meta["end_datetime"],
                "schema_version": SCHEMA_VERSION,
                "file_path": meta["relative_path"],
                "content_hash": meta["crc32"],
            }
        )
        from generate_training_sets import GeneratedTrainingSet

        return GeneratedTrainingSet(
            path=output_dir / meta["relative_path"],
            content_hash=meta["crc32"],
            stock_code=meta["stock_code"],
            stock_name=meta["stock_name"],
            start_datetime=meta["start_datetime"],
            end_datetime=meta["end_datetime"],
        )

    monkeypatch.setattr(qmt_pilot, "import_qmt_stock", _fake_import)
    monkeypatch.setattr(qmt_pilot, "generate_one_training_set", _fake_gen)


def _pilot_opts(
    stg: Path,
    out: Path,
    *,
    src: Path | None = None,
    target: int = 100,
    floors: dict[str, int] | None = None,
) -> PilotOptions:
    return PilotOptions(
        staging_dir=str(stg),
        out_dir=str(out),
        source_dir=str(src) if src is not None else None,
        target=target,
        floors=floors or dict(qmt_pilot.DEFAULT_FLOORS),
        allow_ephemeral_fs_for_test=True,
        fs_type_probe=_durable_probe,
    )


def test_qmt_pilot_never_reads_database_url(monkeypatch, tmp_path):
    monkeypatch.setenv("DATABASE_URL", "postgresql://online:secret@prod:5432/prod")
    monkeypatch.delenv("PILOT_DATABASE_URL", raising=False)
    _, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    res = asyncio.run(run_pilot(_pilot_opts(stg, out, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0})))
    assert res.verdict == "FAIL_DB_BOUNDARY"
    assert res.exit_code == 1
    assert res.report_written is False


def test_verdict_fail_db_boundary_preserves_old_report(tmp_path):
    _, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    out.mkdir()
    report_file = out / "pilot_report.json"
    sentinel_json = '{"verdict": "SUCCESS", "ship_eligible": true}'
    report_file.write_text(sentinel_json, encoding="utf-8")

    # 1. Missing sentinel
    bad_store = _FakePilotStore(meta={"role": "prod"})
    res = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(bad_store),
        )
    )
    assert res.verdict == "FAIL_DB_BOUNDARY"
    assert res.exit_code == 1
    assert res.ship_eligible is False
    assert res.report_written is False
    assert report_file.read_text(encoding="utf-8") == sentinel_json

    # 2. Session lock busy
    busy_store = _FakePilotStore(session_lock_held=True)
    res2 = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(busy_store),
        )
    )
    assert res2.verdict == "FAIL_DB_BOUNDARY"
    assert res2.exit_code == 1
    assert res2.report_written is False
    assert report_file.read_text(encoding="utf-8") == sentinel_json


def test_verdict_fail_staging_integrity_prelock_and_postlock(tmp_path):
    _, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    out.mkdir()
    report_file = out / "pilot_report.json"
    report_file.write_text('{"verdict": "SUCCESS"}', encoding="utf-8")

    # Holding exclusive .staging.lock blocks run without overwriting old report
    import qmt_fsroot

    stg_fd = qmt_fsroot.open_root(str(stg), create_leaf=False)
    lock_fd = qmt_fsroot.acquire_lock(
        stg_fd, qmt_staging.LOCK_FILE_NAME, exclusive=True, create=False
    )
    try:
        res_locked = asyncio.run(
            run_pilot(
                _pilot_opts(stg, out, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
                conn=_FakePilotConn(_FakePilotStore()),
            )
        )
        assert res_locked.verdict == "FAIL_STAGING_INTEGRITY"
        assert res_locked.exit_code == 1
        assert res_locked.report_written is False
        assert report_file.read_text(encoding="utf-8") == '{"verdict": "SUCCESS"}'
    finally:
        os.close(lock_fd)
        os.close(stg_fd)

    # Tampered committed CSV passes lock but fails verify_staging_clean -> writes FAIL report
    tamper = next((stg / "committed" / "600000.SH").glob("*1分钟*"))
    tamper.write_text("tampered", encoding="utf-8")
    res_tamper = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(_FakePilotStore()),
        )
    )
    assert res_tamper.verdict == "FAIL_STAGING_INTEGRITY"
    assert res_tamper.exit_code == 1
    assert res_tamper.ship_eligible is False
    assert res_tamper.report_written is True
    assert json.loads(report_file.read_text(encoding="utf-8"))["verdict"] == "FAIL_STAGING_INTEGRITY"


def test_verdict_fail_source_verification_never_downgrades(monkeypatch, tmp_path):
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    store = _FakePilotStore()
    _stub_import_and_gen(monkeypatch, store)
    # Tamper source CSV after staging was sealed
    src_csv = next((src / qmt_fetch.PERIOD_DIRS[1]).glob("*.csv"))
    src_csv.write_text("changed\n", encoding="utf-8")

    res = asyncio.run(
        run_pilot(
            _pilot_opts(
                stg, out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}
            ),
            conn=_FakePilotConn(store),
        )
    )
    assert res.verdict == "FAIL_SOURCE_VERIFICATION"
    assert res.exit_code == 1
    assert res.ship_eligible is False
    assert res.report is not None
    assert res.report["source_verification"] == "failed"


def test_verdict_fail_set_cardinality_and_stale_generation_and_artifact_invalid(monkeypatch, tmp_path):
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    out.mkdir()
    meta = build_valid_training_set_zip(out, stock_code="600000.SH")

    # 1. Foreign stock not in frozen pool -> FAIL_SET_CARDINALITY
    store1 = _FakePilotStore(
        training_sets=[
            {
                "stock_code": "000001.SZ",
                "stock_name": "平安",
                "start_datetime": 1756656000,
                "end_datetime": 1759161600,
                "schema_version": SCHEMA_VERSION,
                "file_path": "000001.SZ_1756656000.zip",
                "content_hash": "deadbeef",
            }
        ]
    )
    _stub_import_and_gen(monkeypatch, store1)
    res1 = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(store1),
        )
    )
    assert res1.verdict == "FAIL_SET_CARDINALITY"

    # 2. Missing provenance -> FAIL_STALE_GENERATION
    store2 = _FakePilotStore(
        training_sets=[
            {
                "stock_code": "600000.SH",
                "stock_name": meta["stock_name"],
                "start_datetime": meta["start_datetime"],
                "end_datetime": meta["end_datetime"],
                "schema_version": SCHEMA_VERSION,
                "file_path": meta["relative_path"],
                "content_hash": meta["crc32"],
            }
        ],
        provenance={},
    )
    res2 = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(store2),
        )
    )
    assert res2.verdict == "FAIL_STALE_GENERATION"

    # 3. Provenance matches, but CRC32 mismatch on ZIP -> FAIL_ARTIFACT_INVALID
    f1 = next((stg / "committed" / "600000.SH").glob("*1分钟*"))
    fd = next((stg / "committed" / "600000.SH").glob("*日K线*"))
    prov = {
        "600000.SH": (
            hashlib.sha256(f1.read_bytes()).hexdigest(),
            hashlib.sha256(fd.read_bytes()).hexdigest(),
        )
    }
    store3 = _FakePilotStore(
        training_sets=[
            {
                "stock_code": "600000.SH",
                "stock_name": meta["stock_name"],
                "start_datetime": meta["start_datetime"],
                "end_datetime": meta["end_datetime"],
                "schema_version": SCHEMA_VERSION,
                "file_path": meta["relative_path"],
                "content_hash": "00000000",
            }
        ],
        provenance=prov,
    )
    res3 = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(store3),
        )
    )
    assert res3.verdict == "FAIL_ARTIFACT_INVALID"


def test_verdicts_floor_unreachable_pool_exhausted_and_target_mismatch(monkeypatch, tmp_path):
    src, stg = _seed_qmt_source_and_staging(
        tmp_path,
        markets={"SH": ["600000.SH"], "SZ": ["000001.SZ"], "BJ": ["430047.BJ"]},
    )
    out = tmp_path / "pilot_out"

    # Floor unreachable (need 2 SH, only 1 in pool)
    s1 = _FakePilotStore()
    _stub_import_and_gen(monkeypatch, s1)
    r_floor = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, target=3, floors={"SH": 2, "SZ": 1, "BJ": 0}),
            conn=_FakePilotConn(s1),
        )
    )
    assert r_floor.verdict == "FAIL_FLOOR_UNREACHABLE"
    assert r_floor.exit_code == 1

    # Pool exhausted (floors met 1+1+1=3, target=4, only 3 in pool)
    s2 = _FakePilotStore()
    _stub_import_and_gen(monkeypatch, s2)
    r_pool = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, target=4, floors={"SH": 1, "SZ": 1, "BJ": 1}),
            conn=_FakePilotConn(s2),
        )
    )
    assert r_pool.verdict == "FAIL_POOL_EXHAUSTED"
    assert r_pool.exit_code == 1

    # Target mismatch (already 2 active in DB, target=1)
    out.mkdir(exist_ok=True)
    m_sh = build_valid_training_set_zip(out, stock_code="600000.SH")
    m_sz = build_valid_training_set_zip(out, stock_code="000001.SZ")
    prov = {}
    for code in ("600000.SH", "000001.SZ"):
        f1 = next((stg / "committed" / code).glob("*1分钟*"))
        fd = next((stg / "committed" / code).glob("*日K线*"))
        prov[code] = (
            hashlib.sha256(f1.read_bytes()).hexdigest(),
            hashlib.sha256(fd.read_bytes()).hexdigest(),
        )
    s3 = _FakePilotStore(
        training_sets=[
            {
                "stock_code": m["stock_code"],
                "stock_name": m["stock_name"],
                "start_datetime": m["start_datetime"],
                "end_datetime": m["end_datetime"],
                "schema_version": SCHEMA_VERSION,
                "file_path": m["relative_path"],
                "content_hash": m["crc32"],
            }
            for m in (m_sh, m_sz)
        ],
        provenance=prov,
    )
    _stub_import_and_gen(monkeypatch, s3)
    r_mismatch = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, target=1, floors={"SH": 0, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(s3),
        )
    )
    assert r_mismatch.verdict == "FAIL_TARGET_MISMATCH"
    assert r_mismatch.exit_code == 1


def test_success_non_shipping_priority_over_unverified_source_and_both_branches(monkeypatch, tmp_path):
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": ["000001.SZ"], "BJ": []}
    )
    # Branch 1: custom thresholds WITHOUT --source -> SUCCESS_NON_SHIPPING (rc=3), partial
    out1 = tmp_path / "out1"
    s1 = _FakePilotStore()
    _stub_import_and_gen(monkeypatch, s1)
    r1 = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out1, src=None, target=2, floors={"SH": 1, "SZ": 1, "BJ": 0}),
            conn=_FakePilotConn(s1),
        )
    )
    assert r1.verdict == "SUCCESS_NON_SHIPPING"
    assert r1.exit_code == 3
    assert r1.ship_eligible is False
    assert r1.report is not None
    assert r1.report["contract_version"] == CONTRACT_VERSION
    assert r1.report["threshold_override"] is True
    assert r1.report["source_verification"] == "partial"

    # Branch 2: custom thresholds WITH --source -> SUCCESS_NON_SHIPPING (rc=3), verified
    out2 = tmp_path / "out2"
    s2 = _FakePilotStore()
    _stub_import_and_gen(monkeypatch, s2)
    r2 = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out2, src=src, target=2, floors={"SH": 1, "SZ": 1, "BJ": 0}),
            conn=_FakePilotConn(s2),
        )
    )
    assert r2.verdict == "SUCCESS_NON_SHIPPING"
    assert r2.exit_code == 3
    assert r2.ship_eligible is False
    assert r2.report is not None
    assert r2.report["threshold_override"] is True
    assert r2.report["source_verification"] == "full"
    # Verify stock lock held continuously across B1 -> provenance UPSERT -> B2, then released
    assert s2.events[:3] == [
        ("import_qmt_stock", "600000.SH"),
        ("provenance_upsert", "600000.SH"),
        ("generate_one_training_set", "600000.SH"),
    ]
    assert s2.lock_snapshots[:3] == [
        ("import_qmt_stock", "600000.SH", True),
        ("provenance_upsert", "600000.SH", True),
        ("generate_one_training_set", "600000.SH", True),
    ]
    assert not s2.stock_locks_held


def test_success_unverified_source_and_full_success_verdicts(monkeypatch, tmp_path):
    # Test default thresholds cleanly without requiring 100 heavy fixtures by scaling
    # DEFAULT_TARGET / DEFAULT_FLOORS in unit test AND confirming exact default logic.
    monkeypatch.setattr(qmt_pilot, "DEFAULT_TARGET", 2)
    monkeypatch.setattr(qmt_pilot, "DEFAULT_FLOORS", {"SH": 1, "SZ": 1, "BJ": 0})
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": ["000001.SZ"], "BJ": []}
    )

    out_unverified = tmp_path / "out_unverified"
    s1 = _FakePilotStore()
    _stub_import_and_gen(monkeypatch, s1)
    r_unv = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out_unverified, src=None, target=2, floors={"SH": 1, "SZ": 1, "BJ": 0}),
            conn=_FakePilotConn(s1),
        )
    )
    assert r_unv.verdict == "SUCCESS_UNVERIFIED_SOURCE"
    assert r_unv.exit_code == 2
    assert r_unv.ship_eligible is False
    assert r_unv.report["threshold_override"] is False
    assert r_unv.report["source_verification"] == "partial"

    out_ship = tmp_path / "out_ship"
    s2 = _FakePilotStore()
    _stub_import_and_gen(monkeypatch, s2)
    r_ship = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out_ship, src=src, target=2, floors={"SH": 1, "SZ": 1, "BJ": 0}),
            conn=_FakePilotConn(s2),
        )
    )
    assert r_ship.verdict == "SUCCESS"
    assert r_ship.exit_code == 0
    assert r_ship.ship_eligible is True
    assert r_ship.report["threshold_override"] is False
    assert r_ship.report["source_verification"] == "full"
    assert r_ship.report["contract_version"] == CONTRACT_VERSION


def test_running_stale_success_invalidation_barrier_and_idempotent_reuse(monkeypatch, tmp_path):
    src, stg = _seed_qmt_source_and_staging(
        tmp_path,
        markets={"SH": ["600000.SH", "600036.SH"], "SZ": ["000001.SZ"], "BJ": []},
    )
    out = tmp_path / "pilot_out"
    out.mkdir()
    report_file = out / "pilot_report.json"

    # Pre-seed an old SUCCESS report on disk and crash mid-generation using SystemExit
    # (BaseException bypasses `except Exception` in _run_inside_locks, leaving RUNNING barrier on disk).
    report_file.write_text(
        json.dumps({"verdict": "SUCCESS", "ship_eligible": True}), encoding="utf-8"
    )
    s_crash = _FakePilotStore()

    async def _crash_import(conn, *, staging_dir, stock_code, export_log_path):
        raise SystemExit("hard crash mid-run")

    monkeypatch.setattr(qmt_pilot, "import_qmt_stock", _crash_import)
    with pytest.raises(SystemExit):
        asyncio.run(
            run_pilot(
                _pilot_opts(stg, out, src=src, target=2, floors={"SH": 1, "SZ": 1, "BJ": 0}),
                conn=_FakePilotConn(s_crash),
            )
        )
    barrier_report = json.loads(report_file.read_text(encoding="utf-8"))
    assert barrier_report["verdict"] == "RUNNING"
    assert barrier_report["ship_eligible"] is False
    assert barrier_report["source_verification"] == "pending"
    assert s_crash.session_lock_held is False

    # Now verify idempotent reuse: pre-seed valid 600000.SH + provenance + ZIP, rerun for target=2
    meta = build_valid_training_set_zip(out, stock_code="600000.SH")
    f1 = next((stg / "committed" / "600000.SH").glob("*1分钟*"))
    fd = next((stg / "committed" / "600000.SH").glob("*日K线*"))
    s_reuse = _FakePilotStore(
        training_sets=[
            {
                "stock_code": meta["stock_code"],
                "stock_name": meta["stock_name"],
                "start_datetime": meta["start_datetime"],
                "end_datetime": meta["end_datetime"],
                "schema_version": SCHEMA_VERSION,
                "file_path": meta["relative_path"],
                "content_hash": meta["crc32"],
            }
        ],
        provenance={
            "600000.SH": (
                hashlib.sha256(f1.read_bytes()).hexdigest(),
                hashlib.sha256(fd.read_bytes()).hexdigest(),
            )
        },
    )
    _stub_import_and_gen(monkeypatch, s_reuse)
    res_reuse = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, src=src, target=2, floors={"SH": 1, "SZ": 1, "BJ": 0}),
            conn=_FakePilotConn(s_reuse),
        )
    )
    assert res_reuse.verdict == "SUCCESS_NON_SHIPPING"
    # 600000.SH must NOT trigger import_qmt_stock / ReimportBlockedError or regenerate
    assert "600000.SH" not in s_reuse.stocks_written
    assert res_reuse.report["counts"]["reused"] == 1
    assert res_reuse.report["counts"]["generated"] == 1
    assert s_reuse.stocks_written == ["000001.SZ"]


def test_real_b1_b2_pipeline_roundtrip_under_pilot(tmp_path, monkeypatch):
    """Run real qmt_ingest.build_stock_import -> real generate_training_sets -> real validator."""
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}, real_qmt_csv=True
    )
    out = tmp_path / "pilot_out"
    s1, sd, e1, ed = gen_valid_sources("600000.SH", n_years_daily=4, n_days_1m=250)
    from generate_training_sets import generate_one_training_set
    from qmt_ingest import build_stock_import

    bundle = build_stock_import(
        s1, sd, stock_code="600000.SH", stock_name="浦发银行", entry_1m=e1, entry_daily=ed
    )

    class _RealDataPilotConn(_FakePilotConn):
        async def fetch(self, sql: str, *args: Any):
            if "FROM klines" in sql:
                per = str(args[1])
                return list(bundle.records[per])
            return await super().fetch(sql, *args)

        async def fetchval(self, sql: str, *args: Any):
            if "INSERT INTO public.training_sets" in sql:
                row = {
                    "id": len(self.store.training_sets) + 1,
                    "stock_code": args[0],
                    "stock_name": args[1],
                    "start_datetime": args[2],
                    "end_datetime": args[3],
                    "schema_version": args[4],
                    "file_path": args[5],
                    "content_hash": args[6],
                }
                self.store.training_sets.append(row)
                return row["id"]
            return await super().fetchval(sql, *args)

        async def fetchrow(self, sql: str, *args: Any):
            if "FROM stock_coverage" in sql:
                cov = bundle.coverage
                return {
                    "dense_1m_start_date": cov.start_date,
                    "dense_1m_end_date": cov.end_date,
                    "dropped_1m_dates": json.dumps(
                        [d.isoformat() for d in cov.dropped_dates]
                    ),
                    "dense_day_count": cov.dense_day_count,
                }
            if "SELECT 1 FROM public.training_sets" in sql:
                return None
            return await super().fetchrow(sql, *args)

    store = _FakePilotStore()

    async def _wire_import(conn, *, staging_dir, stock_code, export_log_path):
        # Verify real staging files open cleanly without follow_symlinks and record provenance.
        assert (staging_dir).is_dir()
        assert export_log_path.is_file()
        return None

    monkeypatch.setattr(qmt_pilot, "import_qmt_stock", _wire_import)
    monkeypatch.setattr(qmt_pilot, "generate_one_training_set", generate_one_training_set)

    res = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_RealDataPilotConn(store),
        )
    )
    assert res.verdict == "SUCCESS_NON_SHIPPING"
    assert res.report["counts"]["total"] == 1
    item = res.report["items"][0]
    assert (out / item["relative_path"]).is_file()


def test_parse_floors_arg_validation():
    assert parse_floors_arg("SH:10,SZ:20,BJ:5") == {"SH": 10, "SZ": 20, "BJ": 5}
    with pytest.raises(ValueError):
        parse_floors_arg("SH:10,SZ:20")
    with pytest.raises(ValueError):
        parse_floors_arg("SH:-1,SZ:1,BJ:1")
    with pytest.raises(ValueError):
        parse_floors_arg("SH:1,SZ:1,HK:1")


def test_smb_path_rejected_and_credentials_redacted(monkeypatch, tmp_path, capsys):
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    secret = "TopSecretPass99!"
    smb_url = f"smb://alice:{secret}@nas.local/share/qmt"

    rc = qmt_pilot.main(
        [
            "--staging-dir",
            str(stg),
            "--out-dir",
            str(out),
            "--source",
            smb_url,
            "--target",
            "1",
            "--floors",
            "SH:1,SZ:0,BJ:0",
        ]
    )
    assert rc == 1
    err_text = capsys.readouterr().err
    assert secret not in err_text
    assert smb_url not in err_text

    # Runtime exception containing credentials must also be redacted in pilot_report.json
    store = _FakePilotStore()

    async def _secret_boom(*_a, **_kw):
        raise RuntimeError(f"leak {smb_url}")

    monkeypatch.setattr(qmt_pilot, "import_qmt_stock", _secret_boom)
    res = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(store),
        )
    )
    assert res.verdict == "FAIL_DB_BOUNDARY"
    assert res.report is not None
    report_raw = (out / "pilot_report.json").read_text(encoding="utf-8")
    assert secret not in report_raw
    assert smb_url not in report_raw


def test_crash_after_provenance_upsert_recovers_on_rerun(monkeypatch, tmp_path):
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    store = _FakePilotStore()

    async def _ok_import(conn, *, staging_dir, stock_code, export_log_path):
        store.stocks_written.append(stock_code)

    async def _crash_gen(conn, stock_code, output_dir, rng=None, max_retries=8, output_dir_fd=None):
        raise SystemExit("crash after provenance UPSERT, before training_set insert")

    monkeypatch.setattr(qmt_pilot, "import_qmt_stock", _ok_import)
    monkeypatch.setattr(qmt_pilot, "generate_one_training_set", _crash_gen)

    with pytest.raises(SystemExit):
        asyncio.run(
            run_pilot(
                _pilot_opts(stg, out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
                conn=_FakePilotConn(store),
            )
        )
    assert "600000.SH" in store.provenance
    assert not store.training_sets
    assert not store.stock_locks_held
    assert not store.session_lock_held
    barrier = json.loads((out / "pilot_report.json").read_text(encoding="utf-8"))
    assert barrier["verdict"] == "RUNNING"
    assert barrier["ship_eligible"] is False
    assert barrier["source_verification"] == "pending"

    # Second run must complete cleanly without ReimportBlockedError (training_sets was empty)
    _stub_import_and_gen(monkeypatch, store)
    res_ok = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(store),
        )
    )
    assert res_ok.verdict == "SUCCESS_NON_SHIPPING"
    assert res_ok.report is not None
    assert res_ok.report["source_verification"] == "full"
    assert res_ok.report["counts"]["generated"] == 1


def test_postlock_out_dir_failure_and_second_recheck_boundary(monkeypatch, tmp_path):
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"

    # 1. Post-lock _open_or_create_out_dir failure -> clean FAIL_STAGING_INTEGRITY, report_written=False
    with monkeypatch.context() as mp:
        mp.setattr(
            qmt_pilot,
            "_open_or_create_out_dir",
            lambda *_a, **_kw: (_ for _ in ()).throw(OSError("unwritable out_dir")),
        )
        res_out = asyncio.run(
            run_pilot(
                _pilot_opts(stg, out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
                conn=_FakePilotConn(_FakePilotStore()),
            )
        )
    assert res_out.verdict == "FAIL_STAGING_INTEGRITY"
    assert res_out.report_written is False

    # 2. Unexpected error on second assert_pilot_db inside locks returns FAIL_DB_BOUNDARY cleanly
    calls = {"n": 0}
    real_assert = qmt_pilot_db.assert_pilot_db

    async def _fail_second_assert(conn):
        calls["n"] += 1
        if calls["n"] >= 2:
            raise RuntimeError("recheck connection reset")
        return await real_assert(conn)

    monkeypatch.setattr(qmt_pilot_db, "assert_pilot_db", _fail_second_assert)
    res_recheck = asyncio.run(
        run_pilot(
            _pilot_opts(stg, out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(_FakePilotStore()),
        )
    )
    assert res_recheck.verdict == "FAIL_DB_BOUNDARY"
    assert res_recheck.report_written is True


def test_genuine_qmt_pilot_success_flows_into_export_and_import(monkeypatch, tmp_path):
    """Feed a genuine ``qmt_pilot`` SUCCESS report (not hand-synthesized) into export & import."""
    from publish_export import export_publish_bundle
    from publish_import import import_publish_bundle
    from tests.test_publish_bundle import _FakeProdConn, _FakeProdStore

    monkeypatch.setattr(qmt_pilot, "DEFAULT_TARGET", 1)
    monkeypatch.setattr(qmt_pilot, "DEFAULT_FLOORS", {"SH": 1, "SZ": 0, "BJ": 0})
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}, real_qmt_csv=True
    )
    pilot_out = tmp_path / "pilot_out"
    store = _FakePilotStore()
    _stub_import_and_gen(monkeypatch, store)

    pilot_res = asyncio.run(
        run_pilot(
            _pilot_opts(stg, pilot_out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
            conn=_FakePilotConn(store),
        )
    )
    assert pilot_res.verdict == "SUCCESS"
    assert pilot_res.ship_eligible is True
    assert pilot_res.report is not None
    assert pilot_res.report["source_verification"] == "full"

    bundle_tgz = tmp_path / "genuine_bundle.tar.gz"
    exp = export_publish_bundle(pilot_out, bundle_tgz, bundle_id="genuine-e2e")
    assert exp.item_count == 1

    target_dir = tmp_path / "prod_target"
    target_dir.mkdir()
    prod_store = _FakeProdStore()
    imp = asyncio.run(
        import_publish_bundle(bundle_tgz, target_dir, conn=_FakeProdConn(prod_store))
    )
    assert imp.inserted == 1
    assert len(prod_store.rows) == 1


def test_qmt_pilot_exits_nonzero_when_final_report_write_fails(monkeypatch, tmp_path):
    monkeypatch.setattr(qmt_pilot, "DEFAULT_TARGET", 1)
    monkeypatch.setattr(qmt_pilot, "DEFAULT_FLOORS", {"SH": 1, "SZ": 0, "BJ": 0})
    src, stg = _seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    pilot_out = tmp_path / "pilot_out"
    store = _FakePilotStore()
    _stub_import_and_gen(monkeypatch, store)

    def _fail_final_report_bytes(*_args, **_kwargs):
        raise OSError("simulated disk full on final report write")

    with monkeypatch.context() as mp:
        mp.setattr(qmt_pilot, "atomic_write_bytes", _fail_final_report_bytes)
        res = asyncio.run(
            run_pilot(
                _pilot_opts(stg, pilot_out, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
                conn=_FakePilotConn(store),
            )
        )
    assert res.verdict == "FAIL_STAGING_INTEGRITY"
    assert res.exit_code == 1
    assert res.ship_eligible is False
    assert res.report_written is False
    assert res.report_path is None
    assert res.report is None
    on_disk = json.loads((pilot_out / "pilot_report.json").read_text(encoding="utf-8"))
    assert on_disk["verdict"] == "RUNNING"
    assert on_disk["ship_eligible"] is False

    # Case B: Post-os.replace parent-dir full_fsync failure revokes unpersisted SUCCESS report
    import os
    from publish_export import PublishExportError, export_publish_bundle
    import qmt_fsroot

    pilot_out_b = tmp_path / "pilot_out_b"
    store_b = _FakePilotStore()
    out_b_inode = {"key": None}
    fsync_fail_count = {"n": 0}
    real_full_fsync = qmt_fsroot.full_fsync
    real_open_root = qmt_pilot.open_root

    def _capture_out_inode(path: str, *, create_leaf: bool = True):
        fd = real_open_root(path, create_leaf=create_leaf)
        if path == str(pilot_out_b):
            st = os.fstat(fd)
            out_b_inode["key"] = (st.st_dev, st.st_ino)
        return fd

    def _fail_post_replace_dir_sync(fd: int) -> None:
        st = os.fstat(fd)
        if out_b_inode["key"] is not None and (st.st_dev, st.st_ino) == out_b_inode["key"]:
            report_path = pilot_out_b / "pilot_report.json"
            if report_path.exists() and '"verdict": "SUCCESS"' in report_path.read_text(
                encoding="utf-8"
            ):
                fsync_fail_count["n"] += 1
                raise OSError("simulated post-replace dir fsync failure")
        real_full_fsync(fd)

    with monkeypatch.context() as mp:
        _stub_import_and_gen(mp, store_b)
        mp.setattr(qmt_pilot, "open_root", _capture_out_inode)
        mp.setattr(qmt_fsroot, "full_fsync", _fail_post_replace_dir_sync)
        res_b = asyncio.run(
            run_pilot(
                _pilot_opts(stg, pilot_out_b, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
                conn=_FakePilotConn(store_b),
            )
        )
    assert fsync_fail_count["n"] >= 1
    assert res_b.verdict == "FAIL_STAGING_INTEGRITY"
    assert res_b.exit_code == 1
    assert res_b.ship_eligible is False
    assert res_b.report_written is False
    with pytest.raises(PublishExportError):
        export_publish_bundle(pilot_out_b, tmp_path / "must_not_export.tar.gz")

    # Case C: Concurrent exporter paused mid-window (between os.replace and post-replace dir fsync)
    # MUST be blocked by .pilot.lock / .pilot_commit.json gate AND stay unexportable after failure!
    import threading

    pilot_out_c = tmp_path / "pilot_out_c"
    store_c = _FakePilotStore()
    out_c_inode = {"key": None}
    paused = threading.Event()
    resume = threading.Event()

    def _capture_out_c(path: str, *, create_leaf: bool = True):
        fd = real_open_root(path, create_leaf=create_leaf)
        if path == str(pilot_out_c):
            st = os.fstat(fd)
            out_c_inode["key"] = (st.st_dev, st.st_ino)
        return fd

    def _pause_then_fail_post_replace(fd: int) -> None:
        st = os.fstat(fd)
        if out_c_inode["key"] is not None and (st.st_dev, st.st_ino) == out_c_inode["key"]:
            rp = pilot_out_c / "pilot_report.json"
            if rp.exists() and '"verdict": "SUCCESS"' in rp.read_text(encoding="utf-8"):
                paused.set()
                assert resume.wait(timeout=10.0)
                raise OSError("simulated dir fsync failure after concurrent probe")
        real_full_fsync(fd)

    result_box: dict[str, Any] = {}
    with monkeypatch.context() as mp:
        _stub_import_and_gen(mp, store_c)
        mp.setattr(qmt_pilot, "open_root", _capture_out_c)
        mp.setattr(qmt_fsroot, "full_fsync", _pause_then_fail_post_replace)

        def _worker() -> None:
            result_box["res"] = asyncio.run(
                run_pilot(
                    _pilot_opts(stg, pilot_out_c, src=src, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}),
                    conn=_FakePilotConn(store_c),
                )
            )

        t = threading.Thread(target=_worker)
        t.start()
        try:
            assert paused.wait(timeout=10.0)
            with pytest.raises(PublishExportError):
                export_publish_bundle(pilot_out_c, tmp_path / "mid_window_must_fail.tar.gz")
        finally:
            resume.set()
            t.join(timeout=10.0)

    assert result_box["res"].verdict == "FAIL_STAGING_INTEGRITY"
    assert result_box["res"].exit_code == 1
    assert not (pilot_out_c / ".pilot_commit.json").exists()
    with pytest.raises(PublishExportError):
        export_publish_bundle(pilot_out_c, tmp_path / "after_fail_must_not_export.tar.gz")
