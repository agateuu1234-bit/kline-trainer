# backend/tests/test_publish_bundle.py
"""Offline CI-safe tests for ``training_set_validate``, ``publish_export``, and ``publish_import``."""
from __future__ import annotations

import asyncio
from dataclasses import dataclass, field
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import struct
import tarfile
import threading
from typing import Any
from uuid import uuid4
import zipfile
import zlib

import pytest

from generate_training_sets import B2_GENERATION_LOCK_KEY, SCHEMA_VERSION
import publish_export
from publish_export import (
    MANIFEST_FILENAME,
    PublishExportError,
    export_publish_bundle,
)
import publish_import
from publish_import import (
    INCOMING_DIR_NAME,
    PublishConflictError,
    PublishImportError,
    PublishLockBusyError,
    PublishUnknownCommitError,
    import_publish_bundle,
)
from publish_manifest import (
    PILOT_COMMIT_FILENAME,
    PILOT_LOCK_FILENAME,
    TAR_STREAM_OVERHEAD_BYTES,
)
from qmt_fsroot import encode_json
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
    source_verification: str = "full",
    contract_version: str = CONTRACT_VERSION,
    write_commit_marker: bool = True,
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
    report_bytes = encode_json(report)
    (pilot_dir / "pilot_report.json").write_bytes(report_bytes)
    (pilot_dir / PILOT_LOCK_FILENAME).write_bytes(b"")
    if write_commit_marker and verdict == "SUCCESS" and ship_eligible:
        commit_obj = {
            "run_id": report["run_id"],
            "report_sha256": hashlib.sha256(report_bytes).hexdigest(),
        }
        (pilot_dir / PILOT_COMMIT_FILENAME).write_bytes(encode_json(commit_obj))
    return items


