# backend/tests/test_qmt_pilot.py
"""Offline CI-safe behavior tests for ``qmt_pilot`` (0 asyncpg, 0 skips)."""
from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
import hashlib
import json
import os
from pathlib import Path
import random
import sys
import threading
from types import SimpleNamespace
from typing import Any

import pytest

from generate_training_sets import (
    IMPORT_GEN_LOCK_KEY,
    SCHEMA_VERSION,
    GenerateSkipException,
    GeneratedTrainingSet,
    generate_one_training_set,
    stock_lock_key,
)
from import_csv import ReimportBlockedError
from publish_export import PublishExportError, export_publish_bundle
from publish_import import import_publish_bundle
import qmt_fetch
import qmt_fsroot
from qmt_ingest import QmtIngestRejected, build_stock_import
import qmt_pilot
from qmt_pilot import PilotOptions, parse_floors_arg, run_pilot
import qmt_pilot_db
from qmt_pilot_db import CONTRACT_VERSION
import qmt_staging

from tests._qmt_fixtures import gen_valid_sources
from tests.p3_test_helpers import (
    FakePilotConn,
    FakePilotStore,
    FakeProdConn,
    FakeProdStore,
    build_valid_training_set_zip,
    durable_probe,
    seed_qmt_source_and_staging,
)


@pytest.fixture(autouse=True)
def _stub_catalog_fingerprint(monkeypatch: pytest.MonkeyPatch) -> dict[str, bool]:
    state = {"ok": True}

    async def _fake_fp(conn: Any) -> str:
        if not state["ok"] or (hasattr(conn, "store") and not conn.store.catalog_ok):
            raise qmt_pilot_db.PilotDbBoundaryError("business_catalog_drift", "mock drift")
        return qmt_pilot_db.CANONICAL_BUSINESS_CATALOG_SHA256

    monkeypatch.setattr(qmt_pilot_db, "verify_business_catalog_fingerprint", _fake_fp)
    return state


def _stub_import_and_gen(
    monkeypatch: Any,
    store: FakePilotStore,
    *,
    reject_codes: set[str] | None = None,
    skip_gen_codes: set[str] | None = None,
    produce_corrupt_zip_codes: set[str] | None = None,
    crash_on_gen_code: str | None = None,
) -> None:
    reject_codes = reject_codes or set()
    skip_gen_codes = skip_gen_codes or set()
    produce_corrupt_zip_codes = produce_corrupt_zip_codes or set()

    async def _fake_import(
        _conn: Any, *, staging_dir: Path, stock_code: str, export_log_path: Path
    ) -> None:
        del staging_dir, export_log_path
        if any(r["stock_code"] == stock_code for r in store.training_sets):
            raise ReimportBlockedError(f"{stock_code}: already has training_sets")
        if stock_code in reject_codes:
            raise QmtIngestRejected(f"{stock_code}: rejected")
        store.events.append(("import_qmt_stock", stock_code))
        held = (IMPORT_GEN_LOCK_KEY, stock_lock_key(stock_code)) in store.stock_locks_held
        store.lock_snapshots.append(("import_qmt_stock", stock_code, held))
        store.stocks_written.append(stock_code)

    async def _fake_gen(
        _conn: Any,
        stock_code: str,
        output_dir: Path,
        rng: Any = None,
        max_retries: int = 8,
        output_dir_fd: int | None = None,
    ) -> GeneratedTrainingSet:
        del max_retries, output_dir_fd
        assert isinstance(rng, random.Random)
        store.events.append(("generate_one_training_set", stock_code))
        held = (IMPORT_GEN_LOCK_KEY, stock_lock_key(stock_code)) in store.stock_locks_held
        store.lock_snapshots.append(("generate_one_training_set", stock_code, held))
        if crash_on_gen_code == stock_code:
            raise RuntimeError("simulated crash during generation")
        if stock_code in skip_gen_codes:
            raise GenerateSkipException(f"{stock_code}: insufficient window")
        meta = build_valid_training_set_zip(output_dir, stock_code=stock_code, start_dt=1756656000)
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
        fs_type_probe=durable_probe,
    )


