# backend/tests/test_qmt_fetch.py
"""Behavior, bidirectional crash recovery, quota retry, cap, and CLI tests for qmt_fetch."""
from __future__ import annotations

import io
import os
import sqlite3
import sys
import traceback
from pathlib import Path

import pytest

import qmt_fetch
import qmt_fsroot
import qmt_staging
import qmt_staging_fs
import qmt_staging_recovery

_DURABLE_FS = "ext4" if sys.platform.startswith("linux") else "apfs"

_NAMES = {
    "600000.SH": "浦发银行",
    "600001.SH": "邯郸钢铁",
    "000001.SZ": "平安银行",
    "430047.BJ": "诺思兰德",
}


class _InjectedCrash(BaseException):
    """Simulated SIGKILL/power-loss abort inside on_stage hook."""


def _durable_probe(_target: int | str) -> str:
    return _DURABLE_FS


def _write_csv(path: Path, body: str) -> int:
    data = body.encode("utf-8")
    path.write_bytes(data)
    return len(data)


def _create_source(
    base: Path,
    codes: tuple[str, ...] = ("600000.SH", "000001.SZ"),
    *,
    payload_repeat: int = 1,
    skip_pair: set[str] | None = None,
) -> Path:
    src = base / "qmt_src"
    dir_1m = src / "1分钟K线_前复权"
    dir_daily = src / "日K线_前复权"
    dir_1m.mkdir(parents=True, exist_ok=True)
    dir_daily.mkdir(parents=True, exist_ok=True)
    skipped = skip_pair or set()

    log_lines = ["stock,period,status,rows,first_time,last_time"]
    row_1m = "20250820150000,10,11,9,10,100,1000\n" * payload_repeat
    row_d = "20250820,10,11,9,10,100,1000\n" * payload_repeat
    for code in codes:
        log_lines.append(f"{code},1分钟K线,ok,1000,20250102093000,20250820150000")
        log_lines.append(f"{code},1d,ok,800,20220601,20250820")
        if code in skipped:
            continue
        cname = _NAMES.get(code, "样本股")
        _write_csv(
            dir_1m / f"{code}_{cname}_1分钟K线_前复权.csv",
            "time,open,high,low,close,volume,amount\n" + row_1m,
        )
        _write_csv(
            dir_daily / f"{code}_{cname}_日K线_前复权.csv",
            "time,open,high,low,close,volume,amount\n" + row_d,
        )
    (src / qmt_staging.EXPORT_LOG_NAME).write_text("\n".join(log_lines) + "\n", encoding="utf-8")
    return src


def _fetch_opts(
    src: Path,
    dest: Path,
    *,
    quota: dict[str, int] | None = None,
    max_bytes: int = 10_000_000,
    confirm: bool = True,
    on_stage=None,
) -> qmt_fetch.FetchOptions:
    return qmt_fetch.FetchOptions(
        source=str(src),
        staging_root=str(dest),
        seed="seed-fetch",
        quota=quota,
        max_bytes=max_bytes,
        confirm_no_export_window=confirm,
        allow_ephemeral_fs_for_test=True,
        fs_type_probe=_durable_probe,
        on_stage=on_stage,
    )


def _pair_sizes(src: Path, code: str) -> int:
    cname = _NAMES[code]
    b1 = (src / "1分钟K线_前复权" / f"{code}_{cname}_1分钟K线_前复权.csv").stat().st_size
    bd = (src / "日K线_前复权" / f"{code}_{cname}_日K线_前复权.csv").stat().st_size
    return b1 + bd


# ---------------------------------------------------------------------------
# 1. Happy path + CLI + verify_staging_clean
# ---------------------------------------------------------------------------


def test_cli_happy_path_and_verify_staging_clean(tmp_path: Path, monkeypatch) -> None:
    monkeypatch.setattr(qmt_staging_fs, "detect_fs_type", lambda *_, **__: _DURABLE_FS)
    codes = ("600000.SH", "600001.SH", "000001.SZ", "430047.BJ")
    src = _create_source(tmp_path, codes=codes)
    dest = tmp_path / "stg_cli"
    out, err = io.StringIO(), io.StringIO()

    rc = qmt_fetch.main(
        [
            "--source",
            str(src),
            "--dest",
            str(dest),
            "--seed",
            "seed-cli",
            "--quota",
            "SH=2,SZ=1,BJ=1",
            "--confirm-no-export-window",
        ],
        stdout=out,
        stderr=err,
    )
    assert rc == 0, err.getvalue()
    assert "status=completed" in out.getvalue()
    assert err.getvalue() == ""

    snap = qmt_staging.verify_staging_clean(
        str(dest), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
    )
    assert snap.run.status == "completed"
    assert snap.run.source_verified == 1
    assert set(snap.committed_stocks) == set(codes)


# ---------------------------------------------------------------------------
# 2. Bidirectional crash recovery: after_txn1, after_rename, before_seal
# ---------------------------------------------------------------------------


