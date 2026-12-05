# backend/tests/test_training_set_validate.py
"""Offline tests for ``training_set_validate``, ``training_set_zip``, and P3 DAG guardrails."""
from __future__ import annotations

import ast
import dataclasses
import io
from pathlib import Path
import sqlite3
import stat
import struct
import typing
from typing import Any
import zipfile
import zlib

import pytest

import publish_export
import publish_import
import publish_import_stage
import publish_manifest
import qmt_pilot
import qmt_pilot_db
import training_set_validate as tsv
from training_set_validate import (
    MAX_DB_UNCOMPRESSED_BYTES,
    TrainingSetValidationError,
    validate_training_set_bytes,
    validate_training_set_zip,
)

from tests.p3_test_helpers import build_valid_training_set_zip

BACKEND_DIR = Path(__file__).resolve().parents[1]

_P3_MODULE_TIERS: dict[str, int] = {
    "training_set_zip": 1,
    "training_set_validate": 2,
    "publish_manifest": 3,
    "publish_export": 4,
    "publish_import_stage": 4,
    "publish_reconcile": 4,
    "qmt_pilot_report": 4,
    "publish_import": 5,
    "qmt_pilot_audit": 5,
    "qmt_pilot": 6,
}


def _pack_raw_zip(
    *,
    header_names: tuple[bytes, bytes],
    comp_payload: bytes,
    comp_size: int,
    declared_size: int,
    declared_crc: int,
    flags: int = 0x800,
) -> bytes:
    lfh_name, cd_name = header_names
    lfh = (
        struct.pack(
            "<4sHHHHHIIIHH",
            b"PK\x03\x04",
            20,
            flags,
            zipfile.ZIP_DEFLATED,
            0,
            0,
            declared_crc,
            comp_size,
            declared_size,
            len(lfh_name),
            0,
        )
        + lfh_name
    )
    cd_offset = len(lfh) + len(comp_payload)
    cdh = (
        struct.pack(
            "<4sHHHHHHIIIHHHHHII",
            b"PK\x01\x02",
            20,
            20,
            flags,
            zipfile.ZIP_DEFLATED,
            0,
            0,
            declared_crc,
            comp_size,
            declared_size,
            len(cd_name),
            0,
            0,
            0,
            0,
            (stat.S_IFREG | 0o644) << 16,
            0,
        )
        + cd_name
    )
    eocd = struct.pack(
        "<4sHHHHIIH", b"PK\x05\x06", 0, 0, 1, 1, len(cdh), cd_offset, 0
    )
    return lfh + comp_payload + cdh + eocd


def _build_raw_deflate_zip(
    member_name: str,
    comp_payload: bytes,
    *,
    declared_size: int,
    declared_crc: int,
) -> bytes:
    name_b = member_name.encode("utf-8")
    return _pack_raw_zip(
        header_names=(name_b, name_b),
        comp_payload=comp_payload,
        comp_size=len(comp_payload),
        declared_size=declared_size,
        declared_crc=declared_crc,
    )


def _mutate_sqlite_in_zip(src_zip: Path, dst_zip: Path, mutator: Any) -> None:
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