def _build_raw_deflate_zip(
    member_name: str,
    comp_payload: bytes,
    *,
    declared_size: int,
    declared_crc: int,
) -> bytes:
    name_bytes = member_name.encode("utf-8")
    flag = 0x800
    lfh = (
        struct.pack(
            "<4sHHHHHIIIHH",
            b"PK\x03\x04",
            20,
            flag,
            zipfile.ZIP_DEFLATED,
            0,
            0,
            declared_crc,
            len(comp_payload),
            declared_size,
            len(name_bytes),
            0,
        )
        + name_bytes
    )
    cd_offset = len(lfh) + len(comp_payload)
    cdh = (
        struct.pack(
            "<4sHHHHHHIIIHHHHHII",
            b"PK\x01\x02",
            20,
            20,
            flag,
            zipfile.ZIP_DEFLATED,
            0,
            0,
            declared_crc,
            len(comp_payload),
            declared_size,
            len(name_bytes),
            0,
            0,
            0,
            0,
            (stat.S_IFREG | 0o644) << 16,
            0,
        )
        + name_bytes
    )
    eocd = struct.pack(
        "<4sHHHHIIH",
        b"PK\x05\x06",
        0,
        0,
        1,
        1,
        len(cdh),
        cd_offset,
        0,
    )
    return lfh + comp_payload + cdh + eocd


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

    # Real raw-DEFLATE zip bomb where LFH + CD spoof file_size=10
    assert MAX_DB_UNCOMPRESSED_BYTES == 64 * 1024 * 1024
    comp = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -zlib.MAX_WBITS)
    bomb_payload = b"0" * 1024
    bomb_comp = comp.compress(bomb_payload) + comp.flush()
    bomb_zip = _build_raw_deflate_zip(
        db_name,
        bomb_comp,
        declared_size=10,
        declared_crc=zlib.crc32(bomb_payload[:10]) & 0xFFFFFFFF,
    )
    orig_cap = tsv.MAX_DB_UNCOMPRESSED_BYTES
    try:
        tsv.MAX_DB_UNCOMPRESSED_BYTES = 100
        with pytest.raises(TrainingSetValidationError, match="实际解压体积超限"):
            validate_training_set_bytes(bomb_zip, valid_zip.name)
    finally:
        tsv.MAX_DB_UNCOMPRESSED_BYTES = orig_cap

    # Unclipped DEFLATE parity: CPython ZipFile clips to declared_size, whereas validator MUST reject!
    extended_plain = db_bytes + b"UNCLIPPED_TAIL"
    c_ext = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -zlib.MAX_WBITS)
    ext_comp = c_ext.compress(extended_plain) + c_ext.flush()
    clipped_mismatch_zip = _build_raw_deflate_zip(
        db_name,
        ext_comp,
        declared_size=len(db_bytes),
        declared_crc=zlib.crc32(db_bytes) & 0xFFFFFFFF,
    )
    with zipfile.ZipFile(io.BytesIO(clipped_mismatch_zip), "r") as zf:
        # Prove CPython's ZipExtFile silently clips to declared_size
        assert zf.read(db_name) == db_bytes
    with pytest.raises(TrainingSetValidationError, match="不一致"):
        validate_training_set_bytes(clipped_mismatch_zip, valid_zip.name)

    # Trailing bytes appended inside compress_size after DEFLATE EOF MUST be rejected
    c_tail = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -zlib.MAX_WBITS)
    tail_comp = c_tail.compress(db_bytes) + c_tail.flush() + b"\xde\xad\xbe\xef"
    trailing_zip = _build_raw_deflate_zip(
        db_name,
        tail_comp,
        declared_size=len(db_bytes),
        declared_crc=zlib.crc32(db_bytes) & 0xFFFFFFFF,
    )
    with pytest.raises(TrainingSetValidationError, match="多余压缩数据"):
        validate_training_set_bytes(trailing_zip, valid_zip.name)

    # Unsupported ZIP compression method for iOS ZIPFoundation (BZIP2 / LZMA)
    for comp_method in (zipfile.ZIP_BZIP2, zipfile.ZIP_LZMA):
        buf_unsup = io.BytesIO()
        with zipfile.ZipFile(buf_unsup, "w", compression=comp_method) as zf:
            zf.writestr(db_name, db_bytes)
        with pytest.raises(TrainingSetValidationError, match="不受 iOS 支持"):
            validate_training_set_bytes(buf_unsup.getvalue(), valid_zip.name)

    # Local File Header vs Central Directory mismatch (method tampered in LFH)
    buf_lfh = io.BytesIO()
    with zipfile.ZipFile(buf_lfh, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(db_name, db_bytes)
    tampered_zip = bytearray(buf_lfh.getvalue())
    # Compression method sits at bytes [8:10] inside Local File Header (offset 0)
    struct.pack_into("<H", tampered_zip, 8, zipfile.ZIP_BZIP2)
    with pytest.raises(TrainingSetValidationError, match="压缩方式"):
        validate_training_set_bytes(bytes(tampered_zip), valid_zip.name)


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
        {"verdict": "SUCCESS", "ship_eligible": True, "write_commit_marker": False},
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
    assert res_dir.manifest["format_version"] == 1
    assert res_dir.manifest["contract_version"] == CONTRACT_VERSION
    assert res_dir.manifest["schema_version"] == SCHEMA_VERSION
    assert isinstance(res_dir.manifest["created_at"], str) and res_dir.manifest["created_at"]
    assert res_dir.manifest["items"][0]["content_hash"]
    assert res_dir.manifest["items"][0]["bytes"] > 0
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


class _FakeProdTx:
    def __init__(self, conn: _FakeProdConn, tx_id: int) -> None:
        self._conn = conn
        self.tx_id = tx_id
        self.tx_xid = ""
        self._staged: dict[tuple[str, int], dict[str, Any]] = {}
        self.rolled_back = False
        self.committed = False

    async def start(self) -> None:
        if self._conn.store.fail_on_begin:
            raise RuntimeError("simulated DB BEGIN error")
        self._conn._in_tx = True
        self._conn.store.wal_lsn_seq += 1
        self.tx_xid = str(1000 + self._conn.store.wal_lsn_seq)
        self._conn.store.xact_statuses[self.tx_xid] = "in progress"
        self._staged = {}

    async def rollback(self) -> None:
        if self._conn.dropped:
            raise ConnectionResetError("connection already lost")
        self._staged.clear()
        self._conn._in_tx = False
        if self.tx_xid:
            self._conn.store.xact_statuses[self.tx_xid] = "aborted"
        self.rolled_back = True

    async def commit(self) -> None:
        mode = self._conn.store.commit_mode
        self._conn._in_tx = False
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
class _FakeProdStore:
    rows: dict[tuple[str, int], dict[str, Any]] = field(default_factory=dict)
    lock_held: bool = False
    fail_on_begin: bool = False
    fail_on_insert: bool = False
    commit_mode: str = "ok"  # ok | committed_then_err | dropped_then_err | partial_then_err
    extra_rows: list[dict[str, Any]] = field(default_factory=list)
    db_identity: str = field(default_factory=lambda: f"fake-pg:{uuid4().hex}")
    in_recovery: bool = False
    wal_lsn_seq: int = 100
    xact_statuses: dict[str, str | None] = field(default_factory=dict)

    on_tx_proof: Any = None
    on_after_fetch: Any = None

    def current_lsn(self) -> str:
        return f"0/{self.wal_lsn_seq:08X}"


class _FakeProdConn:
    def __init__(self, store: _FakeProdStore, *, in_tx: bool = False) -> None:
        self.store = store
        self.active_tx: _FakeProdTx | None = None
        self.closed = False
        self.dropped = False
        self._in_tx = in_tx
        self._tx_seq = 0
        self.fetch_tx_ids: list[int | None] = []
        self.execute_tx_ids: list[int | None] = []

    def is_in_transaction(self) -> bool:
        return self._in_tx

    def transaction(self) -> _FakeProdTx:
        self._tx_seq += 1
        self.active_tx = _FakeProdTx(self, self._tx_seq)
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
            assert self.active_tx is not None and self._in_tx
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
        tx_id = self.active_tx.tx_id if (self._in_tx and self.active_tx is not None) else None
        self.fetch_tx_ids.append(tx_id)
        codes = set(args[0])
        paths = set(args[1]) if len(args) > 1 else set()
        all_rows = [*self.store.rows.values(), *self.store.extra_rows]
        rows = [
            row
            for row in all_rows
            if row["stock_code"] in codes or row["file_path"] in paths
        ]
        if self.store.on_after_fetch is not None:
            await self.store.on_after_fetch(self, sql, rows)
        return rows

    async def execute(self, sql: str, *args: Any) -> str:
        tx_id = self.active_tx.tx_id if (self._in_tx and self.active_tx is not None) else None
        self.execute_tx_ids.append(tx_id)
        if "INSERT INTO public.training_sets" in sql:
            if self.store.fail_on_insert:
                raise RuntimeError("simulated DB insert error before commit")
            assert self.active_tx is not None and self._in_tx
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
    manifest_item = {
        "stock_code": items[0]["stock_code"],
        "stock_name": items[0]["stock_name"],
        "start_datetime": items[0]["start_datetime"],
        "end_datetime": items[0]["end_datetime"],
        "schema_version": SCHEMA_VERSION,
        "content_hash": items[0]["crc32"],
        "relative_path": zip_name,
        "sha256": items[0]["sha256"],
        "bytes": items[0]["size_bytes"],
    }
    good_manifest = {
        "format_version": 1,
        "contract_version": CONTRACT_VERSION,
        "schema_version": SCHEMA_VERSION,
        "bundle_id": "bad-bundle",
        "created_at": "2026-12-04T00:00:00Z",
        "items": [manifest_item],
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

    # Conflicting pre-existing file at item1 fails preflight before placing item0 or inserting rows
    (target_dir / item1["relative_path"]).write_bytes(b"conflicting-bytes")
    store_conflict = _FakeProdStore()
    with pytest.raises(PublishConflictError, match="拒绝覆盖"):
        asyncio.run(
            import_publish_bundle(bundle_dir, target_dir, conn=_FakeProdConn(store_conflict))
        )
    assert not (target_dir / item0["relative_path"]).exists()
    assert (target_dir / item1["relative_path"]).read_bytes() == b"conflicting-bytes"
    assert not store_conflict.rows
    (target_dir / item1["relative_path"]).unlink()

    # Replace item0 with exact byte-identical orphan + fail DB on insert -> item1 never placed!
    (target_dir / item0["relative_path"]).write_bytes(
        (bundle_dir / item0["relative_path"]).read_bytes()
    )
    store_fail_insert = _FakeProdStore(fail_on_insert=True)
    with pytest.raises(RuntimeError, match="simulated DB insert error"):
        asyncio.run(
            import_publish_bundle(bundle_dir, target_dir, conn=_FakeProdConn(store_fail_insert))
        )
    assert (target_dir / item0["relative_path"]).exists(), "orphan must NOT be deleted on rollback"
    assert not (target_dir / item1["relative_path"]).exists(), (
        "item1 must never be placed when INSERT fails before placement"
    )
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

    # Case B: server rolled back -> retains placed valid ZIPs as adoptable orphans, re-raises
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
    assert (target_b / item0["relative_path"]).is_file()
    assert (target_b / item1["relative_path"]).is_file()
    assert not store_b.lock_held

    store_b.commit_mode = "ok"
    res_b_retry = asyncio.run(
        import_publish_bundle(bundle_tgz, target_b, conn=_FakeProdConn(store_b))
    )
    assert res_b_retry.inserted == 2
    assert set(res_b_retry.adopted_orphans) == {item0["relative_path"], item1["relative_path"]}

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
    assert not (target_dir / INCOMING_DIR_NAME).exists()


def test_validate_catches_zlib_error_and_period_end_overflow(tmp_path, monkeypatch):
    import training_set_validate as tsv

    meta = build_valid_training_set_zip(tmp_path, stock_code="000001.SZ")
    valid_zip = tmp_path / meta["relative_path"]
    raw_bytes = valid_zip.read_bytes()

    # Corrupt a byte inside the actual raw DEFLATE compressed stream (keeping headers valid)
    with zipfile.ZipFile(io.BytesIO(raw_bytes), "r") as zf:
        info = zf.infolist()[0]
        db_name = info.filename
    comp_corrupt = bytearray(b"\x78\x9c" + b"\xff" * 16)
    corrupt_zip = _build_raw_deflate_zip(
        db_name,
        bytes(comp_corrupt),
        declared_size=info.file_size,
        declared_crc=info.CRC,
    )
    with pytest.raises(TrainingSetValidationError, match="ZIP 条目损坏"):
        validate_training_set_bytes(corrupt_zip, valid_zip.name)

    def _overflow_pe(_dt, _period):
        raise OverflowError("timestamp out of platform range")

    monkeypatch.setattr(tsv, "period_end", _overflow_pe)
    with pytest.raises(TrainingSetValidationError, match="period_end"):
        validate_training_set_bytes(raw_bytes, valid_zip.name)


def test_publish_export_enforces_total_byte_cap(tmp_path, monkeypatch):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    monkeypatch.setattr(publish_export, "MAX_BUNDLE_TOTAL_BYTES", items[0]["size_bytes"])
    with pytest.raises(PublishExportError, match="总字节数超限"):
        export_publish_bundle(pilot_dir, tmp_path / "too_big.tar.gz")


def test_publish_import_directory_rejects_hardlinks_and_unsorted_items(tmp_path):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_dir = tmp_path / "bundle_dir"
    export_publish_bundle(pilot_dir, bundle_dir, bundle_id="b-dir-checks")

    # 1. Hardlink inside bundle dir rejected (st_nlink != 1)
    hardlink_dir = tmp_path / "bundle_hardlink"
    hardlink_dir.mkdir()
    os.link(bundle_dir / items[0]["relative_path"], hardlink_dir / items[0]["relative_path"])
    (hardlink_dir / items[1]["relative_path"]).write_bytes(
        (bundle_dir / items[1]["relative_path"]).read_bytes()
    )
    (hardlink_dir / MANIFEST_FILENAME).write_text(
        (bundle_dir / MANIFEST_FILENAME).read_text(encoding="utf-8"), encoding="utf-8"
    )
    target1 = tmp_path / "t1"
    target1.mkdir()
    with pytest.raises(PublishImportError, match="硬链接"):
        asyncio.run(import_publish_bundle(hardlink_dir, target1, conn=_FakeProdConn(_FakeProdStore())))

    # 2. Unsorted manifest items rejected
    unsorted_dir = tmp_path / "bundle_unsorted"
    unsorted_dir.mkdir()
    for it in items:
        (unsorted_dir / it["relative_path"]).write_bytes((bundle_dir / it["relative_path"]).read_bytes())
    manifest = json.loads((bundle_dir / MANIFEST_FILENAME).read_text(encoding="utf-8"))
    manifest["items"] = list(reversed(manifest["items"]))
    (unsorted_dir / MANIFEST_FILENAME).write_text(json.dumps(manifest), encoding="utf-8")
    target2 = tmp_path / "t2"
    target2.mkdir()
    with pytest.raises(PublishImportError, match="严格升序"):
        asyncio.run(import_publish_bundle(unsorted_dir, target2, conn=_FakeProdConn(_FakeProdStore())))


def test_publish_import_replay_preserves_leases_and_rejects_multiowner_path(tmp_path):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_dir = tmp_path / "bundle_dir"
    export_publish_bundle(pilot_dir, bundle_dir, bundle_id="b-lease")

    target_dir = tmp_path / "target"
    target_dir.mkdir()
    for it in items:
        (target_dir / it["relative_path"]).write_bytes((bundle_dir / it["relative_path"]).read_bytes())

    store = _FakeProdStore(
        rows={
            (items[0]["stock_code"], items[0]["start_datetime"]): {
                "stock_code": items[0]["stock_code"],
                "stock_name": items[0]["stock_name"],
                "start_datetime": items[0]["start_datetime"],
                "end_datetime": items[0]["end_datetime"],
                "schema_version": SCHEMA_VERSION,
                "file_path": items[0]["relative_path"],
                "content_hash": items[0]["crc32"],
                "status": "reserved",
                "lease_id": "lease-abc-123",
                "reserved_at": "2026-12-04T10:00:00Z",
                "lease_expires_at": "2026-12-04T10:15:00Z",
            },
            (items[1]["stock_code"], items[1]["start_datetime"]): {
                "stock_code": items[1]["stock_code"],
                "stock_name": items[1]["stock_name"],
                "start_datetime": items[1]["start_datetime"],
                "end_datetime": items[1]["end_datetime"],
                "schema_version": SCHEMA_VERSION,
                "file_path": items[1]["relative_path"],
                "content_hash": items[1]["crc32"],
                "status": "sent",
                "lease_id": "lease-def-456",
                "reserved_at": "2026-12-04T09:00:00Z",
                "lease_expires_at": "2026-12-04T09:15:00Z",
            },
        }
    )
    res = asyncio.run(import_publish_bundle(bundle_dir, target_dir, conn=_FakeProdConn(store)))
    assert res.inserted == 0
    assert res.replayed == 2
    assert store.rows[(items[0]["stock_code"], items[0]["start_datetime"])]["status"] == "reserved"
    assert (
        store.rows[(items[0]["stock_code"], items[0]["start_datetime"])]["lease_id"]
        == "lease-abc-123"
    )
    assert store.rows[(items[1]["stock_code"], items[1]["start_datetime"])]["status"] == "sent"

    # Multi-owner file_path conflict must be rejected even if key matches one owner
    store.extra_rows.append(
        {
            "stock_code": "688981.SH",
            "stock_name": "中芯国际",
            "start_datetime": items[0]["start_datetime"],
            "end_datetime": items[0]["end_datetime"],
            "schema_version": SCHEMA_VERSION,
            "file_path": items[0]["relative_path"],
            "content_hash": items[0]["crc32"],
        }
    )
    with pytest.raises(PublishConflictError, match="file_path 归属冲突"):
        asyncio.run(import_publish_bundle(bundle_dir, target_dir, conn=_FakeProdConn(store)))


def test_publish_import_begin_failure_and_observed_fsync_on_created_and_orphan(
    tmp_path, monkeypatch
):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_dir = tmp_path / "bundle_dir"
    export_publish_bundle(pilot_dir, bundle_dir, bundle_id="b-fsync")

    # 1. tx.start() (BEGIN) failure unlinks newly created files
    target_begin = tmp_path / "target_begin"
    target_begin.mkdir()
    store_begin = _FakeProdStore(fail_on_begin=True)
    with pytest.raises(RuntimeError, match="BEGIN error"):
        asyncio.run(
            import_publish_bundle(bundle_dir, target_begin, conn=_FakeProdConn(store_begin))
        )
    assert not list(target_begin.glob("*.zip"))

    # 2. Observe final file FD opened via open_regular_probe(target_fd, rel_path)
    #    synced DURING its live open lifetime (preventing FD-number reuse false positives)
    target_ok = tmp_path / "target_ok"
    target_ok.mkdir()
    (target_ok / items[0]["relative_path"]).write_bytes(
        (bundle_dir / items[0]["relative_path"]).read_bytes()
    )
    target_dir_stat = target_ok.stat()
    target_dir_key = (target_dir_stat.st_dev, target_dir_stat.st_ino)

    active_probe_fds: dict[int, str] = {}
    synced_during_lifetime: set[str] = set()
    fsynced_inodes: list[tuple[int, int]] = []
    real_full_fsync = publish_import.full_fsync
    real_open_probe = publish_import.open_regular_probe
    real_close_fd = publish_import.CloseFd

    def _spy_fsync(fd: int) -> None:
        if fd in active_probe_fds:
            synced_during_lifetime.add(active_probe_fds[fd])
        st = os.fstat(fd)
        fsynced_inodes.append((st.st_dev, st.st_ino))
        real_full_fsync(fd)

    def _spy_open_probe(dir_fd: int, rel_path: str, **kwargs: Any):
        fd, st = real_open_probe(dir_fd, rel_path, **kwargs)
        dir_st = os.fstat(dir_fd)
        if (dir_st.st_dev, dir_st.st_ino) == target_dir_key and rel_path.endswith(".zip"):
            active_probe_fds[fd] = rel_path
        return fd, st

    class _TrackedCloseFd(real_close_fd):
        def __exit__(self, *exc_info: Any) -> bool:
            active_probe_fds.pop(self._fd, None)
            return super().__exit__(*exc_info)

    monkeypatch.setattr(publish_import, "full_fsync", _spy_fsync)
    monkeypatch.setattr(publish_import, "open_regular_probe", _spy_open_probe)
    monkeypatch.setattr(publish_import, "CloseFd", _TrackedCloseFd)
    res = asyncio.run(
        import_publish_bundle(bundle_dir, target_ok, conn=_FakeProdConn(_FakeProdStore()))
    )
    assert res.adopted_orphans == (items[0]["relative_path"],)
    assert res.newly_created_files == (items[1]["relative_path"],)
    assert not active_probe_fds
    assert synced_during_lifetime == {items[0]["relative_path"], items[1]["relative_path"]}
    target_dir_st = target_ok.stat()
    assert (target_dir_st.st_dev, target_dir_st.st_ino) in fsynced_inodes


def test_publish_import_unknown_commit_handoff_lock_no_env_fallback_and_split(
    tmp_path, monkeypatch
):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_tgz = tmp_path / "bundle.tar.gz"
    export_publish_bundle(pilot_dir, bundle_tgz, bundle_id="b-recon-edge")

    # 1. During zero-row reconciliation query, B2_GENERATION_LOCK_KEY must remain held
    target_lock = tmp_path / "target_lock"
    target_lock.mkdir()
    lock_states_at_recon_fetch: list[bool] = []

    async def _spy_recon_fetch(
        conn: _FakeProdConn, sql: str, _rows: list[dict[str, Any]]
    ) -> None:
        if not conn.is_in_transaction() and "file_path = ANY" not in sql:
            lock_states_at_recon_fetch.append(conn.store.lock_held)

    store_lock = _FakeProdStore(
        commit_mode="dropped_then_err", on_after_fetch=_spy_recon_fetch
    )

    async def _recon_conn():
        return _FakeProdConn(store_lock)

    with pytest.raises(ConnectionResetError, match="before server COMMIT"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz,
                target_lock,
                conn=_FakeProdConn(store_lock),
                reconnect_factory=_recon_conn,
            )
        )
    assert lock_states_at_recon_fetch == [True]
    assert not store_lock.lock_held
    assert (target_lock / items[0]["relative_path"]).is_file()
    assert (target_lock / items[1]["relative_path"]).is_file()

    # 2. Injected conn without dsn or reconnect_factory MUST NOT fall back to DATABASE_URL
    monkeypatch.setenv("DATABASE_URL", "postgresql://wrong:pw@127.0.0.1:5432/wrongdb")
    target_env = tmp_path / "target_env"
    target_env.mkdir()
    store_env = _FakeProdStore(commit_mode="dropped_then_err")
    with pytest.raises(PublishUnknownCommitError, match="缺少用于对账重连的 DSN"):
        asyncio.run(
            import_publish_bundle(bundle_tgz, target_env, conn=_FakeProdConn(store_env))
        )
    assert (target_env / items[0]["relative_path"]).exists()
    assert (target_env / items[1]["relative_path"]).exists()

    # 3. Partial / split unknown-COMMIT state (1 of 2 committed) fails closed retaining both files
    target_split = tmp_path / "target_split"
    target_split.mkdir()
    store_split = _FakeProdStore(commit_mode="partial_then_err")

    async def _recon_split():
        return _FakeProdConn(store_split)

    with pytest.raises(PublishUnknownCommitError, match="COMMIT 对账状态冲突 .*matched=1/2"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz,
                target_split,
                conn=_FakeProdConn(store_split),
                reconnect_factory=_recon_split,
            )
        )
    assert (target_split / items[0]["relative_path"]).exists()
    assert (target_split / items[1]["relative_path"]).exists()

    # 4. Two-database identity mismatch MUST keep newly created files even when reconnect DB has 0 rows
    target_two_db = tmp_path / "target_two_db"
    target_two_db.mkdir()
    store_db_a = _FakeProdStore(commit_mode="committed_then_err", db_identity="pg-prod-a")
    store_db_b = _FakeProdStore(db_identity="pg-wrong-b")

    async def _recon_wrong_db():
        return _FakeProdConn(store_db_b)

    with pytest.raises(PublishUnknownCommitError, match="数据库身份不匹配"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz,
                target_two_db,
                conn=_FakeProdConn(store_db_a),
                reconnect_factory=_recon_wrong_db,
            )
        )
    assert (target_two_db / items[0]["relative_path"]).exists()
    assert (target_two_db / items[1]["relative_path"]).exists()
    assert not store_db_b.lock_held
    assert not store_db_a.lock_held

    # 5a. Same-fingerprint physical standby (pg_is_in_recovery=True, 0 rows) retains both files
    target_standby = tmp_path / "target_standby"
    target_standby.mkdir()
    store_primary_5a = _FakeProdStore(
        commit_mode="committed_then_err", db_identity="shared-cluster-id"
    )
    store_standby_5a = _FakeProdStore(
        db_identity="shared-cluster-id", in_recovery=True, wal_lsn_seq=500
    )

    async def _recon_standby():
        return _FakeProdConn(store_standby_5a)

    with pytest.raises(PublishUnknownCommitError, match="只读恢复备库"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz,
                target_standby,
                conn=_FakeProdConn(store_primary_5a),
                reconnect_factory=_recon_standby,
            )
        )
    assert (target_standby / items[0]["relative_path"]).exists()
    assert (target_standby / items[1]["relative_path"]).exists()
    assert not store_standby_5a.lock_held

    # 5b. Same-fingerprint stale/lagging clone (LSN < tx_lsn or missing xact_status) retains files
    target_stale = tmp_path / "target_stale"
    target_stale.mkdir()
    store_primary_5b = _FakeProdStore(
        commit_mode="committed_then_err", db_identity="shared-cluster-id", wal_lsn_seq=200
    )
    store_stale_5b = _FakeProdStore(
        db_identity="shared-cluster-id", in_recovery=False, wal_lsn_seq=50
    )

    async def _recon_stale():
        return _FakeProdConn(store_stale_5b)

    with pytest.raises(PublishUnknownCommitError, match="WAL LSN 落后"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz,
                target_stale,
                conn=_FakeProdConn(store_primary_5b),
                reconnect_factory=_recon_stale,
            )
        )
    assert (target_stale / items[0]["relative_path"]).exists()
    assert (target_stale / items[1]["relative_path"]).exists()
    assert not store_stale_5b.lock_held