def _run_pilot_sync(
    stg: Path,
    out: Path,
    *,
    store: Any = None,
    src: Path | None = None,
    target: int = 1,
    floors: dict[str, int] | None = None,
) -> Any:
    active_conn = (
        FakePilotConn(store or FakePilotStore())
        if store is None or isinstance(store, FakePilotStore)
        else store
    )
    opts = _pilot_opts(
        stg, out, src=src, target=target, floors=floors or {"SH": 1, "SZ": 0, "BJ": 0}
    )
    return asyncio.run(run_pilot(opts, conn=active_conn))


def _seed_single_sh_workspace(
    tmp_path: Path,
    *,
    out_name: str = "pilot_out",
    monkeypatch: pytest.MonkeyPatch | None = None,
) -> tuple[Path, Path, Path, FakePilotStore]:
    if monkeypatch is not None:
        monkeypatch.setattr(qmt_pilot, "DEFAULT_TARGET", 1)
        monkeypatch.setattr(qmt_pilot, "DEFAULT_FLOORS", {"SH": 1, "SZ": 0, "BJ": 0})
    src, stg = seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    return src, stg, tmp_path / out_name, FakePilotStore()


def _prov_for_codes(stg: Path, *codes: str) -> dict[str, tuple[str, str]]:
    prov: dict[str, tuple[str, str]] = {}
    for code in codes:
        f1 = next((stg / "committed" / code).glob("*1分钟*"))
        fd = next((stg / "committed" / code).glob("*日K线*"))
        prov[code] = (
            hashlib.sha256(f1.read_bytes()).hexdigest(),
            hashlib.sha256(fd.read_bytes()).hexdigest(),
        )
    return prov


def _install_post_replace_fsync_fault(
    mp: pytest.MonkeyPatch, pilot_out: Path, on_success_report: Any
) -> None:
    out_inode: dict[str, Any] = {"key": None}
    real_full_fsync = qmt_fsroot.full_fsync
    real_open_root = qmt_pilot.open_root

    def _capture_out_inode(path: str, *, create_leaf: bool = True) -> int:
        fd = real_open_root(path, create_leaf=create_leaf)
        if path == str(pilot_out):
            st = os.fstat(fd)
            out_inode["key"] = (st.st_dev, st.st_ino)
        return fd

    def _wrapped_fsync(fd: int) -> None:
        st = os.fstat(fd)
        if out_inode["key"] is not None and (st.st_dev, st.st_ino) == out_inode["key"]:
            rp = pilot_out / "pilot_report.json"
            if rp.exists() and '"verdict": "SUCCESS"' in rp.read_text(encoding="utf-8"):
                on_success_report()
        real_full_fsync(fd)

    mp.setattr(qmt_pilot, "open_root", _capture_out_inode)
    mp.setattr(qmt_fsroot, "full_fsync", _wrapped_fsync)


