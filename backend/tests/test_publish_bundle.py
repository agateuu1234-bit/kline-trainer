# backend/tests/test_publish_bundle.py
"""Offline CI-safe tests for ``training_set_validate``, ``publish_export``, and ``publish_import``."""
from __future__ import annotations

import asyncio
from dataclasses import dataclass, field
import io
import json
from pathlib import Path
import re
import sqlite3
import stat
import tarfile
from typing import Any
import zipfile

import pytest

from generate_training_sets import B2_GENERATION_LOCK_KEY
from publish_export import (
    MANIFEST_FILENAME,
    PublishExportError,
    export_publish_bundle,
)
from publish_import import (
    INCOMING_DIR_NAME,
    PublishConflictError,
    PublishImportError,
    PublishLockBusyError,
    PublishUnknownCommitError,
    import_publish_bundle,
)
from qmt_pilot_db import CONTRACT_VERSION
from training_set_validate import (
    MAX_DB_UNCOMPRESSED_BYTES,
    TrainingSetValidationError,
    validate_training_set_bytes,
    validate_training_set_zip,
)

from tests.test_qmt_pilot import build_valid_training_set_zip

_PG_REL_PATH_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$", re.ASCII)


def _write_pilot_success_dir(
    pilot_dir: Path,
    *,
    codes: tuple[tuple[str, str], ...] = (
        ("000001.SZ", "平安银行"),
        ("600000.SH", "浦发银行"),
    ),
    verdict: str = "SUCCESS",
    ship_eligible: bool = True,
    threshold_override: bool = False,
    source_verification: str = "verified",
    contract_version: str = CONTRACT_VERSION,
) -> list[dict[str, Any]]:
    pilot_dir.mkdir(parents=True, exist_ok=True)
    items = [
        build_valid_training_set_zip(
            pilot_dir, stock_code=code, stock_name=name, start_dt=1756656000
        )
        for code, name in codes
    ]
    report = {
        "contract_version": contract_version,
        "run_id": "run-p3-001",
        "verdict": verdict,
        "exit_code": 0 if verdict == "SUCCESS" else 1,
        "ship_eligible": ship_eligible,
        "threshold_override": threshold_override,
        "source_verification": source_verification,
        "items": items,
    }
    (pilot_dir / "pilot_report.json").write_text(
        json.dumps(report), encoding="utf-8"
    )
    return items


def _mutate_sqlite_in_zip(
    src_zip: Path, dst_zip: Path, mutator
) -> None:
    with zipfile.ZipFile(src_zip, "r") as zf:
        member = zf.infolist()[0]
        db_bytes = zf.read(member.filename)
    tmp_db = dst_zip.parent / f".mut_{member.filename}"
    tmp_db.write_bytes(db_bytes)
    conn = sqlite3.connect(tmp_db)
    try:
        mutator(conn)
        conn.commit()
    finally:
        conn.close()
    with zipfile.ZipFile(dst_zip, "w", compression=zipfile.ZIP_DEFLATED) as out_zf:
        out_zf.write(tmp_db, arcname=member.filename)
    tmp_db.unlink()


# ---------------------------------------------------------------------------
# 1. training_set_validate negative matrix
# ---------------------------------------------------------------------------