def test_validate_accepts_valid_zip_and_rejects_archive_member_edges(tmp_path: Path) -> None:
    meta = build_valid_training_set_zip(tmp_path, stock_code="000001.SZ")
    valid_zip = tmp_path / meta["relative_path"]
    validated = validate_training_set_zip(valid_zip)
    assert validated.stock_code == "000001.SZ"
    assert validated.crc32 == meta["crc32"]

    with zipfile.ZipFile(valid_zip, "r") as zf:
        db_name = zf.namelist()[0]
        db_bytes = zf.read(db_name)

    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr(db_name, db_bytes)
        zf.writestr("extra.txt", b"unexpected")
    with pytest.raises(TrainingSetValidationError, match="只能包含 1 个成员"):
        validate_training_set_bytes(buf.getvalue(), valid_zip.name)

    buf_sym = io.BytesIO()
    with zipfile.ZipFile(buf_sym, "w") as zf:
        zi = zipfile.ZipInfo(db_name)
        zi.external_attr = (stat.S_IFLNK | 0o777) << 16
        zf.writestr(zi, b"/etc/passwd")
    with pytest.raises(TrainingSetValidationError, match="非普通文件"):
        validate_training_set_bytes(buf_sym.getvalue(), valid_zip.name)

    buf_name = io.BytesIO()
    with zipfile.ZipFile(buf_name, "w") as zf:
        zf.writestr("wrong.db", db_bytes)
    with pytest.raises(TrainingSetValidationError, match="ZIP 成员名"):
        validate_training_set_bytes(buf_name.getvalue(), valid_zip.name)

    for comp_method in (zipfile.ZIP_BZIP2, zipfile.ZIP_LZMA):
        buf_unsup = io.BytesIO()
        with zipfile.ZipFile(buf_unsup, "w", compression=comp_method) as zf:
            zf.writestr(db_name, db_bytes)
        with pytest.raises(TrainingSetValidationError, match="不受 iOS 支持"):
            validate_training_set_bytes(buf_unsup.getvalue(), valid_zip.name)

    buf_lfh = io.BytesIO()
    with zipfile.ZipFile(buf_lfh, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(db_name, db_bytes)
    tampered_zip = bytearray(buf_lfh.getvalue())
    struct.pack_into("<H", tampered_zip, 8, zipfile.ZIP_BZIP2)
    with pytest.raises(TrainingSetValidationError, match="压缩方式"):
        validate_training_set_bytes(bytes(tampered_zip), valid_zip.name)


def test_validate_rejects_deflate_bombs_unclipped_and_trailing_data(tmp_path: Path) -> None:
    meta = build_valid_training_set_zip(tmp_path, stock_code="000001.SZ")
    valid_zip = tmp_path / meta["relative_path"]
    with zipfile.ZipFile(valid_zip, "r") as zf:
        db_name = zf.namelist()[0]
        db_bytes = zf.read(db_name)

    buf_declared = io.BytesIO()
    with zipfile.ZipFile(buf_declared, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(db_name, b"0" * 1024)
    raw_declared = buf_declared.getvalue()

    orig_cap = tsv.MAX_DB_UNCOMPRESSED_BYTES
    try:
        tsv.MAX_DB_UNCOMPRESSED_BYTES = 100
        with pytest.raises(TrainingSetValidationError, match="超限"):
            validate_training_set_bytes(raw_declared, valid_zip.name)
    finally:
        tsv.MAX_DB_UNCOMPRESSED_BYTES = orig_cap

    assert MAX_DB_UNCOMPRESSED_BYTES == 64 * 1024 * 1024
    comp = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -zlib.MAX_WBITS)
    bomb_payload = b"0" * 1024
    bomb_comp = comp.compress(bomb_payload) + comp.flush()
    bomb_zip = _build_raw_deflate_zip(
        db_name, bomb_comp, declared_size=10,
        declared_crc=zlib.crc32(bomb_payload[:10]) & 0xFFFFFFFF,
    )
    try:
        tsv.MAX_DB_UNCOMPRESSED_BYTES = 100
        with pytest.raises(TrainingSetValidationError, match="实际解压体积超限"):
            validate_training_set_bytes(bomb_zip, valid_zip.name)
    finally:
        tsv.MAX_DB_UNCOMPRESSED_BYTES = orig_cap

    # Unclipped DEFLATE parity: CPython ZipFile clips to declared_size, validator rejects
    extended_plain = db_bytes + b"UNCLIPPED_TAIL"
    c_ext = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -zlib.MAX_WBITS)
    ext_comp = c_ext.compress(extended_plain) + c_ext.flush()
    clipped_mismatch_zip = _build_raw_deflate_zip(
        db_name, ext_comp, declared_size=len(db_bytes),
        declared_crc=zlib.crc32(db_bytes) & 0xFFFFFFFF,
    )
    with zipfile.ZipFile(io.BytesIO(clipped_mismatch_zip), "r") as zf:
        assert zf.read(db_name) == db_bytes
    with pytest.raises(TrainingSetValidationError, match="不一致"):
        validate_training_set_bytes(clipped_mismatch_zip, valid_zip.name)

    c_tail = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -zlib.MAX_WBITS)
    tail_comp = c_tail.compress(db_bytes) + c_tail.flush() + b"\xde\xad\xbe\xef"
    trailing_zip = _build_raw_deflate_zip(
        db_name, tail_comp, declared_size=len(db_bytes),
        declared_crc=zlib.crc32(db_bytes) & 0xFFFFFFFF,
    )
    with pytest.raises(TrainingSetValidationError, match="多余压缩数据"):
        validate_training_set_bytes(trailing_zip, valid_zip.name)