def test_qmt_pilot_never_reads_database_url(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setenv("DATABASE_URL", "postgresql://online:secret@prod:5432/prod")
    monkeypatch.delenv("PILOT_DATABASE_URL", raising=False)
    _, stg = seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    res = asyncio.run(
        run_pilot(_pilot_opts(stg, out, target=1, floors={"SH": 1, "SZ": 0, "BJ": 0}))
    )
    assert res.verdict == "FAIL_DB_BOUNDARY"
    assert res.exit_code == 1
    assert res.report_written is False


def test_verdict_fail_db_boundary_preserves_old_report(tmp_path: Path) -> None:
    _, stg = seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    out.mkdir()
    report_file = out / "pilot_report.json"
    sentinel_json = '{"verdict": "SUCCESS", "ship_eligible": true}'
    report_file.write_text(sentinel_json, encoding="utf-8")

    res = _run_pilot_sync(stg, out, store=FakePilotStore(meta={"role": "prod"}))
    assert res.verdict == "FAIL_DB_BOUNDARY"
    assert res.exit_code == 1
    assert res.ship_eligible is False
    assert res.report_written is False
    assert report_file.read_text(encoding="utf-8") == sentinel_json

    res2 = _run_pilot_sync(stg, out, store=FakePilotStore(session_lock_held=True))
    assert res2.verdict == "FAIL_DB_BOUNDARY"
    assert res2.exit_code == 1
    assert res2.report_written is False
    assert report_file.read_text(encoding="utf-8") == sentinel_json


def test_verdict_fail_staging_integrity_prelock_and_postlock(tmp_path: Path) -> None:
    _, stg = seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    out.mkdir()
    report_file = out / "pilot_report.json"
    report_file.write_text('{"verdict": "SUCCESS"}', encoding="utf-8")

    stg_fd = qmt_fsroot.open_root(str(stg), create_leaf=False)
    lock_fd = qmt_fsroot.acquire_lock(
        stg_fd, qmt_staging.LOCK_FILE_NAME, exclusive=True, create=False
    )
    try:
        res_locked = _run_pilot_sync(stg, out)
        assert res_locked.verdict == "FAIL_STAGING_INTEGRITY"
        assert res_locked.exit_code == 1
        assert res_locked.report_written is False
        assert report_file.read_text(encoding="utf-8") == '{"verdict": "SUCCESS"}'
    finally:
        os.close(lock_fd)
        os.close(stg_fd)

    tamper = next((stg / "committed" / "600000.SH").glob("*1分钟*"))
    tamper.write_text("tampered", encoding="utf-8")
    res_tamper = _run_pilot_sync(stg, out)
    assert res_tamper.verdict == "FAIL_STAGING_INTEGRITY"
    assert res_tamper.exit_code == 1
    assert res_tamper.ship_eligible is False
    assert res_tamper.report_written is True
    assert (
        json.loads(report_file.read_text(encoding="utf-8"))["verdict"]
        == "FAIL_STAGING_INTEGRITY"
    )


def test_verdict_fail_source_verification_never_downgrades(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg, out, store = _seed_single_sh_workspace(tmp_path)
    _stub_import_and_gen(monkeypatch, store)
    next((src / qmt_fetch.PERIOD_DIRS[1]).glob("*.csv")).write_text("changed\n", encoding="utf-8")

    res = _run_pilot_sync(stg, out, store=store, src=src)
    assert res.verdict == "FAIL_SOURCE_VERIFICATION"
    assert res.exit_code == 1
    assert res.ship_eligible is False
    assert res.report is not None
    assert res.report["source_verification"] == "failed"


def test_verdict_fail_set_cardinality_and_stale_generation_and_artifact_invalid(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg, out, _ = _seed_single_sh_workspace(tmp_path)
    out.mkdir()
    meta = build_valid_training_set_zip(out, stock_code="600000.SH")

    store1 = FakePilotStore(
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
    assert _run_pilot_sync(stg, out, store=store1).verdict == "FAIL_SET_CARDINALITY"

    row_template = {
        "stock_code": "600000.SH",
        "stock_name": meta["stock_name"],
        "start_datetime": meta["start_datetime"],
        "end_datetime": meta["end_datetime"],
        "schema_version": SCHEMA_VERSION,
        "file_path": meta["relative_path"],
        "content_hash": meta["crc32"],
    }
    store2 = FakePilotStore(training_sets=[dict(row_template)], provenance={})
    assert _run_pilot_sync(stg, out, store=store2).verdict == "FAIL_STALE_GENERATION"

    store3 = FakePilotStore(
        training_sets=[{**row_template, "content_hash": "00000000"}],
        provenance=_prov_for_codes(stg, "600000.SH"),
    )
    assert _run_pilot_sync(stg, out, store=store3, src=src).verdict == "FAIL_ARTIFACT_INVALID"


def test_verdicts_floor_unreachable_pool_exhausted_and_target_mismatch(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    _, stg = seed_qmt_source_and_staging(
        tmp_path,
        markets={"SH": ["600000.SH"], "SZ": ["000001.SZ"], "BJ": ["430047.BJ"]},
    )
    out = tmp_path / "pilot_out"

    s1 = FakePilotStore()
    _stub_import_and_gen(monkeypatch, s1)
    r_floor = _run_pilot_sync(stg, out, store=s1, target=3, floors={"SH": 2, "SZ": 1, "BJ": 0})
    assert r_floor.verdict == "FAIL_FLOOR_UNREACHABLE"
    assert r_floor.exit_code == 1
    assert r_floor.report is not None and r_floor.report["source_verification"] == "pending"

    s2 = FakePilotStore()
    _stub_import_and_gen(monkeypatch, s2)
    r_pool = _run_pilot_sync(stg, out, store=s2, target=4, floors={"SH": 1, "SZ": 1, "BJ": 1})
    assert r_pool.verdict == "FAIL_POOL_EXHAUSTED"
    assert r_pool.exit_code == 1
    assert r_pool.report is not None and r_pool.report["source_verification"] == "pending"

    out.mkdir(exist_ok=True)
    m_sh = build_valid_training_set_zip(out, stock_code="600000.SH")
    m_sz = build_valid_training_set_zip(out, stock_code="000001.SZ")
    s3 = FakePilotStore(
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
        provenance=_prov_for_codes(stg, "600000.SH", "000001.SZ"),
    )
    _stub_import_and_gen(monkeypatch, s3)
    r_mismatch = _run_pilot_sync(stg, out, store=s3, target=1, floors={"SH": 0, "SZ": 0, "BJ": 0})
    assert r_mismatch.verdict == "FAIL_TARGET_MISMATCH"
    assert r_mismatch.exit_code == 1
    assert r_mismatch.report is not None
    assert r_mismatch.report["source_verification"] == "partial"


def test_success_non_shipping_priority_over_unverified_source_and_both_branches(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg = seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": ["000001.SZ"], "BJ": []}
    )
    floors = {"SH": 1, "SZ": 1, "BJ": 0}
    s1 = FakePilotStore()
    _stub_import_and_gen(monkeypatch, s1)
    r1 = _run_pilot_sync(stg, tmp_path / "out1", store=s1, src=None, target=2, floors=floors)
    assert r1.verdict == "SUCCESS_NON_SHIPPING"
    assert r1.exit_code == 3
    assert r1.ship_eligible is False
    assert r1.report["contract_version"] == CONTRACT_VERSION
    assert r1.report["threshold_override"] is True
    assert r1.report["source_verification"] == "partial"

    s2 = FakePilotStore()
    _stub_import_and_gen(monkeypatch, s2)
    r2 = _run_pilot_sync(stg, tmp_path / "out2", store=s2, src=src, target=2, floors=floors)
    assert r2.verdict == "SUCCESS_NON_SHIPPING"
    assert r2.exit_code == 3
    assert r2.ship_eligible is False
    assert r2.report["threshold_override"] is True
    assert r2.report["source_verification"] == "full"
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


def test_success_unverified_source_and_full_success_verdicts(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setattr(qmt_pilot, "DEFAULT_TARGET", 2)
    monkeypatch.setattr(qmt_pilot, "DEFAULT_FLOORS", {"SH": 1, "SZ": 1, "BJ": 0})
    src, stg = seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": ["000001.SZ"], "BJ": []}
    )
    floors = {"SH": 1, "SZ": 1, "BJ": 0}

    s1 = FakePilotStore()
    _stub_import_and_gen(monkeypatch, s1)
    r_unv = _run_pilot_sync(
        stg, tmp_path / "out_unverified", store=s1, src=None, target=2, floors=floors
    )
    assert r_unv.verdict == "SUCCESS_UNVERIFIED_SOURCE"
    assert r_unv.exit_code == 2
    assert r_unv.ship_eligible is False
    assert r_unv.report["threshold_override"] is False
    assert r_unv.report["source_verification"] == "partial"

    s2 = FakePilotStore()
    _stub_import_and_gen(monkeypatch, s2)
    r_ship = _run_pilot_sync(stg, tmp_path / "out_ship", store=s2, src=src, target=2, floors=floors)
    assert r_ship.verdict == "SUCCESS"
    assert r_ship.exit_code == 0
    assert r_ship.ship_eligible is True
    assert r_ship.report["threshold_override"] is False
    assert r_ship.report["source_verification"] == "full"
    assert r_ship.report["contract_version"] == CONTRACT_VERSION


def test_running_stale_success_invalidation_barrier_and_idempotent_reuse(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg = seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH", "600036.SH"], "SZ": ["000001.SZ"], "BJ": []}
    )
    out = tmp_path / "pilot_out"
    out.mkdir()
    report_file = out / "pilot_report.json"
    report_file.write_text(
        json.dumps({"verdict": "SUCCESS", "ship_eligible": True}), encoding="utf-8"
    )
    s_crash = FakePilotStore()

    async def _crash_import(*_args: Any, **_kwargs: Any) -> None:
        raise SystemExit("hard crash mid-run")

    monkeypatch.setattr(qmt_pilot, "import_qmt_stock", _crash_import)
    with pytest.raises(SystemExit):
        _run_pilot_sync(
            stg, out, store=s_crash, src=src, target=2, floors={"SH": 1, "SZ": 1, "BJ": 0}
        )
    barrier_report = json.loads(report_file.read_text(encoding="utf-8"))
    assert barrier_report["verdict"] == "RUNNING"
    assert barrier_report["ship_eligible"] is False
    assert barrier_report["source_verification"] == "pending"
    assert s_crash.session_lock_held is False

    meta = build_valid_training_set_zip(out, stock_code="600000.SH")
    s_reuse = FakePilotStore(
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
        provenance=_prov_for_codes(stg, "600000.SH"),
    )
    _stub_import_and_gen(monkeypatch, s_reuse)
    res_reuse = _run_pilot_sync(
        stg, out, store=s_reuse, src=src, target=2, floors={"SH": 1, "SZ": 1, "BJ": 0}
    )
    assert res_reuse.verdict == "SUCCESS_NON_SHIPPING"
    assert "600000.SH" not in s_reuse.stocks_written
    assert res_reuse.report["counts"]["reused"] == 1
    assert res_reuse.report["counts"]["generated"] == 1
    assert s_reuse.stocks_written == ["000001.SZ"]


def test_real_b1_b2_pipeline_roundtrip_under_pilot(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Run real ``qmt_ingest.build_stock_import`` -> ``generate_training_sets`` -> validator."""
    src, stg = seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}, real_qmt_csv=True
    )
    out = tmp_path / "pilot_out"
    s1, sd, e1, ed = gen_valid_sources("600000.SH", n_years_daily=4, n_days_1m=250)
    bundle = build_stock_import(
        s1, sd, stock_code="600000.SH", stock_name="浦发银行", entry_1m=e1, entry_daily=ed
    )

    class _RealDataPilotConn(FakePilotConn):
        async def fetch(self, sql: str, *args: Any) -> list[dict[str, Any]]:
            if "FROM klines" in sql:
                return list(bundle.records[str(args[1])])
            return await super().fetch(sql, *args)

        async def fetchval(self, sql: str, *args: Any) -> Any:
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

        async def fetchrow(self, sql: str, *args: Any) -> dict[str, Any] | None:
            if "FROM stock_coverage" in sql:
                cov = bundle.coverage
                return {
                    "dense_1m_start_date": cov.start_date,
                    "dense_1m_end_date": cov.end_date,
                    "dropped_1m_dates": json.dumps([d.isoformat() for d in cov.dropped_dates]),
                    "dense_day_count": cov.dense_day_count,
                }
            if "SELECT 1 FROM public.training_sets" in sql:
                return None
            if "FROM public.stocks" in sql:
                return {"name": "浦发银行"}
            return await super().fetchrow(sql, *args)

    async def _wire_import(
        _conn: Any, *, staging_dir: Path, stock_code: str, export_log_path: Path
    ) -> None:
        del stock_code
        assert staging_dir.is_dir()
        assert export_log_path.is_file()

    monkeypatch.setattr(qmt_pilot, "import_qmt_stock", _wire_import)
    monkeypatch.setattr(qmt_pilot, "generate_one_training_set", generate_one_training_set)
    res = _run_pilot_sync(stg, out, store=_RealDataPilotConn(FakePilotStore()), src=src)
    assert res.verdict == "SUCCESS_NON_SHIPPING"
    assert res.report["counts"]["total"] == 1
    assert res.report["items"][0]["stock_name"] == "浦发银行"
    assert (out / res.report["items"][0]["relative_path"]).is_file()


def test_parse_floors_arg_validation() -> None:
    assert parse_floors_arg("SH:10,SZ:20,BJ:5") == {"SH": 10, "SZ": 20, "BJ": 5}
    for bad in ("SH:10,SZ:20", "SH:-1,SZ:1,BJ:1", "SH:1,SZ:1,HK:1"):
        with pytest.raises(ValueError):
            parse_floors_arg(bad)


def test_smb_path_rejected_and_credentials_redacted(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    src, stg, out, _ = _seed_single_sh_workspace(tmp_path)
    secret = "TopSecretPass99!"
    smb_url = f"smb://alice:{secret}@nas.local/share/qmt"

    rc = qmt_pilot.main(
        [
            "--staging-dir", str(stg), "--out-dir", str(out),
            "--source", smb_url, "--target", "1", "--floors", "SH:1,SZ:0,BJ:0",
        ]
    )
    assert rc == 1
    err_text = capsys.readouterr().err
    assert secret not in err_text and smb_url not in err_text

    async def _secret_boom(*_a: Any, **_kw: Any) -> None:
        raise RuntimeError(f"leak {smb_url}")

    monkeypatch.setattr(qmt_pilot, "import_qmt_stock", _secret_boom)
    res = _run_pilot_sync(stg, out, src=src)
    assert res.verdict == "FAIL_DB_BOUNDARY"
    assert res.report is not None
    report_raw = (out / "pilot_report.json").read_text(encoding="utf-8")
    assert secret not in report_raw and smb_url not in report_raw


def test_crash_after_provenance_upsert_recovers_on_rerun(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg, out, store = _seed_single_sh_workspace(tmp_path)

    async def _ok_import(_conn: Any, **kwargs: Any) -> None:
        store.stocks_written.append(str(kwargs["stock_code"]))

    async def _crash_gen(*_args: Any, **_kwargs: Any) -> None:
        raise SystemExit("crash after provenance UPSERT, before training_set insert")

    monkeypatch.setattr(qmt_pilot, "import_qmt_stock", _ok_import)
    monkeypatch.setattr(qmt_pilot, "generate_one_training_set", _crash_gen)
    with pytest.raises(SystemExit):
        _run_pilot_sync(stg, out, store=store, src=src)
    assert "600000.SH" in store.provenance
    assert not store.training_sets
    assert not store.stock_locks_held
    assert not store.session_lock_held
    barrier = json.loads((out / "pilot_report.json").read_text(encoding="utf-8"))
    assert barrier["verdict"] == "RUNNING"
    assert barrier["ship_eligible"] is False
    assert barrier["source_verification"] == "pending"

    _stub_import_and_gen(monkeypatch, store)
    res_ok = _run_pilot_sync(stg, out, store=store, src=src)
    assert res_ok.verdict == "SUCCESS_NON_SHIPPING"
    assert res_ok.report is not None
    assert res_ok.report["source_verification"] == "full"
    assert res_ok.report["counts"]["generated"] == 1


def test_postlock_out_dir_failure_and_second_recheck_boundary(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg, out, _ = _seed_single_sh_workspace(tmp_path)

    with monkeypatch.context() as mp:
        mp.setattr(
            qmt_pilot,
            "_open_or_create_out_dir",
            lambda *_a, **_kw: (_ for _ in ()).throw(OSError("unwritable out_dir")),
        )
        res_out = _run_pilot_sync(stg, out, src=src)
    assert res_out.verdict == "FAIL_STAGING_INTEGRITY"
    assert res_out.report_written is False

    calls = {"n": 0}
    real_assert = qmt_pilot_db.assert_pilot_db

    async def _fail_second_assert(conn: Any) -> None:
        calls["n"] += 1
        if calls["n"] >= 2:
            raise RuntimeError("recheck connection reset")
        await real_assert(conn)

    monkeypatch.setattr(qmt_pilot_db, "assert_pilot_db", _fail_second_assert)
    res_recheck = _run_pilot_sync(stg, out, src=src)
    assert res_recheck.verdict == "FAIL_DB_BOUNDARY"
    assert res_recheck.report_written is True


def test_genuine_qmt_pilot_success_flows_into_export_and_import(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    """Feed a genuine ``qmt_pilot`` SUCCESS report into export & import."""
    monkeypatch.setattr(qmt_pilot, "DEFAULT_TARGET", 1)
    monkeypatch.setattr(qmt_pilot, "DEFAULT_FLOORS", {"SH": 1, "SZ": 0, "BJ": 0})
    src, stg = seed_qmt_source_and_staging(
        tmp_path, markets={"SH": ["600000.SH"], "SZ": [], "BJ": []}, real_qmt_csv=True
    )
    pilot_out = tmp_path / "pilot_out"
    store = FakePilotStore()
    _stub_import_and_gen(monkeypatch, store)

    pilot_res = _run_pilot_sync(stg, pilot_out, store=store, src=src)
    assert pilot_res.verdict == "SUCCESS"
    assert pilot_res.ship_eligible is True
    assert pilot_res.report is not None and pilot_res.report["source_verification"] == "full"

    bundle_tgz = tmp_path / "genuine_bundle.tar.gz"
    exp = export_publish_bundle(pilot_out, bundle_tgz, bundle_id="genuine-e2e")
    assert exp.item_count == 1

    target_dir = tmp_path / "prod_target"
    target_dir.mkdir()
    prod_store = FakeProdStore()
    imp = asyncio.run(
        import_publish_bundle(bundle_tgz, target_dir, conn=FakeProdConn(prod_store))
    )
    assert imp.inserted == 1 and len(prod_store.rows) == 1


def test_qmt_pilot_exits_nonzero_when_final_report_bytes_write_fails(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg, pilot_out, store = _seed_single_sh_workspace(tmp_path, monkeypatch=monkeypatch)
    _stub_import_and_gen(monkeypatch, store)

    def _fail_final_report_bytes(*_args: Any, **_kwargs: Any) -> None:
        raise OSError("simulated disk full on final report write")

    with monkeypatch.context() as mp:
        mp.setattr(qmt_pilot, "atomic_write_bytes", _fail_final_report_bytes)
        res = _run_pilot_sync(stg, pilot_out, store=store, src=src)
    assert res.verdict == "FAIL_STAGING_INTEGRITY"
    assert res.exit_code == 1
    assert res.ship_eligible is False
    assert res.report_written is False and res.report_path is None and res.report is None
    on_disk = json.loads((pilot_out / "pilot_report.json").read_text(encoding="utf-8"))
    assert on_disk["verdict"] == "RUNNING" and on_disk["ship_eligible"] is False


def test_qmt_pilot_revokes_unpersisted_report_on_post_replace_dir_fsync_failure(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg, pilot_out, store = _seed_single_sh_workspace(
        tmp_path, out_name="pilot_out_b", monkeypatch=monkeypatch
    )
    fsync_fail_count = {"n": 0}

    def _fail_sync() -> None:
        fsync_fail_count["n"] += 1
        raise OSError("simulated post-replace dir fsync failure")

    with monkeypatch.context() as mp:
        _stub_import_and_gen(mp, store)
        _install_post_replace_fsync_fault(mp, pilot_out, _fail_sync)
        res_b = _run_pilot_sync(stg, pilot_out, store=store, src=src)
    assert fsync_fail_count["n"] >= 1
    assert res_b.verdict == "FAIL_STAGING_INTEGRITY"
    assert res_b.exit_code == 1
    assert res_b.ship_eligible is False and res_b.report_written is False
    with pytest.raises(PublishExportError):
        export_publish_bundle(pilot_out, tmp_path / "must_not_export.tar.gz")


def test_qmt_pilot_blocks_concurrent_exporter_during_and_after_fsync_failure(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg, pilot_out, store = _seed_single_sh_workspace(
        tmp_path, out_name="pilot_out_c", monkeypatch=monkeypatch
    )
    paused = threading.Event()
    resume = threading.Event()
    result_box: dict[str, Any] = {}

    def _pause_then_fail() -> None:
        paused.set()
        assert resume.wait(timeout=10.0)
        raise OSError("simulated dir fsync failure after concurrent probe")

    with monkeypatch.context() as mp:
        _stub_import_and_gen(mp, store)
        _install_post_replace_fsync_fault(mp, pilot_out, _pause_then_fail)

        def _worker() -> None:
            result_box["res"] = _run_pilot_sync(stg, pilot_out, store=store, src=src)

        t = threading.Thread(target=_worker)
        t.start()
        try:
            assert paused.wait(timeout=10.0)
            with pytest.raises(PublishExportError):
                export_publish_bundle(pilot_out, tmp_path / "mid_window_must_fail.tar.gz")
        finally:
            resume.set()
            t.join(timeout=10.0)

    assert result_box["res"].verdict == "FAIL_STAGING_INTEGRITY"
    assert result_box["res"].exit_code == 1
    assert not (pilot_out / ".pilot_commit.json").exists()
    with pytest.raises(PublishExportError):
        export_publish_bundle(pilot_out, tmp_path / "after_fail_must_not_export.tar.gz")


def test_omitted_floors_uses_facade_default_and_nosource_running_pending(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    _, stg, out, store = _seed_single_sh_workspace(tmp_path)
    monkeypatch.setattr(qmt_pilot, "DEFAULT_FLOORS", {"SH": 1, "SZ": 0, "BJ": 0})
    _stub_import_and_gen(monkeypatch, store)

    seen_barriers: list[dict[str, Any]] = []
    real_write_barrier = qmt_pilot.write_running_barrier

    def _spy_barrier(session: Any) -> None:
        real_write_barrier(session)
        seen_barriers.append(json.loads((out / "pilot_report.json").read_text(encoding="utf-8")))

    monkeypatch.setattr(qmt_pilot, "write_running_barrier", _spy_barrier)
    opts = PilotOptions(
        staging_dir=str(stg),
        out_dir=str(out),
        source_dir=None,
        target=1,
        allow_ephemeral_fs_for_test=True,
        fs_type_probe=durable_probe,
    )
    assert isinstance(opts.floors, dict) and opts.floors == {"SH": 1, "SZ": 0, "BJ": 0}
    res = asyncio.run(run_pilot(opts, conn=FakePilotConn(store)))
    assert seen_barriers and seen_barriers[0]["source_verification"] == "pending"
    assert res.verdict == "SUCCESS_NON_SHIPPING"
    assert res.report is not None
    assert res.report["floors"] == {"SH": 1, "SZ": 0, "BJ": 0}
    assert res.report["source_verification"] == "partial"


def test_lock_release_holds_file_locks_until_after_pg_session_unlock(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    src, stg, out, store = _seed_single_sh_workspace(tmp_path)
    _stub_import_and_gen(monkeypatch, store)
    order: list[str] = []
    lock_fds: set[int] = set()
    real_lock = qmt_pilot_db.pilot_session_lock
    real_close = qmt_pilot.close_fd_or_note
    real_stg_lock = qmt_pilot.qmt_staging_fs.acquire_staging_lock
    real_out_lock = qmt_pilot.acquire_pilot_output_lock

    class _OwnedSpyConn(FakePilotConn):
        async def close(self) -> None:
            order.append("conn_close")

    @asynccontextmanager
    async def _spy_pg_lock(conn: Any):
        order.append("pg_acquire")
        try:
            async with real_lock(conn):
                yield
        finally:
            order.append("pg_unlock_done")

    def _spy_stg_lock(*args: Any, **kwargs: Any) -> tuple[int, Any]:
        fd, locked = real_stg_lock(*args, **kwargs)
        lock_fds.add(fd)
        return fd, locked

    def _spy_out_lock(out_fd: int) -> int:
        fd = real_out_lock(out_fd)
        lock_fds.add(fd)
        return fd

    def _spy_close(fd: int, pending: BaseException | None) -> None:
        order.append("lock_fd_close" if fd in lock_fds else "fd_close")
        real_close(fd, pending)

    async def _fake_connect(_dsn: str) -> _OwnedSpyConn:
        return _OwnedSpyConn(store)

    monkeypatch.setattr(qmt_pilot_db, "pilot_session_lock", _spy_pg_lock)
    monkeypatch.setattr(qmt_pilot.qmt_staging_fs, "acquire_staging_lock", _spy_stg_lock)
    monkeypatch.setattr(qmt_pilot, "acquire_pilot_output_lock", _spy_out_lock)
    monkeypatch.setattr(qmt_pilot, "close_fd_or_note", _spy_close)
    monkeypatch.setitem(sys.modules, "asyncpg", SimpleNamespace(connect=_fake_connect))

    opts = PilotOptions(
        staging_dir=str(stg),
        out_dir=str(out),
        pilot_dsn="postgresql://pilot_ro@127.0.0.1/pilot",
        source_dir=str(src),
        target=1,
        floors={"SH": 1, "SZ": 0, "BJ": 0},
        allow_ephemeral_fs_for_test=True,
        fs_type_probe=durable_probe,
    )
    res = asyncio.run(run_pilot(opts))
    assert res.verdict == "SUCCESS_NON_SHIPPING"
    assert len(lock_fds) >= 2
    assert order.count("lock_fd_close") == 2
    unlock_idx = order.index("pg_unlock_done")
    conn_close_idx = order.index("conn_close")
    first_lock_close = min(idx for idx, evt in enumerate(order) if evt == "lock_fd_close")
    assert order.index("pg_acquire") < unlock_idx < conn_close_idx < first_lock_close
