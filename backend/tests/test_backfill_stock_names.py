"""Unit and failure-mode tests for backend/scripts/backfill_stock_names.py."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sqlite3
import stat
import zipfile
import zlib

import pytest

from tests.p3_test_helpers import build_valid_training_set_zip
from training_set_validate import ExpectedTrainingSetSpec, validate_training_set_zip

from scripts import backfill_stock_names as B


def _seed_target_fixtures(target_dir: Path) -> tuple[list[B.PgRow], dict[str, str], dict[str, bytes]]:
    specs = [
        (101, "000010.SZ", "*ST美丽", 1756656000, 1759161600),
        (102, "000006.SZ", "深振业Ａ", 1756656000, 1759161600),
        (103, "000858.SZ", "五 粮 液", 1756656000, 1759161600),
    ]
    pg_rows: list[B.PgRow] = []
    mapping: dict[str, str] = {}
    old_bytes: dict[str, bytes] = {}
    for row_id, code, real_name, start_dt, end_dt in specs:
        info = build_valid_training_set_zip(
            target_dir,
            stock_code=code,
            stock_name=code,
            start_dt=start_dt,
            end_dt=end_dt,
        )
        zip_path = target_dir / info["relative_path"]
        os.chmod(zip_path, 0o644)
        old_bytes[info["relative_path"]] = zip_path.read_bytes()
        mapping[code] = real_name
        pg_rows.append(
            B.PgRow(
                id=row_id,
                stock_code=code,
                stock_name=code,
                start_datetime=start_dt,
                end_datetime=end_dt,
                schema_version=3,
                file_path=info["relative_path"],
                content_hash=info["crc32"],
            )
        )
    return pg_rows, mapping, old_bytes


def _snapshot_tree(directory: Path) -> dict[str, tuple[bytes, int]]:
    snap: dict[str, tuple[bytes, int]] = {}
    for p in sorted(directory.iterdir()):
        st = p.stat()
        snap[p.name] = (p.read_bytes(), st.st_ino)
    return snap


def _kline_counts_from_zip(zip_path: Path, db_name: str) -> dict[str, int]:
    tmp_db = zip_path.parent / f".inspect_{db_name}"
    with zipfile.ZipFile(zip_path) as zf:
        tmp_db.write_bytes(zf.read(db_name))
    try:
        with sqlite3.connect(tmp_db) as conn:
            rows = conn.execute("SELECT period, COUNT(*) FROM klines GROUP BY period").fetchall()
        return {str(k): int(v) for k, v in rows}
    finally:
        tmp_db.unlink(missing_ok=True)


# ===== 1. repack_one_zip 确定性与校验器联动 =====


@pytest.mark.parametrize(
    ("code", "real_name"),
    [
        ("000010.SZ", "*ST美丽"),
        ("000006.SZ", "深振业Ａ"),
        ("000858.SZ", "五 粮 液"),
    ],
)
def test_repack_one_zip_updates_meta_preserves_zip_and_passes_contract_validator(
    tmp_path: Path, code: str, real_name: str
) -> None:
    src_dir = tmp_path / "src"
    dst_dir = tmp_path / "dst"
    src_dir.mkdir()
    dst_dir.mkdir()
    built = build_valid_training_set_zip(src_dir, stock_code=code, stock_name=code)
    src_zip = src_dir / built["relative_path"]
    dst_zip = dst_dir / built["relative_path"]
    db_name = f"{code}_{built['start_datetime']}.db"
    counts_before = _kline_counts_from_zip(src_zip, db_name)

    item = B.repack_one_zip(
        src_zip,
        dst_zip,
        stock_code=code,
        new_stock_name=real_name,
        expected_old_crc32=built["crc32"],
        expected_old_stock_name=code,
        expected_start_datetime=built["start_datetime"],
        expected_end_datetime=built["end_datetime"],
    )

    with zipfile.ZipFile(dst_zip) as zf:
        infos = zf.infolist()
        assert len(infos) == 1
        zi = infos[0]
        assert zi.filename == db_name
        assert zi.date_time == (1980, 1, 1, 0, 0, 0)
        assert zi.compress_type == zipfile.ZIP_DEFLATED
        assert zi.external_attr == (stat.S_IFREG | 0o644) << 16

    assert stat.S_IMODE(dst_zip.stat().st_mode) == 0o644
    new_bytes = dst_zip.read_bytes()
    actual_crc = format(zlib.crc32(new_bytes) & 0xFFFFFFFF, "08x")
    assert item.new_content_hash == actual_crc
    assert item.new_content_hash != built["crc32"]
    assert _kline_counts_from_zip(dst_zip, db_name) == counts_before

    validated = validate_training_set_zip(
        dst_zip,
        expected=ExpectedTrainingSetSpec(
            stock_code=code,
            stock_name=real_name,
            start_datetime=built["start_datetime"],
            end_datetime=built["end_datetime"],
            crc32=item.new_content_hash,
            size_bytes=len(new_bytes),
        ),
    )
    assert validated.stock_name == real_name
    assert validated.kline_counts == counts_before


# ===== 2. repack_one_zip 拒绝损坏/失配/非法名输入 =====


def test_repack_one_zip_rejects_corrupt_or_mismatched_inputs(tmp_path: Path) -> None:
    src_dir = tmp_path / "src"
    dst_dir = tmp_path / "dst"
    src_dir.mkdir()
    dst_dir.mkdir()
    built = build_valid_training_set_zip(src_dir, stock_code="000001.SZ", stock_name="000001.SZ")
    src_zip = src_dir / built["relative_path"]
    dst_zip = dst_dir / built["relative_path"]

    # (a) old CRC32 mismatch
    with pytest.raises(B.BackfillError, match="CRC32"):
        B.repack_one_zip(
            src_zip, dst_zip, stock_code="000001.SZ", new_stock_name="平安银行",
            expected_old_crc32="00000000", expected_old_stock_name="000001.SZ",
            expected_start_datetime=built["start_datetime"], expected_end_datetime=built["end_datetime"],
        )
    assert not dst_zip.exists()

    # (b) invalid new stock name (C1 control char)
    with pytest.raises(B.BackfillError, match="控制字符|非法"):
        B.repack_one_zip(
            src_zip, dst_zip, stock_code="000001.SZ", new_stock_name="平安\u009b银行",
            expected_old_crc32=built["crc32"], expected_old_stock_name="000001.SZ",
            expected_start_datetime=built["start_datetime"], expected_end_datetime=built["end_datetime"],
        )
    assert not dst_zip.exists()

    # (c) expected_old_stock_name / expected_end_datetime mismatch
    with pytest.raises(B.BackfillError, match="stock_name|meta"):
        B.repack_one_zip(
            src_zip, dst_zip, stock_code="000001.SZ", new_stock_name="平安银行",
            expected_old_crc32=built["crc32"], expected_old_stock_name="WRONG",
            expected_start_datetime=built["start_datetime"], expected_end_datetime=built["end_datetime"],
        )
    with pytest.raises(B.BackfillError, match="end_datetime|meta"):
        B.repack_one_zip(
            src_zip, dst_zip, stock_code="000001.SZ", new_stock_name="平安银行",
            expected_old_crc32=built["crc32"], expected_old_stock_name="000001.SZ",
            expected_start_datetime=built["start_datetime"], expected_end_datetime=built["end_datetime"] + 1,
        )

    # (d) corrupt zip bytes
    bad_zip = tmp_path / "corrupt.zip"
    bad_zip.write_bytes(b"not a zip archive")
    bad_crc = format(zlib.crc32(b"not a zip archive") & 0xFFFFFFFF, "08x")
    with pytest.raises(B.BackfillError):
        B.repack_one_zip(
            bad_zip, dst_zip, stock_code="000001.SZ", new_stock_name="平安银行",
            expected_old_crc32=bad_crc, expected_old_stock_name="000001.SZ",
            expected_start_datetime=built["start_datetime"], expected_end_datetime=built["end_datetime"],
        )

    # (e) wrong user_version / wrong member name / multiple meta rows
    db_file = tmp_path / "tmp.db"
    with zipfile.ZipFile(src_zip) as zf:
        db_file.write_bytes(zf.read(zf.namelist()[0]))

    def _pack_custom(db_p: Path, arc: str, out_zip: Path) -> str:
        with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.write(db_p, arcname=arc)
        return format(zlib.crc32(out_zip.read_bytes()) & 0xFFFFFFFF, "08x")

    bad_member = tmp_path / "wrong_member.zip"
    mcrc = _pack_custom(db_file, "wrong.db", bad_member)
    with pytest.raises(B.BackfillError, match="成员"):
        B.repack_one_zip(
            bad_member, dst_zip, stock_code="000001.SZ", new_stock_name="平安银行",
            expected_old_crc32=mcrc, expected_old_stock_name="000001.SZ",
            expected_start_datetime=built["start_datetime"], expected_end_datetime=built["end_datetime"],
        )

    db_ver = tmp_path / "ver2.db"
    db_ver.write_bytes(db_file.read_bytes())
    with sqlite3.connect(db_ver) as c:
        c.execute("PRAGMA user_version = 2")
        c.commit()
    ver_zip = tmp_path / "ver2.zip"
    vcrc = _pack_custom(db_ver, f"000001.SZ_{built['start_datetime']}.db", ver_zip)
    with pytest.raises(B.BackfillError, match="user_version"):
        B.repack_one_zip(
            ver_zip, dst_zip, stock_code="000001.SZ", new_stock_name="平安银行",
            expected_old_crc32=vcrc, expected_old_stock_name="000001.SZ",
            expected_start_datetime=built["start_datetime"], expected_end_datetime=built["end_datetime"],
        )

    db_dup = tmp_path / "dup_meta.db"
    db_dup.write_bytes(db_file.read_bytes())
    with sqlite3.connect(db_dup) as c:
        c.execute(
            "INSERT INTO meta VALUES (?, ?, ?, ?)",
            ("000001.SZ", "000001.SZ", built["start_datetime"], built["end_datetime"]),
        )
        c.commit()
    dup_zip = tmp_path / "dup_meta.zip"
    dcrc = _pack_custom(db_dup, f"000001.SZ_{built['start_datetime']}.db", dup_zip)
    with pytest.raises(B.BackfillError, match="meta"):
        B.repack_one_zip(
            dup_zip, dst_zip, stock_code="000001.SZ", new_stock_name="平安银行",
            expected_old_crc32=dcrc, expected_old_stock_name="000001.SZ",
            expected_start_datetime=built["start_datetime"], expected_end_datetime=built["end_datetime"],
        )


# ===== 3. prepare 拒止非法 PG 行与既有 run_dir / backup_dir =====


def test_prepare_rejects_invalid_pg_rows_and_existing_run_or_backup_dir(tmp_path: Path) -> None:
    target_dir = tmp_path / "training-sets"
    target_dir.mkdir()
    rows, mapping, _ = _seed_target_fixtures(target_dir)

    dup_id = [rows[0], B.PgRow(id=rows[0].id, stock_code="000006.SZ", stock_name="000006.SZ",
                               start_datetime=rows[1].start_datetime, end_datetime=rows[1].end_datetime,
                               schema_version=3, file_path=rows[1].file_path, content_hash=rows[1].content_hash)]
    with pytest.raises(B.BackfillError, match="重复 id"):
        B.prepare_backfill(
            existing_ancestor=tmp_path,
            target_dir=target_dir,
            run_dir=tmp_path / ".backfill-tmp" / "run-bad1",
            backup_dir=tmp_path / "backups" / "bak-bad1",
            pg_rows=dup_id,
            mapping=mapping,
        )

    bad_path = [B.PgRow(id=1, stock_code="000010.SZ", stock_name="000010.SZ",
                        start_datetime=1756656000, end_datetime=1759161600,
                        schema_version=3, file_path="wrong.zip", content_hash=rows[0].content_hash)]
    with pytest.raises(B.BackfillError, match="file_path"):
        B.prepare_backfill(
            existing_ancestor=tmp_path,
            target_dir=target_dir,
            run_dir=tmp_path / ".backfill-tmp" / "run-bad2",
            backup_dir=tmp_path / "backups" / "bak-bad2",
            pg_rows=bad_path,
            mapping=mapping,
        )

    non_v3 = [B.PgRow(id=rows[0].id, stock_code=rows[0].stock_code, stock_name=rows[0].stock_name,
                      start_datetime=rows[0].start_datetime, end_datetime=rows[0].end_datetime,
                      schema_version=2, file_path=rows[0].file_path, content_hash=rows[0].content_hash)]
    with pytest.raises(B.BackfillError, match="schema_version"):
        B.prepare_backfill(
            existing_ancestor=tmp_path,
            target_dir=target_dir,
            run_dir=tmp_path / ".backfill-tmp" / "run-bad3",
            backup_dir=tmp_path / "backups" / "bak-bad3",
            pg_rows=non_v3,
            mapping=mapping,
        )

    # 独立 inputs 目录输入成功，且重复 run_dir / backup_dir 被拒止
    inputs_dir = tmp_path / ".backfill-tmp" / "inputs-001"
    inputs_dir.mkdir(parents=True)
    (inputs_dir / "mapping.json").write_text(json.dumps(mapping, ensure_ascii=False), encoding="utf-8")

    run_dir = tmp_path / ".backfill-tmp" / "run-001"
    backup_dir = tmp_path / "backups" / "bak-001"
    manifest = B.prepare_backfill(
        existing_ancestor=tmp_path,
        target_dir=target_dir,
        run_dir=run_dir,
        backup_dir=backup_dir,
        pg_rows=rows,
        mapping=json.loads((inputs_dir / "mapping.json").read_text(encoding="utf-8")),
        workers=2,
    )
    assert manifest["target_dir"] == os.path.realpath(target_dir)
    assert manifest["target_st_dev"] == target_dir.stat().st_dev
    assert manifest["target_st_ino"] == target_dir.stat().st_ino
    assert (run_dir / "backfill_manifest.json").is_file()
    assert (run_dir / "pg_update.csv").is_file()

    with pytest.raises(B.BackfillError, match="已存在"):
        B.prepare_backfill(
            existing_ancestor=tmp_path,
            target_dir=target_dir,
            run_dir=run_dir,
            backup_dir=tmp_path / "backups" / "bak-002",
            pg_rows=rows,
            mapping=mapping,
        )
    with pytest.raises(B.BackfillError, match="已存在"):
        B.prepare_backfill(
            existing_ancestor=tmp_path,
            target_dir=target_dir,
            run_dir=tmp_path / ".backfill-tmp" / "run-002",
            backup_dir=backup_dir,
            pg_rows=rows,
            mapping=mapping,
        )


# ===== 4. 完整准备→替换→校验 & 0o600 权限拒绝 =====


def test_prepare_apply_verify_preserves_target_dir_inode_and_permissions(tmp_path: Path) -> None:
    target_dir = tmp_path / "training-sets"
    target_dir.mkdir()
    rows, mapping, old_bytes = _seed_target_fixtures(target_dir)
    inode_before = target_dir.stat().st_ino

    run_dir = tmp_path / ".backfill-tmp" / "run-happy"
    backup_dir = tmp_path / "backups" / "bak-happy"
    manifest = B.prepare_backfill(
        existing_ancestor=tmp_path,
        target_dir=target_dir,
        run_dir=run_dir,
        backup_dir=backup_dir,
        pg_rows=rows,
        mapping=mapping,
        workers=2,
    )

    pg_state = [
        {"id": item["id"], "stock_name": item["old_stock_name"], "content_hash": item["old_content_hash"]}
        for item in manifest["items"]
    ]
    executed_sql: list[str] = []

    def _exec_pg(sql: str) -> None:
        executed_sql.append(sql)
        pg_state[:] = [
            {"id": item["id"], "stock_name": item["new_stock_name"], "content_hash": item["new_content_hash"]}
            for item in manifest["items"]
        ]

    status = B.apply_backfill(
        target_dir=target_dir,
        run_dir=run_dir,
        pg_query_state_fn=lambda: list(pg_state),
        pg_exec_fn=_exec_pg,
    )
    assert status == "applied"
    assert len(executed_sql) == 1
    assert target_dir.stat().st_ino == inode_before

    # Backup still has verbatim old bytes
    for fn, raw_old in old_bytes.items():
        assert (backup_dir / fn).read_bytes() == raw_old

    expected_new = [
        {
            "file_path": item["file_path"],
            "stock_code": item["stock_code"],
            "stock_name": item["new_stock_name"],
            "start_datetime": item["start_datetime"],
            "end_datetime": item["end_datetime"],
            "content_hash": item["new_content_hash"],
        }
        for item in manifest["items"]
    ]
    report = B.verify_disk_backfill(target_dir=target_dir, expected_rows=expected_new, workers=2)
    assert report["verified_count"] == 3

    # chmod 0o600 must be rejected by verify_disk_backfill before reopening api
    sample_zip = target_dir / expected_new[0]["file_path"]
    os.chmod(sample_zip, 0o600)
    with pytest.raises(B.BackfillError, match="权限"):
        B.verify_disk_backfill(target_dir=target_dir, expected_rows=expected_new, workers=1)


# ===== 5. 替换前/恢复前只读全验（零实盘触碰） =====


def test_apply_pre_mutation_checks_leave_target_dir_untouched(tmp_path: Path) -> None:
    target_dir = tmp_path / "training-sets"
    target_dir.mkdir()
    rows, mapping, _ = _seed_target_fixtures(target_dir)
    run_dir = tmp_path / ".backfill-tmp" / "run-preflight"
    backup_dir = tmp_path / "backups" / "bak-preflight"
    manifest = B.prepare_backfill(
        existing_ancestor=tmp_path,
        target_dir=target_dir,
        run_dir=run_dir,
        backup_dir=backup_dir,
        pg_rows=rows,
        mapping=mapping,
    )
    pg_old = [
        {"id": it["id"], "stock_name": it["old_stock_name"], "content_hash": it["old_content_hash"]}
        for it in manifest["items"]
    ]
    target_snap = _snapshot_tree(target_dir)
    backup_snap = _snapshot_tree(backup_dir)

    def _never_exec(_sql: str) -> None:
        raise AssertionError("preflight failure must not invoke pg_exec_fn")

    # (1) Wrong target_dir passed to apply_backfill & restore_backup (e.g. backup_dir / sibling dir)
    wrong_dir = tmp_path / "sibling"
    wrong_dir.mkdir()
    with pytest.raises(B.BackfillError, match="target_dir"):
        B.apply_backfill(
            target_dir=backup_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_old,
            pg_exec_fn=_never_exec,
        )
    with pytest.raises(B.BackfillError, match="target_dir"):
        B.restore_backup(
            target_dir=wrong_dir,
            run_dir=run_dir,
            confirm_pg_is_old=True,
            pg_query_activity_fn=lambda: 0,
            pg_query_state_fn=lambda: pg_old,
        )
    assert _snapshot_tree(backup_dir) == backup_snap
    assert _snapshot_tree(target_dir) == target_snap

    # (2) Generic stray.tmp in target_dir rejected
    stray = target_dir / "stray.tmp"
    stray.write_bytes(b"leftover")
    with pytest.raises(B.BackfillError, match="\\.tmp"):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_old,
            pg_exec_fn=_never_exec,
        )
    stray.unlink()
    assert _snapshot_tree(target_dir) == target_snap

    # (3) PG not all_old (all_new / mixed)
    pg_mixed = [dict(pg_old[0], stock_name=manifest["items"][0]["new_stock_name"]), pg_old[1], pg_old[2]]
    with pytest.raises(B.BackfillError, match="all_old"):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_mixed,
            pg_exec_fn=_never_exec,
        )
    assert _snapshot_tree(target_dir) == target_snap

    # (4) Tampered pg_update.csv sha256 mismatch
    csv_path = run_dir / "pg_update.csv"
    orig_csv = csv_path.read_text(encoding="utf-8")
    csv_path.write_text(orig_csv + "\n", encoding="utf-8")
    with pytest.raises(B.BackfillError, match="csv_sha256|CSV"):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_old,
            pg_exec_fn=_never_exec,
        )
    csv_path.write_text(orig_csv, encoding="utf-8")
    assert _snapshot_tree(target_dir) == target_snap

    # (5) Corrupted staged ZIP in staging_dir
    staged_zip = run_dir / "repacked" / manifest["items"][0]["file_path"]
    orig_staged = staged_zip.read_bytes()
    staged_zip.write_bytes(b"corrupted staged bytes")
    with pytest.raises(B.BackfillError, match="CRC32"):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_old,
            pg_exec_fn=_never_exec,
        )
    staged_zip.write_bytes(orig_staged)
    assert _snapshot_tree(target_dir) == target_snap

    # (6) Corrupted backup ZIP in backup_dir
    bak_zip = backup_dir / manifest["items"][0]["file_path"]
    orig_bak = bak_zip.read_bytes()
    bak_zip.write_bytes(b"corrupted backup bytes")
    with pytest.raises(B.BackfillError, match="CRC32"):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_old,
            pg_exec_fn=_never_exec,
        )
    bak_zip.write_bytes(orig_bak)
    assert _snapshot_tree(target_dir) == target_snap


# ===== 6. 半途换盘中断 + psql 失败不盲回 + classify_pg_state + 幂等恢复 =====


def test_partial_swap_and_pg_failure_do_not_auto_rollback_and_restore_backup_recovers(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    target_dir = tmp_path / "training-sets"
    target_dir.mkdir()
    rows, mapping, old_bytes = _seed_target_fixtures(target_dir)
    inode_before = target_dir.stat().st_ino
    run_dir = tmp_path / ".backfill-tmp" / "run-recover"
    backup_dir = tmp_path / "backups" / "bak-recover"
    manifest = B.prepare_backfill(
        existing_ancestor=tmp_path,
        target_dir=target_dir,
        run_dir=run_dir,
        backup_dir=backup_dir,
        pg_rows=rows,
        mapping=mapping,
    )
    pg_old = [
        {"id": it["id"], "stock_name": it["old_stock_name"], "content_hash": it["old_content_hash"]}
        for it in manifest["items"]
    ]
    pg_new = [
        {"id": it["id"], "stock_name": it["new_stock_name"], "content_hash": it["new_content_hash"]}
        for it in manifest["items"]
    ]
    expected_filenames = sorted(it["file_path"] for it in manifest["items"])
    expected_old_rows = [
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

    # (a) Partially completed disk swap: inject OSError on 2nd os.replace
    real_replace = os.replace
    replace_calls = {"n": 0}
    pg_called = {"n": 0}

    def _fail_second_replace(src, dst, *, src_dir_fd=None, dst_dir_fd=None):
        replace_calls["n"] += 1
        if replace_calls["n"] == 2:
            raise OSError("simulated disk swap failure")
        return real_replace(src, dst, src_dir_fd=src_dir_fd, dst_dir_fd=dst_dir_fd)

    monkeypatch.setattr(os, "replace", _fail_second_replace)
    with pytest.raises(B.BackfillApplyFailedError):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_old,
            pg_exec_fn=lambda _sql: pg_called.__setitem__("n", pg_called["n"] + 1),
        )
    monkeypatch.undo()
    assert pg_called["n"] == 0
    # File #1 was swapped to new bytes (no auto-rollback); files #2 & #3 still old; finally cleaned attempt's tmp
    assert (target_dir / manifest["items"][0]["file_path"]).read_bytes() != old_bytes[manifest["items"][0]["file_path"]]
    assert (target_dir / manifest["items"][1]["file_path"]).read_bytes() == old_bytes[manifest["items"][1]["file_path"]]
    assert sorted(p.name for p in target_dir.iterdir()) == expected_filenames

    with pytest.raises(B.BackfillError):
        B.verify_disk_backfill(target_dir=target_dir, expected_rows=expected_old_rows)

    B.restore_backup(
        target_dir=target_dir,
        run_dir=run_dir,
        confirm_pg_is_old=True,
        pg_query_activity_fn=lambda: 0,
        pg_query_state_fn=lambda: pg_old,
    )
    assert target_dir.stat().st_ino == inode_before
    for fn, raw_old in old_bytes.items():
        assert (target_dir / fn).read_bytes() == raw_old

    # (b) psql failure after full swap: no blind rollback + classify_pg_state + any-state activity SQL + idempotent restore
    def _boom_pg(_sql: str) -> None:
        raise RuntimeError("psql exited 1")

    with pytest.raises(B.BackfillApplyFailedError, match="kline_backfill_apply|check-pg-state|api"):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_old,
            pg_exec_fn=_boom_pg,
        )
    # Disk still holds new zips (NOT blindly rolled back)
    assert (target_dir / manifest["items"][0]["file_path"]).read_bytes() != old_bytes[manifest["items"][0]["file_path"]]

    assert B.classify_pg_state(pg_old, manifest) == "all_old"
    assert B.classify_pg_state(pg_new, manifest) == "all_new"
    assert B.classify_pg_state([pg_old[0], pg_old[1]], manifest) == "mixed"
    assert B.classify_pg_state([dict(pg_old[0], content_hash="ffffffff"), pg_old[1], pg_old[2]], manifest) == "mixed"

    act_sql = B.build_check_activity_sql()
    assert "pg_stat_activity" in act_sql and "kline_backfill_apply" in act_sql
    assert "state" not in act_sql.lower()  # Must inspect ANY state (incl. idle in transaction)

    # restore_backup rejects confirm_pg_is_old=False, all_new, mixed, or unreadable PG without modifying target_dir
    snap_before_reject = _snapshot_tree(target_dir)
    with pytest.raises(B.BackfillError, match="confirm"):
        B.restore_backup(
            target_dir=target_dir,
            run_dir=run_dir,
            confirm_pg_is_old=False,
            pg_query_activity_fn=lambda: 0,
            pg_query_state_fn=lambda: pg_old,
        )
    for bad_state in (pg_new, [pg_old[0], pg_new[1], pg_old[2]]):
        with pytest.raises(B.BackfillError, match="all_old"):
            B.restore_backup(
                target_dir=target_dir,
                run_dir=run_dir,
                confirm_pg_is_old=True,
                pg_query_activity_fn=lambda: 0,
                pg_query_state_fn=lambda s=bad_state: s,
            )
    with pytest.raises(RuntimeError, match="pg unreachable"):
        B.restore_backup(
            target_dir=target_dir,
            run_dir=run_dir,
            confirm_pg_is_old=True,
            pg_query_activity_fn=lambda: 0,
            pg_query_state_fn=lambda: (_ for _ in ()).throw(RuntimeError("pg unreachable")),
        )
    assert _snapshot_tree(target_dir) == snap_before_reject

    # Plant orphan .apply.*.tmp & .restore.*.tmp links and run restore_backup TWICE idempotently
    orphan_a = target_dir / f".apply.{manifest['items'][0]['file_path']}.999.deadbeef.tmp"
    orphan_r = target_dir / f".restore.{manifest['items'][1]['file_path']}.999.cafebabe.tmp"
    os.link(target_dir / manifest["items"][0]["file_path"], orphan_a)
    os.link(target_dir / manifest["items"][1]["file_path"], orphan_r)

    for _ in range(2):
        rep = B.restore_backup(
            target_dir=target_dir,
            run_dir=run_dir,
            confirm_pg_is_old=True,
            pg_query_activity_fn=lambda: 0,
            pg_query_state_fn=lambda: pg_old,
        )
        assert rep["verified_count"] == 3
        assert sorted(p.name for p in target_dir.iterdir()) == expected_filenames
        assert target_dir.stat().st_ino == inode_before
        for fn, raw_old in old_bytes.items():
            assert (target_dir / fn).read_bytes() == raw_old
            assert (backup_dir / fn).read_bytes() == raw_old


# ===== 7. 重试无条件全祖先 fsync + 拒绝包装二进制 + QMT CSV 映射校验 =====


def test_ensure_durable_dir_fsyncs_all_ancestors_on_retry_and_mapping_validation(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    existing_tmp = tmp_path / ".backfill-tmp"
    existing_tmp.mkdir()  # simulate prior crash after mkdir but before fsync_dir

    events: list[tuple[str, str]] = []
    dir_fds: dict[int, str] = {}
    real_open = os.open
    real_close = os.close
    real_fsync = os.fsync
    real_mkdir = os.mkdir

    def _spy_mkdir(path, mode=0o777, *, dir_fd=None):
        events.append(("mkdir", os.path.realpath(path)))
        return real_mkdir(path, mode, dir_fd=dir_fd)

    def _spy_open(path, flags, mode=0o777, *, dir_fd=None):
        fd = real_open(path, flags, mode, dir_fd=dir_fd)
        if flags & getattr(os, "O_DIRECTORY", 0):
            dir_fds[fd] = os.path.realpath(path)
        return fd

    def _spy_fsync(fd: int) -> None:
        if fd in dir_fds:
            events.append(("fsync_dir", dir_fds[fd]))
        real_fsync(fd)

    def _spy_close(fd: int) -> None:
        dir_fds.pop(fd, None)
        real_close(fd)

    monkeypatch.setattr(os, "mkdir", _spy_mkdir)
    monkeypatch.setattr(os, "open", _spy_open)
    monkeypatch.setattr(os, "fsync", _spy_fsync)
    monkeypatch.setattr(os, "close", _spy_close)
    target = existing_tmp / "deep" / "run-001" / "repacked"
    B.ensure_durable_dir(target, tmp_path)
    monkeypatch.undo()

    expected_fsync_order = [
        os.path.realpath(target),
        os.path.realpath(existing_tmp / "deep" / "run-001"),
        os.path.realpath(existing_tmp / "deep"),
        os.path.realpath(existing_tmp),
        os.path.realpath(tmp_path),
    ]
    mkdir_indices = [i for i, ev in enumerate(events) if ev[0] == "mkdir"]
    fsync_events = [(i, ev[1]) for i, ev in enumerate(events) if ev[0] == "fsync_dir"]
    assert mkdir_indices and fsync_events
    assert max(mkdir_indices) < min(i for i, _ in fsync_events)
    assert [p for _, p in fsync_events] == expected_fsync_order

    # Reject wrapper binaries in run_psql_apply
    for wrapper in ("docker", "docker-compose", "ssh"):
        with pytest.raises(B.BackfillError, match="包装器|wrapper"):
            B.run_psql_apply(
                psql_bin=Path(f"/usr/bin/{wrapper}"),
                pg_host="127.0.0.1",
                pg_port=5433,
                pg_user="kline",
                pg_db="kline_trainer",
                sql="SELECT 1;",
            )

    # load_authoritative_mapping happy + status='ok' filter + missing status header + extra universe code + conflicts
    u_csv = tmp_path / "universe.csv"
    l_csv = tmp_path / "export_log.csv"
    u_csv.write_text(
        "code,name\n000010.SZ,*ST美丽\n000006.SZ,深振业Ａ\n999999.SZ,未导出股\n999998.SZ,失败股\n",
        encoding="utf-8",
    )
    l_csv.write_text(
        "code,name,status\n000010.SZ,*ST美丽,ok\n000006.SZ,深振业Ａ,ok\n999998.SZ,失败股,failed\n",
        encoding="utf-8",
    )
    assert B.load_authoritative_mapping(u_csv, l_csv, expected_codes=None) == {
        "000010.SZ": "*ST美丽",
        "000006.SZ": "深振业Ａ",
    }
    m = B.load_authoritative_mapping(u_csv, l_csv, expected_codes={"000010.SZ", "000006.SZ"})
    assert m == {"000010.SZ": "*ST美丽", "000006.SZ": "深振业Ａ"}

    with pytest.raises(B.BackfillError, match="缺失"):
        B.load_authoritative_mapping(u_csv, l_csv, expected_codes={"000010.SZ", "000006.SZ", "999999.SZ"})
    with pytest.raises(B.BackfillError, match="缺失"):
        B.load_authoritative_mapping(u_csv, l_csv, expected_codes={"000010.SZ", "000006.SZ", "999998.SZ"})
    with pytest.raises(B.BackfillError, match="缺失"):
        B.load_authoritative_mapping(u_csv, l_csv, expected_codes={"000010.SZ", "000006.SZ", "000858.SZ"})

    l_no_status = tmp_path / "export_log_no_status.csv"
    l_no_status.write_text("code,name\n000010.SZ,*ST美丽\n000006.SZ,深振业Ａ\n", encoding="utf-8")
    with pytest.raises(B.BackfillError, match="status|列名"):
        B.load_authoritative_mapping(u_csv, l_no_status, expected_codes={"000010.SZ", "000006.SZ"})

    l_csv.write_text(
        "code,name,status\n000010.SZ,*ST美丽,ok\n000006.SZ,深振业A,ok\n",
        encoding="utf-8",
    )
    with pytest.raises(B.BackfillError, match="不一致|冲突"):
        B.load_authoritative_mapping(u_csv, l_csv, expected_codes={"000010.SZ", "000006.SZ"})


def test_target_dir_allows_publish_import_lock_untouched(tmp_path: Path) -> None:
    target_dir = tmp_path / "training-sets"
    target_dir.mkdir()
    rows, mapping, _ = _seed_target_fixtures(target_dir)
    lock_file = target_dir / ".publish_import.lock"
    lock_file.write_bytes(b"")
    os.chmod(lock_file, 0o755)
    lock_ino_before = lock_file.stat().st_ino

    run_dir = tmp_path / ".backfill-tmp" / "run-lock"
    backup_dir = tmp_path / "backups" / "bak-lock"
    manifest = B.prepare_backfill(
        existing_ancestor=tmp_path,
        target_dir=target_dir,
        run_dir=run_dir,
        backup_dir=backup_dir,
        pg_rows=rows,
        mapping=mapping,
        workers=2,
    )
    assert not (backup_dir / ".publish_import.lock").exists()

    pg_state = [
        {"id": it["id"], "stock_name": it["old_stock_name"], "content_hash": it["old_content_hash"]}
        for it in manifest["items"]
    ]

    def _exec_pg(_sql: str) -> None:
        pg_state[:] = [
            {"id": it["id"], "stock_name": it["new_stock_name"], "content_hash": it["new_content_hash"]}
            for it in manifest["items"]
        ]

    assert (
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: list(pg_state),
            pg_exec_fn=_exec_pg,
        )
        == "applied"
    )
    assert lock_file.is_file() and not lock_file.is_symlink()
    assert lock_file.stat().st_ino == lock_ino_before
    assert lock_file.read_bytes() == b""

    expected_new = [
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
    assert B.verify_disk_backfill(target_dir=target_dir, expected_rows=expected_new)["verified_count"] == 3

    # Unexpected stray non-lock file still rejected
    stray = target_dir / "stray.txt"
    stray.write_text("bad", encoding="utf-8")
    with pytest.raises(B.BackfillError, match="文件集合"):
        B.verify_disk_backfill(target_dir=target_dir, expected_rows=expected_new)
    stray.unlink()

    # Symlink .publish_import.lock rejected
    lock_file.unlink()
    lock_file.symlink_to(tmp_path / "elsewhere")
    with pytest.raises(B.BackfillError, match="软链接|普通文件"):
        B.verify_disk_backfill(target_dir=target_dir, expected_rows=expected_new)


# ===== 8. 路径遍历 / 目录别名防线 + 会话优先级 + 不变行分类 =====


def test_rejects_traversal_and_mismatched_paths_across_pipeline(tmp_path: Path) -> None:
    target_dir = tmp_path / "training-sets"
    target_dir.mkdir()
    rows, mapping, _ = _seed_target_fixtures(target_dir)

    evil_zip = target_dir / rows[0].file_path
    with pytest.raises(B.BackfillError, match="stock_code"):
        B.repack_one_zip(
            evil_zip,
            tmp_path / "out.zip",
            stock_code="../evil",
            new_stock_name="*ST美丽",
            expected_old_crc32=rows[0].content_hash,
            expected_old_stock_name=rows[0].stock_name,
            expected_start_datetime=rows[0].start_datetime,
            expected_end_datetime=rows[0].end_datetime,
        )

    bad_row = B.PgRow(
        id=rows[0].id,
        stock_code="../evil",
        stock_name="../evil",
        start_datetime=rows[0].start_datetime,
        end_datetime=rows[0].end_datetime,
        schema_version=3,
        file_path="../evil.zip",
        content_hash=rows[0].content_hash,
    )
    with pytest.raises(B.BackfillError, match="stock_code"):
        B.prepare_backfill(
            existing_ancestor=tmp_path,
            target_dir=target_dir,
            run_dir=tmp_path / ".backfill-tmp" / "run-evil-code",
            backup_dir=tmp_path / "backups" / "bak-evil-code",
            pg_rows=[bad_row, rows[1], rows[2]],
            mapping=mapping,
        )

    mismatch_row = B.PgRow(
        id=rows[0].id,
        stock_code=rows[0].stock_code,
        stock_name=rows[0].stock_name,
        start_datetime=rows[0].start_datetime,
        end_datetime=rows[0].end_datetime,
        schema_version=3,
        file_path=rows[1].file_path,
        content_hash=rows[0].content_hash,
    )
    with pytest.raises(B.BackfillError, match="file_path"):
        B.prepare_backfill(
            existing_ancestor=tmp_path,
            target_dir=target_dir,
            run_dir=tmp_path / ".backfill-tmp" / "run-evil-path",
            backup_dir=tmp_path / "backups" / "bak-evil-path",
            pg_rows=[mismatch_row, rows[1], rows[2]],
            mapping=mapping,
        )

    with pytest.raises(B.BackfillError, match="file_path"):
        B.verify_disk_backfill(
            target_dir=target_dir,
            expected_rows=[
                {
                    "file_path": "../evil.zip",
                    "stock_code": rows[0].stock_code,
                    "stock_name": mapping[rows[0].stock_code],
                    "start_datetime": rows[0].start_datetime,
                    "end_datetime": rows[0].end_datetime,
                    "content_hash": rows[0].content_hash,
                }
            ],
        )

    # Tampered manifest file_path rejected before touching files or PG
    run_dir = tmp_path / ".backfill-tmp" / "run-manifest-tamper"
    backup_dir = tmp_path / "backups" / "bak-manifest-tamper"
    B.prepare_backfill(
        existing_ancestor=tmp_path,
        target_dir=target_dir,
        run_dir=run_dir,
        backup_dir=backup_dir,
        pg_rows=rows,
        mapping=mapping,
    )
    snap_before = _snapshot_tree(target_dir)
    manifest_path = run_dir / "backfill_manifest.json"
    tampered = json.loads(manifest_path.read_text(encoding="utf-8"))
    tampered["items"][0]["file_path"] = "../outside.zip"
    manifest_path.write_text(json.dumps(tampered, ensure_ascii=False, indent=2), encoding="utf-8")

    with pytest.raises(B.BackfillError, match="file_path"):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: [],
            pg_exec_fn=lambda _sql: pytest.fail("must not execute SQL"),
        )
    with pytest.raises(B.BackfillError, match="file_path"):
        B.restore_backup(
            target_dir=target_dir,
            run_dir=run_dir,
            confirm_pg_is_old=True,
            pg_query_activity_fn=lambda: 0,
            pg_query_state_fn=lambda: [],
        )
    assert _snapshot_tree(target_dir) == snap_before


def test_rejects_symlink_or_aliased_dirs_with_zero_mutations(tmp_path: Path) -> None:
    target_dir = tmp_path / "training-sets"
    target_dir.mkdir()
    rows, mapping, _ = _seed_target_fixtures(target_dir)
    run_dir = tmp_path / ".backfill-tmp" / "run-alias"
    backup_dir = tmp_path / "backups" / "bak-alias"
    manifest = B.prepare_backfill(
        existing_ancestor=tmp_path,
        target_dir=target_dir,
        run_dir=run_dir,
        backup_dir=backup_dir,
        pg_rows=rows,
        mapping=mapping,
    )
    snap_t = _snapshot_tree(target_dir)
    snap_b = _snapshot_tree(backup_dir)
    pg_old = [
        {"id": it["id"], "stock_name": it["old_stock_name"], "content_hash": it["old_content_hash"]}
        for it in manifest["items"]
    ]

    # Case A: replace staging_dir with a symlink to target_dir -> apply_backfill rejects with 0 mutations
    staging_dir = run_dir / "repacked"
    saved_staging = run_dir / "repacked.saved"
    staging_dir.rename(saved_staging)
    staging_dir.symlink_to(target_dir)
    with pytest.raises(B.BackfillError, match="staging_dir|软链接"):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_old,
            pg_exec_fn=lambda _sql: pytest.fail("must not execute SQL"),
        )
    staging_dir.unlink()
    saved_staging.rename(staging_dir)

    # Case B: replace backup_dir with a symlink to target_dir -> apply & restore reject with 0 mutations
    saved_backup = tmp_path / "backups" / "bak-saved"
    backup_dir.rename(saved_backup)
    backup_dir.symlink_to(target_dir)
    with pytest.raises(B.BackfillError, match="backup_dir|软链接"):
        B.apply_backfill(
            target_dir=target_dir,
            run_dir=run_dir,
            pg_query_state_fn=lambda: pg_old,
            pg_exec_fn=lambda _sql: pytest.fail("must not execute SQL"),
        )
    with pytest.raises(B.BackfillError, match="backup_dir|软链接"):
        B.restore_backup(
            target_dir=target_dir,
            run_dir=run_dir,
            confirm_pg_is_old=True,
            pg_query_activity_fn=lambda: 0,
            pg_query_state_fn=lambda: pg_old,
        )
    backup_dir.unlink()
    saved_backup.rename(backup_dir)
    assert _snapshot_tree(target_dir) == snap_t
    assert _snapshot_tree(backup_dir) == snap_b


def test_restore_backup_and_check_pg_state_enforce_session_gate_before_state(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    target_dir = tmp_path / "training-sets"
    target_dir.mkdir()
    rows, mapping, _ = _seed_target_fixtures(target_dir)
    run_dir = tmp_path / ".backfill-tmp" / "run-sess"
    backup_dir = tmp_path / "backups" / "bak-sess"
    manifest = B.prepare_backfill(
        existing_ancestor=tmp_path,
        target_dir=target_dir,
        run_dir=run_dir,
        backup_dir=backup_dir,
        pg_rows=rows,
        mapping=mapping,
    )
    snap_t = _snapshot_tree(target_dir)
    pg_old = [
        {"id": it["id"], "stock_name": it["old_stock_name"], "content_hash": it["old_content_hash"]}
        for it in manifest["items"]
    ]

    state_called = {"n": 0}
    with pytest.raises(B.BackfillError, match="kline_backfill_apply"):
        B.restore_backup(
            target_dir=target_dir,
            run_dir=run_dir,
            confirm_pg_is_old=True,
            pg_query_activity_fn=lambda: 1,
            pg_query_state_fn=lambda: state_called.__setitem__("n", state_called["n"] + 1) or pg_old,
        )
    assert state_called["n"] == 0
    assert _snapshot_tree(target_dir) == snap_t

    # CLI check-pg-state queries activity strictly before PG state and reports safe_to_restore
    sql_calls: list[str] = []
    json_lines = "\n".join(json.dumps(r, ensure_ascii=False) for r in pg_old) + "\n"

    def _fake_run_psql(*, sql: str, **_kwargs) -> str:
        sql_calls.append(sql)
        if "pg_stat_activity" in sql:
            return " 1 \n"
        return json_lines

    monkeypatch.setattr(B, "_run_psql_raw", _fake_run_psql)
    assert B.main(["check-pg-state", "--run-dir", str(run_dir)]) == 0
    out = json.loads(capsys.readouterr().out)
    assert "pg_stat_activity" in sql_calls[0]
    assert "public.training_sets" in sql_calls[1]
    assert out == {
        "active_backfill_sessions": 1,
        "state": "all_old",
        "pg_rows": 3,
        "safe_to_restore": False,
    }


def test_classify_pg_state_and_psql_json_newline_parsing() -> None:
    manifest = {
        "items": [
            {"id": 1, "old_stock_name": "万科Ａ", "old_content_hash": "11111111", "new_stock_name": "万科Ａ", "new_content_hash": "11111111"},
            {"id": 2, "old_stock_name": "000010.SZ", "old_content_hash": "22222222", "new_stock_name": "*ST美丽", "new_content_hash": "aaaaaaaa"},
        ]
    }
    assert B.classify_pg_state(
        [
            {"id": 1, "stock_name": "万科Ａ", "content_hash": "11111111"},
            {"id": 2, "stock_name": "000010.SZ", "content_hash": "22222222"},
        ],
        manifest,
    ) == "all_old"
    assert B.classify_pg_state(
        [
            {"id": 1, "stock_name": "万科Ａ", "content_hash": "11111111"},
            {"id": 2, "stock_name": "*ST美丽", "content_hash": "aaaaaaaa"},
        ],
        manifest,
    ) == "all_new"

    # _query_psql_json_rows splits strictly on ASCII '\n', preserving Unicode line separators inside strings
    from types import SimpleNamespace

    args = SimpleNamespace(psql_bin="/usr/bin/psql", pg_host="127.0.0.1", pg_port=5433, pg_user="k", pg_db="d")
    orig_raw = B._run_psql_raw
    try:
        B._run_psql_raw = lambda **_kw: '{"id":1,"name":"A\\u2028B"}\n{"id":2,"name":"C"}\n'
        parsed = B._query_psql_json_rows(args, {}, "SELECT 1;")
        assert parsed == [{"id": 1, "name": "A\u2028B"}, {"id": 2, "name": "C"}]
    finally:
        B._run_psql_raw = orig_raw
