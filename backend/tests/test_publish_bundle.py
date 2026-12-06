# backend/tests/test_publish_bundle.py
"""Offline CI-safe tests for ``publish_export`` and ``publish_import``."""
from __future__ import annotations

import asyncio
import gzip
import io
import json
import os
from pathlib import Path
import re
import tarfile
import threading
from typing import Any

import pytest

from generate_training_sets import SCHEMA_VERSION
import publish_export
from publish_export import MANIFEST_FILENAME, PublishExportError, export_publish_bundle
import publish_import
from publish_import import (
    INCOMING_DIR_NAME,
    PublishConflictError,
    PublishImportError,
    PublishLockBusyError,
    PublishUnknownCommitError,
    import_publish_bundle,
)
from publish_manifest import TAR_STREAM_OVERHEAD_BYTES
from qmt_fsroot import encode_json
from qmt_pilot_db import CONTRACT_VERSION
from training_set_validate import validate_training_set_zip

from tests.p3_test_helpers import (
    FakeProdConn,
    FakeProdStore,
    build_valid_training_set_zip,
    write_pilot_success_dir,
)

_PG_REL_PATH_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$", re.ASCII)


def _setup_bundle_target(
    tmp_path: Path,
    *,
    name: str = "target",
    bundle_id: str = "b-import",
    as_dir: bool = False,
) -> tuple[Path, list[dict[str, Any]], Path]:
    pilot_dir = tmp_path / "pilot"
    items = write_pilot_success_dir(pilot_dir)
    bundle_path = tmp_path / ("bundle_dir" if as_dir else "bundle.tar.gz")
    export_publish_bundle(pilot_dir, bundle_path, bundle_id=bundle_id)
    target_dir = tmp_path / name
    target_dir.mkdir(parents=True, exist_ok=True)
    return bundle_path, items, target_dir


def _make_custom_targz(path: Path, entries: list[tuple[tarfile.TarInfo, bytes]]) -> None:
    with tarfile.open(path, "w:gz") as tf:
        for info, payload in entries:
            tf.addfile(info, io.BytesIO(payload))


@pytest.mark.parametrize(
    ("overrides", "write_commit_marker"),
    [
        (
            {"verdict": "SUCCESS_NON_SHIPPING", "ship_eligible": False, "threshold_override": True},
            True,
        ),
        (
            {
                "verdict": "SUCCESS_UNVERIFIED_SOURCE",
                "ship_eligible": False,
                "source_verification": "partial",
            },
            True,
        ),
        ({"verdict": "RUNNING", "ship_eligible": False}, True),
        ({"verdict": "FAIL_POOL_EXHAUSTED", "ship_eligible": False}, True),
        ({"contract_version": "1.17"}, True),
        ({"verdict": "SUCCESS_NON_SHIPPING", "ship_eligible": True}, True),
        ({"verdict": "SUCCESS", "ship_eligible": False}, True),
        ({"verdict": "SUCCESS", "ship_eligible": True, "threshold_override": True}, True),
        ({"verdict": "SUCCESS", "ship_eligible": True, "source_verification": "partial"}, True),
        ({"verdict": "SUCCESS", "ship_eligible": True}, False),
    ],
)
def test_publish_export_rejects_non_shipping_reports(
    tmp_path: Path, overrides: dict[str, Any], write_commit_marker: bool
) -> None:
    pilot_dir = tmp_path / "pilot"
    write_pilot_success_dir(
        pilot_dir, write_commit_marker=write_commit_marker, report_overrides=overrides
    )
    out_bundle = tmp_path / "bundle.tar.gz"
    with pytest.raises(PublishExportError):
        export_publish_bundle(pilot_dir, out_bundle)
    assert not out_bundle.exists()


def test_publish_export_dir_and_targz_immutable(tmp_path: Path) -> None:
    pilot_dir = tmp_path / "pilot"
    write_pilot_success_dir(pilot_dir)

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
    assert res_tar.item_count == 2 and out_tar.is_file()
    with tarfile.open(out_tar, "r:gz") as tf:
        assert tf.getnames()[-1] == MANIFEST_FILENAME
    with pytest.raises(PublishExportError, match="已存在"):
        export_publish_bundle(pilot_dir, out_tar, bundle_id="b-tar-1")