def test_validate_accepts_valid_zip_and_rejects_archive_edge_cases(tmp_path):
    meta = build_valid_training_set_zip(tmp_path, stock_code="000001.SZ")
    valid_zip = tmp_path / meta["relative_path"]
    validated = validate_training_set_zip(valid_zip)
    assert validated.stock_code == "000001.SZ"
    assert validated.crc32 == meta["crc32"]

    with zipfile.ZipFile(valid_zip, "r") as zf:
        db_name = zf.namelist()[0]
        db_bytes = zf.read(db_name)

    # Extra member rejected
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr(db_name, db_bytes)
        zf.writestr("extra.txt", b"unexpected")
    with pytest.raises(TrainingSetValidationError, match="只能包含 1 个成员"):
        validate_training_set_bytes(buf.getvalue(), valid_zip.name)

    # Symlink Unix mode member rejected
    buf_sym = io.BytesIO()
    with zipfile.ZipFile(buf_sym, "w") as zf:
        zi = zipfile.ZipInfo(db_name)
        zi.external_attr = (stat.S_IFLNK | 0o777) << 16
        zf.writestr(zi, b"/etc/passwd")
    with pytest.raises(TrainingSetValidationError, match="非普通文件"):
        validate_training_set_bytes(buf_sym.getvalue(), valid_zip.name)

    # Wrong internal .db name rejected
    buf_name = io.BytesIO()
    with zipfile.ZipFile(buf_name, "w") as zf:
        zf.writestr("wrong.db", db_bytes)
    with pytest.raises(TrainingSetValidationError, match="ZIP 成员名"):
        validate_training_set_bytes(buf_name.getvalue(), valid_zip.name)

    # Declared file_size > limit rejected (ZIP bomb pre-check)
    buf_declared = io.BytesIO()
    with zipfile.ZipFile(buf_declared, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(db_name, b"0" * 1024)
    raw_declared = buf_declared.getvalue()
    import training_set_validate as tsv

    orig_cap = tsv.MAX_DB_UNCOMPRESSED_BYTES
    try:
        tsv.MAX_DB_UNCOMPRESSED_BYTES = 100
        with pytest.raises(TrainingSetValidationError, match="超限"):
            validate_training_set_bytes(raw_declared, valid_zip.name)
    finally:
        tsv.MAX_DB_UNCOMPRESSED_BYTES = orig_cap

    # Streaming uncompressed bomb guard when ZipInfo.file_size is spoofed small
    assert MAX_DB_UNCOMPRESSED_BYTES == 64 * 1024 * 1024
    orig_infolist = zipfile.ZipFile.infolist
    orig_open = zipfile.ZipFile.open

    def _spoofed_infolist(zf_self):
        infos = orig_infolist(zf_self)
        for info in infos:
            info.file_size = 10
        return infos

    class _BombStream:
        def __init__(self) -> None:
            self._reads = 0

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def read(self, size: int = -1) -> bytes:
            if self._reads >= 4:
                return b""
            self._reads += 1
            return b"0" * (min(size, 64) if size > 0 else 64)

    orig_cap = tsv.MAX_DB_UNCOMPRESSED_BYTES
    try:
        tsv.MAX_DB_UNCOMPRESSED_BYTES = 100
        zipfile.ZipFile.infolist = _spoofed_infolist
        zipfile.ZipFile.open = lambda *_a, **_kw: _BombStream()
        with pytest.raises(TrainingSetValidationError, match="实际解压体积超限"):
            validate_training_set_bytes(raw_declared, valid_zip.name)
    finally:
        zipfile.ZipFile.infolist = orig_infolist
        zipfile.ZipFile.open = orig_open
        tsv.MAX_DB_UNCOMPRESSED_BYTES = orig_cap


def test_validate_rejects_corrupt_sqlite_schema_and_meta(tmp_path):
    meta = build_valid_training_set_zip(tmp_path)
    src_zip = tmp_path / meta["relative_path"]
    bad_zip = tmp_path / "mut" / meta["relative_path"]
    bad_zip.parent.mkdir()

    # 1. Wrong user_version (1 instead of 2)
    _mutate_sqlite_in_zip(src_zip, bad_zip, lambda c: c.execute("PRAGMA user_version = 1"))
    with pytest.raises(TrainingSetValidationError, match="user_version"):
        validate_training_set_zip(bad_zip)

    # 2. Duplicate meta row
    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute(
            "INSERT INTO meta VALUES ('000001.SZ', '平安', 1756656000, 1759161600)"
        ),
    )
    with pytest.raises(TrainingSetValidationError, match="恰有 1 行"):
        validate_training_set_zip(bad_zip)

    # 3. Unknown period ("5m")
    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute(
            "INSERT INTO klines VALUES (NULL,'5m',1756689180,10,11,9,10,100,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,1)"
        ),
    )
    with pytest.raises(TrainingSetValidationError, match="非法 period"):
        validate_training_set_zip(bad_zip)

    # 4. Empty 3m
    _mutate_sqlite_in_zip(
        src_zip, bad_zip, lambda c: c.execute("DELETE FROM klines WHERE period='3m'")
    )
    with pytest.raises(TrainingSetValidationError, match="缺少周期"):
        validate_training_set_zip(bad_zip)

    # 5. Corrupt OHLC (high < close)
    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute(
            "UPDATE klines SET high = 5.0 WHERE period='3m' AND global_index=0"
        ),
    )
    with pytest.raises(TrainingSetValidationError, match="OHLC"):
        validate_training_set_zip(bad_zip)

    # 6. TEXT coerced into numeric price column (DefaultTrainingSetReader typeof guard)
    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute(
            "UPDATE klines SET open = 'bad' WHERE period='3m' AND global_index=0"
        ),
    )
    with pytest.raises(TrainingSetValidationError, match="价格列 open 类型非法"):
        validate_training_set_zip(bad_zip)