def test_validate_rejects_corrupt_sqlite_schema_and_meta(tmp_path: Path) -> None:
    meta = build_valid_training_set_zip(tmp_path)
    src_zip = tmp_path / meta["relative_path"]
    bad_zip = tmp_path / "mut" / meta["relative_path"]
    bad_zip.parent.mkdir()

    cases = [
        ("PRAGMA user_version = 1", "user_version"),
        ("PRAGMA user_version = 2", "user_version"),
        (
            "INSERT INTO meta VALUES ('000001.SZ', '平安', 1756656000, 1759161600)",
            "恰有 1 行",
        ),
        (
            "INSERT INTO klines VALUES "
            "(NULL,'2m',1756690320,10,11,9,10,100,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,1)",
            "非法 period",
        ),
        ("DELETE FROM klines WHERE period='1m'", "缺少周期"),
        ("DELETE FROM klines WHERE period='3m'", "缺少周期"),
        ("DELETE FROM klines WHERE period='5m'", "缺少周期"),
        ("DELETE FROM klines WHERE period='30m'", "缺少周期"),
        ("UPDATE klines SET global_index = 0 WHERE period='3m' AND end_global_index=2", "global_index 存储类型应为 null"),
        ("UPDATE klines SET global_index = NULL WHERE period='1m' AND end_global_index=0", "global_index 存储类型应为 integer"),
        ("UPDATE klines SET global_index = 99 WHERE period='1m' AND end_global_index=0", "1m index 在位置 0 不连续"),
        ("UPDATE klines SET high = 5.0 WHERE period='1m' AND global_index=0", "OHLC"),
        (
            "UPDATE klines SET open = 'bad' WHERE period='1m' AND global_index=0",
            "价格列 open 类型非法",
        ),
    ]
    for sql, expected_match in cases:
        _mutate_sqlite_in_zip(src_zip, bad_zip, lambda c, q=sql: c.execute(q))
        with pytest.raises(TrainingSetValidationError, match=expected_match):
            validate_training_set_zip(bad_zip)


def test_validate_rejects_bad_end_global_index_and_coverage_lower_bounds(tmp_path: Path) -> None:
    meta = build_valid_training_set_zip(tmp_path)
    src_zip = tmp_path / meta["relative_path"]
    bad_zip = tmp_path / "mut" / meta["relative_path"]
    bad_zip.parent.mkdir()

    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute("UPDATE klines SET end_global_index = 58 WHERE period='60m'"),
    )
    with pytest.raises(TrainingSetValidationError, match="end_global_index 失配"):
        validate_training_set_zip(bad_zip)

    # Violate close-labelled coverage lower bound: 15m[0]=1756691100 (09:45:00),
    # 15m[1] mutated to 1756691101 (09:45:01) & end_global_index=14 => expected_end=14, lower=15 > 14
    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute(
            "UPDATE klines SET datetime = 1756691101, end_global_index = 14 "
            "WHERE period='15m' AND end_global_index=29"
        ),
    )
    with pytest.raises(TrainingSetValidationError, match="覆盖下界越界"):
        validate_training_set_zip(bad_zip)

    _mutate_sqlite_in_zip(
        src_zip,
        bad_zip,
        lambda c: c.execute("UPDATE klines SET datetime = 1756742400 WHERE period='daily'"),
    )
    with pytest.raises(TrainingSetValidationError, match="覆盖下界越界"):
        validate_training_set_zip(bad_zip)