def test_publish_export_enforces_total_byte_cap(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pilot_dir = tmp_path / "pilot"
    items = write_pilot_success_dir(pilot_dir)
    monkeypatch.setattr(publish_export, "MAX_BUNDLE_TOTAL_BYTES", items[0]["size_bytes"])
    with pytest.raises(PublishExportError, match="总字节数超限"):
        export_publish_bundle(pilot_dir, tmp_path / "too_big.tar.gz")


def _chmod_pilot_tree(
    files: list[Path], dirs: list[Path], *, file_mode: int, dir_mode: int
) -> None:
    for path in files:
        path.chmod(file_mode)
    for directory in dirs:
        directory.chmod(dir_mode)


def test_publish_export_succeeds_on_readonly_pilot_directory(tmp_path: Path) -> None:
    pilot_dir = tmp_path / "ro_pilot"
    write_pilot_success_dir(pilot_dir)
    all_files = [p for p in pilot_dir.rglob("*") if p.is_file()]
    all_dirs = [pilot_dir, *(p for p in pilot_dir.rglob("*") if p.is_dir())]
    _chmod_pilot_tree(all_files, list(reversed(all_dirs)), file_mode=0o444, dir_mode=0o555)
    try:
        out_tgz = tmp_path / "ro_bundle.tar.gz"
        res = export_publish_bundle(pilot_dir, out_tgz, bundle_id="b-ro")
        assert res.item_count == 2
        assert out_tgz.is_file()
    finally:
        _chmod_pilot_tree(all_files, all_dirs, file_mode=0o644, dir_mode=0o755)


def test_publish_import_happy_path_relative_file_path_and_replay(tmp_path: Path) -> None:
    pilot_dir = tmp_path / "pilot"
    items = write_pilot_success_dir(pilot_dir)
    bundle_dir = tmp_path / "bundle_dir"
    bundle_tgz = tmp_path / "bundle.tar.gz"
    export_publish_bundle(pilot_dir, bundle_dir, bundle_id="b-dir")
    export_publish_bundle(pilot_dir, bundle_tgz, bundle_id="b-tgz")

    target_dir = tmp_path / "target_dir"
    target_dir.mkdir()
    store = FakeProdStore()

    res = asyncio.run(import_publish_bundle(bundle_tgz, target_dir, conn=FakeProdConn(store)))
    assert res.inserted == 2 and res.replayed == 0
    assert not store.lock_held
    assert not (target_dir / INCOMING_DIR_NAME).exists()

    for row in store.rows.values():
        assert _PG_REL_PATH_RE.fullmatch(row["file_path"])
        assert "/" not in row["file_path"]
        assert (target_dir / row["file_path"]).is_file()

    res_replay = asyncio.run(
        import_publish_bundle(bundle_dir, target_dir, conn=FakeProdConn(store))
    )
    assert res_replay.inserted == 0 and res_replay.replayed == len(items)

    (target_dir / items[0]["relative_path"]).write_bytes(b"corrupted")
    with pytest.raises(PublishConflictError, match="重放校验失败"):
        asyncio.run(import_publish_bundle(bundle_dir, target_dir, conn=FakeProdConn(store)))


def test_publish_import_rejects_hostile_targz_and_bad_contract_version(tmp_path: Path) -> None:
    pilot_dir = tmp_path / "pilot"
    items = write_pilot_success_dir(pilot_dir)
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
    store = FakeProdStore()

    tar_sym = tmp_path / "sym.tar.gz"
    sym = tarfile.TarInfo(name="evil.zip")
    sym.type = tarfile.SYMTYPE
    sym.linkname = "/etc/passwd"
    _make_custom_targz(tar_sym, [(sym, b"")])
    with pytest.raises(PublishImportError, match="非普通文件"):
        asyncio.run(import_publish_bundle(tar_sym, target_dir, conn=FakeProdConn(store)))

    tar_trav = tmp_path / "trav.tar.gz"
    trav = tarfile.TarInfo(name="../escape.zip")
    trav.type = tarfile.REGTYPE
    trav.size = 4
    _make_custom_targz(tar_trav, [(trav, b"evil")])
    with pytest.raises(PublishImportError, match="非法路径条目"):
        asyncio.run(import_publish_bundle(tar_trav, target_dir, conn=FakeProdConn(store)))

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
        asyncio.run(import_publish_bundle(tar_dup, target_dir, conn=FakeProdConn(store)))

    tar_cv = tmp_path / "cv.tar.gz"
    bad_m_bytes = json.dumps(dict(good_manifest, contract_version="1.17")).encode()
    mi2 = tarfile.TarInfo(name=MANIFEST_FILENAME)
    mi2.type = tarfile.REGTYPE
    mi2.size = len(bad_m_bytes)
    _make_custom_targz(tar_cv, [(ti1, zip_bytes), (mi2, bad_m_bytes)])
    with pytest.raises(PublishImportError, match="contract_version"):
        asyncio.run(import_publish_bundle(tar_cv, target_dir, conn=FakeProdConn(store)))
    assert not list(target_dir.glob("*.zip"))


def test_publish_v3_manifest_emits_contract_1_18_and_rejects_v2_bundle_and_manifest(
    tmp_path: Path,
) -> None:
    import hashlib
    import sqlite3
    import zipfile
    import zlib
    from publish_manifest import PublishManifestError, parse_manifest_dict

    assert SCHEMA_VERSION == 3
    assert CONTRACT_VERSION == "1.19"
    pilot_dir = tmp_path / "pilot_v3"
    items = write_pilot_success_dir(pilot_dir)
    bundle_dir = tmp_path / "bundle_v3"
    export_publish_bundle(pilot_dir, bundle_dir, bundle_id="b-v3-119")
    manifest = json.loads((bundle_dir / MANIFEST_FILENAME).read_text(encoding="utf-8"))
    assert manifest["contract_version"] == "1.19"
    assert manifest["schema_version"] == 3
    assert all(it["schema_version"] == 3 for it in manifest["items"])

    bad_hdr = dict(manifest, schema_version=2)
    with pytest.raises(PublishManifestError, match="schema_version"):
        parse_manifest_dict(bad_hdr)

    bad_item = json.loads(json.dumps(manifest))
    bad_item["items"][0]["schema_version"] = 2
    with pytest.raises(PublishManifestError, match="schema_version"):
        parse_manifest_dict(bad_item)

    # Swapping in a v2 (PRAGMA user_version=2) ZIP even with a schema_version=3 manifest header/item must fail
    src_zip = pilot_dir / items[0]["relative_path"]
    v2_zip = tmp_path / items[0]["relative_path"]
    with zipfile.ZipFile(src_zip, "r") as zf:
        db_name = zf.namelist()[0]
        db_bytes = zf.read(db_name)
    tmp_db = tmp_path / db_name
    tmp_db.write_bytes(db_bytes)
    c = sqlite3.connect(tmp_db)
    try:
        c.execute("PRAGMA user_version = 2")
        c.commit()
    finally:
        c.close()
    with zipfile.ZipFile(v2_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(db_name, tmp_db.read_bytes())
    v2_bytes = v2_zip.read_bytes()
    v2_manifest = {
        "format_version": 1,
        "contract_version": "1.19",
        "schema_version": 3,
        "bundle_id": "swapped-v2",
        "created_at": "2026-12-05T00:00:00Z",
        "items": [
            {
                "stock_code": items[0]["stock_code"],
                "stock_name": items[0]["stock_name"],
                "start_datetime": items[0]["start_datetime"],
                "end_datetime": items[0]["end_datetime"],
                "schema_version": 3,
                "content_hash": format(zlib.crc32(v2_bytes) & 0xFFFFFFFF, "08x"),
                "relative_path": v2_zip.name,
                "sha256": hashlib.sha256(v2_bytes).hexdigest(),
                "bytes": len(v2_bytes),
            }
        ],
    }
    tar_v2 = tmp_path / "v2_swapped.tar.gz"
    ti_z = tarfile.TarInfo(name=v2_zip.name)
    ti_z.type = tarfile.REGTYPE
    ti_z.size = len(v2_bytes)
    m_v2_bytes = json.dumps(v2_manifest).encode()
    ti_m = tarfile.TarInfo(name=MANIFEST_FILENAME)
    ti_m.type = tarfile.REGTYPE
    ti_m.size = len(m_v2_bytes)
    _make_custom_targz(tar_v2, [(ti_z, v2_bytes), (ti_m, m_v2_bytes)])
    target_dir = tmp_path / "target_v3"
    target_dir.mkdir()
    store = FakeProdStore()
    with pytest.raises(PublishImportError, match="user_version"):
        asyncio.run(import_publish_bundle(tar_v2, target_dir, conn=FakeProdConn(store)))


def test_publish_import_orphan_adoption_conflict_and_rollback(tmp_path: Path) -> None:
    bundle_dir, items, target_dir = _setup_bundle_target(
        tmp_path, bundle_id="b-orphan", as_dir=True
    )
    item0, item1 = items[0], items[1]

    (target_dir / item1["relative_path"]).write_bytes(b"conflicting-bytes")
    store_conflict = FakeProdStore()
    with pytest.raises(PublishConflictError, match="拒绝覆盖"):
        asyncio.run(
            import_publish_bundle(bundle_dir, target_dir, conn=FakeProdConn(store_conflict))
        )
    assert not (target_dir / item0["relative_path"]).exists()
    assert (target_dir / item1["relative_path"]).read_bytes() == b"conflicting-bytes"
    assert not store_conflict.rows
    (target_dir / item1["relative_path"]).unlink()

    (target_dir / item0["relative_path"]).write_bytes(
        (bundle_dir / item0["relative_path"]).read_bytes()
    )
    store_fail_insert = FakeProdStore(fail_on_insert=True)
    with pytest.raises(RuntimeError, match="simulated DB insert error"):
        asyncio.run(
            import_publish_bundle(bundle_dir, target_dir, conn=FakeProdConn(store_fail_insert))
        )
    assert (target_dir / item0["relative_path"]).exists(), "orphan must NOT be deleted on rollback"
    assert not (target_dir / item1["relative_path"]).exists(), (
        "item1 must never be placed when INSERT fails before placement"
    )
    assert not store_fail_insert.lock_held


def test_publish_import_unknown_commit_reconciliation_all_cases(tmp_path: Path) -> None:
    bundle_tgz, items, target_a = _setup_bundle_target(
        tmp_path, name="target_a", bundle_id="b-recon"
    )
    item0, item1 = items[0], items[1]

    store_a = FakeProdStore(commit_mode="committed_then_err")

    async def _recon_a() -> FakeProdConn:
        return FakeProdConn(store_a)

    res_a = asyncio.run(
        import_publish_bundle(
            bundle_tgz, target_a, conn=FakeProdConn(store_a), reconnect_factory=_recon_a
        )
    )
    assert res_a.reconciled_after_commit_error is True and res_a.inserted == 2
    assert (target_a / item0["relative_path"]).is_file()
    assert (target_a / item1["relative_path"]).is_file()
    assert not store_a.lock_held

    target_b = tmp_path / "target_b"
    target_b.mkdir()
    (target_b / item0["relative_path"]).write_bytes(
        (tmp_path / "pilot" / item0["relative_path"]).read_bytes()
    )
    store_b = FakeProdStore(commit_mode="dropped_then_err")

    async def _recon_b() -> FakeProdConn:
        return FakeProdConn(store_b)

    with pytest.raises(ConnectionResetError, match="before server COMMIT"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz, target_b, conn=FakeProdConn(store_b), reconnect_factory=_recon_b
            )
        )
    assert (target_b / item0["relative_path"]).is_file()
    assert (target_b / item1["relative_path"]).is_file()
    assert not store_b.lock_held

    store_b.commit_mode = "ok"
    res_b_retry = asyncio.run(
        import_publish_bundle(bundle_tgz, target_b, conn=FakeProdConn(store_b))
    )
    assert res_b_retry.inserted == 2
    assert set(res_b_retry.adopted_orphans) == {item0["relative_path"], item1["relative_path"]}

    target_c = tmp_path / "target_c"
    target_c.mkdir()
    store_c = FakeProdStore(commit_mode="committed_then_err")

    async def _recon_fail() -> FakeProdConn:
        raise OSError("DB unreachable during reconciliation")

    with pytest.raises(PublishUnknownCommitError, match="已保留 2 个新文件"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz, target_c, conn=FakeProdConn(store_c), reconnect_factory=_recon_fail
            )
        )
    assert (target_c / item0["relative_path"]).exists()
    assert (target_c / item1["relative_path"]).exists()
    assert not store_c.lock_held