def test_validate_rejects_bad_end_global_index_and_coverage_lower_bounds(tmp_path):
    meta = build_valid_training_set_zip(tmp_path)
    src_zip = tmp_path / meta["relative_path"]
    bad_zip = tmp_path / "mut" / meta["relative_path"]
    bad_zip.parent.mkdir()

    # Wrong end_global_index on 60m
    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute(
            "UPDATE klines SET end_global_index = 18 WHERE period='60m'"
        ),
    )
    with pytest.raises(TrainingSetValidationError, match="end_global_index 失配"):
        validate_training_set_zip(bad_zip)

    # Violate close-labelled coverage lower bound:
    # 15m[0] datetime=m3_dts[4]=1756689720 (end_gi=4)
    # 15m[1] datetime=1756689721 > 1756689720 -> expected end_gi=4, but lower=bisect_right(m3,1756689720)=5 > 4!
    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute(
            "UPDATE klines SET datetime = 1756689721, end_global_index = 4 "
            "WHERE period='15m' AND end_global_index=9"
        ),
    )
    with pytest.raises(TrainingSetValidationError, match="覆盖下界越界"):
        validate_training_set_zip(bad_zip)

    # Violate opening-side daily coverage lower bound (daily datetime strictly after last 3m)
    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute(
            "UPDATE klines SET datetime = 1756742400 WHERE period='daily'"
        ),
    )
    with pytest.raises(TrainingSetValidationError, match="覆盖下界越界"):
        validate_training_set_zip(bad_zip)


# ---------------------------------------------------------------------------
# 2. publish_export gating & immutability
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(
    "kwargs",
    [
        {"verdict": "SUCCESS_NON_SHIPPING", "ship_eligible": False, "threshold_override": True},
        {"verdict": "SUCCESS_UNVERIFIED_SOURCE", "ship_eligible": False, "source_verification": "partial"},
        {"verdict": "RUNNING", "ship_eligible": False},
        {"verdict": "FAIL_POOL_EXHAUSTED", "ship_eligible": False},
        {"contract_version": "1.16"},
    ],
)
def test_publish_export_rejects_non_shipping_reports(tmp_path, kwargs):
    pilot_dir = tmp_path / "pilot"
    _write_pilot_success_dir(pilot_dir, **kwargs)
    out_bundle = tmp_path / "bundle.tar.gz"
    with pytest.raises(PublishExportError):
        export_publish_bundle(pilot_dir, out_bundle)
    assert not out_bundle.exists()


def test_publish_export_dir_and_targz_immutable(tmp_path):
    pilot_dir = tmp_path / "pilot"
    _write_pilot_success_dir(pilot_dir)

    out_dir = tmp_path / "bundle_dir"
    res_dir = export_publish_bundle(pilot_dir, out_dir, bundle_id="b-dir-1")
    assert res_dir.item_count == 2
    assert res_dir.manifest["contract_version"] == CONTRACT_VERSION
    assert (out_dir / MANIFEST_FILENAME).is_file()
    with pytest.raises(PublishExportError, match="已存在"):
        export_publish_bundle(pilot_dir, out_dir, bundle_id="b-dir-1")

    out_tar = tmp_path / "bundle.tar.gz"
    res_tar = export_publish_bundle(pilot_dir, out_tar, bundle_id="b-tar-1")
    assert res_tar.item_count == 2
    assert out_tar.is_file()
    with tarfile.open(out_tar, "r:gz") as tf:
        names = tf.getnames()
    assert names[-1] == MANIFEST_FILENAME
    with pytest.raises(PublishExportError, match="已存在"):
        export_publish_bundle(pilot_dir, out_tar, bundle_id="b-tar-1")