def test_publish_import_single_tx_ownership_and_in_tx_rejection(tmp_path):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_dir = tmp_path / "bundle_dir"
    export_publish_bundle(pilot_dir, bundle_dir, bundle_id="b-tx")

    # 1. Pre-opened transaction connection MUST be rejected BEFORE locking or modifying files
    target_in_tx = tmp_path / "target_in_tx"
    target_in_tx.mkdir()
    store_in_tx = _FakeProdStore()
    with pytest.raises(PublishImportError, match="未提交事务"):
        asyncio.run(
            import_publish_bundle(
                bundle_dir, target_in_tx, conn=_FakeProdConn(store_in_tx, in_tx=True)
            )
        )
    assert not store_in_tx.lock_held
    assert not list(target_in_tx.glob("*.zip"))

    # 2. Step C (SELECT) + preflight + INSERT + Step D (placement) share ONE top-level tx
    target_ok = tmp_path / "target_ok"
    target_ok.mkdir()
    conn_ok = _FakeProdConn(_FakeProdStore())
    asyncio.run(import_publish_bundle(bundle_dir, target_ok, conn=conn_ok))
    assert conn_ok.fetch_tx_ids == [1]
    assert conn_ok.execute_tx_ids == [1, 1]
    assert conn_ok.active_tx is not None and conn_ok.active_tx.committed is True

    # 3. Preflight target conflict (conflicting target file at item1) rolls back tx before placing item0
    target_stepd = tmp_path / "target_stepd"
    target_stepd.mkdir()
    (target_stepd / items[1]["relative_path"]).write_bytes(b"conflict-zip")
    conn_stepd = _FakeProdConn(_FakeProdStore())
    with pytest.raises(PublishConflictError, match="拒绝覆盖"):
        asyncio.run(import_publish_bundle(bundle_dir, target_stepd, conn=conn_stepd))
    assert conn_stepd.fetch_tx_ids == [1]
    assert conn_stepd.active_tx is not None and conn_stepd.active_tx.rolled_back is True
    assert not (target_stepd / items[0]["relative_path"]).exists()
    assert (target_stepd / items[1]["relative_path"]).read_bytes() == b"conflict-zip"