def test_crash_after_txn1_rolls_back_new_and_prior_failed(tmp_path: Path) -> None:
    # Part A: prior_status='new' crash at after_txn1 -> row deleted cleanly, tmp purged
    src = _create_source(tmp_path, codes=("600000.SH",))
    dest_new = tmp_path / "stg_txn1_new"

    def _abort_txn1(stage: str, _code: str | None) -> None:
        if stage == "after_txn1":
            raise _InjectedCrash("kill-after-txn1")

    with pytest.raises(_InjectedCrash):
        qmt_fetch.run_fetch(_fetch_opts(src, dest_new, on_stage=_abort_txn1))

    assert (dest_new / "tmp" / "600000.SH").is_dir()
    assert not (dest_new / "committed" / "600000.SH").exists()

    res = qmt_fetch.run_fetch(_fetch_opts(src, dest_new))
    assert res.exit_code == 0 and res.status == "completed" and res.committed_count == 1
    snap = qmt_staging.verify_staging_clean(
        str(dest_new), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
    )
    assert snap.committed_stocks["600000.SH"].attempts == 1

    # Part B: prior_status='failed' (attempts=1) fixed before retry, crash at after_txn1
    src_b = _create_source(tmp_path / "b", codes=("600000.SH",), skip_pair={"600000.SH"})
    dest_prev = tmp_path / "stg_txn1_failed"
    res1 = qmt_fetch.run_fetch(_fetch_opts(src_b, dest_prev))
    assert res1.failed_count == 1

    # Fix missing CSVs in src_b and crash right after record_copying (txn1)
    _create_source(tmp_path / "b", codes=("600000.SH",))
    with pytest.raises(_InjectedCrash):
        qmt_fetch.run_fetch(_fetch_opts(src_b, dest_prev, on_stage=_abort_txn1))

    # Reopen should roll back 'copying' to 'failed' with attempts=1 before copying again
    with qmt_staging.open_staging_session(
        qmt_staging.StagingOptions(
            source=str(src_b),
            staging_root=str(dest_prev),
            seed="seed-fetch",
            max_bytes=10_000_000,
            allow_ephemeral_fs_for_test=True,
            fs_type_probe=_durable_probe,
        )
    ) as session:
        rec = session.get_stock_record("600000.SH")
        assert rec is not None and rec.status == "failed" and rec.attempts == 1

    res2 = qmt_fetch.run_fetch(_fetch_opts(src_b, dest_prev))
    assert res2.exit_code == 0 and res2.committed_count == 1
    snap_b = qmt_staging.verify_staging_clean(
        str(dest_prev), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
    )
    assert snap_b.committed_stocks["600000.SH"].attempts == 2


def test_crash_after_rename_forward_promotes_and_rejects_tamper(tmp_path: Path) -> None:
    src = _create_source(tmp_path, codes=("600000.SH",))
    dest = tmp_path / "stg_rename"

    def _abort_rename(stage: str, _code: str | None) -> None:
        if stage == "after_rename":
            raise _InjectedCrash("kill-after-rename")

    with pytest.raises(_InjectedCrash):
        qmt_fetch.run_fetch(_fetch_opts(src, dest, on_stage=_abort_rename))

    assert (dest / "committed" / "600000.SH").is_dir()
    # Next run with verify_existing=True promotes without re-copying & finishes
    res = qmt_fetch.run_fetch(_fetch_opts(src, dest))
    assert res.exit_code == 0 and res.status == "completed"
    snap = qmt_staging.verify_staging_clean(
        str(dest), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
    )
    assert snap.run.cursor_sh == 1

    # Same-length byte mutation in after_rename state -> StagingIntegrityError
    dest_bad = tmp_path / "stg_rename_bad"
    with pytest.raises(_InjectedCrash):
        qmt_fetch.run_fetch(_fetch_opts(src, dest_bad, on_stage=_abort_rename))
    p1 = dest_bad / "committed" / "600000.SH" / "600000.SH_浦发银行_1分钟K线_前复权.csv"
    orig_b = p1.read_bytes()
    p1.write_bytes(orig_b[:-2] + (b"X" if orig_b[-2:-1] != b"X" else b"Y") + orig_b[-1:])
    with pytest.raises(qmt_staging.StagingIntegrityError):
        qmt_fetch.run_fetch(_fetch_opts(src, dest_bad))