# ---------------------------------------------------------------------------
# 3. publish_import offline store + host FS tests
# ---------------------------------------------------------------------------


@dataclass
class _FakeProdStore:
    rows: dict[tuple[str, int], dict[str, Any]] = field(default_factory=dict)
    lock_held: bool = False
    fail_on_insert: bool = False
    commit_mode: str = "ok"  # ok | committed_then_err | dropped_then_err


class _FakeProdTx:
    def __init__(self, conn: _FakeProdConn) -> None:
        self._conn = conn
        self._staged: dict[tuple[str, int], dict[str, Any]] = {}
        self.rolled_back = False

    async def start(self) -> None:
        self._staged = {}

    async def rollback(self) -> None:
        self._staged.clear()
        self.rolled_back = True

    async def commit(self) -> None:
        mode = self._conn.store.commit_mode
        if mode == "committed_then_err":
            self._conn.store.rows.update(self._staged)
            self._staged.clear()
            raise ConnectionResetError("connection lost after server COMMIT")
        if mode == "dropped_then_err":
            self._staged.clear()
            raise ConnectionResetError("connection lost before server COMMIT")
        self._conn.store.rows.update(self._staged)
        self._staged.clear()


class _FakeProdConn:
    def __init__(self, store: _FakeProdStore) -> None:
        self.store = store
        self.active_tx: _FakeProdTx | None = None
        self.closed = False

    def transaction(self) -> _FakeProdTx:
        self.active_tx = _FakeProdTx(self)
        return self.active_tx

    async def close(self) -> None:
        self.closed = True

    async def fetchval(self, sql: str, *args: Any) -> Any:
        if "pg_try_advisory_lock" in sql and args[0] == B2_GENERATION_LOCK_KEY:
            if self.store.lock_held:
                return False
            self.store.lock_held = True
            return True
        if "pg_advisory_unlock" in sql and args[0] == B2_GENERATION_LOCK_KEY:
            self.store.lock_held = False
            return True
        return None

    async def fetch(self, sql: str, *args: Any) -> list[dict[str, Any]]:
        codes = set(args[0])
        paths = set(args[1]) if len(args) > 1 else set()
        return [
            row
            for row in self.store.rows.values()
            if row["stock_code"] in codes or row["file_path"] in paths
        ]

    async def execute(self, sql: str, *args: Any) -> str:
        if "INSERT INTO public.training_sets" in sql:
            if self.store.fail_on_insert:
                raise RuntimeError("simulated DB insert error before commit")
            assert self.active_tx is not None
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


def _make_custom_targz(path: Path, entries: list[tuple[tarfile.TarInfo, bytes]]) -> None:
    with tarfile.open(path, "w:gz") as tf:
        for info, payload in entries:
            tf.addfile(info, io.BytesIO(payload))


def test_publish_import_happy_path_relative_file_path_and_replay(tmp_path):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_dir = tmp_path / "bundle_dir"
    bundle_tgz = tmp_path / "bundle.tar.gz"
    export_publish_bundle(pilot_dir, bundle_dir, bundle_id="b-dir")
    export_publish_bundle(pilot_dir, bundle_tgz, bundle_id="b-tgz")

    target_dir = tmp_path / "target_dir"
    target_dir.mkdir()
    store = _FakeProdStore()

    res = asyncio.run(
        import_publish_bundle(bundle_tgz, target_dir, conn=_FakeProdConn(store))
    )
    assert res.inserted == 2
    assert res.replayed == 0
    assert not store.lock_held
    assert not (target_dir / INCOMING_DIR_NAME).exists()

    for row in store.rows.values():
        assert _PG_REL_PATH_RE.fullmatch(row["file_path"])
        assert "/" not in row["file_path"]
        assert (target_dir / row["file_path"]).is_file()

    # Idempotent replay (both tar.gz and directory form)
    res_replay = asyncio.run(
        import_publish_bundle(bundle_dir, target_dir, conn=_FakeProdConn(store))
    )
    assert res_replay.inserted == 0
    assert res_replay.replayed == len(items)

    # Corrupted replay target file raises conflict instead of silently returning OK
    (target_dir / items[0]["relative_path"]).write_bytes(b"corrupted")
    with pytest.raises(PublishConflictError, match="重放校验失败"):
        asyncio.run(
            import_publish_bundle(bundle_dir, target_dir, conn=_FakeProdConn(store))
        )