def test_publish_import_blocks_pax_header_bomb_before_member_yield(
    tmp_path, monkeypatch
):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir, codes=(("000001.SZ", "平安银行"),))
    zip_name = items[0]["relative_path"]
    zip_bytes = (pilot_dir / zip_name).read_bytes()

    # Build a small .tar.gz carrying a huge 10 MiB PAX extended header
    pax_tar = tmp_path / "pax_bomb.tar.gz"
    with (
        gzip.GzipFile(pax_tar, "wb", mtime=0) as gz,
        tarfile.TarFile(fileobj=gz, mode="w", format=tarfile.PAX_FORMAT) as tf,
    ):
        info = tarfile.TarInfo(name=zip_name)
        info.type = tarfile.REGTYPE
        info.size = len(zip_bytes)
        info.pax_headers = {"LIBARCHIVE.xattr.bomb": "A" * (10 * 1024 * 1024)}
        tf.addfile(info, io.BytesIO(zip_bytes))

    # Build a GNU longname extension header ('L') archive
    gnu_tar = tmp_path / "gnu_longname.tar.gz"
    with (
        gzip.GzipFile(gnu_tar, "wb", mtime=0) as gz,
        tarfile.TarFile(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT) as tf,
    ):
        gnu_hdr = tarfile.TarInfo(name="././@LongLink")
        gnu_hdr.type = tarfile.GNUTYPE_LONGNAME
        gnu_hdr.size = 200
        tf.addfile(gnu_hdr, io.BytesIO(b"A" * 200))

    target_dir = tmp_path / "target"
    target_dir.mkdir()
    bytes_read = {"n": 0}
    real_stream_read = publish_import._BoundedReadStream.read

    def _spy_read(self, size=-1):
        chunk = real_stream_read(self, size)
        bytes_read["n"] += len(chunk)
        return chunk

    monkeypatch.setattr(publish_import._BoundedReadStream, "read", _spy_read)

    # Case A: 10 MiB PAX extension record rejected at its 512-byte header BEFORE body read
    with pytest.raises(PublishImportError, match="仅允许 USTAR 普通文件"):
        asyncio.run(
            import_publish_bundle(
                pax_tar, target_dir, conn=_FakeProdConn(_FakeProdStore())
            )
        )
    assert bytes_read["n"] <= 1024

    # Case B: GNU longname extension rejected on 512-byte header BEFORE reading body
    bytes_read["n"] = 0
    with pytest.raises(PublishImportError, match="仅允许 USTAR 普通文件"):
        asyncio.run(
            import_publish_bundle(
                gnu_tar, target_dir, conn=_FakeProdConn(_FakeProdStore())
            )
        )
    assert bytes_read["n"] <= 1024

    # Case C: Corrupt gzip CRC32 trailer MUST be detected and rejected
    valid_tgz = tmp_path / "valid.tar.gz"
    export_publish_bundle(pilot_dir, valid_tgz, bundle_id="b-crc")
    corrupt_bytes = bytearray(valid_tgz.read_bytes())
    corrupt_bytes[-5] ^= 0xFF  # Flip byte in gzip ISIZE/CRC32 trailer
    corrupt_tgz = tmp_path / "corrupt_trailer.tar.gz"
    corrupt_tgz.write_bytes(bytes(corrupt_bytes))
    with pytest.raises(PublishImportError, match="读取或解包"):
        asyncio.run(
            import_publish_bundle(
                corrupt_tgz, target_dir, conn=_FakeProdConn(_FakeProdStore())
            )
        )

    # Case D: Truncated tar stream missing EOF zero blocks MUST be rejected
    with gzip.open(valid_tgz, "rb") as gz:
        raw_tar = gz.read()
    truncated_tgz = tmp_path / "truncated_eof.tar.gz"
    non_zero_tar = raw_tar.rstrip(b"\x00")
    pad_len = (-len(non_zero_tar)) % 512
    truncated_tar_bytes = non_zero_tar + (b"\x00" * pad_len)
    with gzip.GzipFile(truncated_tgz, "wb", mtime=0) as gz:
        gz.write(truncated_tar_bytes)
    with pytest.raises(PublishImportError, match="EOF"):
        asyncio.run(
            import_publish_bundle(
                truncated_tgz, target_dir, conn=_FakeProdConn(_FakeProdStore())
            )
        )


