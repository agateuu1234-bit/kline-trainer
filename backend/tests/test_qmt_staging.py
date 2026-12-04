# backend/tests/test_qmt_staging.py
"""Behavior, crash-recovery, budget, FS-whitelist, and redaction tests for qmt_staging."""
from __future__ import annotations

import ast
import builtins
import hashlib
import io
import os
import signal
import sqlite3
import subprocess
import sys
import traceback
from pathlib import Path

import pytest

import qmt_staging
import qmt_staging_fs
import qmt_staging_recovery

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


def test_active_outer_exception_suppressed_in_traceback(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    missing_stg = tmp_path / "no_such_staging"
    outer_secret = "OuterLeak!99"
    for call in (
        lambda: qmt_staging.precheck_readonly(
            _ALLOW(
                source=str(tmp_path / "missing_src"),
                staging_root=str(missing_stg),
                seed="seed-outer",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        ),
        lambda: qmt_staging.verify_staging_clean(
            str(missing_stg),
            allow_ephemeral_fs_for_test=True,
            fs_type_probe=_durable_probe,
        ),
    ):
        with pytest.raises(qmt_staging.StagingError) as exc_info:
            try:
                raise RuntimeError(f"outer smb://svc:{outer_secret}@nas/share")
            except RuntimeError:
                call()
        err = exc_info.value
        assert err.__suppress_context__ is True
        tb_text = "".join(traceback.format_exception(err))
        assert outer_secret not in tb_text
    assert src.exists()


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
    shared_walk = qmt_staging_fs.collect_existing_ancestor_ids(str(src), label="source")
    orig_collect = qmt_staging_fs.collect_existing_ancestor_ids
    collect_calls = 0

    def _mock_collect(norm_path: str, *, label: str):
        nonlocal collect_calls
        collect_calls += 1
        if label == "staging":
            return False, str(src), shared_walk[2]
        return orig_collect(norm_path, label=label)

    monkeypatch.setattr(qmt_staging_fs, "collect_existing_ancestor_ids", _mock_collect)
    with pytest.raises(qmt_staging.StagingBoundaryError, match="重叠"):
        qmt_staging.precheck_readonly(_opts(src, new_dest))
    assert collect_calls >= 1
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
        qmt_staging_fs.clean_dir_contents(
            sub_fd, label="probe", expected_dev=os.fstat(sub_fd).st_dev
        )
        with pytest.raises(qmt_staging.StagingBoundaryError, match="挂载边界"):
            qmt_staging_fs.clean_dir_contents(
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
            qmt_staging_fs.clean_dir_contents(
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


def test_staging_meta_strict_checks_and_wal_immutable_probe(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)

    # 1) Empty staging_meta + foreign table under admissible layout -> SQLite gate -> Branch D
    f_db_dir = tmp_path / "foreign_empty_meta"
    with qmt_staging.open_staging_session(_opts(src, f_db_dir)):
        pass
    db_f = f_db_dir / qmt_staging.SQLITE_DB_NAME
    db_f.unlink()
    conn = sqlite3.connect(str(db_f))
    conn.execute(
        "CREATE TABLE staging_meta "
        "(id INTEGER PRIMARY KEY, tool TEXT, schema_version INTEGER, created_at TEXT)"
    )
    conn.execute("CREATE TABLE foreign_app (k TEXT PRIMARY KEY)")
    conn.commit()
    conn.close()
    sentinel = f_db_dir / "tmp" / "keep.part"
    sentinel.write_text("keep", encoding="utf-8")
    assert qmt_staging_recovery.check_staging_meta_ro(str(db_f)) == "invalid"
    with pytest.raises(qmt_staging.StagingBoundaryError, match="Branch D"):
        qmt_staging.open_staging_session(_opts(src, f_db_dir))
    assert sentinel.read_text(encoding="utf-8") == "keep"

    # 2) Valid staging_meta row but missing core table (`stocks`) -> SQLite gate -> Branch D
    incomplete_dir = tmp_path / "incomplete_tables"
    with qmt_staging.open_staging_session(_opts(src, incomplete_dir)):
        pass
    db_inc = incomplete_dir / qmt_staging.SQLITE_DB_NAME
    db_inc.unlink()
    c2 = sqlite3.connect(str(db_inc))
    c2.execute(
        "CREATE TABLE staging_meta "
        "(id INTEGER PRIMARY KEY, tool TEXT, schema_version INTEGER, created_at TEXT)"
    )
    c2.execute("INSERT INTO staging_meta VALUES (1, 'qmt_staging', 1, '2026-01-01T00:00:00Z')")
    c2.commit()
    c2.close()
    keep2 = incomplete_dir / "tmp" / "keep2.part"
    keep2.write_text("keep2", encoding="utf-8")
    assert qmt_staging_recovery.check_staging_meta_ro(str(db_inc)) == "invalid"
    with pytest.raises(qmt_staging.StagingBoundaryError, match="Branch D"):
        qmt_staging.open_staging_session(_opts(src, incomplete_dir))
    assert keep2.read_text(encoding="utf-8") == "keep2"

    # 3) Empty created_at rejected
    blank_ts = tmp_path / "blank_created_at"
    with qmt_staging.open_staging_session(_opts(src, blank_ts)):
        pass
    c3 = sqlite3.connect(str(blank_ts / qmt_staging.SQLITE_DB_NAME))
    c3.execute("UPDATE staging_meta SET created_at = '   ' WHERE id = 1")
    c3.commit()
    c3.close()
    assert (
        qmt_staging_recovery.check_staging_meta_ro(str(blank_ts / qmt_staging.SQLITE_DB_NAME))
        == "invalid"
    )
    with pytest.raises(qmt_staging.StagingBoundaryError, match="Branch D"):
        qmt_staging.open_staging_session(_opts(src, blank_ts))


def test_wal_mode_foreign_db_immutable_probe_no_sidecars(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    wal_dir = tmp_path / "foreign_wal"
    with qmt_staging.open_staging_session(_opts(src, wal_dir)):
        pass
    db_wal = wal_dir / qmt_staging.SQLITE_DB_NAME
    db_wal.unlink()
    c4 = sqlite3.connect(str(db_wal))
    c4.execute("PRAGMA journal_mode=WAL")
    c4.execute("CREATE TABLE unrelated (id INTEGER PRIMARY KEY)")
    c4.execute("INSERT INTO unrelated VALUES (1)")
    c4.commit()
    c4.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    c4.close()
    for suf in ("-wal", "-shm"):
        p = wal_dir / f"{qmt_staging.SQLITE_DB_NAME}{suf}"
        if p.exists():
            p.unlink()
    assert qmt_staging_recovery.check_staging_meta_ro(str(db_wal)) == "invalid"
    with pytest.raises(qmt_staging.StagingBoundaryError, match="Branch D"):
        qmt_staging.open_staging_session(_opts(src, wal_dir))
    assert not (wal_dir / f"{qmt_staging.SQLITE_DB_NAME}-wal").exists()
    assert not (wal_dir / f"{qmt_staging.SQLITE_DB_NAME}-shm").exists()


def test_clean_dir_contents_same_dev_and_parent_fence(tmp_path: Path) -> None:
    root = tmp_path / "parent"
    sub = root / "child_dir"
    nested = sub / "deep"
    sibling = tmp_path / "other_parent"
    nested.mkdir(parents=True)
    sibling.mkdir()
    precious = sub / "precious.csv"
    precious.write_bytes(b"data")
    (nested / "inner.csv").write_bytes(b"inner")

    root_fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    sub_fd = os.open(sub, os.O_RDONLY | os.O_DIRECTORY)
    sib_fd = os.open(sibling, os.O_RDONLY | os.O_DIRECTORY)
    try:
        dev = os.fstat(root_fd).st_dev
        # Mismatched parent directory (..) or st_dev is rejected before touching child contents
        with pytest.raises(qmt_staging.StagingBoundaryError, match="父目录不匹配"):
            qmt_staging_fs.assert_child_dir_same_dev(
                (sib_fd, sub_fd), label="tmp/child_dir", expected_dev=dev
            )
        with pytest.raises(qmt_staging.StagingBoundaryError, match="挂载边界"):
            qmt_staging_fs.assert_child_dir_same_dev(
                (root_fd, sub_fd), label="tmp/child_dir", expected_dev=dev + 1
            )
        assert precious.read_bytes() == b"data"
    finally:
        for fd in (sib_fd, sub_fd, root_fd):
            qmt_staging.qmt_fsroot.close_fd_or_note(fd, None)

    # Normal cleanup removes nested directories and regular files safely
    sym = root / "link.csv"
    sym.symlink_to(sibling)
    root_fd2 = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        dev2 = os.fstat(root_fd2).st_dev
        with pytest.raises(qmt_staging.StagingBoundaryError, match="符号链接"):
            qmt_staging_fs.clean_dir_contents(root_fd2, label="tmp", expected_dev=dev2)
        sym.unlink()
        qmt_staging_fs.clean_dir_contents(root_fd2, label="tmp", expected_dev=dev2)
        assert list(root.iterdir()) == []
    finally:
        qmt_staging.qmt_fsroot.close_fd_or_note(root_fd2, None)


def test_hot_journal_sqlite_unlinked_still_calls_full_fsync(tmp_path: Path, monkeypatch) -> None:
    src = _write_source_tree(tmp_path)
    dest = tmp_path / "stg_hot_sync"
    with qmt_staging.open_staging_session(_opts(src, dest)) as session:
        session.seal_run(status="completed", source_verified=1)

    killer = (
        "import os, signal, sqlite3\n"
        "conn = sqlite3.connect(os.environ['DB'], isolation_level=None)\n"
        "conn.execute('PRAGMA journal_mode=DELETE')\n"
        "conn.execute('PRAGMA synchronous=FULL')\n"
        "conn.execute('PRAGMA cache_size=1')\n"
        "conn.execute('BEGIN IMMEDIATE')\n"
        "for i in range(40):\n"
        "    conn.execute(\"INSERT OR REPLACE INTO stocks VALUES "
        "(?, 'SH', ?, 9, 'failed', 'a', 'b', 1, 1, 'x', 'y', 'copying', ?, 'now')\", "
        "(f'998{i:03d}.SH', i, 'Q'*500))\n"
        "os.kill(os.getpid(), signal.SIGKILL)\n"
    )
    env = dict(os.environ, DB=str(dest / qmt_staging.SQLITE_DB_NAME))
    proc = subprocess.run([sys.executable, "-c", killer], env=env, check=False)
    assert proc.returncode == -signal.SIGKILL
    journal = dest / qmt_staging.SQLITE_JOURNAL_NAME
    assert journal.is_file()

    fsync_ids: list[tuple[int, int]] = []
    orig_full_fsync = qmt_staging.qmt_fsroot.full_fsync

    def _spy_fsync(fd: int) -> None:
        st = os.fstat(fd)
        fsync_ids.append((st.st_dev, st.st_ino))
        orig_full_fsync(fd)

    monkeypatch.setattr(qmt_staging.qmt_fsroot, "full_fsync", _spy_fsync)
    # Zero stale .tmp files and zero copying rows -> only _cleanup_cold_journal fsyncs stg_fd
    dest_st = os.stat(dest)
    with qmt_staging.open_staging_session(_opts(src, dest)):
        assert not journal.exists()
        assert (dest_st.st_dev, dest_st.st_ino) in fsync_ids


def test_mixed_source_resume_rejected_and_stock_path_secret_redacted(tmp_path: Path) -> None:
    src_a = _write_source_tree(tmp_path / "src_a", codes=("600000.SH", "000001.SZ"))
    src_b = _write_source_tree(tmp_path / "src_b", codes=("600000.SH", "000001.SZ"))
    dest = tmp_path / "stg_mix"
    empty_sha = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    with qmt_staging.open_staging_session(_opts(src_a, dest)) as session:
        stock_dir = dest / "committed" / "600000.SH"
        stock_dir.mkdir()
        (stock_dir / "600000.SH_1分钟.csv").write_bytes(b"")
        (stock_dir / "600000.SH_日线.csv").write_bytes(b"")
        slot = qmt_staging.qmt_pool.Slot(code="600000.SH", market="SH", universe_idx=0)
        session.record_copying(
            slot,
            ("600000.SH/600000.SH_1分钟.csv", "600000.SH/600000.SH_日线.csv"),
            (0, empty_sha, 0, empty_sha),
            1,
        )
        session.commit_stock(slot)
        session.seal_run(status="stopped_cap", source_verified=1)

    stale_tmp = dest / "tmp" / "preserve_on_reject.part"
    stale_tmp.write_text("keep", encoding="utf-8")

    # Different source path even with identical export_log.csv must be rejected cleanly
    with pytest.raises(qmt_staging.StagingIntegrityError, match="混源"):
        qmt_staging.open_staging_session(_opts(src_b, dest))
    assert stale_tmp.read_text(encoding="utf-8") == "keep"

    # Mutated source export_log.csv under same path also rejected
    (src_a / qmt_staging.EXPORT_LOG_NAME).write_text("mutated\n", encoding="utf-8")
    with pytest.raises(qmt_staging.StagingIntegrityError, match="混源"):
        qmt_staging.open_staging_session(_opts(src_a, dest))

    # Tampered stocks.rel_1m with SMB secret -> redacted with no __cause__ or __context__
    secret = "StockPathSecret!55"
    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    conn.execute(
        "UPDATE stocks SET rel_1m = ? WHERE stock_code = '600000.SH'",
        (f"smb://alice:{secret}@nas.local/qmt/600000.SH/a.csv",),
    )
    conn.commit()
    conn.close()
    with pytest.raises(qmt_staging.StagingIntegrityError) as err:
        qmt_staging.verify_staging_clean(
            str(dest), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
        )
    assert secret not in str(err.value)
    assert secret not in qmt_staging.sanitize_exception_text(err.value)
    assert err.value.__cause__ is None and err.value.__context__ is None


def test_corrupted_run_universe_and_quote_containing_smb_redaction(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path)
    dest = tmp_path / "stg_bad_uni"
    with qmt_staging.open_staging_session(_opts(src, dest)):
        pass
    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    conn.execute(
        "UPDATE run_universe SET universe_json = ? WHERE run_id = 1",
        ('{"SH": ["../outside"], "SZ": [], "BJ": []}',),
    )
    conn.commit()
    conn.close()
    with pytest.raises(qmt_staging.StagingIntegrityError, match="run_universe"):
        qmt_staging.open_staging_session(_opts(src, dest))

    quote_samples = [
        ('smb://alice:pa"ssSecret1@nas.local/share', "pa\"ssSecret1"),
        ("smb://alice:pa'ssSecret2@nas.local/share", "pa'ssSecret2"),
        ('smb://alice:pa"ssSecret3/share', "pa\"ssSecret3"),
        ('//alice:pa"ssSecret4/share', "pa\"ssSecret4"),
    ]
    for sample, secret in quote_samples:
        red = qmt_staging.redact_smb_credentials(f"failed '{sample}'")
        assert secret not in red and "ssSecret" not in red

    malformed_samples = (
        'smb://alice:fragA@fragB"fragC@nas.local/share',
        'smb://alice:fragA@fragB"fragC/share',
        'smb://alice:fragA@fragB"fragC fragD/share trailing-drop',
        'smb://alice:fragA@fragB"fragC@nas.local fragD/share trailing-drop',
        '//alice:fragA@fragB"fragC fragD/share trailing-drop',
        r'\\alice:fragA@fragB"fragC fragD\share trailing-drop',
        'smb://alice:fragA@fragB"fragC fragD<fragE>/share trailing-drop',
        'smb://alice:fragA@fragB"fragC fragD>fragE/share trailing-drop',
        '//alice:fragA@fragB"fragC fragD<fragE>/share trailing-drop',
        r'\\alice:fragA@fragB"fragC fragD<fragE>\share trailing-drop',
        '<smb://alice:fragA@fragB"fragC fragD<fragE>/share> trailing-drop',
        'smb://alice:fragA//fragB/share trailing-drop',
        'smb://alice:fragA"//fragB fragC"@nas.local/share trailing-drop',
        'smb://alice:fragA"@fragB//fragC fragD"@nas.local/share trailing-drop',
        'smb://alice:fragA@fragB"//fragC fragD"@nas.local/share trailing-drop',
        'smb://alice:fragA"//fragB fragC"/share trailing-drop',
        r'\\alice:fragA"\\fragB fragC"@nas.local\share trailing-drop',
        'smb://alice"//fragB fragC"@nas.local/share trailing-drop',
        '//alice"//fragB fragC"@nas.local/share trailing-drop',
        '//alice fragB@nas.local/share trailing-drop',
        'smb://alice:fragA"smb://fragB/share trailing-drop',
        'smb://alice:fragA/fragB fragC/share trailing-drop',
        'smb://alice:fragA@fragB/fragC\tfragD@nas.local/share trailing-drop',
        'smb://alice:fragA@fragB/fragC\u00a0fragD@nas.local/share trailing-drop',
        'smb://alice:fragA@nas.local?fragB/fragC trailing-drop',
        'smb://alice:fragA@nas.local#fragB/fragC trailing-drop',
        '<smb://alice:fragA>fragB@nas.local/share> trailing-drop',
        'smb://alice:fragA@fragB/fragC fragD@nas.local/share trailing-drop',
        '//alice:fragA@fragB/fragC fragD@nas.local/share trailing-drop',
        r'\\alice:fragA@fragB\fragC fragD@nas.local\share trailing-drop',
        '<smb://alice:fragA@fragB/fragC>fragD@nas.local/share> trailing-drop',
        '<smb://alice:fragA@fragB/fragC> fragD@nas.local/share trailing-drop',
        '/user:fragA@fragB"fragC/s',
    )
    for payload in malformed_samples:
        raw_msg = f"failed {payload}\nnext-line-ok"
        red_direct = qmt_staging.redact_smb_credentials(raw_msg)
        err_obj = qmt_staging.StagingIntegrityError(raw_msg)
        rendered = qmt_staging.sanitize_exception_text(err_obj)
        for frag in ("alice", "fragA", "fragB", "fragC", "fragD", "fragE", "trailing-drop"):
            assert frag not in red_direct
            assert frag not in str(err_obj)
            assert frag not in rendered
        assert red_direct.startswith("failed ") and red_direct.endswith("\nnext-line-ok")
        assert rendered.startswith("failed ") and rendered.endswith("\nnext-line-ok")
    assert (
        qmt_staging.redact_smb_credentials("failed /user:fragA<fragE>@nas.local/s trailing-ok")
        == "failed /<redacted>@nas.local/s trailing-ok"
    )
    angle_once = qmt_staging.redact_smb_credentials("ok <smb://alice:secret@nas.local/share> ok")
    assert angle_once == "ok <smb://<redacted>@nas.local/share> ok"
    assert qmt_staging.redact_smb_credentials(angle_once) == angle_once
    assert (
        qmt_staging.redact_smb_credentials("//safe.host/share contact bob@example.com")
        == "//safe.host/share contact bob@example.com"
    )
    assert (
        qmt_staging.redact_smb_credentials(
            "smb://nas.local/@GMT-2025.08.20-12.00.00/export_log.csv"
        )
        == "smb://nas.local/@GMT-2025.08.20-12.00.00/export_log.csv"
    )
    assert (
        qmt_staging.redact_smb_credentials("//safe.host failed: /tmp/x")
        == "//safe.host failed: /tmp/x"
    )
    assert (
        qmt_staging.redact_smb_credentials("ok smb://alice:secret@nas.local/share trailing-ok")
        == "ok smb://<redacted>@nas.local/share trailing-ok"
    )
    assert (
        qmt_staging.redact_smb_credentials(
            qmt_staging.redact_smb_credentials("failed reading smb://CORP;svc:Secret!88@nas.local/s")
        )
        == "failed reading smb://<redacted>@nas.local/s"
    )


def test_copying_universe_idx_guard(tmp_path: Path) -> None:
    src = _write_source_tree(tmp_path, codes=("600000.SH", "600001.SH"))

    # Forward recovery must reject copying row whose universe_idx maps to a different stock_code
    dest_idx = tmp_path / "stg_copy_idx"
    empty_sha = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    with qmt_staging.open_staging_session(_opts(src, dest_idx)) as s1:
        cdir = dest_idx / "committed" / "600000.SH"
        cdir.mkdir()
        (cdir / "600000.SH_1分钟.csv").write_bytes(b"")
        (cdir / "600000.SH_日线.csv").write_bytes(b"")
        uni = s1.load_universe()
        bad_idx = 1 if uni["SH"][0] == "600000.SH" else 0
        slot_bad = qmt_staging.qmt_pool.Slot(
            code="600000.SH", market="SH", universe_idx=bad_idx
        )
        s1.record_copying(
            slot_bad,
            ("600000.SH/600000.SH_1分钟.csv", "600000.SH/600000.SH_日线.csv"),
            (0, empty_sha, 0, empty_sha),
            1,
        )
    with pytest.raises(qmt_staging.StagingIntegrityError, match="run_universe"):
        qmt_staging.open_staging_session(_opts(src, dest_idx))
    conn = sqlite3.connect(str(dest_idx / qmt_staging.SQLITE_DB_NAME))
    cur_sh = conn.execute("SELECT cursor_sh FROM runs WHERE run_id = 1").fetchone()[0]
    assert cur_sh == 0
    conn.execute("UPDATE stocks SET universe_idx = 0.5 WHERE stock_code = '600000.SH'")
    conn.commit()
    conn.close()
    with pytest.raises(qmt_staging.StagingIntegrityError, match="run_universe"):
        qmt_staging.open_staging_session(_opts(src, dest_idx))


def _collect_qmt_imports(path: Path, modules: set[str]) -> set[str]:
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    mod = path.stem
    deps: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            mods = (alias.name.split(".")[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module:
            mods = (node.module.split(".")[0],)
        else:
            continue
        deps.update(top for top in mods if top in modules and top != mod)
    return deps


def _assert_acyclic(edges: dict[str, set[str]]) -> None:
    state: dict[str, int] = {}

    def _visit(node: str) -> None:
        state[node] = 1
        for dep in edges[node]:
            st = state.get(dep, 0)
            assert st != 1, f"import cycle detected: {node} -> {dep}"
            if st == 0:
                _visit(dep)
        state[node] = 2

    for mod in sorted(edges):
        if state.get(mod, 0) == 0:
            _visit(mod)


def test_qmt_module_graph_acyclic() -> None:
    backend_dir = Path(qmt_staging.__file__).resolve().parent
    files = sorted(backend_dir.glob("qmt_*.py"))
    modules = {p.stem for p in files}
    edges = {p.stem: _collect_qmt_imports(p, modules) for p in files}
    _assert_acyclic(edges)


def test_qmt_staging_public_api_facade() -> None:
    expected_public = {
        "ALLOWED_TOP_LEVEL_FIXED",
        "BOOTSTRAP_MARKER_NAME",
        "BOOTSTRAP_TMP_RE",
        "COMMITTED_DIR_NAME",
        "CleanStagingSnapshot",
        "DARWIN_DURABLE_FS_WHITELIST",
        "DEFAULT_MAX_BYTES",
        "EXPORT_LOG_NAME",
        "EXPORT_LOG_PART_NAME",
        "LEGACY_4B_MARKERS",
        "LINUX_DURABLE_FS_WHITELIST",
        "LOCK_FILE_NAME",
        "MaxBytesReached",
        "PrecheckResult",
        "RunState",
        "SCHEMA_VERSION",
        "SQLITE_DB_NAME",
        "SQLITE_JOURNAL_NAME",
        "StagingBoundaryError",
        "StagingBudgetError",
        "StagingError",
        "StagingIntegrityError",
        "StagingLockError",
        "StagingOptions",
        "StagingSession",
        "StockRecord",
        "TEST_EPHEMERAL_FS_ALLOWLIST",
        "TMP_DIR_NAME",
        "TOOL_NAME",
        "assert_durable_fs",
        "check_smb_device",
        "detect_fs_type",
        "open_staging_session",
        "precheck_readonly",
        "raise_sanitized",
        "read_regular_file_digest",
        "redact_device_for_diagnostic",
        "redact_smb_credentials",
        "reject_raw_smb_path",
        "sanitize_exception_text",
        "stream_copy_with_budget",
        "verify_staging_clean",
    }
    assert set(qmt_staging.__all__) == expected_public
    for sym in expected_public:
        assert hasattr(qmt_staging, sym), f"missing re-exported symbol {sym}"


def test_linux_static_bind_mount_fence_at_cleanup_boundary(
    tmp_path: Path, monkeypatch
) -> None:
    root = tmp_path / "cleanup_parent"
    sub = root / "bind_sub"
    sub.mkdir(parents=True)
    precious = sub / "precious.csv"
    precious.write_bytes(b"keep-me")
    orig_open = builtins.open
    root_fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)

    def _mismatch_open(path, *args, **kwargs):
        if isinstance(path, str) and path.startswith("/proc/self/fdinfo/"):
            fd_num = int(path.rsplit("/", 1)[1])
            mid = "100" if fd_num == root_fd else "200"
            return io.StringIO(f"pos:\t0\nmnt_id:\t{mid}\n")
        return orig_open(path, *args, **kwargs)

    def _deny_open(path, *args, **kwargs):
        if isinstance(path, str) and path.startswith("/proc/self/fdinfo/"):
            raise PermissionError("denied")
        return orig_open(path, *args, **kwargs)

    monkeypatch.setattr(qmt_staging_fs.sys, "platform", "linux")
    try:
        dev = os.fstat(root_fd).st_dev
        monkeypatch.setattr(builtins, "open", _mismatch_open)
        with pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"):
            qmt_staging_fs.clean_dir_contents(root_fd, label="tmp", expected_dev=dev)
        assert precious.read_bytes() == b"keep-me"

        monkeypatch.setattr(builtins, "open", _deny_open)
        with pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"):
            qmt_staging_fs.clean_dir_contents(root_fd, label="tmp", expected_dev=dev)
        assert precious.read_bytes() == b"keep-me"

        # Flat directory with only a regular file pins the clean_dir_contents entry fdinfo check
        flat = tmp_path / "flat_dir"
        flat.mkdir()
        direct = flat / "direct.csv"
        direct.write_bytes(b"keep-direct")
        flat_fd = os.open(flat, os.O_RDONLY | os.O_DIRECTORY)
        try:
            with pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"):
                qmt_staging_fs.clean_dir_contents(
                    flat_fd, label="tmp", expected_dev=os.fstat(flat_fd).st_dev
                )
        finally:
            qmt_staging.qmt_fsroot.close_fd_or_note(flat_fd, None)
        assert direct.read_bytes() == b"keep-direct"
    finally:
        qmt_staging.qmt_fsroot.close_fd_or_note(root_fd, None)


def test_linux_tmp_mount_fence_on_session_open(tmp_path: Path, monkeypatch) -> None:
    src = _write_source_tree(tmp_path / "src_mnt")
    stg = tmp_path / "stg_mnt"
    with qmt_staging.open_staging_session(_opts(src, stg)) as sess:
        sess.seal_run(status="completed", source_verified=1)
    tmp_keep = stg / "tmp" / "operator_file.csv"
    tmp_keep.write_bytes(b"safe")
    tmp_ino = (stg / "tmp").stat().st_ino
    orig_open = builtins.open

    def _by_ino_open(path, *args, **kwargs):
        if isinstance(path, str) and path.startswith("/proc/self/fdinfo/"):
            fd_num = int(path.rsplit("/", 1)[1])
            mid = "22" if os.fstat(fd_num).st_ino == tmp_ino else "11"
            return io.StringIO(f"pos:\t0\nmnt_id:\t{mid}\n")
        return orig_open(path, *args, **kwargs)

    monkeypatch.setattr(qmt_staging_fs.sys, "platform", "linux")
    monkeypatch.setattr(builtins, "open", _by_ino_open)
    with pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"):
        qmt_staging.open_staging_session(
            _ALLOW(
                source=str(src),
                staging_root=str(stg),
                seed="seed-1",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=lambda _t: "ext4",
            )
        )
    assert tmp_keep.read_bytes() == b"safe"


def test_lock_close_on_fsync_failure_and_session_unwind_order(
    tmp_path: Path, monkeypatch
) -> None:
    stg = tmp_path / "stg_lock"
    stg.mkdir()
    stg_fd = os.open(stg, os.O_RDONLY | os.O_DIRECTORY)
    try:
        monkeypatch.setattr(
            qmt_staging.qmt_fsroot,
            "full_fsync",
            lambda _fd: (_ for _ in ()).throw(OSError("fsync boom")),
        )
        with pytest.raises(OSError, match="fsync boom"):
            qmt_staging_fs.acquire_staging_lock(
                stg_fd, qmt_staging.LOCK_FILE_NAME, exclusive=True, create=True
            )
        monkeypatch.undo()
        lock_fd, _ = qmt_staging_fs.acquire_staging_lock(
            stg_fd, qmt_staging.LOCK_FILE_NAME, exclusive=True, create=False
        )
        qmt_staging.qmt_fsroot.close_fd_or_note(lock_fd, None)
    finally:
        qmt_staging.qmt_fsroot.close_fd_or_note(stg_fd, None)

    src = _write_source_tree(tmp_path / "src_unwind")
    dest = tmp_path / "stg_unwind"
    events: list[str] = []
    orig_branch = qmt_staging_recovery.open_branch_connection
    orig_close = qmt_staging.qmt_fsroot.close_fd_or_note

    def _spy_branch(*args, **kwargs):
        lfd, conn = orig_branch(*args, **kwargs)

        class _ConnProxy:
            def __getattr__(self, name):
                return getattr(conn, name)

            def close(self) -> None:
                events.append("conn.close")
                conn.close()

        def _spy_close(fd: int, extra) -> None:
            if fd == lfd:
                events.append("lock_fd.close")
            orig_close(fd, extra)

        monkeypatch.setattr(qmt_staging.qmt_fsroot, "close_fd_or_note", _spy_close)
        return lfd, _ConnProxy()

    monkeypatch.setattr(qmt_staging_recovery, "open_branch_connection", _spy_branch)
    monkeypatch.setattr(
        qmt_staging,
        "_open_checked_subdir",
        lambda *_a, **_kw: (_ for _ in ()).throw(qmt_staging.StagingBoundaryError("subdir fail")),
    )
    with pytest.raises(qmt_staging.StagingBoundaryError, match="subdir fail"):
        qmt_staging.open_staging_session(_opts(src, dest))
    assert "conn.close" in events and "lock_fd.close" in events
    assert events.index("conn.close") < events.index("lock_fd.close")