def test_publish_import_fails_closed_when_b2_lock_busy(tmp_path: Path) -> None:
    bundle_dir, _, target_dir = _setup_bundle_target(tmp_path, bundle_id="b-lock", as_dir=True)
    store = FakeProdStore(lock_held=True)
    with pytest.raises(PublishLockBusyError, match="B2_GENERATION_LOCK_KEY"):
        asyncio.run(import_publish_bundle(bundle_dir, target_dir, conn=FakeProdConn(store)))
    assert not list(target_dir.glob("*.zip"))
    assert not (target_dir / INCOMING_DIR_NAME).exists()


def test_publish_import_directory_rejects_hardlinks_and_unsorted_items(tmp_path: Path) -> None:
    bundle_dir, items, target1 = _setup_bundle_target(
        tmp_path, name="t1", bundle_id="b-dir-checks", as_dir=True
    )

    hardlink_dir = tmp_path / "bundle_hardlink"
    hardlink_dir.mkdir()
    os.link(bundle_dir / items[0]["relative_path"], hardlink_dir / items[0]["relative_path"])
    (hardlink_dir / items[1]["relative_path"]).write_bytes(
        (bundle_dir / items[1]["relative_path"]).read_bytes()
    )
    (hardlink_dir / MANIFEST_FILENAME).write_text(
        (bundle_dir / MANIFEST_FILENAME).read_text(encoding="utf-8"), encoding="utf-8"
    )
    with pytest.raises(PublishImportError, match="硬链接"):
        asyncio.run(
            import_publish_bundle(hardlink_dir, target1, conn=FakeProdConn(FakeProdStore()))
        )

    unsorted_dir = tmp_path / "bundle_unsorted"
    unsorted_dir.mkdir()
    for it in items:
        (unsorted_dir / it["relative_path"]).write_bytes(
            (bundle_dir / it["relative_path"]).read_bytes()
        )
    manifest = json.loads((bundle_dir / MANIFEST_FILENAME).read_text(encoding="utf-8"))
    manifest["items"] = list(reversed(manifest["items"]))
    (unsorted_dir / MANIFEST_FILENAME).write_text(json.dumps(manifest), encoding="utf-8")
    target2 = tmp_path / "t2"
    target2.mkdir()
    with pytest.raises(PublishImportError, match="严格升序"):
        asyncio.run(
            import_publish_bundle(unsorted_dir, target2, conn=FakeProdConn(FakeProdStore()))
        )