def test_publish_export_import_exact_byte_budget_parity(tmp_path, monkeypatch):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir, codes=(("000001.SZ", "平安银行"),))
    zip_size = items[0]["size_bytes"]

    # Measure exact serialized manifest size using an unconstrained export first
    ref_dir = tmp_path / "ref_dir"
    ref_res = export_publish_bundle(pilot_dir, ref_dir, bundle_id="b-cap")
    manifest_len = len(encode_json(ref_res.manifest))
    exact_cap = zip_size + manifest_len

    # 1. Exact cap - 1 rejects in BOTH directory and .tar.gz export (manifest counted)
    monkeypatch.setattr(publish_export, "MAX_BUNDLE_TOTAL_BYTES", exact_cap - 1)
    with pytest.raises(PublishExportError, match="总字节数超限"):
        export_publish_bundle(pilot_dir, tmp_path / "over_dir", bundle_id="b-cap")
    with pytest.raises(PublishExportError, match="总字节数超限"):
        export_publish_bundle(pilot_dir, tmp_path / "over.tar.gz", bundle_id="b-cap")

    # 2. Exact cap == zip_size + manifest_len exports AND imports cleanly for BOTH formats
    monkeypatch.setattr(publish_export, "MAX_BUNDLE_TOTAL_BYTES", exact_cap)
    monkeypatch.setattr(publish_import, "_MAX_TAR_TOTAL_BYTES", exact_cap)
    monkeypatch.setattr(publish_import, "_TAR_STREAM_OVERHEAD_BYTES", TAR_STREAM_OVERHEAD_BYTES)

    ok_dir = tmp_path / "ok_dir"
    ok_tgz = tmp_path / "ok.tar.gz"
    export_publish_bundle(pilot_dir, ok_dir, bundle_id="b-cap")
    export_publish_bundle(pilot_dir, ok_tgz, bundle_id="b-cap")

    # Exported tar archive uses USTAR format (no PAX headers on any entry)
    with tarfile.open(ok_tgz, "r:gz") as tf:
        assert all(not m.pax_headers for m in tf.getmembers())

    target_dir_fmt = tmp_path / "t_dir"
    target_dir_fmt.mkdir()
    res_dir = asyncio.run(
        import_publish_bundle(ok_dir, target_dir_fmt, conn=_FakeProdConn(_FakeProdStore()))
    )
    assert res_dir.inserted == 1

    target_tgz_fmt = tmp_path / "t_tgz"
    target_tgz_fmt.mkdir()
    res_tgz = asyncio.run(
        import_publish_bundle(ok_tgz, target_tgz_fmt, conn=_FakeProdConn(_FakeProdStore()))
    )
    assert res_tgz.inserted == 1