def test_validate_rejects_zip_cd_overlap_and_cd_nul_name_truncation(tmp_path: Path) -> None:
    meta = build_valid_training_set_zip(tmp_path, stock_code="000001.SZ")
    valid_zip = tmp_path / meta["relative_path"]
    with zipfile.ZipFile(valid_zip, "r") as zf:
        db_name = zf.namelist()[0]
        db_bytes = zf.read(db_name)

    comp = zlib.compressobj(zlib.Z_DEFAULT_COMPRESSION, zlib.DEFLATED, -zlib.MAX_WBITS)
    comp_bytes = comp.compress(db_bytes) + comp.flush()
    crc = zlib.crc32(db_bytes) & 0xFFFFFFFF
    name_b = db_name.encode("utf-8")

    overlap_csize = len(comp_bytes) + 4
    overlap_zip = _pack_raw_zip(
        header_names=(name_b, name_b), comp_payload=comp_bytes,
        comp_size=overlap_csize, declared_size=len(db_bytes), declared_crc=crc, flags=0,
    )
    with pytest.raises(TrainingSetValidationError, match="中央目录重叠"):
        validate_training_set_bytes(overlap_zip, valid_zip.name)

    nul_zip = _pack_raw_zip(
        header_names=(name_b, name_b + b"\x00evil"), comp_payload=comp_bytes,
        comp_size=len(comp_bytes), declared_size=len(db_bytes), declared_crc=crc,
    )
    with zipfile.ZipFile(io.BytesIO(nul_zip), "r") as zf_check:
        assert zf_check.infolist()[0].filename == db_name
    with pytest.raises(TrainingSetValidationError, match="NUL"):
        validate_training_set_bytes(nul_zip, valid_zip.name)

    bad_utf8_zip = _pack_raw_zip(
        header_names=(name_b, b"\xff\xfe.db"),
        comp_payload=comp_bytes,
        comp_size=len(comp_bytes),
        declared_size=len(db_bytes),
        declared_crc=crc,
    )
    with pytest.raises(TrainingSetValidationError, match="损坏"):
        validate_training_set_bytes(bad_utf8_zip, valid_zip.name)