def test_publish_import_rejects_hostile_targz_and_bad_contract_version(tmp_path):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    zip_name = items[0]["relative_path"]
    zip_bytes = (pilot_dir / zip_name).read_bytes()
    good_manifest = {
        "manifest_version": 1,
        "contract_version": CONTRACT_VERSION,
        "bundle_id": "bad-bundle",
        "item_count": 1,
        "items": [items[0]],
    }
    target_dir = tmp_path / "target"
    target_dir.mkdir()
    store = _FakeProdStore()

    # 1. Symlink member
    tar_sym = tmp_path / "sym.tar.gz"
    sym = tarfile.TarInfo(name="evil.zip")
    sym.type = tarfile.SYMTYPE
    sym.linkname = "/etc/passwd"
    _make_custom_targz(tar_sym, [(sym, b"")])
    with pytest.raises(PublishImportError, match="非普通文件"):
        asyncio.run(import_publish_bundle(tar_sym, target_dir, conn=_FakeProdConn(store)))

    # 2. Traversal path member
    tar_trav = tmp_path / "trav.tar.gz"
    trav = tarfile.TarInfo(name="../escape.zip")
    trav.type = tarfile.REGTYPE
    trav.size = 4
    _make_custom_targz(tar_trav, [(trav, b"evil")])
    with pytest.raises(PublishImportError, match="非法路径条目"):
        asyncio.run(import_publish_bundle(tar_trav, target_dir, conn=_FakeProdConn(store)))

    # 3. Duplicate member
    tar_dup = tmp_path / "dup.tar.gz"
    ti1 = tarfile.TarInfo(name=zip_name)
    ti1.type = tarfile.REGTYPE
    ti1.size = len(zip_bytes)
    ti2 = tarfile.TarInfo(name=zip_name)
    ti2.type = tarfile.REGTYPE
    ti2.size = len(zip_bytes)
    mi = tarfile.TarInfo(name=MANIFEST_FILENAME)
    mi.type = tarfile.REGTYPE
    m_bytes = json.dumps(good_manifest).encode()
    mi.size = len(m_bytes)
    _make_custom_targz(tar_dup, [(ti1, zip_bytes), (ti2, zip_bytes), (mi, m_bytes)])
    with pytest.raises(PublishImportError, match="重复成员"):
        asyncio.run(import_publish_bundle(tar_dup, target_dir, conn=_FakeProdConn(store)))

    # 4. Wrong contract_version ("1.16")
    tar_cv = tmp_path / "cv.tar.gz"
    bad_manifest = dict(good_manifest, contract_version="1.16")
    bad_m_bytes = json.dumps(bad_manifest).encode()
    mi2 = tarfile.TarInfo(name=MANIFEST_FILENAME)
    mi2.type = tarfile.REGTYPE
    mi2.size = len(bad_m_bytes)
    _make_custom_targz(tar_cv, [(ti1, zip_bytes), (mi2, bad_m_bytes)])
    with pytest.raises(PublishImportError, match="contract_version"):
        asyncio.run(import_publish_bundle(tar_cv, target_dir, conn=_FakeProdConn(store)))
    assert not list(target_dir.glob("*.zip"))