def test_import_retains_placed_files_on_tx_proof_disconnect_and_adoption(tmp_path):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_tgz = tmp_path / "bundle.tar.gz"
    export_publish_bundle(pilot_dir, bundle_tgz, bundle_id="b-drop-proof")

    target_dir = tmp_path / "target"
    target_dir.mkdir()
    concurrent_blocked = {"raised": False}

    async def _drop_then_probe(conn1: _FakeProdConn) -> None:
        # Simulate PG disconnect after placement/INSERT: rolls back tx1 and frees PG lock,
        # while local .publish_import.lock MUST still block any concurrent importer!
        conn1.store.on_tx_proof = None
        assert conn1.active_tx is not None
        await conn1.active_tx.rollback()
        conn1.dropped = True
        conn1.store.lock_held = False
        try:
            await import_publish_bundle(
                bundle_tgz, target_dir, conn=_FakeProdConn(conn1.store)
            )
        except PublishLockBusyError:
            concurrent_blocked["raised"] = True
        raise ConnectionResetError("connection dropped during tx_proof")

    store = _FakeProdStore(on_tx_proof=_drop_then_probe)
    with pytest.raises(ConnectionResetError, match="during tx_proof"):
        asyncio.run(import_publish_bundle(bundle_tgz, target_dir, conn=_FakeProdConn(store)))

    assert concurrent_blocked["raised"] is True
    # Placed files are retained (not unlinked on uncertain rollback) for subsequent adoption
    for it in items:
        assert (target_dir / it["relative_path"]).is_file()

    # After Importer 1 exits and releases .publish_import.lock, retry adopts orphans and commits
    retry_res = asyncio.run(
        import_publish_bundle(bundle_tgz, target_dir, conn=_FakeProdConn(store))
    )
    assert retry_res.inserted == 2
    assert set(retry_res.adopted_orphans) == {it["relative_path"] for it in items}
    assert len(store.rows) == 2
    for it in items:
        assert (target_dir / it["relative_path"]).is_file()