def test_before_seal_empty_worklist_drift_and_window_proof(
    tmp_path: Path, monkeypatch
) -> None:
    src = _create_source(tmp_path, codes=("600000.SH",))
    dest = tmp_path / "stg_seal"

    def _abort_seal(stage: str, _code: str | None) -> None:
        if stage == "before_seal":
            raise _InjectedCrash("kill-before-seal")

    with pytest.raises(_InjectedCrash):
        qmt_fetch.run_fetch(_fetch_opts(src, dest, on_stage=_abort_seal))

    # Empty worklist re-run seals status='completed', source_verified=1
    res = qmt_fetch.run_fetch(_fetch_opts(src, dest))
    assert res.exit_code == 0 and res.status == "completed" and res.source_verified == 1

    # Missing window proof fails sealing with rc=1, source_verified=0
    dest_np = tmp_path / "stg_noproof"
    res_np = qmt_fetch.run_fetch(_fetch_opts(src, dest_np, confirm=False))
    assert res_np.exit_code == 1 and res_np.status == "failed" and res_np.source_verified == 0

    # Plain source directory without matching snapshot token component must fail closed
    with pytest.raises(qmt_staging.StagingBoundaryError, match="--snapshot-gmt-token"):
        qmt_fetch.run_fetch(
            qmt_fetch.FetchOptions(
                source=str(src),
                staging_root=str(tmp_path / "stg_plain_tok"),
                seed="seed-fetch",
                max_bytes=10_000_000,
                snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        )

    # Writable @GMT-... directory without confirm window or read-only backing must fail closed
    snap_src = _create_source(tmp_path / "@GMT-2025.08.20-12.00.00", codes=("600000.SH",))
    writable_dest = tmp_path / "stg_gmt_writable"
    with pytest.raises(qmt_staging.StagingBoundaryError, match="ST_RDONLY"):
        qmt_fetch.run_fetch(
            qmt_fetch.FetchOptions(
                source=str(snap_src),
                staging_root=str(writable_dest),
                seed="seed-fetch",
                max_bytes=10_000_000,
                snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        )
    assert not writable_dest.exists()

    # Both 0o755 and 0o555 dirs on writable mounts must fail closed without ST_RDONLY
    snap_src.chmod(0o555)
    try:
        with pytest.raises(qmt_staging.StagingBoundaryError, match="ST_RDONLY"):
            qmt_fetch.run_fetch(
                qmt_fetch.FetchOptions(
                    source=str(snap_src),
                    staging_root=str(tmp_path / "stg_gmt_0555"),
                    seed="seed-fetch",
                    max_bytes=10_000_000,
                    snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
                    allow_ephemeral_fs_for_test=True,
                    fs_type_probe=_durable_probe,
                )
            )
    finally:
        snap_src.chmod(0o755)

    # Read-only mount (ST_RDONLY via fstatvfs) seals cleanly without --confirm-no-export-window
    dest_tok = tmp_path / "stg_gmt_token"
    orig_fstatvfs = os.fstatvfs
    rdonly_flag = getattr(os, "ST_RDONLY", 1)

    class _RdOnlyVfs:
        def __init__(self, inner: os.statvfs_result) -> None:
            self._inner = inner
            self.f_flag = inner.f_flag | rdonly_flag

        def __getattr__(self, name: str):
            return getattr(self._inner, name)

    monkeypatch.setattr(os, "fstatvfs", lambda fd: _RdOnlyVfs(orig_fstatvfs(fd)))
    res_tok = qmt_fetch.run_fetch(
        qmt_fetch.FetchOptions(
            source=str(snap_src),
            staging_root=str(dest_tok),
            seed="seed-fetch",
            max_bytes=10_000_000,
            snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
            allow_ephemeral_fs_for_test=True,
            fs_type_probe=_durable_probe,
        )
    )
    monkeypatch.undo()
    assert res_tok.exit_code == 0 and res_tok.status == "completed" and res_tok.source_verified == 1

    # Explicit read-only mount probe override (covers read-only CIFS/NFS on root CI)
    dest_probe = tmp_path / "stg_gmt_probe"
    res_probe = qmt_fetch.run_fetch(
        qmt_fetch.FetchOptions(
            source=str(snap_src),
            staging_root=str(dest_probe),
            seed="seed-fetch",
            max_bytes=10_000_000,
            snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
            allow_ephemeral_fs_for_test=True,
            fs_type_probe=_durable_probe,
            source_readonly_probe=lambda _fd: True,
        )
    )
    assert res_probe.exit_code == 0 and res_probe.source_verified == 1
    with pytest.raises(qmt_staging.StagingBoundaryError, match="ST_RDONLY"):
        qmt_fetch.run_fetch(
            qmt_fetch.FetchOptions(
                source=str(snap_src),
                staging_root=str(tmp_path / "stg_gmt_probe_false"),
                seed="seed-fetch",
                max_bytes=10_000_000,
                snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
                source_readonly_probe=lambda _fd: False,
            )
        )

    # Source export_log.csv drift before seal fails with rc=1
    src_d = _create_source(tmp_path / "drift", codes=("600000.SH",))
    dest_d = tmp_path / "stg_drift"

    def _mutate_during_run(stage: str, _code: str | None) -> None:
        if stage == "before_seal":
            p = src_d / qmt_staging.EXPORT_LOG_NAME
            p.write_text(p.read_text(encoding="utf-8") + " ", encoding="utf-8")

    res_d = qmt_fetch.run_fetch(_fetch_opts(src_d, dest_d, on_stage=_mutate_during_run))
    assert res_d.exit_code == 1 and res_d.status == "failed" and res_d.source_verified == 0


# ---------------------------------------------------------------------------
# 3. qmt_pool retry draining without consuming quota
# ---------------------------------------------------------------------------


def test_retry_draining_without_consuming_quota(tmp_path: Path) -> None:
    src = _create_source(
        tmp_path,
        codes=("600000.SH", "600001.SH"),
        skip_pair={"600000.SH"},
    )
    dest = tmp_path / "stg_retry"

    # Run 1 with SH=1: attempts 600000.SH -> fails (attempts=1), cursor_sh=1
    r1 = qmt_fetch.run_fetch(_fetch_opts(src, dest, quota={"SH": 1, "SZ": 0, "BJ": 0}))
    assert r1.failed_count == 1 and r1.committed_count == 0

    # Fix 600000.SH pair; Run 2 with cumulative SH=2 retries 600000.SH AND fills SH[1]
    _create_source(tmp_path, codes=("600000.SH", "600001.SH"))
    r2 = qmt_fetch.run_fetch(_fetch_opts(src, dest, quota={"SH": 2, "SZ": 0, "BJ": 0}))
    assert r2.committed_count == 2 and r2.failed_count == 0

    # Also test retry limit exhaustion at attempts == RETRY_LIMIT (2)
    src2 = _create_source(
        tmp_path / "exhaust",
        codes=("600000.SH",),
        skip_pair={"600000.SH"},
    )
    dest2 = tmp_path / "stg_exhaust"
    assert qmt_fetch.run_fetch(_fetch_opts(src2, dest2)).failed_count == 1
    assert qmt_fetch.run_fetch(_fetch_opts(src2, dest2)).failed_count == 1
    # 3rd run: exhausted (attempts=2), planner skips it completely -> committed=0, failed=0
    r3 = qmt_fetch.run_fetch(_fetch_opts(src2, dest2))
    assert r3.committed_count == 0 and r3.failed_count == 0


# ---------------------------------------------------------------------------
# 4. Scheme 1 --max-bytes boundaries & lowered resume rejection
# ---------------------------------------------------------------------------


def test_scheme1_max_bytes_runtime_cap_exact_cap_and_resume(tmp_path: Path) -> None:
    src = _create_source(
        tmp_path,
        codes=("600000.SH", "600001.SH"),
        payload_repeat=20,
    )
    log_bytes = (src / qmt_staging.EXPORT_LOG_NAME).stat().st_size
    c1 = _pair_sizes(src, "600000.SH")
    c2 = _pair_sizes(src, "600001.SH")

    # Bootstrap overflow writes zero directories/DB
    dest_boot = tmp_path / "stg_boot_over"
    with pytest.raises(qmt_staging.StagingBudgetError):
        qmt_fetch.run_fetch(_fetch_opts(src, dest_boot, max_bytes=log_bytes - 1))
    assert not dest_boot.exists()

    # Runtime overflow after 1st stock + partial 2nd stock budget -> stops clean, attempts unbumped
    cap_mid = log_bytes + c1 + 10
    dest_mid = tmp_path / "stg_mid"
    r_mid = qmt_fetch.run_fetch(_fetch_opts(src, dest_mid, max_bytes=cap_mid))
    assert r_mid.exit_code == 0 and r_mid.status == "stopped_cap" and r_mid.cap_hit is True
    assert r_mid.committed_count == 1
    assert not (dest_mid / "tmp" / "600001.SH").exists()

    conn = sqlite3.connect(str(dest_mid / qmt_staging.SQLITE_DB_NAME))
    assert conn.execute("SELECT status FROM stocks WHERE stock_code='600001.SH'").fetchone() is None
    assert conn.execute("SELECT cursor_sh FROM runs WHERE run_id=1").fetchone()[0] == 1
    conn.close()

    # Resume lowered (< committed_payload_bytes = log_bytes + c1) -> StagingBudgetError, untouched
    committed_now = log_bytes + c1
    with pytest.raises(qmt_staging.StagingBudgetError):
        qmt_fetch.run_fetch(_fetch_opts(src, dest_mid, max_bytes=committed_now - 1))

    # Resume equal (== committed_payload_bytes) -> seals stopped_cap without copying 600001.SH
    r_eq = qmt_fetch.run_fetch(_fetch_opts(src, dest_mid, max_bytes=committed_now))
    assert r_eq.status == "stopped_cap" and r_eq.committed_count == 0

    # Resume raised (>= log_bytes + c1 + c2) -> completes remaining 600001.SH despite SQLite size!
    exact_cap = log_bytes + c1 + c2
    assert (dest_mid / qmt_staging.SQLITE_DB_NAME).stat().st_size > 0
    r_exact = qmt_fetch.run_fetch(_fetch_opts(src, dest_mid, max_bytes=exact_cap))
    assert r_exact.exit_code == 0 and r_exact.status == "completed" and r_exact.committed_count == 1
    snap = qmt_staging.verify_staging_clean(
        str(dest_mid), allow_ephemeral_fs_for_test=True, fs_type_probe=_durable_probe
    )
    assert set(snap.committed_stocks) == {"600000.SH", "600001.SH"}


def test_scheme1_post_precheck_growth_and_zero_overbudget_write(
    tmp_path: Path, monkeypatch
) -> None:
    src = _create_source(tmp_path, codes=("600000.SH", "600001.SH"), payload_repeat=20)
    log_path = src / qmt_staging.EXPORT_LOG_NAME
    log_bytes = log_path.stat().st_size

    # Post-precheck export_log.csv growth during bootstrap deletes .part & creates 0 runs rows
    orig_copy = qmt_staging_recovery.copy_or_adopt_export_log
    grown = False

    def _grow_before_copy(*args, **kwargs):
        nonlocal grown
        if not grown:
            grown = True
            log_path.write_text(
                log_path.read_text(encoding="utf-8") + ("Z" * 100), encoding="utf-8"
            )
        return orig_copy(*args, **kwargs)

    monkeypatch.setattr(qmt_staging_recovery, "copy_or_adopt_export_log", _grow_before_copy)
    dest_grow = tmp_path / "stg_grow"
    with pytest.raises(qmt_staging.StagingBudgetError, match="超出"):
        qmt_fetch.run_fetch(_fetch_opts(src, dest_grow, max_bytes=log_bytes))
    assert grown
    assert not (dest_grow / "tmp" / qmt_staging.EXPORT_LOG_PART_NAME).exists()
    conn = sqlite3.connect(str(dest_grow / qmt_staging.SQLITE_DB_NAME))
    assert conn.execute("SELECT COUNT(*) FROM runs").fetchone()[0] == 0
    conn.close()
    monkeypatch.undo()

    # Runtime overflow spies on _write_all across small 32B chunks: CSV payload never exceeds cap
    src2 = _create_source(tmp_path / "s2", codes=("600000.SH", "600001.SH"), payload_repeat=20)
    b2_log = (src2 / qmt_staging.EXPORT_LOG_NAME).stat().st_size
    c1 = _pair_sizes(src2, "600000.SH")
    cap = b2_log + c1 + 40
    monkeypatch.setattr(qmt_staging_fs, "_READ_CHUNK_BYTES", 32)
    orig_write = qmt_fsroot._write_all
    written_sizes: list[int] = []
    in_meta = False
    marker_called = False
    orig_marker = qmt_staging_recovery.write_bootstrap_marker

    def _spy_write(fd: int, data: bytes) -> None:
        if not in_meta:
            written_sizes.append(len(data))
        orig_write(fd, data)

    def _wrap_marker(stg_fd: int) -> None:
        nonlocal in_meta, marker_called
        in_meta = True
        marker_called = True
        try:
            orig_marker(stg_fd)
        finally:
            in_meta = False

    monkeypatch.setattr(qmt_staging_recovery, "write_bootstrap_marker", _wrap_marker)
    monkeypatch.setattr(qmt_fsroot, "_write_all", _spy_write)
    r = qmt_fetch.run_fetch(_fetch_opts(src2, tmp_path / "stg_spy", max_bytes=cap))
    assert marker_called
    assert 32 in written_sizes
    assert r.status == "stopped_cap" and r.cap_hit is True
    assert b2_log + c1 < sum(written_sizes) <= cap


# ---------------------------------------------------------------------------
# 5. Source boundary (symlink/FIFO), invalid CLI, SMB stderr/DB redaction
# ---------------------------------------------------------------------------


def test_source_symlink_and_fifo_fail_closed(tmp_path: Path) -> None:
    # Symlink in source period dir
    src_sym = _create_source(tmp_path / "sym", codes=("600000.SH",))
    target = src_sym / "1分钟K线_前复权" / "600000.SH_浦发银行_1分钟K线_前复权.csv"
    sym_csv = src_sym / "1分钟K线_前复权" / "600001.SH_假_1分钟K线_前复权.csv"
    sym_csv.symlink_to(target)
    with pytest.raises(qmt_staging.StagingBoundaryError, match="符号链接"):
        qmt_fetch.run_fetch(_fetch_opts(src_sym, tmp_path / "stg_sym"))

    # FIFO masquerading as source CSV must fail without blocking O_NONBLOCK
    src_fifo = _create_source(tmp_path / "fifo", codes=("600000.SH",), skip_pair={"600000.SH"})
    fifo_1m = src_fifo / "1分钟K线_前复权" / "600000.SH_浦发银行_1分钟K线_前复权.csv"
    os.mkfifo(fifo_1m)
    _write_csv(src_fifo / "日K线_前复权" / "600000.SH_浦发银行_日K线_前复权.csv", "a,b\n1,2\n")
    with pytest.raises(qmt_staging.StagingBoundaryError, match="普通文件"):
        qmt_fetch.run_fetch(_fetch_opts(src_fifo, tmp_path / "stg_fifo"))


def test_cli_invalid_args_and_smb_redaction_in_stderr_and_db(
    tmp_path: Path, monkeypatch
) -> None:
    monkeypatch.setattr(qmt_staging_fs, "detect_fs_type", lambda *_, **__: _DURABLE_FS)
    # Invalid CLI arguments & raw UNC input (never echoed) -> rc=2 cleanly
    d_arg = str(tmp_path / "d")
    raw_secret = "CliSecret!99"
    with pytest.raises(qmt_staging.StagingBoundaryError) as rf_exc:
        qmt_fetch.run_fetch(
            qmt_fetch.FetchOptions(
                source=f"smb://alice:{raw_secret}@nas.local/@GMT-2025.08.20-12.00.00",
                staging_root=d_arg,
                seed="s",
                snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
            )
        )
    assert raw_secret not in str(rf_exc.value)
    assert raw_secret not in qmt_staging.sanitize_exception_text(rf_exc.value)
    assert rf_exc.value.__cause__ is None and rf_exc.value.__context__ is None
    out_unc, err_unc = io.StringIO(), io.StringIO()
    assert (
        qmt_fetch.main(
            [
                "--source",
                f"//admin:{raw_secret}@nas.local/share",
                "--dest",
                d_arg,
                "--seed",
                "s",
            ],
            stdout=out_unc,
            stderr=err_unc,
        )
        == 2
    )
    assert raw_secret not in err_unc.getvalue()
    bad_cases = [
        [],
        ["--source", str(tmp_path), "--dest", d_arg, "--seed", "s", "--max-bytes", "0"],
        ["--source", str(tmp_path), "--dest", d_arg, "--seed", "s", "--quota", "HK=1"],
        [
            "--source",
            str(tmp_path),
            "--dest",
            str(tmp_path / "d"),
            "--seed",
            "s",
            "--confirm-no-export-window",
            "--snapshot-gmt-token",
            "@GMT-2025.08.20-12.00.00",
        ],
    ]
    for argv in bad_cases:
        out, err = io.StringIO(), io.StringIO()
        assert qmt_fetch.main(argv, stdout=out, stderr=err) == 2

    # Inject SMB secret into copy error -> verify redacted in stocks.error_reason and CLI stderr
    src = _create_source(tmp_path, codes=("600000.SH",))
    dest = tmp_path / "stg_smb"
    orig_copy = qmt_staging.stream_copy_with_budget
    copy_intercepted = False

    def _boom_copy(
        src_dir_fd, src_rel, dst_dir_fd, dst_name, *, max_chunk_total, src_validator=None
    ):
        nonlocal copy_intercepted
        if src_rel == qmt_staging.EXPORT_LOG_NAME:
            return orig_copy(
                src_dir_fd,
                src_rel,
                dst_dir_fd,
                dst_name,
                max_chunk_total=max_chunk_total,
                src_validator=src_validator,
            )
        copy_intercepted = True
        raise OSError("failed reading smb://CORP;svc:MegaSecret!88@nas.local/qmt/600000.SH")

    monkeypatch.setattr(qmt_staging, "stream_copy_with_budget", _boom_copy)
    res = qmt_fetch.run_fetch(_fetch_opts(src, dest))
    assert copy_intercepted
    assert res.failed_count == 1
    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    row = conn.execute("SELECT error_reason FROM stocks WHERE stock_code='600000.SH'").fetchone()
    reason = row[0]
    conn.close()
    assert reason and "MegaSecret!88" not in reason and "<redacted>@nas.local" in reason

    def _boom_run(_opts):
        raise qmt_staging.StagingBoundaryError(
            "bad mount //admin:UltraSecret42@fileserver/share"
        )

    monkeypatch.setattr(qmt_fetch, "run_fetch", _boom_run)
    out, err = io.StringIO(), io.StringIO()
    rc = qmt_fetch.main(
        [
            "--source",
            str(src),
            "--dest",
            str(tmp_path / "d2"),
            "--seed",
            "s",
            "--confirm-no-export-window",
        ],
        stdout=out,
        stderr=err,
    )
    assert rc == 1
    assert "UltraSecret42" not in err.getvalue()
    assert "<redacted>@fileserver/share" in err.getvalue()


def test_crash_resume_export_log_drift_seals_failed_and_cleanup_guards(
    tmp_path: Path, monkeypatch
) -> None:
    src = _create_source(tmp_path / "crash_drift", codes=("600000.SH",))
    dest = tmp_path / "stg_crash_drift"

    def _abort_before_seal(stage: str, _code: str | None) -> None:
        if stage == "before_seal":
            raise _InjectedCrash("crash-before-seal")

    with pytest.raises(_InjectedCrash):
        qmt_fetch.run_fetch(_fetch_opts(src, dest, on_stage=_abort_before_seal))

    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    row_mid = conn.execute("SELECT status, source_verified FROM runs WHERE run_id = 1").fetchone()
    conn.close()
    assert row_mid == ("running", 0)

    # Mutate export_log.csv on the SAME source path -> empty-plan resume must seal failed
    exp = src / qmt_staging.EXPORT_LOG_NAME
    exp.write_text(exp.read_text(encoding="utf-8") + " ", encoding="utf-8")
    res = qmt_fetch.run_fetch(_fetch_opts(src, dest))
    assert res.exit_code == 1 and res.status == "failed" and res.source_verified == 0

    conn = sqlite3.connect(str(dest / qmt_staging.SQLITE_DB_NAME))
    row_after = conn.execute(
        "SELECT status, source_verified FROM runs WHERE run_id = 1"
    ).fetchone()
    conn.close()
    assert row_after == ("failed", 0)

    # Guard _cleanup_tmp_stock_dir input and verify lookup err skips cleanup
    probe_dir_fd = os.open(tmp_path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        with pytest.raises(qmt_staging.StagingIntegrityError):
            qmt_fetch._cleanup_tmp_stock_dir(probe_dir_fd, "../escape")
    finally:
        qmt_staging.qmt_fsroot.close_fd_or_note(probe_dir_fd, None)

    cleanup_calls: list[str] = []
    monkeypatch.setattr(
        qmt_fetch, "_cleanup_tmp_stock_dir", lambda _fd, c: cleanup_calls.append(c)
    )
    src_miss = _create_source(tmp_path / "miss", codes=("600000.SH",), skip_pair={"600000.SH"})
    dest_miss = tmp_path / "stg_miss"
    res_miss = qmt_fetch.run_fetch(_fetch_opts(src_miss, dest_miss))
    assert res_miss.failed_count == 1
    assert cleanup_calls == []


def test_cli_quote_containing_smb_redacted_and_suppressed(tmp_path: Path) -> None:
    d_arg = str(tmp_path / "d")
    pre = "QuoPre77"
    suf = "QuoSuf88"
    bad_cred_uri = f'smb://alice:{pre}"{suf}@nas.local/share'
    cases = [
        ["--source", bad_cred_uri, "--dest", d_arg, "--seed", "s"],
        ["--source", str(tmp_path), "--dest", d_arg, "--seed", "s", "--quota", bad_cred_uri],
        ["--source", str(tmp_path), "--dest", d_arg, "--seed", "s", "--max-bytes", bad_cred_uri],
        ["--source", str(tmp_path), "--dest", d_arg, "--seed", "s", bad_cred_uri],
    ]
    for argv in cases:
        out, err = io.StringIO(), io.StringIO()
        assert qmt_fetch.main(argv, stdout=out, stderr=err) == 2
        text = err.getvalue()
        assert pre not in text and suf not in text


def test_reverted_drift_and_snapshot_submount_payload_guards(tmp_path: Path) -> None:
    # 1) Reverted export_log.csv after crash must still force status='failed', source_verified=0
    src_r = _create_source(tmp_path / "rev_drift", codes=("600000.SH", "600001.SH"))
    dest_r = tmp_path / "stg_rev_drift"

    def _abort_seal(stage: str, _code: str | None) -> None:
        if stage == "before_seal":
            raise _InjectedCrash("crash")

    with pytest.raises(_InjectedCrash):
        qmt_fetch.run_fetch(
            _fetch_opts(src_r, dest_r, quota={"SH": 1, "SZ": 0, "BJ": 0}, on_stage=_abort_seal)
        )

    exp_p = src_r / qmt_staging.EXPORT_LOG_NAME
    orig_exp = exp_p.read_bytes()
    exp_p.write_bytes(orig_exp + b" ")

    def _restore_before_seal(stage: str, _code: str | None) -> None:
        if stage == "before_seal":
            exp_p.write_bytes(orig_exp)

    res_rev = qmt_fetch.run_fetch(
        _fetch_opts(
            src_r,
            dest_r,
            quota={"SH": 2, "SZ": 0, "BJ": 0},
            on_stage=_restore_before_seal,
        )
    )
    assert res_rev.exit_code == 1 and res_rev.status == "failed" and res_rev.source_verified == 0
    assert res_rev.committed_count == 0
    conn = sqlite3.connect(str(dest_r / qmt_staging.SQLITE_DB_NAME))
    assert conn.execute("SELECT status, source_verified FROM runs WHERE run_id = 1").fetchone() == (
        "failed",
        0,
    )
    conn.close()

    # 2) Writable period subdir / CSV payload under ST_RDONLY @GMT root must fail cleanly
    snap_sub = _create_source(tmp_path / "@GMT-2025.08.20-12.00.00", codes=("600000.SH",))
    period_1m_ino = (snap_sub / qmt_fetch.PERIOD_DIRS[0]).stat().st_ino
    csv_ino = next((snap_sub / qmt_fetch.PERIOD_DIRS[0]).glob("600000.SH*.csv")).stat().st_ino

    with pytest.raises(qmt_staging.StagingBoundaryError, match="ST_RDONLY"):
        qmt_fetch.run_fetch(
            qmt_fetch.FetchOptions(
                source=str(snap_sub),
                staging_root=str(tmp_path / "stg_writable_period"),
                seed="seed-fetch",
                max_bytes=10_000_000,
                snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
                source_readonly_probe=lambda fd: os.fstat(fd).st_ino != period_1m_ino,
            )
        )

    dest_csv = tmp_path / "stg_writable_csv"
    with pytest.raises(qmt_staging.StagingBoundaryError, match="ST_RDONLY"):
        qmt_fetch.run_fetch(
            qmt_fetch.FetchOptions(
                source=str(snap_sub),
                staging_root=str(dest_csv),
                seed="seed-fetch",
                max_bytes=10_000_000,
                snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
                source_readonly_probe=lambda fd: os.fstat(fd).st_ino != csv_ino,
            )
        )
    conn2 = sqlite3.connect(str(dest_csv / qmt_staging.SQLITE_DB_NAME))
    assert conn2.execute(
        "SELECT status, source_verified FROM runs WHERE run_id = 1"
    ).fetchone() == ("running", 0)
    conn2.close()


def test_snapshot_validates_actual_export_log_fds_in_precheck_and_bootstrap(
    tmp_path: Path,
) -> None:
    snap = _create_source(tmp_path / "@GMT-2025.08.20-12.00.00", codes=("600000.SH",))
    exp_ino = (snap / qmt_staging.EXPORT_LOG_NAME).stat().st_ino

    # Case A: precheck export_log.csv fd fails ST_RDONLY after preopen probe passes
    precheck_calls = 0

    def _fail_precheck_exp_fd(fd: int) -> bool:
        nonlocal precheck_calls
        if os.fstat(fd).st_ino == exp_ino:
            precheck_calls += 1
            return precheck_calls < 1
        return True

    dest_pre = tmp_path / "stg_fail_precheck_exp"
    with pytest.raises(qmt_staging.StagingBoundaryError, match="ST_RDONLY"):
        qmt_fetch.run_fetch(
            qmt_fetch.FetchOptions(
                source=str(snap),
                staging_root=str(dest_pre),
                seed="seed-fetch",
                max_bytes=10_000_000,
                snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
                source_readonly_probe=_fail_precheck_exp_fd,
            )
        )
    assert precheck_calls == 1
    assert not dest_pre.exists()

    # Case B: bootstrap copy export_log.csv fd fails ST_RDONLY after precheck passes
    boot_calls = 0

    def _fail_bootstrap_exp_fd(fd: int) -> bool:
        nonlocal boot_calls
        if os.fstat(fd).st_ino == exp_ino:
            boot_calls += 1
            return boot_calls < 2
        return True

    dest_boot = tmp_path / "stg_fail_boot_exp"
    with pytest.raises(qmt_staging.StagingBoundaryError, match="ST_RDONLY"):
        qmt_fetch.run_fetch(
            qmt_fetch.FetchOptions(
                source=str(snap),
                staging_root=str(dest_boot),
                seed="seed-fetch",
                max_bytes=10_000_000,
                snapshot_gmt_token="@GMT-2025.08.20-12.00.00",
                allow_ephemeral_fs_for_test=True,
                fs_type_probe=_durable_probe,
                source_readonly_probe=_fail_bootstrap_exp_fd,
            )
        )
    assert boot_calls == 2
    assert not (dest_boot / qmt_staging.COMMITTED_DIR_NAME / qmt_staging.EXPORT_LOG_NAME).exists()
    conn = sqlite3.connect(str(dest_boot / qmt_staging.SQLITE_DB_NAME))
    assert conn.execute("SELECT COUNT(*) FROM runs").fetchone()[0] == 0
    conn.close()


def test_qmt_fetch_uses_no_private_qmt_staging_helpers() -> None:
    fetch_src = Path(qmt_fetch.__file__).read_text(encoding="utf-8")
    assert "qmt_staging._" not in fetch_src


def test_open_period_dir_suppresses_active_outer_context(tmp_path: Path) -> None:
    src = _create_source(tmp_path)
    (src / "bad_period").write_text("not a dir", encoding="utf-8")
    src_fd = qmt_fsroot.open_root(str(src), create_leaf=False)
    secret = "OuterLeak!99"
    try:
        with pytest.raises(qmt_staging.StagingBoundaryError) as exc_info:
            try:
                raise RuntimeError(f"outer smb://svc:{secret}@nas/share")
            except RuntimeError:
                qmt_fetch._open_period_dir(src_fd, "bad_period")
        err = exc_info.value
        assert err.__suppress_context__ is True
        assert secret not in "".join(traceback.format_exception(err))
    finally:
        qmt_fsroot.close_fd_or_note(src_fd, None)
