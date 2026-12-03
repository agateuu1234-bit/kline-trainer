# backend/tests/test_qmt_staging.py
"""Behavior, crash-recovery, budget, FS-whitelist, and redaction tests for qmt_staging."""
from __future__ import annotations

import hashlib
import os
import signal
import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest

import qmt_staging

_ALLOW = qmt_staging.StagingOptions


_DURABLE_FS = "ext4" if sys.platform.startswith("linux") else "apfs"


def _durable_probe(_target: int | str) -> str:
    return _DURABLE_FS


_ROW_1M = "time,open,high,low,close,volume,amount\n20250820150000,10,11,9,10,100,1000\n"
_ROW_DAILY = "time,open,high,low,close,volume,amount\n20250820,10,11,9,10,100,1000\n"


def _write_source_tree(
    base: Path, *, codes: tuple[str, ...] = ("600000.SH", "000001.SZ")
) -> Path:
    src = base / "qmt_src"
    dir_1m = src / "1分钟K线_前复权"
    dir_daily = src / "日K线_前复权"
    dir_1m.mkdir(parents=True, exist_ok=True)
    dir_daily.mkdir(parents=True, exist_ok=True)

    log_lines = ["stock,period,status,rows,first_time,last_time"]
    for idx, code in enumerate(codes):
        log_lines.append(f"{code},1分钟K线,ok,1000,20250102093000,20250820150000")
        log_lines.append(f"{code},1d,ok,800,20220601,20250820")
        p1 = dir_1m / f"{code}_测试{idx}_1分钟K线_前复权.csv"
        pd_f = dir_daily / f"{code}_测试{idx}_日K线_前复权.csv"
        p1.write_text(_ROW_1M, encoding="utf-8")
        pd_f.write_text(_ROW_DAILY, encoding="utf-8")
    (src / qmt_staging.EXPORT_LOG_NAME).write_text("\n".join(log_lines) + "\n", encoding="utf-8")
    return src


def _opts(
    src: Path, dest: Path, *, max_bytes: int = 10_000_000, probe=None
) -> qmt_staging.StagingOptions:
    return qmt_staging.StagingOptions(
        source=str(src),
        staging_root=str(dest),
        seed="seed-p1",
        max_bytes=max_bytes,
        allow_ephemeral_fs_for_test=True,
        fs_type_probe=probe or _durable_probe,
    )


def _seed_valid_committed_pair(
    session: qmt_staging.StagingSession, src: Path, code: str = "600000.SH"
) -> None:
    import qmt_pool

    f1 = src / "1分钟K线_前复权" / f"{code}_测试0_1分钟K线_前复权.csv"
    fd = src / "日K线_前复权" / f"{code}_测试0_日K线_前复权.csv"
    stock_committed = Path(session.norm_dest) / "committed" / code
    stock_committed.mkdir(parents=True, exist_ok=True)
    b1 = f1.read_bytes()
    bd = fd.read_bytes()
    (stock_committed / f1.name).write_bytes(b1)
    (stock_committed / fd.name).write_bytes(bd)
    s1 = hashlib.sha256(b1).hexdigest()
    sd = hashlib.sha256(bd).hexdigest()
    slot = qmt_pool.Slot(code=code, market="SH", universe_idx=0)
    session.record_copying(
        slot,
        (f"{code}/{f1.name}", f"{code}/{fd.name}"),
        (len(b1), s1, len(bd), sd),
        attempts=1,
    )
    session.commit_stock(slot)


# ---------------------------------------------------------------------------
# 1. Four bootstrap & hot/cold rollback journal crash fixtures
# ---------------------------------------------------------------------------