def test_validate_rejects_zip_cd_overlap_and_cd_nul_name_truncation(tmp_path):
    meta = build_valid_training_set_zip(tmp_path, stock_code="000001.SZ")
    valid_zip = tmp_path / meta["relative_path"]
    with zipfile.ZipFile(valid_zip, "r") as zf:
        db_name = zf.namelist()[0]
        db_bytes = zf.read(db_name)

    comp = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -zlib.MAX_WBITS)
    comp_bytes = comp.compress(db_bytes) + comp.flush()
    crc = zlib.crc32(db_bytes) & 0xFFFFFFFF
    fsize = len(db_bytes)
    name_b = db_name.encode("utf-8")

    # 1. Payload compress_size overlaps start of Central Directory while < total file size
    overlap_csize = len(comp_bytes) + 4
    lfh = (
        struct.pack(
            "<4sHHHHHIIIHH",
            b"PK\x03\x04",
            20,
            0,
            zipfile.ZIP_DEFLATED,
            0,
            0,
            crc,
            overlap_csize,
            fsize,
            len(name_b),
            0,
        )
        + name_b
    )
    cd_offset = len(lfh) + len(comp_bytes)
    cd = (
        struct.pack(
            "<4sHHHHHHIIIHHHHHII",
            b"PK\x01\x02",
            20,
            20,
            0,
            zipfile.ZIP_DEFLATED,
            0,
            0,
            crc,
            overlap_csize,
            fsize,
            len(name_b),
            0,
            0,
            0,
            0,
            0o100644 << 16,
            0,
        )
        + name_b
    )
    eocd = struct.pack(
        "<4sHHHHIIH",
        b"PK\x05\x06",
        0,
        0,
        1,
        1,
        len(cd),
        cd_offset,
        0,
    )
    overlap_zip = lfh + comp_bytes + cd + eocd
    assert len(lfh) + overlap_csize < len(overlap_zip)
    with pytest.raises(TrainingSetValidationError, match="中央目录重叠"):
        validate_training_set_bytes(overlap_zip, valid_zip.name)

    # 2. Central Directory name contains NUL suffix hidden by Python ZipInfo truncation
    cd_nul_name = name_b + b"\x00evil"
    lfh2 = (
        struct.pack(
            "<4sHHHHHIIIHH",
            b"PK\x03\x04",
            20,
            0x800,
            zipfile.ZIP_DEFLATED,
            0,
            0,
            crc,
            len(comp_bytes),
            fsize,
            len(name_b),
            0,
        )
        + name_b
    )
    cd_offset2 = len(lfh2) + len(comp_bytes)
    cd2 = (
        struct.pack(
            "<4sHHHHHHIIIHHHHHII",
            b"PK\x01\x02",
            20,
            20,
            0x800,
            zipfile.ZIP_DEFLATED,
            0,
            0,
            crc,
            len(comp_bytes),
            fsize,
            len(cd_nul_name),
            0,
            0,
            0,
            0,
            0o100644 << 16,
            0,
        )
        + cd_nul_name
    )
    eocd2 = struct.pack(
        "<4sHHHHIIH",
        b"PK\x05\x06",
        0,
        0,
        1,
        1,
        len(cd2),
        cd_offset2,
        0,
    )
    nul_zip = lfh2 + comp_bytes + cd2 + eocd2
    with zipfile.ZipFile(io.BytesIO(nul_zip), "r") as zf_check:
        assert zf_check.infolist()[0].filename == db_name
    with pytest.raises(TrainingSetValidationError, match="NUL"):
        validate_training_set_bytes(nul_zip, valid_zip.name)


def test_publish_export_succeeds_on_readonly_pilot_directory(tmp_path):
    pilot_dir = tmp_path / "ro_pilot"
    _write_pilot_success_dir(pilot_dir)
    all_files = [p for p in pilot_dir.rglob("*") if p.is_file()]
    all_dirs = [pilot_dir, *(p for p in pilot_dir.rglob("*") if p.is_dir())]
    for p in all_files:
        p.chmod(0o444)
    for d in reversed(all_dirs):
        d.chmod(0o555)
    try:
        out_tgz = tmp_path / "ro_bundle.tar.gz"
        res = export_publish_bundle(pilot_dir, out_tgz, bundle_id="b-ro")
        assert res.item_count == 2
        assert out_tgz.is_file()
    finally:
        for d in all_dirs:
            d.chmod(0o755)
        for p in all_files:
            p.chmod(0o644)