def test_validate_catches_zlib_error_and_period_end_overflow(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    meta = build_valid_training_set_zip(tmp_path, stock_code="000001.SZ")
    valid_zip = tmp_path / meta["relative_path"]
    raw_bytes = valid_zip.read_bytes()

    with zipfile.ZipFile(io.BytesIO(raw_bytes), "r") as zf:
        info = zf.infolist()[0]
        db_name = info.filename
    comp_corrupt = b"\x78\x9c" + b"\xff" * 16
    corrupt_zip = _build_raw_deflate_zip(
        db_name,
        comp_corrupt,
        declared_size=info.file_size,
        declared_crc=info.CRC,
    )
    with pytest.raises(TrainingSetValidationError, match="ZIP 条目损坏"):
        validate_training_set_bytes(corrupt_zip, valid_zip.name)

    def _overflow_pe(_dt: Any, _period: Any) -> int:
        raise OverflowError("timestamp out of platform range")

    monkeypatch.setattr(tsv, "period_end", _overflow_pe)
    with pytest.raises(TrainingSetValidationError, match="period_end"):
        validate_training_set_bytes(raw_bytes, valid_zip.name)


def _backend_local_modules() -> set[str]:
    return {p.stem for p in BACKEND_DIR.glob("*.py") if p.stem != "__init__"}


def _record_import_node(
    node: ast.AST,
    backend_mods: set[str],
    deps: set[str],
    private_edges: list[tuple[str, str]],
) -> None:
    if isinstance(node, ast.Import):
        for alias in node.names:
            top = alias.name.split(".")[0]
            if top in backend_mods:
                deps.add(top)
        return
    if not (isinstance(node, ast.ImportFrom) and node.level == 0 and node.module):
        return
    top = node.module.split(".")[0]
    if top not in backend_mods:
        return
    deps.add(top)
    private_edges.extend(
        (top, alias.name) for alias in node.names if alias.name.startswith("_")
    )


def _collect_local_imports(
    path: Path, backend_mods: set[str]
) -> tuple[set[str], list[tuple[str, str]]]:
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    deps: set[str] = set()
    private_edges: list[tuple[str, str]] = []
    for node in ast.walk(tree):
        _record_import_node(node, backend_mods, deps, private_edges)
    return deps, private_edges


def test_p3_module_graph_acyclic_and_no_private_coupling() -> None:
    """Guard 6-tier P3 production DAG, fan-out ceilings, private coupling, and test independence."""
    backend_mods = _backend_local_modules()
    for mod, tier in _P3_MODULE_TIERS.items():
        deps, private_edges = _collect_local_imports(BACKEND_DIR / f"{mod}.py", backend_mods)
        assert not private_edges, f"{mod} has cross-module private imports: {private_edges}"
        for dep in deps:
            if dep in _P3_MODULE_TIERS:
                assert _P3_MODULE_TIERS[dep] < tier, (
                    f"P3 DAG violation: {mod} (T{tier}) imports {dep} (T{_P3_MODULE_TIERS[dep]})"
                )
        fanout_cap = 10 if mod == "qmt_pilot" else 6
        assert len(deps) <= fanout_cap, f"{mod} fan-out {len(deps)} > {fanout_cap}: {sorted(deps)}"
        if mod == "qmt_pilot":
            assert "publish_manifest" not in deps and "training_set_validate" not in deps

    # Also ensure test_qmt_pilot <-> test_publish_bundle has zero direct cross-imports
    pilot_test_src = (BACKEND_DIR / "tests" / "test_qmt_pilot.py").read_text(encoding="utf-8")
    bundle_test_src = (BACKEND_DIR / "tests" / "test_publish_bundle.py").read_text(encoding="utf-8")
    assert "test_publish_bundle" not in pilot_test_src
    assert "test_qmt_pilot" not in bundle_test_src


def test_p3_public_facade_api_parity() -> None:
    """Lock backward-compatible public symbols and critical monkeypatch hooks."""
    for removed in (
        "MANIFEST_FILENAME",
        "MANIFEST_FORMAT_VERSION",
        "PILOT_LOCK_FILENAME",
        "PILOT_COMMIT_FILENAME",
        "MAX_BUNDLE_MEMBERS",
        "MAX_BUNDLE_TOTAL_BYTES",
        "MAX_MANIFEST_BYTES",
        "TAR_STREAM_OVERHEAD_BYTES",
    ):
        assert not hasattr(tsv, removed), f"{removed} leaked back onto training_set_validate"

    expected_facade: dict[Any, tuple[str, ...]] = {
        tsv: (
            "MAX_DB_UNCOMPRESSED_BYTES", "MAX_ZIP_BYTES", "ExpectedTrainingSetSpec",
            "TrainingSetValidationError", "ValidatedTrainingSet", "parse_zip_filename",
            "read_regular_file_bytes", "read_regular_under_fd",
            "validate_training_set_bytes", "validate_training_set_zip",
        ),
        publish_manifest: (
            "MANIFEST_FILENAME", "MANIFEST_FORMAT_VERSION", "MANIFEST_VERSION",
            "PILOT_COMMIT_FILENAME", "PILOT_LOCK_FILENAME", "MAX_BUNDLE_MEMBERS",
            "MAX_BUNDLE_TOTAL_BYTES", "MAX_MANIFEST_BYTES", "TAR_STREAM_OVERHEAD_BYTES",
            "ManifestItem", "PublishConflictError", "PublishImportError",
            "PublishLockBusyError", "PublishManifestError", "PublishUnknownCommitError",
            "build_manifest", "parse_manifest_dict", "validate_bundle_id",
        ),
        publish_export: (
            "MANIFEST_FILENAME", "PublishExportError", "ExportResult",
            "export_publish_bundle", "main",
        ),
        publish_import: (
            "IMPORT_LOCK_FILENAME", "INCOMING_DIR_NAME", "MANIFEST_VERSION", "ManifestItem",
            "PublishConflictError", "PublishImportError", "PublishImportResult",
            "PublishLockBusyError", "PublishUnknownCommitError", "_BoundedReadStream",
            "import_publish_bundle", "main",
        ),
        qmt_pilot: (
            "DEFAULT_FLOORS", "DEFAULT_TARGET", "MARKET_ORDER", "REPORT_FILENAME",
            "VERDICT_EXIT_CODES", "PilotOptions", "PilotRunResult", "PilotVerdictError",
            "main", "parse_floors_arg", "run_pilot",
        ),
    }
    for mod, names in expected_facade.items():
        for name in names:
            assert hasattr(mod, name), f"{mod.__name__} missing public attribute {name}"

    assert publish_import._BoundedReadStream is publish_import_stage.BoundedReadStream
    assert hasattr(qmt_pilot_db, "verify_business_catalog_fingerprint")
    import qmt_pilot_report

    hints = typing.get_type_hints(qmt_pilot.PilotOptions.__init__)
    assert "fs_type_probe" in hints and "floors" in hints
    assert [f.name for f in dataclasses.fields(qmt_pilot.PilotOptions)] == [
        f.name for f in dataclasses.fields(qmt_pilot_report.PilotOptions)
    ]