def test_fixture_1_branch_l_lock_only_and_negative_twins(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    dest = tmp_path / "stg_l"
    dest.mkdir()
    lock_file = dest / qmt_staging.LOCK_FILE_NAME
    lock_file.write_bytes(b"")

    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        assert (dest / qmt_staging.BOOTSTRAP_MARKER_NAME).is_file()
        assert (dest / qmt_staging.SQLITE_DB_NAME).is_file()
        assert (dest / qmt_staging.COMMITTED_DIR_NAME / qmt_staging.EXPORT_LOG_NAME).is_file()
        assert session.load_run_state().seed == "seed-p1"

    # Negative twin 1: lock + stray file -> Branch D rejects, nothing deleted
    neg1 = tmp_path / "neg_l_stray"
    neg1.mkdir()
    (neg1 / qmt_staging.LOCK_FILE_NAME).write_bytes(b"")
    keep = neg1 / "important.txt"
    keep.write_text("keep", encoding="utf-8")
    with pytest.raises(qmt_staging.StagingBoundaryError, match="Branch D"):
        qmt_staging.open_staging_session(_opts(src, neg1))
    assert keep.read_text(encoding="utf-8") == "keep"

    # Negative twin 2: non-zero lock file -> Branch D rejects
    neg2 = tmp_path / "neg_l_nonzero"
    neg2.mkdir()
    (neg2 / qmt_staging.LOCK_FILE_NAME).write_bytes(b"abc")
    with pytest.raises(qmt_staging.StagingBoundaryError, match="Branch D"):
        qmt_staging.open_staging_session(_opts(src, neg2))
    assert (neg2 / qmt_staging.LOCK_FILE_NAME).read_bytes() == b"abc"


def test_fixture_2_branch_b_bootstrap_tmp_crash_and_negative(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    dest = tmp_path / "stg_b"
    dest.mkdir()
    (dest / qmt_staging.LOCK_FILE_NAME).write_bytes(b"")
    tmp_marker = dest / ".staging_bootstrap.json.12345.deadbeef1234.tmp"
    tmp_marker.write_text("partial", encoding="utf-8")

    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        assert not tmp_marker.exists()
        assert (dest / qmt_staging.BOOTSTRAP_MARKER_NAME).is_file()
        assert session.load_run_state().status == "running"

    # Negative: unrecognized temp suffix with no bootstrap marker -> Branch D
    neg = tmp_path / "stg_b_neg"
    neg.mkdir()
    (neg / qmt_staging.LOCK_FILE_NAME).write_bytes(b"")
    bad_tmp = neg / ".staging_bootstrap.json.bad.tmp"
    bad_tmp.write_text("x", encoding="utf-8")
    with pytest.raises(qmt_staging.StagingBoundaryError, match="Branch D"):
        qmt_staging.open_staging_session(_opts(src, neg))
    assert bad_tmp.read_text(encoding="utf-8") == "x"


def test_fixture_3_branch_c_meta_only_heals_and_adopt_paths(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    dest = tmp_path / "stg_c"
    with qmt_staging.open_staging_session(_opts(src, dest)):
        pass

    # Simulate Branch C: keep staging_meta while dropping tmp, committed, runs, run_universe
    import shutil

    shutil.rmtree(dest / "tmp")
    shutil.rmtree(dest / "committed")
    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    conn.execute("DELETE FROM runs")
    conn.execute("DELETE FROM run_universe")
    conn.commit()
    conn.close()

    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        assert (dest / "tmp").is_dir()
        assert (dest / "committed" / qmt_staging.EXPORT_LOG_NAME).is_file()
        assert session.load_run_state().export_log_bytes > 0

    # Branch C happy adopt: keep valid committed/export_log.csv while dropping runs/run_universe
    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    conn.execute("DELETE FROM runs")
    conn.execute("DELETE FROM run_universe")
    conn.commit()
    conn.close()
    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        assert session.load_run_state().export_log_bytes > 0

    # Branch C stray entry in committed/ with empty runs -> StagingBoundaryError
    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    conn.execute("DELETE FROM runs")
    conn.execute("DELETE FROM run_universe")
    conn.commit()
    conn.close()
    stray = dest / "committed" / "stray_file.txt"
    stray.write_text("stray", encoding="utf-8")
    with pytest.raises(qmt_staging.StagingBoundaryError, match="committed"):
        qmt_staging.open_staging_session(_opts(src, dest))
    stray.unlink()

    # Branch C adopt mismatch: keep runs empty but tamper committed/export_log.csv
    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    conn.execute("DELETE FROM runs")
    conn.execute("DELETE FROM run_universe")
    conn.commit()
    conn.close()
    (dest / "committed" / qmt_staging.EXPORT_LOG_NAME).write_text("tampered\n", encoding="utf-8")
    with pytest.raises(qmt_staging.StagingIntegrityError, match="export_log.csv"):
        qmt_staging.open_staging_session(_opts(src, dest))


def test_fixture_4_hot_sigkill_journal_and_cold_journals(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    dest = tmp_path / "stg_journal"
    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        _seed_valid_committed_pair(session, src, "600000.SH")
        session.seal_run(status="completed", source_verified=1)

    # Trigger a real SIGKILL inside SQLite pager spill so journal gets valid hot magic
    killer = (
        "import os, signal, sqlite3\n"
        "conn = sqlite3.connect(os.environ['DB'], isolation_level=None)\n"
        "conn.execute('PRAGMA journal_mode=DELETE')\n"
        "conn.execute('PRAGMA synchronous=FULL')\n"
        "conn.execute('PRAGMA cache_size=1')\n"
        "conn.execute('BEGIN IMMEDIATE')\n"
        "conn.execute(\"UPDATE runs SET status='failed', source_verified=0 WHERE run_id=1\")\n"
        "for i in range(40):\n"
        "    conn.execute(\"INSERT OR REPLACE INTO stocks VALUES "
        "(?, 'SH', ?, 9, 'failed', 'a', 'b', 1, 1, 'x', 'y', 'copying', ?, 'now')\", "
        "(f'999{i:03d}.SH', i, 'Z'*500))\n"
        "os.kill(os.getpid(), signal.SIGKILL)\n"
    )
    env = dict(os.environ, DB=str(dest / qmt_staging.SQLITE_DB_NAME))
    proc = subprocess.run([sys.executable, "-c", killer], env=env, check=False)
    assert proc.returncode == -signal.SIGKILL

    journal = dest / qmt_staging.SQLITE_JOURNAL_NAME
    assert journal.is_file()
    header = journal.read_bytes()[:8]
    assert header == b"\xd9\xd5\x05\xf9\x20\xa1\x63\xd7"

    # Put a leftover tmp/stock dir and leftover bootstrap .tmp file to verify A-journal cleanup too
    (dest / "tmp" / "000001.SZ").mkdir()
    (dest / "tmp" / "000001.SZ" / "partial.csv").write_bytes(b"junk")
    tmp_boot = dest / ".staging_bootstrap.json.9999.0123456789ab.tmp"
    tmp_boot.write_text("stale", encoding="utf-8")

    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        assert not journal.exists()
        assert not tmp_boot.exists()
        assert not (dest / "tmp" / "000001.SZ").exists()
        # SIGKILL dirty write rolled back completely
        run = session.load_run_state()
        assert run.status == "completed"
        assert session.get_stock_record("999000.SH") is None
        snap = session.get_stock_record("600000.SH")
        assert snap is not None and snap.status == "committed"
        session.seal_run(status="completed", source_verified=1)

    # Cold journals (0-byte and 512-byte zeroed) are deterministically cleaned up
    for payload in (b"", b"\x00" * 512):
        journal.write_bytes(payload)
        with qmt_staging.open_staging_session(_opts(src, dest)) as session:
            assert not journal.exists()
            assert session.conn.execute("PRAGMA integrity_check").fetchone() == ("ok",)

    # Negative zero-deletion Branch D twin: remove .staging_bootstrap.json & plant hot/cold journal
    (dest / qmt_staging.BOOTSTRAP_MARKER_NAME).unlink()
    journal.write_bytes(b"\x00" * 512)
    with pytest.raises(qmt_staging.StagingBoundaryError, match="Branch D"):
        qmt_staging.open_staging_session(_opts(src, dest))
    assert journal.exists()
    assert journal.read_bytes() == b"\x00" * 512


def test_branch_a_journal_invalid_meta_zero_deletion(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    bad_aj = tmp_path / "stg_a_journal_bad_meta"
    with qmt_staging.open_staging_session(_opts(src, bad_aj)):
        pass
    db_path = bad_aj / qmt_staging.SQLITE_DB_NAME
    db_path.unlink()
    conn = sqlite3.connect(str(db_path))
    conn.execute(
        "CREATE TABLE staging_meta "
        "(id INTEGER PRIMARY KEY, tool TEXT, schema_version INTEGER, created_at TEXT)"
    )
    conn.execute("INSERT INTO staging_meta VALUES (1, 'wrong_tool', 1, 'now')")
    conn.commit()
    conn.close()
    (bad_aj / qmt_staging.SQLITE_JOURNAL_NAME).write_bytes(b"\x00" * 512)
    keep_tmp = bad_aj / ".staging_bootstrap.json.7777.abcdef012345.tmp"
    keep_tmp.write_text("preserve", encoding="utf-8")
    with pytest.raises(qmt_staging.StagingIntegrityError, match="staging_meta"):
        qmt_staging.open_staging_session(_opts(src, bad_aj))
    assert keep_tmp.read_text(encoding="utf-8") == "preserve"

    # Missing required column in staging_meta must NOT fall into Branch C & delete .tmp/journal
    bad_col = tmp_path / "stg_a_journal_missing_col"
    with qmt_staging.open_staging_session(_opts(src, bad_col)):
        pass
    db_col = bad_col / qmt_staging.SQLITE_DB_NAME
    db_col.unlink()
    c2 = sqlite3.connect(str(db_col))
    c2.execute("CREATE TABLE staging_meta (id INTEGER PRIMARY KEY)")
    c2.execute("INSERT INTO staging_meta VALUES (1)")
    c2.commit()
    c2.close()
    j2 = bad_col / qmt_staging.SQLITE_JOURNAL_NAME
    j2.write_bytes(b"\x00" * 512)
    keep_tmp2 = bad_col / ".staging_bootstrap.json.8888.fedcba987654.tmp"
    keep_tmp2.write_text("keep2", encoding="utf-8")
    with pytest.raises(qmt_staging.StagingIntegrityError, match="staging_meta"):
        qmt_staging.open_staging_session(_opts(src, bad_col))
    assert keep_tmp2.read_text(encoding="utf-8") == "keep2"
    assert j2.read_bytes() == b"\x00" * 512


# ---------------------------------------------------------------------------
# 2. Read-only precheck zero-write failures
# ---------------------------------------------------------------------------


def test_precheck_zero_writes_on_budget_overlap_legacy_and_symlink(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    new_dest = tmp_path / "never_created"

    # max_bytes < export_log_bytes fails read-only BEFORE creating staging_root
    with pytest.raises(qmt_staging.StagingBudgetError, match="--max-bytes"):
        qmt_staging.open_staging_session(_opts(src, new_dest, max_bytes=10))
    assert not new_dest.exists()

    # Source/dest overlap fails before any write
    nested = src / "sub_stg"
    with pytest.raises(qmt_staging.StagingBoundaryError, match="目录树"):
        qmt_staging.precheck_readonly(_opts(src, nested))
    assert not nested.exists()

    # Legacy 4b markers fail without modification
    for marker in sorted(qmt_staging.LEGACY_4B_MARKERS):
        legacy_dir = tmp_path / f"legacy_{marker}"
        legacy_dir.mkdir()
        (legacy_dir / marker).write_text("old", encoding="utf-8")
        with pytest.raises(qmt_staging.StagingBoundaryError, match="旧版 4b"):
            qmt_staging.open_staging_session(_opts(src, legacy_dir))
        assert (legacy_dir / marker).read_text(encoding="utf-8") == "old"
        assert not (legacy_dir / qmt_staging.SQLITE_DB_NAME).exists()

    # Symlink staging_root rejected without touch
    real_dir = tmp_path / "real_dir"
    real_dir.mkdir()
    sym_dest = tmp_path / "sym_dest"
    sym_dest.symlink_to(real_dir)
    with pytest.raises(qmt_staging.StagingBoundaryError, match="符号链接"):
        qmt_staging.precheck_readonly(_opts(src, sym_dest))


# ---------------------------------------------------------------------------
# 3. FS whitelist & child checks
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("platform_name", "fs_type", "allow_ephemeral", "expected_ok"),
    [
        ("linux", "ext4", False, True),
        ("linux", "xfs", False, True),
        ("linux", "btrfs", False, True),
        ("linux", "zfs", False, True),
        ("linux", "cifs", False, False),
        ("linux", "smb2", False, False),
        ("linux", "smbfs", False, False),
        ("linux", "nfs", False, False),
        ("linux", "fuse", False, False),
        ("linux", "unknown", False, False),
        ("linux", "tmpfs", False, False),
        ("linux", "overlay", False, False),
        ("linux", "tmpfs", True, True),
        ("linux", "overlay", True, True),
        ("darwin", "apfs", False, True),
        ("darwin", "hfs", False, True),
        ("darwin", "smbfs", False, False),
        ("darwin", "tmpfs", False, False),
        ("darwin", "tmpfs", True, False),
    ],
)
def test_fs_whitelist_matrix(
    platform_name: str, fs_type: str, allow_ephemeral: bool, expected_ok: bool
) -> None:
    if expected_ok:
        qmt_staging.assert_durable_fs(
            "dummy",
            label="staging_root",
            allow_ephemeral_fs_for_test=allow_ephemeral,
            fs_type_probe=lambda _: fs_type,
            platform_name=platform_name,
        )
    else:
        with pytest.raises(qmt_staging.StagingBoundaryError):
            qmt_staging.assert_durable_fs(
                "dummy",
                label="staging_root",
                allow_ephemeral_fs_for_test=allow_ephemeral,
                fs_type_probe=lambda _: fs_type,
                platform_name=platform_name,
            )


def test_fs_child_mount_checks_and_real_detect(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    dest = tmp_path / "stg_child_fs"

    # First open cleanly on apfs probe
    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        session.seal_run(status="completed", source_verified=1)

    # Real platform probe should detect a non-empty concrete fstype (apfs on macOS / durable in CI)
    detected = qmt_staging.detect_fs_type(str(dest))
    assert isinstance(detected, str) and detected

    # Simulate nested mount under tmp/ or staging.sqlite3 resolving to smbfs while root is apfs
    db_ino = os.stat(dest / qmt_staging.SQLITE_DB_NAME).st_ino
    tmp_ino = os.stat(dest / "tmp").st_ino
    committed_ino = os.stat(dest / "committed").st_ino

    for bad_ino in (db_ino, tmp_ino, committed_ino):
        def _probe(target: int | str, _bad=bad_ino) -> str:
            if isinstance(target, int):
                return "smbfs" if os.fstat(target).st_ino == _bad else _DURABLE_FS
            return _DURABLE_FS

        with pytest.raises(qmt_staging.StagingBoundaryError, match="白名单"):
            qmt_staging.open_staging_session(_opts(src, dest, probe=_probe))
        with pytest.raises(qmt_staging.StagingBoundaryError, match="白名单"):
            qmt_staging.verify_staging_clean(str(dest), fs_type_probe=_probe)


# ---------------------------------------------------------------------------
# 4. SMB/UNC credential redaction & rejection
# ---------------------------------------------------------------------------


def test_smb_redaction_covers_str_repr_notes_cause_context() -> None:
    secrets = ["SecRet#1", "PassWord!99", "UncPass_2", "BSlash$3", "TokVal42"]
    sample = (
        f"open failed smb://CORP;alice:{secrets[0]}@nas.local:445/qmt/x?k=1#f "
        f"cifs://bob:{secrets[1]}@10.0.0.2/data "
        f"//{secrets[2]}@server1/share //user:{secrets[2]}@server2/share "
        f"\\\\CORP;u:{secrets[3]}@winhost\\share "
        f"smb://:onlypass@nas.local/s smb://secret@:8080/x "
        f"smb://CORP;u:my secret@nas.local/qmt /user:collapsedPass@nas.local/s "
        f"password={secrets[4]} pwd=inline_secret"
    )
    redacted = qmt_staging.redact_smb_credentials(sample)
    for sec in secrets + ["inline_secret", "onlypass", "my secret", "collapsedPass"]:
        assert sec not in redacted
    assert "<redacted>@nas.local:445/qmt/x" in redacted
    assert "<redacted-smb-uri>" in redacted
    assert qmt_staging.redact_smb_credentials("//safe.host/share") == "//safe.host/share"

    # Exception chain inspection: str / repr / __notes__ / __cause__ / __context__
    cause = OSError(f"mount smb://u:{secrets[0]}@nas/share failed")
    cause.add_note(f"note //u:{secrets[1]}@nas/s")
    ctx = RuntimeError(f"ctx password={secrets[4]}")
    try:
        try:
            raise ctx
        except RuntimeError:
            raise OSError(f"mid \\\\u:{secrets[3]}@h\\s") from cause
    except OSError as raw:
        combined = qmt_staging.sanitize_exception_text(raw)
        for sec in (secrets[0], secrets[1], secrets[3], secrets[4]):
            assert sec not in combined
        captured_msg = combined

    with pytest.raises(qmt_staging.StagingBoundaryError) as exc_info:
        qmt_staging.raise_sanitized(
            qmt_staging.StagingBoundaryError,
            captured_msg,
            notes=(f"diag cifs://a:{secrets[1]}@b/c",),
        )
    err = exc_info.value
    assert err.__cause__ is None
    assert err.__context__ is None
    for sec in secrets:
        assert sec not in str(err)
        assert sec not in repr(err)
        assert all(sec not in n for n in getattr(err, "__notes__", ()))


def test_check_smb_device_never_echoes_secrets() -> None:
    canon, err = qmt_staging.check_smb_device("//NAS01.local/QMT_Data/")
    assert err is None and canon == "//nas01.local/QMT_Data"

    canon_u, err_u = qmt_staging.check_smb_device("//CORP;reader@nas01/share/sub")
    assert err_u is None and canon_u == "//nas01/share/sub"
    assert (
        qmt_staging.redact_device_for_diagnostic("//nas01/share")
        == "//<redacted>@nas01/share"
    )

    secret_samples = [
        "smb://user:SuperSecret!@nas/share",
        "//user:SuperSecret!@nas/share",
        "//nas/share?token=SuperSecret!",
        "\\\\nas\\share\\SuperSecret!",
        "//user@nas/share\nSuperSecret!",
    ]
    for bad in secret_samples:
        c, msg = qmt_staging.check_smb_device(bad)
        assert c is None and msg is not None
        assert "SuperSecret!" not in msg
        assert qmt_staging.redact_device_for_diagnostic(bad) == "<redacted-invalid-device>"


# ---------------------------------------------------------------------------
# 5. Lowered resume cap & verify_staging_clean invariants
# ---------------------------------------------------------------------------


def test_budget_lower_resume_rejects_and_verify_staging_clean(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    dest = tmp_path / "stg_clean"
    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        _seed_valid_committed_pair(session, src, "600000.SH")
        committed_bytes = session.committed_payload_bytes()
        session.seal_run(status="completed", source_verified=1)

    # Lowered max_bytes < committed_payload_bytes -> StagingBudgetError, DB unchanged
    with pytest.raises(qmt_staging.StagingBudgetError, match="小于已提交载荷字节"):
        qmt_staging.open_staging_session(_opts(src, dest, max_bytes=committed_bytes - 1))

    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    assert conn.execute("SELECT max_bytes FROM runs WHERE run_id=1").fetchone()[0] == 10_000_000
    conn.close()

    snap = qmt_staging.verify_staging_clean(
        str(dest), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
    )
    assert snap.run.status == "completed"
    assert snap.run.source_verified == 1
    assert "600000.SH" in snap.committed_stocks

    # Exclusive lock blocks verify_staging_clean
    with qmt_staging.open_staging_session(_opts(src, dest, max_bytes=committed_bytes)) as session:
        with pytest.raises(qmt_staging.StagingLockError, match="持有"):
            qmt_staging.verify_staging_clean(
                str(dest), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
            )
        session.seal_run(status="completed", source_verified=1)

    # Tampering committed CSV with SAME byte length fails verify_staging_clean (SHA-256 check)
    csv_1m = dest / "committed" / "600000.SH" / "600000.SH_测试0_1分钟K线_前复权.csv"
    orig_bytes = csv_1m.read_bytes()
    flipped = orig_bytes[:-2] + (b"X" if orig_bytes[-2:-1] != b"X" else b"Y") + orig_bytes[-1:]
    assert len(flipped) == len(orig_bytes)
    csv_1m.write_bytes(flipped)
    with pytest.raises(qmt_staging.StagingIntegrityError, match="失配"):
        qmt_staging.verify_staging_clean(
            str(dest), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
        )


def test_overlap_cross_device_mount_and_db_path_validation(
    tmp_path: Path, monkeypatch
) -> None:
    src = _write_source_tree(tmp_path)
    new_dest = tmp_path / "never_made"

    # Case-insensitive APFS spelling overlap (or mocked shared ancestor id on Linux)
    shared_walk = qmt_staging._collect_existing_ancestor_ids(str(src), label="source")
    orig_collect = qmt_staging._collect_existing_ancestor_ids

    def _mock_collect(norm_path: str, *, label: str):
        if label == "staging":
            return False, str(src), shared_walk[2]
        return orig_collect(norm_path, label=label)

    monkeypatch.setattr(qmt_staging, "_collect_existing_ancestor_ids", _mock_collect)
    with pytest.raises(qmt_staging.StagingBoundaryError, match="重叠"):
        qmt_staging.precheck_readonly(_opts(src, new_dest))
    assert not new_dest.exists()
    monkeypatch.undo()

    # Cross-device mount fence inside tmp/ refuses cleanup & preserves files
    dest = tmp_path / "stg_xdev"
    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        session.seal_run(status="completed", source_verified=1)
    nested_mnt = dest / "tmp" / "mounted_sub"
    nested_mnt.mkdir()
    mounted_file = nested_mnt / "precious.dat"
    mounted_file.write_bytes(b"keep")
    sub_fd = os.open(nested_mnt, os.O_RDONLY | os.O_DIRECTORY)
    try:
        qmt_staging._clean_dir_contents(sub_fd, label="probe", expected_dev=os.fstat(sub_fd).st_dev)
        with pytest.raises(qmt_staging.StagingBoundaryError, match="挂载边界"):
            qmt_staging._clean_dir_contents(
                sub_fd, label="probe", expected_dev=os.fstat(sub_fd).st_dev + 1
            )
    finally:
        qmt_staging.qmt_fsroot.close_fd_or_note(sub_fd, None)
    assert (dest / "tmp" / "mounted_sub").exists()
    # Re-create precious.dat if single-file unlink probe cleared it, verify dir entry guard
    mounted_file.write_bytes(b"keep")
    tmp_fd = os.open(dest / "tmp", os.O_RDONLY | os.O_DIRECTORY)
    try:
        with pytest.raises(qmt_staging.StagingBoundaryError, match="挂载边界"):
            qmt_staging._clean_dir_contents(
                tmp_fd, label="tmp", expected_dev=os.fstat(tmp_fd).st_dev + 1
            )
    finally:
        qmt_staging.qmt_fsroot.close_fd_or_note(tmp_fd, None)
    assert mounted_file.read_bytes() == b"keep"

    # Unvalidated DB stock_code / rel_1m rejected before opening committed paths
    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    conn.execute(
        "INSERT INTO stocks VALUES ('../escape', 'SH', 0, 1, 'new', '../a.csv', '../b.csv', "
        "1, 1, 'a', 'b', 'committed', NULL, 'now')"
    )
    conn.commit()
    conn.close()
    with pytest.raises(qmt_staging.StagingIntegrityError, match="非法"):
        qmt_staging.verify_staging_clean(
            str(dest), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
        )


def test_raw_smb_path_rejected_before_normalization(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    secret = "RawSmbSecret!77"
    with pytest.raises(qmt_staging.StagingBoundaryError) as exc_info:
        qmt_staging.precheck_readonly(
            _opts(src, Path(f"//admin:{secret}@nas.local/share"))
        )
    assert secret not in str(exc_info.value)
    assert exc_info.value.__context__ is None
    with pytest.raises(qmt_staging.StagingBoundaryError) as v_exc:
        qmt_staging.verify_staging_clean(f"smb://u:{secret}@nas/share")
    assert secret not in str(v_exc.value)