def test_b2_writer_and_concurrent_importer_safe_across_both_cleanup_windows(tmp_path):
    pilot_dir = tmp_path / "pilot"
    items = _write_pilot_success_dir(pilot_dir)
    bundle_tgz = tmp_path / "bundle.tar.gz"
    export_publish_bundle(pilot_dir, bundle_tgz, bundle_id="b-b2-race")

    def _run_simulated_b2_replace(
        store: _FakeProdStore, target_dir: Path, b2_dir: Path
    ) -> tuple[dict[str, Any], bytes]:
        b2_meta = build_valid_training_set_zip(
            b2_dir,
            stock_code=items[0]["stock_code"],
            stock_name=items[0]["stock_name"],
            start_dt=items[0]["start_datetime"],
            end_dt=items[0]["end_datetime"] + 300,
        )
        b2_zip_bytes = (b2_dir / b2_meta["relative_path"]).read_bytes()
        # B2 takes B2_GENERATION_LOCK_KEY but NEVER takes .publish_import.lock
        assert not store.lock_held
        store.lock_held = True
        try:
            tmp_b2 = target_dir / f".b2_tmp_{b2_meta['relative_path']}"
            tmp_b2.write_bytes(b2_zip_bytes)
            os.replace(tmp_b2, target_dir / b2_meta["relative_path"])
            store.rows[(b2_meta["stock_code"], b2_meta["start_datetime"])] = {
                "stock_code": b2_meta["stock_code"],
                "stock_name": b2_meta["stock_name"],
                "start_datetime": b2_meta["start_datetime"],
                "end_datetime": b2_meta["end_datetime"],
                "schema_version": SCHEMA_VERSION,
                "file_path": b2_meta["relative_path"],
                "content_hash": b2_meta["crc32"],
            }
        finally:
            store.lock_held = False
        return b2_meta, b2_zip_bytes

    # Window A: Pre-commit PG disconnect after placement (rollback path) + concurrent B2 & importer
    target_a = tmp_path / "target_win_a"
    target_a.mkdir()
    b2_dir_a = tmp_path / "b2_win_a"
    b2_dir_a.mkdir()
    win_a_state: dict[str, Any] = {"importer2_blocked": False, "b2": None}

    async def _window_a_hook(conn1: _FakeProdConn) -> None:
        conn1.store.on_tx_proof = None
        assert conn1.active_tx is not None
        await conn1.active_tx.rollback()
        conn1.dropped = True
        conn1.store.lock_held = False
        try:
            await import_publish_bundle(bundle_tgz, target_a, conn=_FakeProdConn(conn1.store))
        except PublishLockBusyError:
            win_a_state["importer2_blocked"] = True
        win_a_state["b2"] = _run_simulated_b2_replace(conn1.store, target_a, b2_dir_a)
        raise ConnectionResetError("connection lost in tx_proof (window A)")

    store_a = _FakeProdStore(on_tx_proof=_window_a_hook)
    with pytest.raises(ConnectionResetError, match="window A"):
        asyncio.run(import_publish_bundle(bundle_tgz, target_a, conn=_FakeProdConn(store_a)))

    b2_meta_a, b2_bytes_a = win_a_state["b2"]
    assert win_a_state["importer2_blocked"] is True
    assert (target_a / b2_meta_a["relative_path"]).read_bytes() == b2_bytes_a
    assert (
        store_a.rows[(b2_meta_a["stock_code"], b2_meta_a["start_datetime"])]["content_hash"]
        == b2_meta_a["crc32"]
    )
    validate_training_set_zip(target_a / b2_meta_a["relative_path"])

    # Window B: Unknown-COMMIT reconciliation after final 0-row fetch + concurrent B2 & importer
    target_b = tmp_path / "target_win_b"
    target_b.mkdir()
    b2_dir_b = tmp_path / "b2_win_b"
    b2_dir_b.mkdir()
    win_b_state: dict[str, Any] = {
        "hook_fired": False,
        "importer2_blocked": False,
        "importer2_err": None,
        "b2": None,
    }

    async def _window_b_hook(
        conn: _FakeProdConn, sql: str, rows: list[dict[str, Any]]
    ) -> None:
        if conn.is_in_transaction() or "file_path = ANY" in sql:
            return
        assert not rows
        win_b_state["hook_fired"] = True
        conn.store.on_after_fetch = None
        # PG releases reconciler's advisory lock right after row query
        conn.store.lock_held = False

        def _probe_concurrent_importer() -> None:
            try:
                asyncio.run(import_publish_bundle(bundle_tgz, target_b, conn=_FakeProdConn(conn.store)))
            except PublishLockBusyError:
                win_b_state["importer2_blocked"] = True
            except BaseException as exc:
                win_b_state["importer2_err"] = exc

        worker = threading.Thread(target=_probe_concurrent_importer)
        worker.start()
        worker.join(timeout=10.0)
        assert not worker.is_alive()
        # B2 replaces item0 and commits without touching .publish_import.lock
        win_b_state["b2"] = _run_simulated_b2_replace(conn.store, target_b, b2_dir_b)

    store_b = _FakeProdStore(commit_mode="dropped_then_err", on_after_fetch=_window_b_hook)

    async def _recon_win_b() -> _FakeProdConn:
        return _FakeProdConn(store_b)

    with pytest.raises(ConnectionResetError, match="before server COMMIT"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz,
                target_b,
                conn=_FakeProdConn(store_b),
                reconnect_factory=_recon_win_b,
            )
        )

    b2_meta_b, b2_bytes_b = win_b_state["b2"]
    assert win_b_state["hook_fired"] is True
    assert win_b_state["importer2_err"] is None
    assert win_b_state["importer2_blocked"] is True
    assert (target_b / b2_meta_b["relative_path"]).read_bytes() == b2_bytes_b
    assert (
        store_b.rows[(b2_meta_b["stock_code"], b2_meta_b["start_datetime"])]["content_hash"]
        == b2_meta_b["crc32"]
    )
    validate_training_set_zip(target_b / b2_meta_b["relative_path"])