def test_publish_import_replay_preserves_leases_and_rejects_multiowner_path(tmp_path: Path) -> None:
    bundle_dir, items, target_dir = _setup_bundle_target(tmp_path, bundle_id="b-lease", as_dir=True)
    for it in items:
        (target_dir / it["relative_path"]).write_bytes(
            (bundle_dir / it["relative_path"]).read_bytes()
        )

    store = FakeProdStore(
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
    res = asyncio.run(import_publish_bundle(bundle_dir, target_dir, conn=FakeProdConn(store)))
    assert res.inserted == 0 and res.replayed == 2
    assert store.rows[(items[0]["stock_code"], items[0]["start_datetime"])]["status"] == "reserved"
    assert (
        store.rows[(items[0]["stock_code"], items[0]["start_datetime"])]["lease_id"]
        == "lease-abc-123"
    )
    assert store.rows[(items[1]["stock_code"], items[1]["start_datetime"])]["status"] == "sent"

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
        asyncio.run(import_publish_bundle(bundle_dir, target_dir, conn=FakeProdConn(store)))


def test_publish_import_begin_failure_and_observed_fsync_on_created_and_orphan(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    bundle_dir, items, target_begin = _setup_bundle_target(
        tmp_path, name="target_begin", bundle_id="b-fsync", as_dir=True
    )
    store_begin = FakeProdStore(fail_on_begin=True)
    with pytest.raises(RuntimeError, match="BEGIN error"):
        asyncio.run(
            import_publish_bundle(bundle_dir, target_begin, conn=FakeProdConn(store_begin))
        )
    assert not list(target_begin.glob("*.zip"))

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

    def _spy_open_probe(dir_fd: int, rel_path: str, **kwargs: Any) -> tuple[int, Any]:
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
        import_publish_bundle(bundle_dir, target_ok, conn=FakeProdConn(FakeProdStore()))
    )
    assert res.adopted_orphans == (items[0]["relative_path"],)
    assert res.newly_created_files == (items[1]["relative_path"],)
    assert not active_probe_fds
    assert synced_during_lifetime == {items[0]["relative_path"], items[1]["relative_path"]}
    target_dir_st = target_ok.stat()
    assert (target_dir_st.st_dev, target_dir_st.st_ino) in fsynced_inodes


def test_publish_import_unknown_commit_handoff_lock_and_no_env_fallback(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    bundle_tgz, items, target_lock = _setup_bundle_target(
        tmp_path, name="target_lock", bundle_id="b-recon-edge"
    )
    lock_states_at_recon_fetch: list[bool] = []

    async def _spy_recon_fetch(conn: FakeProdConn, sql: str, _rows: list[dict[str, Any]]) -> None:
        if not conn.is_in_transaction() and "file_path = ANY" not in sql:
            lock_states_at_recon_fetch.append(conn.store.lock_held)

    store_lock = FakeProdStore(commit_mode="dropped_then_err", on_after_fetch=_spy_recon_fetch)

    async def _recon_conn() -> FakeProdConn:
        return FakeProdConn(store_lock)

    with pytest.raises(ConnectionResetError, match="before server COMMIT"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz,
                target_lock,
                conn=FakeProdConn(store_lock),
                reconnect_factory=_recon_conn,
            )
        )
    assert lock_states_at_recon_fetch == [True]
    assert not store_lock.lock_held
    assert (target_lock / items[0]["relative_path"]).is_file()
    assert (target_lock / items[1]["relative_path"]).is_file()

    monkeypatch.setenv("DATABASE_URL", "postgresql://wrong:pw@127.0.0.1:5432/wrongdb")
    target_env = tmp_path / "target_env"
    target_env.mkdir()
    store_env = FakeProdStore(commit_mode="dropped_then_err")
    with pytest.raises(PublishUnknownCommitError, match="缺少用于对账重连的 DSN"):
        asyncio.run(import_publish_bundle(bundle_tgz, target_env, conn=FakeProdConn(store_env)))
    assert (target_env / items[0]["relative_path"]).exists()
    assert (target_env / items[1]["relative_path"]).exists()


def _assert_unknown_commit_conflict_retains_files(
    bundle_tgz: Path,
    target_dir: Path,
    items: list[dict[str, Any]],
    primary_store: FakeProdStore,
    recon_store: FakeProdStore,
    match: str,
) -> None:
    target_dir.mkdir()

    async def _recon() -> FakeProdConn:
        return FakeProdConn(recon_store)

    with pytest.raises(PublishUnknownCommitError, match=match):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz, target_dir, conn=FakeProdConn(primary_store), reconnect_factory=_recon
            )
        )
    assert (target_dir / items[0]["relative_path"]).exists()
    assert (target_dir / items[1]["relative_path"]).exists()
    assert not recon_store.lock_held
    assert not primary_store.lock_held