def test_publish_import_orphan_adoption_conflict_and_rollback(tmp_path):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_dir = tmp_path / "bundle_dir"
    export_publish_bundle(pilot_dir, bundle_dir, bundle_id="b-orphan")

    item0, item1 = items[0], items[1]
    target_dir = tmp_path / "target"
    target_dir.mkdir()

    # Conflicting pre-existing file at item0 fails without overwriting
    (target_dir / item0["relative_path"]).write_bytes(b"conflicting-bytes")
    store_conflict = _FakeProdStore()
    with pytest.raises(PublishConflictError, match="拒绝覆盖"):
        asyncio.run(
            import_publish_bundle(bundle_dir, target_dir, conn=_FakeProdConn(store_conflict))
        )
    assert (target_dir / item0["relative_path"]).read_bytes() == b"conflicting-bytes"
    assert not (target_dir / item1["relative_path"]).exists()

    # Replace item0 with exact byte-identical orphan + fail DB on insert -> ONLY new item1 deleted!
    (target_dir / item0["relative_path"]).write_bytes(
        (bundle_dir / item0["relative_path"]).read_bytes()
    )
    store_fail_insert = _FakeProdStore(fail_on_insert=True)
    with pytest.raises(RuntimeError, match="simulated DB insert error"):
        asyncio.run(
            import_publish_bundle(bundle_dir, target_dir, conn=_FakeProdConn(store_fail_insert))
        )
    assert (target_dir / item0["relative_path"]).exists(), "orphan must NOT be deleted on rollback"
    assert not (target_dir / item1["relative_path"]).exists(), "newly created file must be unlinked"
    assert not store_fail_insert.lock_held


def test_publish_import_unknown_commit_reconciliation_all_cases(tmp_path):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_tgz = tmp_path / "bundle.tar.gz"
    export_publish_bundle(pilot_dir, bundle_tgz, bundle_id="b-recon")
    item0, item1 = items[0], items[1]

    # Case A: server actually committed before client lost connection -> reconcile keeps all & succeeds
    target_a = tmp_path / "target_a"
    target_a.mkdir()
    store_a = _FakeProdStore(commit_mode="committed_then_err")

    async def _recon_a():
        return _FakeProdConn(store_a)

    res_a = asyncio.run(
        import_publish_bundle(
            bundle_tgz, target_a, conn=_FakeProdConn(store_a), reconnect_factory=_recon_a
        )
    )
    assert res_a.reconciled_after_commit_error is True
    assert res_a.inserted == 2
    assert (target_a / item0["relative_path"]).is_file()
    assert (target_a / item1["relative_path"]).is_file()
    assert not store_a.lock_held

    # Case B: server rolled back -> reconcile unlinks newly_created ONLY, keeps adopted orphan, re-raises
    target_b = tmp_path / "target_b"
    target_b.mkdir()
    (target_b / item0["relative_path"]).write_bytes((pilot_dir / item0["relative_path"]).read_bytes())
    store_b = _FakeProdStore(commit_mode="dropped_then_err")

    async def _recon_b():
        return _FakeProdConn(store_b)

    with pytest.raises(ConnectionResetError, match="before server COMMIT"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz, target_b, conn=_FakeProdConn(store_b), reconnect_factory=_recon_b
            )
        )
    assert (target_b / item0["relative_path"]).exists()
    assert not (target_b / item1["relative_path"]).exists()
    assert not store_b.lock_held

    # Case C: reconnect fails -> keeps newly_created files safely and raises PublishUnknownCommitError
    target_c = tmp_path / "target_c"
    target_c.mkdir()
    store_c = _FakeProdStore(commit_mode="committed_then_err")

    async def _recon_fail():
        raise OSError("DB unreachable during reconciliation")

    with pytest.raises(PublishUnknownCommitError, match="已保留 2 个新文件"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz, target_c, conn=_FakeProdConn(store_c), reconnect_factory=_recon_fail
            )
        )
    assert (target_c / item0["relative_path"]).exists()
    assert (target_c / item1["relative_path"]).exists()
    assert not store_c.lock_held


def test_publish_import_fails_closed_when_b2_lock_busy(tmp_path):
    pilot_dir = tmp_path / "pilot"
    _write_pilot_success_dir(pilot_dir)
    bundle_dir = tmp_path / "bundle"
    export_publish_bundle(pilot_dir, bundle_dir, bundle_id="b-lock")

    target_dir = tmp_path / "target"
    target_dir.mkdir()
    store = _FakeProdStore(lock_held=True)
    with pytest.raises(PublishLockBusyError, match="B2_GENERATION_LOCK_KEY"):
        asyncio.run(import_publish_bundle(bundle_dir, target_dir, conn=_FakeProdConn(store)))
    assert not list(target_dir.glob("*.zip"))