def test_publish_import_unknown_commit_rejects_partial_two_db_standby_and_lagging(
    tmp_path: Path,
) -> None:
    bundle_tgz, items, _ = _setup_bundle_target(tmp_path, name="unused", bundle_id="b-recon-neg")

    store_split = FakeProdStore(commit_mode="partial_then_err")
    _assert_unknown_commit_conflict_retains_files(
        bundle_tgz, tmp_path / "target_split", items, store_split, store_split,
        r"COMMIT 对账状态冲突 .*matched=1/2",
    )

    # Case 4: identity mismatch across different PG clusters/DBs
    _assert_unknown_commit_conflict_retains_files(
        bundle_tgz, tmp_path / "target_two_db", items,
        FakeProdStore(commit_mode="committed_then_err", db_identity="pg-prod-a"),
        FakeProdStore(db_identity="pg-wrong-b"),
        "数据库身份不匹配",
    )
    # Case 5a: same-fingerprint physical standby (pg_is_in_recovery=True)
    _assert_unknown_commit_conflict_retains_files(
        bundle_tgz, tmp_path / "target_standby", items,
        FakeProdStore(commit_mode="committed_then_err", db_identity="shared-cluster-id"),
        FakeProdStore(db_identity="shared-cluster-id", in_recovery=True, wal_lsn_seq=500),
        "只读恢复备库",
    )
    # Case 5b: lagging clone (WAL LSN < tx_lsn)
    _assert_unknown_commit_conflict_retains_files(
        bundle_tgz, tmp_path / "target_stale", items,
        FakeProdStore(
            commit_mode="committed_then_err", db_identity="shared-cluster-id", wal_lsn_seq=200
        ),
        FakeProdStore(db_identity="shared-cluster-id", in_recovery=False, wal_lsn_seq=50),
        "WAL LSN 落后",
    )


def test_publish_import_single_tx_ownership_and_in_tx_rejection(tmp_path: Path) -> None:
    bundle_dir, items, target_in_tx = _setup_bundle_target(
        tmp_path, name="target_in_tx", bundle_id="b-tx", as_dir=True
    )
    store_in_tx = FakeProdStore()
    with pytest.raises(PublishImportError, match="未提交事务"):
        asyncio.run(
            import_publish_bundle(
                bundle_dir, target_in_tx, conn=FakeProdConn(store_in_tx, in_tx=True)
            )
        )
    assert not store_in_tx.lock_held
    assert not list(target_in_tx.glob("*.zip"))

    target_ok = tmp_path / "target_ok"
    target_ok.mkdir()
    conn_ok = FakeProdConn(FakeProdStore())
    asyncio.run(import_publish_bundle(bundle_dir, target_ok, conn=conn_ok))
    assert conn_ok.fetch_tx_ids == [1] and conn_ok.execute_tx_ids == [1, 1]
    assert conn_ok.active_tx is not None and conn_ok.active_tx.committed is True

    # Preflight conflict rolls back tx before placing item0
    target_stepd = tmp_path / "target_stepd"
    target_stepd.mkdir()
    (target_stepd / items[1]["relative_path"]).write_bytes(b"conflict-zip")
    conn_stepd = FakeProdConn(FakeProdStore())
    with pytest.raises(PublishConflictError, match="拒绝覆盖"):
        asyncio.run(import_publish_bundle(bundle_dir, target_stepd, conn=conn_stepd))
    assert conn_stepd.fetch_tx_ids == [1]
    assert conn_stepd.active_tx is not None and conn_stepd.active_tx.rolled_back is True
    assert not (target_stepd / items[0]["relative_path"]).exists()
    assert (target_stepd / items[1]["relative_path"]).read_bytes() == b"conflict-zip"


def test_publish_import_blocks_pax_header_bomb_before_member_yield(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pilot_dir = tmp_path / "pilot"
    items = write_pilot_success_dir(pilot_dir, codes=(("000001.SZ", "平安银行"),))
    zip_name = items[0]["relative_path"]
    zip_bytes = (pilot_dir / zip_name).read_bytes()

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

    def _spy_read(self: Any, size: int = -1) -> bytes:
        chunk = real_stream_read(self, size)
        bytes_read["n"] += len(chunk)
        return chunk

    monkeypatch.setattr(publish_import._BoundedReadStream, "read", _spy_read)

    with pytest.raises(PublishImportError, match="仅允许 USTAR 普通文件"):
        asyncio.run(import_publish_bundle(pax_tar, target_dir, conn=FakeProdConn(FakeProdStore())))
    assert bytes_read["n"] <= 1024

    bytes_read["n"] = 0
    with pytest.raises(PublishImportError, match="仅允许 USTAR 普通文件"):
        asyncio.run(import_publish_bundle(gnu_tar, target_dir, conn=FakeProdConn(FakeProdStore())))
    assert bytes_read["n"] <= 1024

    valid_tgz = tmp_path / "valid.tar.gz"
    export_publish_bundle(pilot_dir, valid_tgz, bundle_id="b-crc")
    corrupt_bytes = bytearray(valid_tgz.read_bytes())
    corrupt_bytes[-5] ^= 0xFF
    corrupt_tgz = tmp_path / "corrupt_trailer.tar.gz"
    corrupt_tgz.write_bytes(bytes(corrupt_bytes))
    with pytest.raises(PublishImportError, match="读取或解包"):
        asyncio.run(
            import_publish_bundle(corrupt_tgz, target_dir, conn=FakeProdConn(FakeProdStore()))
        )

    with gzip.open(valid_tgz, "rb") as gz:
        raw_tar = gz.read()
    non_zero_tar = raw_tar.rstrip(b"\x00")
    truncated_tgz = tmp_path / "truncated_eof.tar.gz"
    with gzip.GzipFile(truncated_tgz, "wb", mtime=0) as gz:
        gz.write(non_zero_tar + b"\x00" * ((-len(non_zero_tar)) % 512))
    with pytest.raises(PublishImportError, match="EOF"):
        asyncio.run(
            import_publish_bundle(truncated_tgz, target_dir, conn=FakeProdConn(FakeProdStore()))
        )


def test_publish_export_import_exact_byte_budget_parity(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    pilot_dir = tmp_path / "pilot"
    items = write_pilot_success_dir(pilot_dir, codes=(("000001.SZ", "平安银行"),))
    ref_res = export_publish_bundle(pilot_dir, tmp_path / "ref_dir", bundle_id="b-cap")
    exact_cap = items[0]["size_bytes"] + len(encode_json(ref_res.manifest))

    monkeypatch.setattr(publish_export, "MAX_BUNDLE_TOTAL_BYTES", exact_cap - 1)
    with pytest.raises(PublishExportError, match="总字节数超限"):
        export_publish_bundle(pilot_dir, tmp_path / "over_dir", bundle_id="b-cap")
    with pytest.raises(PublishExportError, match="总字节数超限"):
        export_publish_bundle(pilot_dir, tmp_path / "over.tar.gz", bundle_id="b-cap")

    monkeypatch.setattr(publish_export, "MAX_BUNDLE_TOTAL_BYTES", exact_cap)
    monkeypatch.setattr(publish_import, "_MAX_TAR_TOTAL_BYTES", exact_cap)
    monkeypatch.setattr(publish_import, "_TAR_STREAM_OVERHEAD_BYTES", TAR_STREAM_OVERHEAD_BYTES)

    ok_dir = tmp_path / "ok_dir"
    ok_tgz = tmp_path / "ok.tar.gz"
    export_publish_bundle(pilot_dir, ok_dir, bundle_id="b-cap")
    export_publish_bundle(pilot_dir, ok_tgz, bundle_id="b-cap")
    with tarfile.open(ok_tgz, "r:gz") as tf:
        assert all(not m.pax_headers for m in tf.getmembers())

    for tag, bundle_src in (("t_dir", ok_dir), ("t_tgz", ok_tgz)):
        target = tmp_path / tag
        target.mkdir()
        res = asyncio.run(
            import_publish_bundle(bundle_src, target, conn=FakeProdConn(FakeProdStore()))
        )
        assert res.inserted == 1


def test_import_retains_placed_files_on_tx_proof_disconnect_and_adoption(tmp_path: Path) -> None:
    bundle_tgz, items, target_dir = _setup_bundle_target(tmp_path, bundle_id="b-drop-proof")
    concurrent_blocked = {"raised": False}

    async def _drop_then_probe(conn1: FakeProdConn) -> None:
        conn1.store.on_tx_proof = None
        assert conn1.active_tx is not None
        await conn1.active_tx.rollback()
        conn1.dropped = True
        conn1.store.lock_held = False
        try:
            await import_publish_bundle(bundle_tgz, target_dir, conn=FakeProdConn(conn1.store))
        except PublishLockBusyError:
            concurrent_blocked["raised"] = True
        raise ConnectionResetError("connection dropped during tx_proof")

    store = FakeProdStore(on_tx_proof=_drop_then_probe)
    with pytest.raises(ConnectionResetError, match="during tx_proof"):
        asyncio.run(import_publish_bundle(bundle_tgz, target_dir, conn=FakeProdConn(store)))
    assert concurrent_blocked["raised"] is True
    for it in items:
        assert (target_dir / it["relative_path"]).is_file()

    retry_res = asyncio.run(import_publish_bundle(bundle_tgz, target_dir, conn=FakeProdConn(store)))
    assert retry_res.inserted == 2
    assert set(retry_res.adopted_orphans) == {it["relative_path"] for it in items}
    assert len(store.rows) == 2
    for it in items:
        assert (target_dir / it["relative_path"]).is_file()


def _run_simulated_b2_replace(
    store: FakeProdStore, target_dir: Path, b2_dir: Path, item0: dict[str, Any]
) -> tuple[dict[str, Any], bytes]:
    b2_meta = build_valid_training_set_zip(
        b2_dir,
        stock_code=item0["stock_code"],
        stock_name=item0["stock_name"],
        start_dt=item0["start_datetime"],
        end_dt=item0["end_datetime"] + 300,
    )
    b2_zip_bytes = (b2_dir / b2_meta["relative_path"]).read_bytes()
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


def test_b2_writer_and_concurrent_importer_safe_in_precommit_cleanup_window(
    tmp_path: Path,
) -> None:
    bundle_tgz, items, target_a = _setup_bundle_target(
        tmp_path, name="target_win_a", bundle_id="b-b2-win-a"
    )
    b2_dir_a = tmp_path / "b2_win_a"
    b2_dir_a.mkdir()
    win_a_state: dict[str, Any] = {"importer2_blocked": False, "b2": None}

    async def _window_a_hook(conn1: FakeProdConn) -> None:
        conn1.store.on_tx_proof = None
        assert conn1.active_tx is not None
        await conn1.active_tx.rollback()
        conn1.dropped = True
        conn1.store.lock_held = False
        try:
            await import_publish_bundle(bundle_tgz, target_a, conn=FakeProdConn(conn1.store))
        except PublishLockBusyError:
            win_a_state["importer2_blocked"] = True
        win_a_state["b2"] = _run_simulated_b2_replace(conn1.store, target_a, b2_dir_a, items[0])
        raise ConnectionResetError("connection lost in tx_proof (window A)")

    store_a = FakeProdStore(on_tx_proof=_window_a_hook)
    with pytest.raises(ConnectionResetError, match="window A"):
        asyncio.run(import_publish_bundle(bundle_tgz, target_a, conn=FakeProdConn(store_a)))

    b2_meta_a, b2_bytes_a = win_a_state["b2"]
    assert win_a_state["importer2_blocked"] is True
    assert (target_a / b2_meta_a["relative_path"]).read_bytes() == b2_bytes_a
    assert (
        store_a.rows[(b2_meta_a["stock_code"], b2_meta_a["start_datetime"])]["content_hash"]
        == b2_meta_a["crc32"]
    )
    validate_training_set_zip(target_a / b2_meta_a["relative_path"])


def test_b2_writer_and_concurrent_importer_safe_in_reconcile_cleanup_window(
    tmp_path: Path,
) -> None:
    bundle_tgz, items, target_b = _setup_bundle_target(
        tmp_path, name="target_win_b", bundle_id="b-b2-win-b"
    )
    b2_dir_b = tmp_path / "b2_win_b"
    b2_dir_b.mkdir()
    win_b_state: dict[str, Any] = {
        "hook_fired": False,
        "importer2_blocked": False,
        "importer2_err": None,
        "b2": None,
    }

    async def _window_b_hook(conn: FakeProdConn, sql: str, rows: list[dict[str, Any]]) -> None:
        if conn.is_in_transaction() or "file_path = ANY" in sql:
            return
        assert not rows
        win_b_state["hook_fired"] = True
        conn.store.on_after_fetch = None
        conn.store.lock_held = False

        def _probe_concurrent_importer() -> None:
            try:
                asyncio.run(
                    import_publish_bundle(bundle_tgz, target_b, conn=FakeProdConn(conn.store))
                )
            except PublishLockBusyError:
                win_b_state["importer2_blocked"] = True
            except BaseException as exc:
                win_b_state["importer2_err"] = exc

        worker = threading.Thread(target=_probe_concurrent_importer)
        worker.start()
        worker.join(timeout=10.0)
        assert not worker.is_alive()
        # B2 replaces item0 without touching .publish_import.lock
        win_b_state["b2"] = _run_simulated_b2_replace(conn.store, target_b, b2_dir_b, items[0])

    store_b = FakeProdStore(commit_mode="dropped_then_err", on_after_fetch=_window_b_hook)

    async def _recon_win_b() -> FakeProdConn:
        return FakeProdConn(store_b)

    with pytest.raises(ConnectionResetError, match="before server COMMIT"):
        asyncio.run(
            import_publish_bundle(
                bundle_tgz, target_b, conn=FakeProdConn(store_b), reconnect_factory=_recon_win_b
            )
        )

    b2_meta_b, b2_bytes_b = win_b_state["b2"]
    assert win_b_state["hook_fired"] is True and win_b_state["importer2_err"] is None
    assert win_b_state["importer2_blocked"] is True
    assert (target_b / b2_meta_b["relative_path"]).read_bytes() == b2_bytes_b
    assert (
        store_b.rows[(b2_meta_b["stock_code"], b2_meta_b["start_datetime"])]["content_hash"]
        == b2_meta_b["crc32"]
    )
    validate_training_set_zip(target_b / b2_meta_b["relative_path"])


def test_stage_unlinked_bundle_file_preserves_primary_error_on_close_oserror(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import publish_import_stage

    bundle_dir, _items, target_dir = _setup_bundle_target(
        tmp_path, name="target_close_note", bundle_id="b-close-note", as_dir=True
    )
    (bundle_dir / MANIFEST_FILENAME).write_bytes(b"{" + b" " * 64 + b"}")
    monkeypatch.setattr(publish_import, "_MAX_MANIFEST_BYTES", 32)

    opened_fds: list[int] = []
    real_open_probe = publish_import_stage.open_regular_probe
    real_os_close = os.close

    def _spy_probe(
        dir_fd: int, name: str, *, flags: int = os.O_RDONLY
    ) -> tuple[int, os.stat_result]:
        fd, st = real_open_probe(dir_fd, name, flags=flags)
        opened_fds.append(fd)
        return fd, st

    def _close_with_oserror(fd: int) -> None:
        real_os_close(fd)
        if fd in opened_fds:
            opened_fds.remove(fd)
            raise OSError("simulated close error")

    monkeypatch.setattr(publish_import_stage, "open_regular_probe", _spy_probe)
    monkeypatch.setattr(os, "close", _close_with_oserror)

    with pytest.raises(PublishImportError, match="体积超限") as exc_info:
        asyncio.run(
            import_publish_bundle(bundle_dir, target_dir, conn=FakeProdConn(FakeProdStore()))
        )
    notes = getattr(exc_info.value, "__notes__", ())
    assert any("simulated close error" in note for note in notes)
