"""Tests for backend/qmt_fetch_cli.py & qmt_fetch __main__ CLI lifecycle (D-S5-4).

Zero-skip, stdlib + pytest only, compatible with macOS and Linux CI.
"""
from __future__ import annotations

import copy
import errno
import hashlib
import inspect
import json
import os
import subprocess
import sys
import time
from pathlib import Path
from types import SimpleNamespace

import pytest

import qmt_fetch
import qmt_fetch_cli
import qmt_fetch_run
import qmt_fsroot
import qmt_manifest
import qmt_source_boundary
from qmt_manifest import MANIFEST_NAME, MANIFEST_VERSION
from qmt_source_boundary import MountEntry, MountProbeUnavailableError, SourceBoundaryError


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _make_export_log_for_codes(codes: list[str] | tuple[str, ...]) -> bytes:
    lines = ["stock,period,status,rows,first_time,last_time"]
    for code in codes:
        lines.append(f"{code},1m,ok,100,20230103093100,20240628150000")
        lines.append(f"{code},1d,ok,100,20200102,20240628")
    return ("\n".join(lines) + "\n").encode("utf-8")


def _setup_source_tree(
    tmp_path: Path,
    *,
    codes: tuple[str, ...] = ("600000.SH",),
    device: str = "//agate@192.168.5.151/QMT_Export",
    fstype: str = "smbfs",
    mount_id: int = 101,
    gmt_token: str | None = None,
    rel_sub: str = "export_root",
    mountpoint_name: str = "mnt",
) -> dict:
    mp = tmp_path / mountpoint_name
    src = mp / rel_sub if rel_sub else mp
    src.mkdir(parents=True, exist_ok=True)
    log_bytes = _make_export_log_for_codes(codes)
    (src / "export_log.csv").write_bytes(log_bytes)

    payloads: dict[str, tuple[str, bytes, str, bytes]] = {}
    for i, code in enumerate(codes):
        r1m = f"1分钟K线_前复权/{code}_股{i}_1分钟K线_前复权.csv"
        rd = f"日K线_前复权/{code}_股{i}_日K线_前复权.csv"
        b1m = f"1m-payload-{code}-{i}".encode() * 4
        bd = f"daily-payload-{code}-{i}".encode() * 4
        for rel, data in ((r1m, b1m), (rd, bd)):
            p = src / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(data)
        payloads[code] = (r1m, b1m, rd, bd)

    src_st = os.stat(src)
    dev_pair = (os.major(src_st.st_dev), os.minor(src_st.st_dev))
    opts = ("ro",) if gmt_token is None else ("ro", f"snapshot={gmt_token}")
    entry = MountEntry(
        device=device,
        mountpoint=str(mp),
        fstype=fstype,
        options=opts,
        gmt_token=gmt_token,
        dev_id=dev_pair,
        mount_id=mount_id,
        fs_root="/",
    )
    return {
        "mp": mp,
        "src": src,
        "norm_src": qmt_fsroot.normalize_abs_path(str(src)),
        "log_bytes": log_bytes,
        "log_sha": _sha256_bytes(log_bytes),
        "payloads": payloads,
        "dev_pair": dev_pair,
        "mount_id": mount_id,
        "entry": entry,
        "mount_table_reader": lambda entries=(entry,): list(entries),
        "fd_mount_id_reader": lambda _fd, mid=mount_id: mid,
        "fstatvfs_fn": lambda _fd: SimpleNamespace(f_flag=os.ST_RDONLY),
    }


def _snapshot_dir(root: Path) -> dict[str, tuple[bytes, int]]:
    snap: dict[str, tuple[bytes, int]] = {}
    for item in sorted(root.rglob("*")):
        rel = item.relative_to(root).as_posix()
        st = os.lstat(item)
        if os.path.islink(item):
            snap[rel] = (b"SYMLINK:" + os.readlink(item).encode(), st.st_mtime_ns)
        elif item.is_dir():
            snap[rel] = (b"<DIR>", st.st_mtime_ns)
        else:
            snap[rel] = (item.read_bytes(), st.st_mtime_ns)
    return snap


def _probe_kwargs(fx: dict) -> dict:
    return {
        "mount_table_reader": fx["mount_table_reader"],
        "fd_mount_id_reader": fx["fd_mount_id_reader"],
        "fstatvfs_fn": fx["fstatvfs_fn"],
    }


def _bootstrap_valid_staging(
    tmp_path: Path,
    *,
    seed: str = "cli-seed-1",
    codes: tuple[str, ...] = ("600000.SH",),
    quota: str = "SH=0,SZ=0,BJ=0",
    gmt_token: str | None = None,
    dest_name: str = "dest",
) -> tuple[dict, Path]:
    fx = _setup_source_tree(tmp_path, codes=codes, gmt_token=gmt_token)
    dest = tmp_path / dest_name
    argv = [
        "--source",
        fx["norm_src"],
        "--dest",
        qmt_fsroot.normalize_abs_path(str(dest)),
        "--seed",
        seed,
        "--quota",
        quota,
    ]
    if gmt_token is not None:
        argv.extend(["--snapshot-gmt-token", gmt_token])
    rc, out, err = qmt_fetch_cli._run_cli_for_test(argv, **_probe_kwargs(fx))
    assert rc == 0, f"setup bootstrap failed: out={out!r}, err={err!r}"
    return fx, dest


# ── 1. CLI Arguments & Forbidden Flags ────────────────────────────────────────


def test_cli_arg_validation_and_forbidden_flags(tmp_path: Path) -> None:
    src = str(tmp_path / "src")
    dest = str(tmp_path / "dest")
    tok = "@GMT-2026.12.01-12.00.00"

    bad_invocations = [
        [],
        ["--source", src, "--dest", dest],  # missing --seed
        ["--source", src, "--seed", "s1"],  # missing --dest
        ["--dest", dest, "--seed", "s1"],  # missing --source
        ["--source", src, "--dest", dest, "--seed", ""],  # empty --seed
        ["--source", "relative/src", "--dest", dest, "--seed", "s1"],
        ["--source", src, "--dest", "relative/dest", "--seed", "s1"],
        ["--source", f"{src}/../x", "--dest", dest, "--seed", "s1"],
        ["--source", src, "--dest", f"{dest}/./x", "--seed", "s1"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--snapshot-gmt-token", tok, "--confirm-no-export-window"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--skip-existing-verify", "--snapshot-gmt-token", tok],
        ["--source", src, "--dest", dest, "--seed", "s1", "--skip-existing-verify", "--confirm-no-export-window"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--skip-first"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--output", str(tmp_path / "out")],
        ["--source", src, "--dest", dest, "--seed", "s1", "--allow-nonsmb-source"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--quota", ""],
        ["--source", src, "--dest", dest, "--seed", "s1", "--quota", "XX=10"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--quota", "SH=-1"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--quota", "SH=abc"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--quota", "SH=1,SH=2"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--quota", "SH"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--max-bytes", "-1"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--max-bytes", "abc"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--max-bytes", "1.5"],
        ["--source", src, "--dest", dest, "--seed", "s1", "--snapshot-gmt-token", "not-a-gmt-token"],
    ]
    for argv in bad_invocations:
        rc, _out, err = qmt_fetch_cli._run_cli_for_test(argv)
        assert rc == 2, f"expected rc=2 for {argv!r}, got rc={rc}, err={err!r}"
        assert err.strip() != "", f"expected error message on stderr for {argv!r}"
        assert not (tmp_path / "dest").exists()

    rc_help, out_help, err_help = qmt_fetch_cli._run_cli_for_test(["--help"])
    assert rc_help == 0
    assert "--source" in out_help and "--dest" in out_help and "--seed" in out_help
    assert err_help == ""


# ── 2. O4-F7 Sequence, Claim Bootstrap Artifacts, Unclaimed & Seed ───────────


def test_cli_o4_f7_sequence_and_claim_dir_bootstrap_artifacts(
    tmp_path: Path, monkeypatch
) -> None:
    fx = _setup_source_tree(tmp_path)
    dest_fresh = tmp_path / "dest_fresh"
    norm_dest_fresh = qmt_fsroot.normalize_abs_path(str(dest_fresh))

    # 2a. Path overlap detected BEFORE touching --dest
    rc_ov, _out, err_ov = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", f"{fx['norm_src']}/sub", "--seed", "s1"],
        **_probe_kwargs(fx),
    )
    assert rc_ov == 1
    assert "FAIL_SOURCE_BOUNDARY" in err_ov and "source_path_overlap" in err_ov
    assert not (fx["src"] / "sub").exists()

    # 2b. Verify O4-F7 order: _read_manifest_with_digest runs BEFORE open_root(--source) on fresh claim
    events: list[str] = []
    real_read_mf = qmt_fetch_run._read_manifest_with_digest
    real_open_root = qmt_source_boundary.open_root

    def spy_read_mf(stg_fd: int):
        events.append("read_manifest")
        return real_read_mf(stg_fd)

    def spy_src_open_root(abs_path: str, *, create_leaf: bool = False):
        if abs_path == fx["norm_src"]:
            events.append("open_source_root")
        return real_open_root(abs_path, create_leaf=create_leaf)

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fetch_run, "_read_manifest_with_digest", spy_read_mf)
        mc.setattr(qmt_source_boundary, "open_root", spy_src_open_root)
        # Gate 1 failure on fresh claim keeps the 4 R60-F3 artifacts
        rc_ro, _out, err_ro = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest_fresh, "--seed", "s-fresh"],
            mount_table_reader=fx["mount_table_reader"],
            fd_mount_id_reader=fx["fd_mount_id_reader"],
            fstatvfs_fn=lambda _fd: SimpleNamespace(f_flag=0),  # writable -> Gate 1 fails
        )
    assert rc_ro == 1
    assert "FAIL_SOURCE_BOUNDARY" in err_ro
    assert events.index("read_manifest") < events.index("open_source_root")
    assert dest_fresh.is_dir()
    assert (dest_fresh / ".staging.lock").is_file()
    assert (dest_fresh / ".staging.lock.holder").is_file()
    assert (dest_fresh / ".staging_owner.json").is_file()
    assert not (dest_fresh / MANIFEST_NAME).exists()

    # Retrying after source becomes read-only succeeds idempotently (and still follows O4-F7)
    events.clear()
    with monkeypatch.context() as mc:
        mc.setattr(qmt_fetch_run, "_read_manifest_with_digest", spy_read_mf)
        mc.setattr(qmt_source_boundary, "open_root", spy_src_open_root)
        rc_ok, out_ok, err_ok = qmt_fetch_cli._run_cli_for_test(
            [
                "--source",
                fx["norm_src"],
                "--dest",
                norm_dest_fresh,
                "--seed",
                "s-fresh",
                "--quota",
                "SH=1,SZ=0,BJ=0",
            ],
            **_probe_kwargs(fx),
        )
    assert rc_ok == 0, err_ok
    assert "status=completed" in out_ok
    assert events.index("read_manifest") < events.index("open_source_root")

    # 2c. Unclaimed directory branches: vacuum (empty & non-empty), busy, stale, symlink marker, seed mismatch
    # vacuum (empty)
    d_vac = tmp_path / "unclaimed_vac"
    d_vac.mkdir()
    before_vac = _snapshot_dir(d_vac)
    rc_vac, _o, err_vac = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", str(d_vac), "--seed", "s1"],
        **_probe_kwargs(fx),
    )
    assert rc_vac == 1
    assert "vacuum" in err_vac and "rmdir" in err_vac
    assert _snapshot_dir(d_vac) == before_vac

    # vacuum (non-empty)
    d_vac_ne = tmp_path / "unclaimed_vac_ne"
    d_vac_ne.mkdir()
    (d_vac_ne / "unrelated.txt").write_text("keep", encoding="utf-8")
    before_vac_ne = _snapshot_dir(d_vac_ne)
    rc_vac_ne, _o, err_vac_ne = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", str(d_vac_ne), "--seed", "s1"],
        **_probe_kwargs(fx),
    )
    assert rc_vac_ne == 1
    assert "vacuum" in err_vac_ne
    assert _snapshot_dir(d_vac_ne) == before_vac_ne

    # busy
    d_busy = tmp_path / "unclaimed_busy"
    d_busy.mkdir()
    lock_path = d_busy / ".staging.lock"
    lock_path.write_bytes(b"")
    import fcntl
    busy_fd = os.open(lock_path, os.O_RDWR)
    try:
        fcntl.flock(busy_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        before_busy = _snapshot_dir(d_busy)
        rc_busy, _o, err_busy = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", str(d_busy), "--seed", "s1"],
            **_probe_kwargs(fx),
        )
    finally:
        os.close(busy_fd)
    assert rc_busy == 1
    assert "busy" in err_busy
    assert "rmdir" not in err_busy
    assert _snapshot_dir(d_busy) == before_busy

    # stale
    d_stale = tmp_path / "unclaimed_stale"
    d_stale.mkdir()
    (d_stale / ".staging.lock").write_bytes(b"")
    before_stale = _snapshot_dir(d_stale)
    rc_stale, _o, err_stale = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", str(d_stale), "--seed", "s1"],
        **_probe_kwargs(fx),
    )
    assert rc_stale == 1
    assert "stale" in err_stale and "rm -f" in err_stale and "rmdir" in err_stale
    assert _snapshot_dir(d_stale) == before_stale

    # symlink .staging_owner.json
    d_sym_owner = tmp_path / "sym_owner"
    d_sym_owner.mkdir()
    outside = tmp_path / "outside_owner.json"
    outside.write_text('{"tool":"qmt_fetch"}', encoding="utf-8")
    (d_sym_owner / ".staging_owner.json").symlink_to(outside)
    before_sym_owner = _snapshot_dir(d_sym_owner)
    rc_so, _o, err_so = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", str(d_sym_owner), "--seed", "s1"],
        **_probe_kwargs(fx),
    )
    assert rc_so == 1
    assert "FAIL_STAGING_INTEGRITY" in err_so
    assert _snapshot_dir(d_sym_owner) == before_sym_owner

    # owner marker seed mismatch
    before_fresh = _snapshot_dir(dest_fresh)
    rc_sm, _o, err_sm = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", norm_dest_fresh, "--seed", "wrong-seed"],
        **_probe_kwargs(fx),
    )
    assert rc_sm == 1
    assert "FAIL_MANIFEST_INVALID" in err_sm and "seed_mismatch" in err_sm
    assert _snapshot_dir(dest_fresh) == before_fresh


# ── 3. Existing-Lock & Missing-Lock Zero-Delta Admission ─────────────────────


def test_cli_existing_lock_and_missing_lock_zero_delta_admission(
    tmp_path: Path, monkeypatch
) -> None:
    seed = "cli-reuse-seed"
    fx, dest = _bootstrap_valid_staging(tmp_path, seed=seed)
    norm_dest = qmt_fsroot.normalize_abs_path(str(dest))
    mf_path = dest / MANIFEST_NAME
    orig_manifest = json.loads(mf_path.read_text(encoding="utf-8"))

    # 3a. Existing-lock reuse failures MUST maintain 0-byte / 0-file / 0-mtime delta (no .holder write!)
    def _check_existing_lock_reject(mutator, *, extra_args=(), expected_tag: str) -> None:
        m = copy.deepcopy(orig_manifest)
        mutator(m)
        mf_path.write_text(json.dumps(m), encoding="utf-8")
        before = _snapshot_dir(dest)
        rc, _o, err = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed, *extra_args],
            **_probe_kwargs(fx),
        )
        assert rc == 1
        assert expected_tag in err, f"expected {expected_tag!r} in {err!r}"
        assert _snapshot_dir(dest) == before

    _check_existing_lock_reject(lambda m: m.__setitem__("manifest_version", 1), expected_tag="FAIL_MANIFEST_INVALID")
    _check_existing_lock_reject(lambda m: m.__setitem__("manifest_version", 3), expected_tag="FAIL_MANIFEST_INVALID")
    _check_existing_lock_reject(lambda m: m.pop("committed_bytes"), expected_tag="FAIL_MANIFEST_INVALID")
    _check_existing_lock_reject(lambda m: m.__setitem__("batches", {}), expected_tag="FAIL_MANIFEST_INVALID")
    _check_existing_lock_reject(lambda m: m.__setitem__("seed", "other-seed"), expected_tag="FAIL_MANIFEST_INVALID")
    _check_existing_lock_reject(
        lambda m: (
            m.__setitem__("stopped_reason", "source_path_escape"),
            m.__setitem__(
                "fetch_fatal_error",
                {"kind": "source_path_escape", "relative_path": "x", "component": "x", "errno": "ELOOP"},
            ),
        ),
        extra_args=("--skip-existing-verify",),
        expected_tag="FAIL_STAGING_INTEGRITY",
    )

    # Malformed JSON manifest -> 0-byte delta
    mf_path.write_text("{broken-json", encoding="utf-8")
    before_bad_json = _snapshot_dir(dest)
    rc_bj, _o, err_bj = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
        **_probe_kwargs(fx),
    )
    assert rc_bj == 1 and "FAIL_MANIFEST_INVALID" in err_bj
    assert _snapshot_dir(dest) == before_bad_json

    # Restore valid manifest, fail Gate 3 export_log_mismatch -> 0-byte delta (no .holder write!)
    mf_path.write_text(json.dumps(orig_manifest), encoding="utf-8")
    orig_src_log = (fx["src"] / "export_log.csv").read_bytes()
    (fx["src"] / "export_log.csv").write_bytes(b"changed-source-export-log")
    before_gate = _snapshot_dir(dest)
    rc_g, _o, err_g = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
        **_probe_kwargs(fx),
    )
    (fx["src"] / "export_log.csv").write_bytes(orig_src_log)
    assert rc_g == 1 and "FAIL_SOURCE_BOUNDARY" in err_g
    assert _snapshot_dir(dest) == before_gate

    # 3b. Missing-lock reuse (LockFileMissingError) failing ANY readonly pre-admission check -> 0-byte delta (NEVER creates .staging.lock!)
    mf_path.write_text(json.dumps(orig_manifest), encoding="utf-8")
    (dest / ".staging.lock").unlink()
    (dest / ".staging.lock.holder").unlink()

    def _check_missing_lock_reject(mutator, *, extra_args=(), probe_override=None, expected_tag: str) -> None:
        m = copy.deepcopy(orig_manifest)
        mutator(m)
        mf_path.write_text(json.dumps(m), encoding="utf-8")
        before = _snapshot_dir(dest)
        assert ".staging.lock" not in before
        kwargs = dict(_probe_kwargs(fx))
        if probe_override:
            kwargs.update(probe_override)
        rc, _o, err = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed, *extra_args],
            **kwargs,
        )
        assert rc == 1
        assert expected_tag in err
        assert not (dest / ".staging.lock").exists()
        assert not (dest / ".staging.lock.holder").exists()
        assert _snapshot_dir(dest) == before

    _check_missing_lock_reject(lambda m: m.__setitem__("manifest_version", 1), expected_tag="FAIL_MANIFEST_INVALID")
    _check_missing_lock_reject(lambda m: m.__setitem__("batches", {}), expected_tag="FAIL_MANIFEST_INVALID")
    _check_missing_lock_reject(lambda m: m.__setitem__("seed", "other"), expected_tag="FAIL_MANIFEST_INVALID")
    _check_missing_lock_reject(
        lambda m: (
            m.__setitem__("stopped_reason", "staging_path_escape"),
            m.__setitem__(
                "fetch_fatal_error",
                {"kind": "staging_path_escape", "relative_path": "x", "component": "x", "errno": "ELOOP"},
            ),
        ),
        extra_args=("--skip-existing-verify",),
        expected_tag="FAIL_STAGING_INTEGRITY",
    )
    _check_missing_lock_reject(
        lambda m: None,
        probe_override={"fstatvfs_fn": lambda _fd: SimpleNamespace(f_flag=0)},
        expected_tag="FAIL_SOURCE_BOUNDARY",
    )
    (fx["src"] / "export_log.csv").write_bytes(b"changed-source-export-log")
    _check_missing_lock_reject(
        lambda m: None,
        expected_tag="FAIL_SOURCE_BOUNDARY",
    )
    (fx["src"] / "export_log.csv").write_bytes(orig_src_log)

    # 3c. Missing-lock passing pre-admission then hitting post-lock drift -> creates .staging.lock, NEVER unlinks it, refuses .holder & run_fetch
    mf_path.write_text(json.dumps(orig_manifest), encoding="utf-8")
    real_acquire_lock = qmt_fsroot.acquire_lock
    run_fetch_calls = [0]

    def spy_run_fetch(*a, **kw):
        run_fetch_calls[0] += 1
        raise AssertionError("run_fetch must not be called on post-lock drift")

    def drift_during_create_lock(dir_fd, lock_name, *, tool, write_holder=True, create=True):
        lfd = real_acquire_lock(dir_fd, lock_name, tool=tool, write_holder=write_holder, create=create)
        if create:
            m_drift = copy.deepcopy(orig_manifest)
            m_drift["cursor"]["SH"] = 1
            mf_path.write_text(json.dumps(m_drift), encoding="utf-8")
        return lfd

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fsroot, "acquire_lock", drift_during_create_lock)
        mc.setattr(qmt_fetch_run, "_run_fetch_for_test", spy_run_fetch)
        rc_drift, _o, err_drift = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc_drift == 1
    assert "FAIL_MANIFEST_INVALID" in err_drift and "manifest_state_changed" in err_drift
    assert (dest / ".staging.lock").exists()  # must NOT unlink created lock
    assert not (dest / ".staging.lock.holder").exists()
    assert run_fetch_calls[0] == 0

    # Restore manifest cleanly and confirm missing-lock + post-flock deletion inside acquire_lock(create=False)
    mf_path.write_text(json.dumps(orig_manifest), encoding="utf-8")
    assert (dest / ".staging.lock").exists()
    real_assert_lock = qmt_fsroot.assert_lock_still_held

    def delete_lock_before_assert_held(dir_fd, lock_name, lock_fd):
        os.unlink(lock_name, dir_fd=dir_fd)
        return real_assert_lock(dir_fd, lock_name, lock_fd)

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fsroot, "assert_lock_still_held", delete_lock_before_assert_held)
        rc_del, _o, err_del = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc_del == 1
    assert "FAIL_STAGING_INTEGRITY" in err_del and "LockDisciplineError" in err_del
    assert not (dest / ".staging.lock.holder").exists()

    # 3d. Lock swap before .holder on existing-lock reuse -> blocks .holder, exits boundary_lost
    (dest / ".staging.lock").write_bytes(b"")
    (dest / ".staging.lock.holder").write_text('{"sentinel":"keep"}', encoding="utf-8")
    before_swap = _snapshot_dir(dest)
    real_verify = qmt_source_boundary._verify_source_boundary_with_probes

    def swap_lock_during_verify(*a, **kw):
        res = real_verify(*a, **kw)
        (dest / ".staging.lock").unlink()
        (dest / ".staging.lock").write_bytes(b"")
        return res

    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", swap_lock_during_verify)
        rc_sw, _o, err_sw = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc_sw == 1
    assert "boundary_lost" in err_sw
    assert (dest / ".staging.lock.holder").read_bytes() == before_swap[".staging.lock.holder"][0]
    assert (dest / ".staging.lock.holder").stat().st_mtime_ns == before_swap[".staging.lock.holder"][1]


# ── 4. Immediate Post-Admission verify_mount_proof Probe Unavailable ───────────


def test_cli_post_admission_verify_mount_proof_probe_unavailable_closes_fd_with_zero_delta(
    tmp_path: Path, monkeypatch
) -> None:
    seed = "cli-r8-probe"
    fx, dest = _bootstrap_valid_staging(tmp_path, seed=seed)
    norm_dest = qmt_fsroot.normalize_abs_path(str(dest))

    run_fetch_calls = [0]

    def forbid_run_fetch(*a, **kw):
        run_fetch_calls[0] += 1
        raise AssertionError("run_fetch must not be called when probe is unavailable")

    # 4a. Existing-lock reuse: MountProbeUnavailableError during immediate verify_mount_proof
    captured_fds: list[int] = []
    real_verify = qmt_source_boundary._verify_source_boundary_with_probes

    def capture_src_fd(*a, **kw):
        src_fd, ident, proof = real_verify(*a, **kw)
        captured_fds.append(src_fd)
        return src_fd, ident, proof

    def fail_vmp_probe(*a, **kw):
        raise MountProbeUnavailableError("fdinfo vanished right after admission")

    before_existing = _snapshot_dir(dest)
    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", capture_src_fd)
        mc.setattr(qmt_source_boundary, "verify_mount_proof", fail_vmp_probe)
        mc.setattr(qmt_fetch_run, "_run_fetch_for_test", forbid_run_fetch)
        rc1, _o, err1 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc1 == 1
    assert "FAIL_SOURCE_BOUNDARY" in err1 and "mount_table_unavailable" in err1
    assert _snapshot_dir(dest) == before_existing
    assert run_fetch_calls[0] == 0
    assert len(captured_fds) == 1
    with pytest.raises(OSError) as ebadf1:
        os.fstat(captured_fds[0])
    assert ebadf1.value.errno == errno.EBADF

    # 4b. Missing-lock reuse: MountProbeUnavailableError during immediate verify_mount_proof
    (dest / ".staging.lock").unlink()
    (dest / ".staging.lock.holder").unlink()
    captured_fds.clear()
    before_missing = _snapshot_dir(dest)
    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", capture_src_fd)
        mc.setattr(qmt_source_boundary, "verify_mount_proof", fail_vmp_probe)
        mc.setattr(qmt_fetch_run, "_run_fetch_for_test", forbid_run_fetch)
        rc2, _o, err2 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc2 == 1
    assert "FAIL_SOURCE_BOUNDARY" in err2 and "mount_table_unavailable" in err2
    assert not (dest / ".staging.lock").exists()
    assert not (dest / ".staging.lock.holder").exists()
    assert _snapshot_dir(dest) == before_missing
    assert run_fetch_calls[0] == 0
    with pytest.raises(OSError) as ebadf2:
        os.fstat(captured_fds[0])
    assert ebadf2.value.errno == errno.EBADF

    # 4c. Missing-lock post-lock recheck (after create=True): MountProbeUnavailableError blocks .holder & run_fetch
    captured_fds.clear()
    real_asfa = qmt_source_boundary.assert_source_fd_still_at

    def fail_post_lock_recheck(*a, **kw):
        if (dest / ".staging.lock").exists():
            raise MountProbeUnavailableError("lost post-lock")
        return real_asfa(*a, **kw)

    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", capture_src_fd)
        mc.setattr(qmt_source_boundary, "assert_source_fd_still_at", fail_post_lock_recheck)
        mc.setattr(qmt_fetch_run, "_run_fetch_for_test", forbid_run_fetch)
        rc3, _o, err3 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc3 == 1
    assert "FAIL_SOURCE_BOUNDARY" in err3 and "mount_table_unavailable" in err3
    assert (dest / ".staging.lock").exists()
    assert not (dest / ".staging.lock.holder").exists()
    assert run_fetch_calls[0] == 0

    # 4d. Existing-lock pre-.holder recheck: MountProbeUnavailableError blocks .holder & run_fetch
    before_preholder = _snapshot_dir(dest)
    seen_vsb_done = [False]

    def mark_after_vsb(*a, **kw):
        res = real_verify(*a, **kw)
        seen_vsb_done[0] = True
        return res

    def fail_preholder_recheck(*a, **kw):
        if seen_vsb_done[0]:
            raise MountProbeUnavailableError("lost pre-holder")
        return real_asfa(*a, **kw)

    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", mark_after_vsb)
        mc.setattr(qmt_source_boundary, "assert_source_fd_still_at", fail_preholder_recheck)
        mc.setattr(qmt_fetch_run, "_run_fetch_for_test", forbid_run_fetch)
        rc4, _o, err4 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc4 == 1
    assert "FAIL_SOURCE_BOUNDARY" in err4 and "mount_table_unavailable" in err4
    assert _snapshot_dir(dest) == before_preholder
    assert run_fetch_calls[0] == 0


# ── 5. Admitted Escape Priorities & Pre-.holder Manifest Swap ────────────────


def test_cli_admitted_escape_priorities_and_pre_holder_manifest_swap(
    tmp_path: Path, monkeypatch
) -> None:
    seed = "cli-admitted-esc"
    fx, dest = _bootstrap_valid_staging(tmp_path, seed=seed)
    norm_dest = qmt_fsroot.normalize_abs_path(str(dest))
    mf_path = dest / MANIFEST_NAME
    orig_manifest_text = mf_path.read_text(encoding="utf-8")

    # Replace source export_log.csv with a symlink to trigger Gate 3 admitted escape
    outside_log = tmp_path / "outside_export.csv"
    outside_log.write_bytes(fx["log_bytes"])
    (fx["src"] / "export_log.csv").unlink()
    (fx["src"] / "export_log.csv").symlink_to(outside_log)

    # Outcome 4: External manifest swap right before write_lock_holder -> blocks .holder, skips _record_admitted_source_escape
    record_calls = [0]
    real_rec = qmt_fetch_run._record_admitted_source_escape
    real_asfa = qmt_source_boundary.assert_source_fd_still_at
    real_vsb = qmt_source_boundary._verify_source_boundary_with_probes
    admitted_raised = [False]

    def mark_admitted_escape(*a, **kw):
        try:
            return real_vsb(*a, **kw)
        except SourceBoundaryError as exc:
            if exc.admitted_source_root:
                admitted_raised[0] = True
            raise

    def spy_record(*a, **kw):
        record_calls[0] += 1
        return real_rec(*a, **kw)

    def swap_manifest_in_recheck(*a, **kw):
        real_asfa(*a, **kw)
        if admitted_raised[0]:
            swapped = json.loads(orig_manifest_text)
            swapped["cursor"]["SH"] = 1
            mf_path.write_text(json.dumps(swapped), encoding="utf-8")

    holder_mtime_before = (dest / ".staging.lock.holder").stat().st_mtime_ns
    holder_bytes_before = (dest / ".staging.lock.holder").read_bytes()
    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", mark_admitted_escape)
        mc.setattr(qmt_source_boundary, "assert_source_fd_still_at", swap_manifest_in_recheck)
        mc.setattr(qmt_fetch_run, "_record_admitted_source_escape", spy_record)
        rc4, _o, err4 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc4 == 1
    assert "FAIL_MANIFEST_INVALID" in err4 and "manifest_state_changed" in err4
    assert record_calls[0] == 0
    assert (dest / ".staging.lock.holder").read_bytes() == holder_bytes_before
    assert (dest / ".staging.lock.holder").stat().st_mtime_ns == holder_mtime_before

    # Outcome 3: commit_final plain OSError(EIO) -> keeps FAIL_SOURCE_BOUNDARY + final_commit_durability=
    mf_path.write_text(orig_manifest_text, encoding="utf-8")
    with monkeypatch.context() as mc:
        mc.setattr(
            qmt_manifest,
            "commit_final",
            lambda *a, **kw: (_ for _ in ()).throw(OSError(errno.EIO, "final EIO")),
        )
        rc3, _o, err3 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc3 == 1
    assert "FAIL_SOURCE_BOUNDARY" in err3
    assert "final_commit_durability=" in err3
    assert "EIO" in err3 or "final EIO" in err3

    # Outcome 2: lock/fd drift -> boundary_lost (plus observed escape note), no .holder write on drift
    mf_path.write_text(orig_manifest_text, encoding="utf-8")
    admitted_raised[0] = False

    def fail_post_admit_drift(*a, **kw):
        if admitted_raised[0]:
            raise qmt_source_boundary.SourceMountForkedError("forked")
        return real_asfa(*a, **kw)

    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", mark_admitted_escape)
        mc.setattr(qmt_source_boundary, "assert_source_fd_still_at", fail_post_admit_drift)
        rc2, _o, err2 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc2 == 1
    assert "boundary_lost" in err2

    # Outcome 1: commit_final hits fetch_manifest.json symlink -> FAIL_STAGING_INTEGRITY
    mf_path.write_text(orig_manifest_text, encoding="utf-8")
    outside_mf = tmp_path / "outside_mf.json"
    outside_mf.write_text("{}", encoding="utf-8")

    def plant_mf_symlink(*a, **kw):
        mf_path.unlink()
        mf_path.symlink_to(outside_mf)
        raise OSError(errno.EIO, "hit symlink")

    with monkeypatch.context() as mc:
        mc.setattr(qmt_manifest, "commit_final", plant_mf_symlink)
        rc1, _o, err1 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc1 == 1
    assert "FAIL_STAGING_INTEGRITY" in err1

    # Outcome 5: missing-lock reuse + admitted escape + probe unavailable -> creates lock, refuses .holder
    mf_path.unlink()
    mf_path.write_text(orig_manifest_text, encoding="utf-8")
    (dest / ".staging.lock").unlink()
    (dest / ".staging.lock.holder").unlink()
    admitted_raised[0] = False

    def probe_loss_post_admit(*a, **kw):
        if admitted_raised[0]:
            raise MountProbeUnavailableError("probe lost on admitted escape")
        return real_asfa(*a, **kw)

    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", mark_admitted_escape)
        mc.setattr(qmt_source_boundary, "assert_source_fd_still_at", probe_loss_post_admit)
        rc5, _o, err5 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc5 == 1
    assert "FAIL_SOURCE_BOUNDARY" in err5 and "mount_table_unavailable" in err5
    assert "observed_source_path_escape" in err5
    assert (dest / ".staging.lock").exists()
    assert not (dest / ".staging.lock.holder").exists()


# ── 6. Exit Codes, Error Tags, Credential Non-Echo & __main__ Invocation ──────


def test_cli_exit_codes_error_tags_and_no_credential_echo(
    tmp_path: Path, monkeypatch
) -> None:
    # 6a. Production entrypoint isolation & __all__
    assert qmt_fetch_cli.__all__ == ["main"]
    assert "_run_cli_for_test" not in qmt_fetch_cli.__all__
    main_sig = inspect.signature(qmt_fetch_cli.main)
    assert list(main_sig.parameters) == ["argv"]

    # main() calls production verify_source_boundary and run_fetch (never test probe hooks)
    prod_calls: list[str] = []
    fx_prod = _setup_source_tree(tmp_path / "prod_case")
    dest_prod = tmp_path / "prod_case" / "dest"

    in_vsb = [False]
    in_run_fetch = [False]
    cli_vmp_calls = [0]

    def spy_prod_vsb(src_abs_path, **kw):
        prod_calls.append("verify_source_boundary")
        assert "mount_table_reader" not in kw
        assert "fd_mount_id_reader" not in kw
        in_vsb[0] = True
        try:
            # Delegate to test helper only in spy to avoid requiring real SMB mount in CI
            return qmt_source_boundary._verify_source_boundary_with_probes(
                src_abs_path,
                **kw,
                mount_table_reader=fx_prod["mount_table_reader"],
                fd_mount_id_reader=fx_prod["fd_mount_id_reader"],
                fstatvfs_fn=fx_prod["fstatvfs_fn"],
            )
        finally:
            in_vsb[0] = False

    real_vmp = qmt_source_boundary.verify_mount_proof
    real_asfa = qmt_source_boundary.assert_source_fd_still_at

    def spy_prod_vmp(proof, src_fd, **kw):
        if not in_run_fetch[0] and not in_vsb[0]:
            cli_vmp_calls[0] += 1
            assert kw.get("allow_test_proof", False) is False
            assert "fd_mount_id_reader" not in kw
            return real_vmp(
                proof,
                src_fd,
                **{
                    **kw,
                    "fd_mount_id_reader": fx_prod["fd_mount_id_reader"],
                    "allow_test_proof": True,
                },
            )
        return real_vmp(proof, src_fd, **kw)

    def spy_prod_asfa(norm_src, src_fd, **kw):
        if not in_run_fetch[0] and not in_vsb[0]:
            assert "fd_mount_id_reader" not in kw
            return real_asfa(
                norm_src,
                src_fd,
                **{**kw, "fd_mount_id_reader": fx_prod["fd_mount_id_reader"]},
            )
        return real_asfa(norm_src, src_fd, **kw)

    def spy_prod_run_fetch(src_fd, stg_fd, **kw):
        prod_calls.append("run_fetch")
        assert "_fd_mount_id_reader" not in kw
        assert "_allow_test_proof" not in kw
        in_run_fetch[0] = True
        try:
            return qmt_fetch_run._run_fetch_for_test(
                src_fd,
                stg_fd,
                **kw,
                _fd_mount_id_reader=fx_prod["fd_mount_id_reader"],
                _allow_test_proof=True,
            )
        finally:
            in_run_fetch[0] = False

    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "verify_source_boundary", spy_prod_vsb)
        mc.setattr(qmt_source_boundary, "verify_mount_proof", spy_prod_vmp)
        mc.setattr(qmt_source_boundary, "assert_source_fd_still_at", spy_prod_asfa)
        mc.setattr(qmt_fetch_run, "run_fetch", spy_prod_run_fetch)
        rc_prod = qmt_fetch_cli.main(
            ["--source", fx_prod["norm_src"], "--dest", str(dest_prod), "--seed", "s-prod", "--quota", "SH=0,SZ=0,BJ=0"]
        )
        # Also verify reuse path via main() passes allow_test_proof=False & zero probe hooks
        rc_prod_reuse = qmt_fetch_cli.main(
            ["--source", fx_prod["norm_src"], "--dest", str(dest_prod), "--seed", "s-prod", "--quota", "SH=1,SZ=0,BJ=0"]
        )
    assert rc_prod == 0 and rc_prod_reuse == 0
    assert cli_vmp_calls[0] == 1
    assert prod_calls == [
        "verify_source_boundary",
        "run_fetch",
        "verify_source_boundary",
        "run_fetch",
    ]

    # 6b. rc=0 summary stdout for snapshot & full
    tok = "@GMT-2026.12.01-12.00.00"
    fx_snap = _setup_source_tree(tmp_path / "snap_case", gmt_token=tok)
    dest_snap = tmp_path / "snap_case" / "dest"
    rc_snap, out_snap, err_snap = qmt_fetch_cli._run_cli_for_test(
        [
            "--source",
            fx_snap["norm_src"],
            "--dest",
            str(dest_snap),
            "--seed",
            "s-snap",
            "--quota",
            "SH=1,SZ=0,BJ=0",
            "--snapshot-gmt-token",
            tok,
        ],
        **_probe_kwargs(fx_snap),
    )
    assert rc_snap == 0, err_snap
    for key in ("status=completed", "source_verification=snapshot", "added=1", "skipped=0", "failed=0", "committed_bytes="):
        assert key in out_snap

    fx_full = _setup_source_tree(tmp_path / "full_case")
    dest_full = tmp_path / "full_case" / "dest"
    rc_full, out_full, err_full = qmt_fetch_cli._run_cli_for_test(
        [
            "--source",
            fx_full["norm_src"],
            "--dest",
            str(dest_full),
            "--seed",
            "s-full",
            "--quota",
            "SH=1,SZ=0,BJ=0",
            "--confirm-no-export-window",
        ],
        **_probe_kwargs(fx_full),
    )
    assert rc_full == 0, err_full
    assert "source_verification=full" in out_full

    # 6c. rc=2 on export_log_schema_error
    fx_sch = _setup_source_tree(tmp_path / "schema_case")
    bad_csv = b"wrong,header\n1,2\n"
    (fx_sch["src"] / "export_log.csv").write_bytes(bad_csv)
    rc_sch, _o, err_sch = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx_sch["norm_src"], "--dest", str(tmp_path / "schema_case" / "dest"), "--seed", "s-sch"],
        **_probe_kwargs(fx_sch),
    )
    assert rc_sch == 2
    assert "export_log_schema_error" in err_sch

    # 6d. rc=1 FAIL_SOURCE_BOUNDARY: source_mount_crossed & late missing export_log
    fx_cross = _setup_source_tree(tmp_path / "cross_case")
    nested_entry = MountEntry(
        device="//agate@192.168.5.151/QMT_Export",
        mountpoint=str(fx_cross["src"] / "1分钟K线_前复权"),
        fstype="smbfs",
        options=("ro",),
        dev_id=fx_cross["dev_pair"],
        mount_id=999,
        fs_root="/",
    )
    rc_cr, _o, err_cr = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx_cross["norm_src"], "--dest", str(tmp_path / "cross_case" / "dest"), "--seed", "s-cr"],
        mount_table_reader=lambda: [fx_cross["entry"], nested_entry],
        fd_mount_id_reader=fx_cross["fd_mount_id_reader"],
        fstatvfs_fn=fx_cross["fstatvfs_fn"],
    )
    assert rc_cr == 1
    assert "FAIL_SOURCE_BOUNDARY" in err_cr and "source_mount_crossed" in err_cr

    fx_late = _setup_source_tree(tmp_path / "late_case")
    real_vsb = qmt_source_boundary._verify_source_boundary_with_probes

    def unlink_export_log_after_admit(*a, **kw):
        res = real_vsb(*a, **kw)
        (fx_late["src"] / "export_log.csv").unlink()
        return res

    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", unlink_export_log_after_admit)
        rc_late, _o, err_late = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx_late["norm_src"], "--dest", str(tmp_path / "late_case" / "dest"), "--seed", "s-late"],
            **_probe_kwargs(fx_late),
        )
    assert rc_late == 1
    assert "FAIL_SOURCE_BOUNDARY" in err_late and "source_export_log_invalid" in err_late

    # 6e. rc=1 FAIL_STAGING_INTEGRITY: staged_export_log_invalid
    fx_stg, dest_stg = _bootstrap_valid_staging(tmp_path / "stg_bad_log", seed="s-sbl")
    (dest_stg / "export_log.csv").write_bytes(b"corrupted")
    rc_sbl, _o, err_sbl = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx_stg["norm_src"], "--dest", str(dest_stg), "--seed", "s-sbl"],
        **_probe_kwargs(fx_stg),
    )
    assert rc_sbl == 1
    assert "FAIL_STAGING_INTEGRITY" in err_sbl and "staged_export_log_invalid" in err_sbl

    # 6f. rc=1 source_file_vanished, source_verification_failed, max_bytes, LockUnavailableError
    fx_van, dest_van = _bootstrap_valid_staging(tmp_path / "vanished_case", seed="s-van", quota="SH=1,SZ=0,BJ=0")
    (fx_van["src"] / fx_van["payloads"]["600000.SH"][0]).unlink()
    rc_van, _o, err_van = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx_van["norm_src"], "--dest", str(dest_van), "--seed", "s-van", "--quota", "SH=1,SZ=0,BJ=0"],
        **_probe_kwargs(fx_van),
    )
    assert rc_van == 1
    assert "source_file_vanished" in err_van

    fx_mis, dest_mis = _bootstrap_valid_staging(tmp_path / "mismatch_case", seed="s-mis", quota="SH=1,SZ=0,BJ=0")
    (fx_mis["src"] / fx_mis["payloads"]["600000.SH"][0]).write_bytes(b"tampered")
    rc_mis, _o, err_mis = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx_mis["norm_src"], "--dest", str(dest_mis), "--seed", "s-mis", "--quota", "SH=1,SZ=0,BJ=0"],
        **_probe_kwargs(fx_mis),
    )
    assert rc_mis == 1
    assert "source_verification_failed" in err_mis

    fx_mb = _setup_source_tree(tmp_path / "maxbytes_case")
    rc_mb, _o, err_mb = qmt_fetch_cli._run_cli_for_test(
        [
            "--source",
            fx_mb["norm_src"],
            "--dest",
            str(tmp_path / "maxbytes_case" / "dest"),
            "--seed",
            "s-mb",
            "--max-bytes",
            "1",
        ],
        **_probe_kwargs(fx_mb),
    )
    assert rc_mb == 1
    assert "max_bytes" in err_mb

    fx_lu, dest_lu = _bootstrap_valid_staging(tmp_path / "lockbusy_case", seed="s-lu")
    import fcntl
    held_fd = os.open(dest_lu / ".staging.lock", os.O_RDWR)
    try:
        fcntl.flock(held_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        rc_lu, _o, err_lu = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx_lu["norm_src"], "--dest", str(dest_lu), "--seed", "s-lu"],
            **_probe_kwargs(fx_lu),
        )
    finally:
        os.close(held_fd)
    assert rc_lu == 1
    assert "LockUnavailableError" in err_lu

    # 6g. Review Focus #3: SMB credential non-echo across stderr
    for bad_dev in (
        "//alice:super_secret_pw@192.168.5.151/QMT_Export",
        "smb://alice:super_secret_pw@192.168.5.151/QMT_Export",
        r"\\alice:super_secret_pw@192.168.5.151\QMT_Export",
    ):
        fx_sec = _setup_source_tree(tmp_path / f"sec_{abs(hash(bad_dev))}", device=bad_dev)
        rc_sec, out_sec, err_sec = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx_sec["norm_src"], "--dest", str(fx_sec["mp"].parent / "dest"), "--seed", "s-sec"],
            **_probe_kwargs(fx_sec),
        )
        assert rc_sec == 1
        assert "FAIL_SOURCE_BOUNDARY" in err_sec
        assert "super_secret_pw" not in err_sec
        assert "super_secret_pw" not in out_sec

    # 6h. python -m qmt_fetch & python backend/qmt_fetch.py entrypoints
    backend_dir = Path(__file__).resolve().parents[1]
    repo_root = backend_dir.parent
    proc_mod = subprocess.run(
        [sys.executable, "-m", "qmt_fetch", "--help"],
        cwd=str(backend_dir),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_mod.returncode == 0, proc_mod.stderr
    assert "--source" in proc_mod.stdout

    proc_script = subprocess.run(
        [sys.executable, "backend/qmt_fetch.py", "--help"],
        cwd=str(repo_root),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_script.returncode == 0, proc_script.stderr
    assert "--source" in proc_script.stdout


# ── 7. Subprocess SIGKILL Lock Release & Tier 1 Recovery (§9-5n / Focus #5) ──


def test_cli_subprocess_sigkill_releases_flock_and_resumes_tier1_with_same_lock_inode(
    tmp_path: Path,
) -> None:
    fx = _setup_source_tree(tmp_path, codes=("600000.SH", "600004.SH"))
    dest = tmp_path / "dest_sigkill"
    norm_dest = qmt_fsroot.normalize_abs_path(str(dest))
    ready_file = tmp_path / "before_commit.ready"
    seed = "s-sigkill-tier1"
    backend_dir = Path(__file__).resolve().parents[1]

    child_code = """
import os
import sys
import time
from pathlib import Path
from types import SimpleNamespace

import qmt_fetch
import qmt_fetch_cli
from qmt_source_boundary import MountEntry

norm_src = sys.argv[1]
norm_dest = sys.argv[2]
mp_str = sys.argv[3]
ready_path = Path(sys.argv[4])
seed = sys.argv[5]

src_st = os.stat(norm_src)
dev_pair = (os.major(src_st.st_dev), os.minor(src_st.st_dev))
entry = MountEntry(
    device="//agate@192.168.5.151/QMT_Export",
    mountpoint=mp_str,
    fstype="smbfs",
    options=("ro",),
    gmt_token=None,
    dev_id=dev_pair,
    mount_id=101,
    fs_root="/",
)

real_copy_stock = qmt_fetch.copy_stock

def blocking_copy_stock(*args, checkpoint=None, **kwargs):
    def wrapped_checkpoint(stage: str):
        if checkpoint is not None:
            checkpoint(stage)
        if stage == "before_commit":
            ready_path.write_text("ready", encoding="utf-8")
            time.sleep(60)
    return real_copy_stock(*args, checkpoint=wrapped_checkpoint, **kwargs)

qmt_fetch.copy_stock = blocking_copy_stock

rc, out, err = qmt_fetch_cli._run_cli_for_test(
    [
        "--source", norm_src,
        "--dest", norm_dest,
        "--seed", seed,
        "--quota", "SH=1,SZ=0,BJ=0",
    ],
    mount_table_reader=lambda: [entry],
    fd_mount_id_reader=lambda _fd: 101,
    fstatvfs_fn=lambda _fd: SimpleNamespace(f_flag=os.ST_RDONLY),
)
sys.exit(rc)
"""

    env = dict(os.environ)
    env["PYTHONPATH"] = str(backend_dir)
    proc = subprocess.Popen(
        [
            sys.executable,
            "-c",
            child_code,
            fx["norm_src"],
            norm_dest,
            str(fx["mp"]),
            str(ready_file),
            seed,
        ],
        cwd=str(backend_dir),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        deadline = time.monotonic() + 15.0
        while not ready_file.exists():
            if proc.poll() is not None:
                out_c, err_c = proc.communicate(timeout=2)
                raise AssertionError(f"child exited early rc={proc.returncode}: out={out_c!r}, err={err_c!r}")
            if time.monotonic() > deadline:
                raise AssertionError("timed out waiting for child before_commit ready signal")
            time.sleep(0.02)

        lock_path = dest / ".staging.lock"
        inflight_path = dest / qmt_fetch.INFLIGHT
        assert lock_path.is_file()
        assert inflight_path.is_file()
        lock_st_before = os.stat(lock_path)
        lock_id_before = (lock_st_before.st_dev, lock_st_before.st_ino)

        proc.kill()
        proc.wait(timeout=10)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)
        if proc.stdout:
            proc.stdout.close()
        if proc.stderr:
            proc.stderr.close()

    # Verify lock inode and .inflight.json persist on disk after SIGKILL
    assert lock_path.is_file()
    assert inflight_path.is_file()
    lock_st_after_kill = os.stat(lock_path)
    assert (lock_st_after_kill.st_dev, lock_st_after_kill.st_ino) == lock_id_before

    # Resume WITHOUT deleting .staging.lock
    rc_res, out_res, err_res = qmt_fetch_cli._run_cli_for_test(
        [
            "--source",
            fx["norm_src"],
            "--dest",
            norm_dest,
            "--seed",
            seed,
            "--quota",
            "SH=1,SZ=0,BJ=0",
        ],
        **_probe_kwargs(fx),
    )
    assert rc_res == 0, f"resume failed: out={out_res!r}, err={err_res!r}"

    lock_st_after_resume = os.stat(lock_path)
    assert (lock_st_after_resume.st_dev, lock_st_after_resume.st_ino) == lock_id_before
    assert not inflight_path.exists()

    manifest_disk = json.loads((dest / MANIFEST_NAME).read_text(encoding="utf-8"))
    assert manifest_disk["manifest_version"] == 2
    assert manifest_disk["inflight_rollbacks"] == {"SH:0": 1}
    assert "inflight_recovery_state" not in manifest_disk or manifest_disk["inflight_recovery_state"] is None
    expected_cb = sum(f["bytes"] for f in manifest_disk["files"]) + manifest_disk["staged_export_log"]["bytes"]
    assert manifest_disk["committed_bytes"] == expected_cb
    assert manifest_disk["source_verification"] == "partial"
    assert manifest_disk["source_verification_evidence"] == {"level": "partial", "passes": []}
    assert manifest_disk["cursor"] == {"SH": 1, "SZ": 0, "BJ": 0}
    assert len(manifest_disk["pool_order"]["SH"]) == 1
    assert len(manifest_disk["files"]) == 2


# ── 8. L3 Pre-PR Review Fix-Wave Regression Tests ───────────────────────────


def test_cli_reuse_manifest_swap_and_lock_swap_during_reverify_block_holder(
    tmp_path: Path, monkeypatch
) -> None:
    """Finding 1(a) & 1(b): unconditional _reverify_manifest_unchanged + final boundary fence before .holder."""
    seed = "cli-l3-f1"
    fx, dest = _bootstrap_valid_staging(tmp_path, seed=seed)
    norm_dest = qmt_fsroot.normalize_abs_path(str(dest))
    mf_path = dest / MANIFEST_NAME
    holder_path = dest / ".staging.lock.holder"
    orig_manifest = json.loads(mf_path.read_text(encoding="utf-8"))

    run_fetch_calls = [0]

    def forbid_run_fetch(*a, **kw):
        run_fetch_calls[0] += 1
        raise AssertionError("run_fetch must not be called when pre-.holder recheck fails")

    # (a) Manifest swapped during ordinary existing-lock admission -> blocks .holder, FAIL_MANIFEST_INVALID
    holder_path.write_text('{"sentinel":"f1a"}', encoding="utf-8")
    holder_before_a = holder_path.read_bytes()
    holder_mtime_a = holder_path.stat().st_mtime_ns
    real_vsb = qmt_source_boundary._verify_source_boundary_with_probes

    def swap_manifest_during_admission(*a, **kw):
        res = real_vsb(*a, **kw)
        swapped = copy.deepcopy(orig_manifest)
        swapped["cursor"]["SH"] = 1
        mf_path.write_text(json.dumps(swapped), encoding="utf-8")
        return res

    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", swap_manifest_during_admission)
        mc.setattr(qmt_fetch_run, "_run_fetch_for_test", forbid_run_fetch)
        rc_a, _o, err_a = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc_a == 1
    assert "FAIL_MANIFEST_INVALID" in err_a and "manifest_state_changed" in err_a
    assert holder_path.read_bytes() == holder_before_a
    assert holder_path.stat().st_mtime_ns == holder_mtime_a
    assert run_fetch_calls[0] == 0

    # (b) Lock swapped during _reverify_manifest_unchanged -> blocks .holder, boundary_lost
    mf_path.write_text(json.dumps(orig_manifest), encoding="utf-8")
    holder_before_b = holder_path.read_bytes()
    holder_mtime_b = holder_path.stat().st_mtime_ns
    real_reverify = qmt_fetch_cli._reverify_manifest_unchanged

    def swap_lock_during_reverify(*a, **kw):
        res = real_reverify(*a, **kw)
        (dest / ".staging.lock").unlink()
        (dest / ".staging.lock").write_bytes(b"")
        return res

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fetch_cli, "_reverify_manifest_unchanged", swap_lock_during_reverify)
        mc.setattr(qmt_fetch_run, "_run_fetch_for_test", forbid_run_fetch)
        rc_b, _o, err_b = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc_b == 1
    assert "boundary_lost" in err_b
    assert holder_path.read_bytes() == holder_before_b
    assert holder_path.stat().st_mtime_ns == holder_mtime_b
    assert run_fetch_calls[0] == 0

    # (c) Manifest swapped during Step 4 assert_source_fd_still_at on ordinary existing-lock reuse -> blocks .holder
    mf_path.write_text(json.dumps(orig_manifest), encoding="utf-8")
    holder_before_c = holder_path.read_bytes()
    holder_mtime_c = holder_path.stat().st_mtime_ns
    real_asfa = qmt_source_boundary.assert_source_fd_still_at
    vsb_done = [False]

    def mark_vsb_done(*a, **kw):
        res = real_vsb(*a, **kw)
        vsb_done[0] = True
        return res

    def swap_manifest_during_step4(*a, **kw):
        real_asfa(*a, **kw)
        if vsb_done[0]:
            swapped = copy.deepcopy(orig_manifest)
            swapped["cursor"]["SH"] = 1
            mf_path.write_text(json.dumps(swapped), encoding="utf-8")

    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_verify_source_boundary_with_probes", mark_vsb_done)
        mc.setattr(qmt_source_boundary, "assert_source_fd_still_at", swap_manifest_during_step4)
        mc.setattr(qmt_fetch_run, "_run_fetch_for_test", forbid_run_fetch)
        rc_c, _o, err_c = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc_c == 1
    assert "FAIL_MANIFEST_INVALID" in err_c and "manifest_state_changed" in err_c
    assert holder_path.read_bytes() == holder_before_c
    assert holder_path.stat().st_mtime_ns == holder_mtime_c
    assert run_fetch_calls[0] == 0

    # (d) Real filesystem source drift during Step 5 _reverify_manifest_unchanged -> blocks .holder
    mf_path.write_text(json.dumps(orig_manifest), encoding="utf-8")
    holder_before_d = holder_path.read_bytes()
    holder_mtime_d = holder_path.stat().st_mtime_ns
    moved_src = tmp_path / "src_moved_f1d"

    def swap_source_during_reverify(*a, **kw):
        res = real_reverify(*a, **kw)
        fx["src"].rename(moved_src)
        fx["src"].mkdir()
        return res

    try:
        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_cli, "_reverify_manifest_unchanged", swap_source_during_reverify)
            mc.setattr(qmt_fetch_run, "_run_fetch_for_test", forbid_run_fetch)
            rc_d, _o, err_d = qmt_fetch_cli._run_cli_for_test(
                ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
                **_probe_kwargs(fx),
            )
    finally:
        if moved_src.exists():
            if fx["src"].exists():
                fx["src"].rmdir()
            moved_src.rename(fx["src"])
    assert rc_d == 1
    assert "boundary_lost" in err_d
    assert holder_path.read_bytes() == holder_before_d
    assert holder_path.stat().st_mtime_ns == holder_mtime_d
    assert run_fetch_calls[0] == 0

    # (e) Lock swapped during Step 6 source check -> caught by final staging & lock check before .holder
    mf_path.write_text(json.dumps(orig_manifest), encoding="utf-8")
    holder_before_e = holder_path.read_bytes()
    holder_mtime_e = holder_path.stat().st_mtime_ns
    reverify_done = [False]

    def mark_reverify_done(*a, **kw):
        res = real_reverify(*a, **kw)
        reverify_done[0] = True
        return res

    def swap_lock_during_step6_source(*a, **kw):
        real_asfa(*a, **kw)
        if reverify_done[0]:
            (dest / ".staging.lock").unlink()
            (dest / ".staging.lock").write_bytes(b"")

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fetch_cli, "_reverify_manifest_unchanged", mark_reverify_done)
        mc.setattr(qmt_source_boundary, "assert_source_fd_still_at", swap_lock_during_step6_source)
        mc.setattr(qmt_fetch_run, "_run_fetch_for_test", forbid_run_fetch)
        rc_e, _o, err_e = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
            **_probe_kwargs(fx),
        )
    assert rc_e == 1
    assert "boundary_lost" in err_e
    assert holder_path.read_bytes() == holder_before_e
    assert holder_path.stat().st_mtime_ns == holder_mtime_e
    assert run_fetch_calls[0] == 0


def test_cli_missing_lock_recovery_exception_closes_and_releases_flock(
    tmp_path: Path, monkeypatch
) -> None:
    """Finding 2: unexpected exception after acquire_lock(create=True) must not leak lock_fd."""
    seed = "cli-l3-f2"
    fx, dest = _bootstrap_valid_staging(tmp_path, seed=seed)
    norm_dest = qmt_fsroot.normalize_abs_path(str(dest))
    (dest / ".staging.lock").unlink()
    (dest / ".staging.lock.holder").unlink()

    def boom_post_lock(*a, **kw):
        raise RuntimeError("injected post-lock failure")

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fetch_cli, "_verify_owner_post_lock", boom_post_lock)
        with pytest.raises(RuntimeError, match="injected post-lock failure"):
            qmt_fetch_cli._run_cli_for_test(
                ["--source", fx["norm_src"], "--dest", norm_dest, "--seed", seed],
                **_probe_kwargs(fx),
            )

    # Lock file was created, AND its flock fd was closed & released so a new acquire_lock succeeds immediately.
    stg_fd = qmt_fsroot.open_root(norm_dest, create_leaf=False)
    try:
        reacquired_fd = qmt_fsroot.acquire_lock(
            stg_fd,
            qmt_fetch_run.STAGING_LOCK_NAME,
            tool="qmt_fetch",
            write_holder=False,
            create=False,
        )
        os.close(reacquired_fd)
    finally:
        os.close(stg_fd)


def test_cli_unclaimed_dir_shell_quoting_active_writer_note_and_listdir_error(
    tmp_path: Path, monkeypatch
) -> None:
    """Finding 3: shlex.quote on paths with spaces/$, active-writer note, and safe stale listdir error."""
    import shlex

    fx = _setup_source_tree(tmp_path)

    # 1. vacuum with spaces and $ metacharacter
    d_vac = tmp_path / "vac with $pecial"
    d_vac.mkdir()
    norm_vac = qmt_fsroot.normalize_abs_path(str(d_vac))
    rc_v, _o, err_v = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", norm_vac, "--seed", "s1"],
        **_probe_kwargs(fx),
    )
    assert rc_v == 1
    assert f"rmdir {shlex.quote(norm_vac)}" in err_v
    assert "活跃写者" in err_v

    # 2. stale with spaces and $ metacharacter
    d_stale = tmp_path / "stale with $pecial"
    d_stale.mkdir()
    (d_stale / ".staging.lock").write_bytes(b"")
    norm_stale = qmt_fsroot.normalize_abs_path(str(d_stale))
    lock_quoted = shlex.quote(f"{norm_stale}/.staging.lock")
    dest_quoted = shlex.quote(norm_stale)
    rc_s, _o, err_s = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx["norm_src"], "--dest", norm_stale, "--seed", "s1"],
        **_probe_kwargs(fx),
    )
    assert rc_s == 1
    assert f"ls -la {dest_quoted}" in err_s
    assert f"rm -f {lock_quoted} && rmdir {dest_quoted}" in err_s
    assert "活跃写者" in err_s

    # 3. stale when os.listdir(stg_fd) fails -> no rm -f / rmdir advice, no fabricated [STAGING_LOCK_NAME]
    real_listdir = os.listdir

    def fail_listdir(arg):
        if isinstance(arg, int):
            raise OSError(errno.EACCES, "listdir denied")
        return real_listdir(arg)

    with monkeypatch.context() as mc:
        mc.setattr(os, "listdir", fail_listdir)
        rc_err, _o, err_ld = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx["norm_src"], "--dest", norm_stale, "--seed", "s1"],
            **_probe_kwargs(fx),
        )
    assert rc_err == 1
    assert "stale" in err_ld
    assert "读取目录内容失败" in err_ld
    assert "rm -f" not in err_ld
    assert "rmdir" not in err_ld
    assert "['.staging.lock']" not in err_ld


def test_cli_end_to_end_declared_error_tags_bootstrap_inflight_and_recovery_fence(
    tmp_path: Path, monkeypatch
) -> None:
    """Finding 4 (CLI end-to-end): staged_export_log_invalid, inflight_invalid, recovery manifest_state_changed."""
    # 1. Non-regular export_log.csv.part created during bootstrap -> FAIL_STAGING_INTEGRITY
    fx1 = _setup_source_tree(tmp_path / "boot_part_fifo")
    dest1 = tmp_path / "boot_part_fifo" / "dest"
    norm_dest1 = qmt_fsroot.normalize_abs_path(str(dest1))
    # First claim directory (fails Gate 1 writable mount, leaving claimed dir without manifest)
    rc_claim, _o, _e = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx1["norm_src"], "--dest", norm_dest1, "--seed", "s1"],
        mount_table_reader=fx1["mount_table_reader"],
        fd_mount_id_reader=fx1["fd_mount_id_reader"],
        fstatvfs_fn=lambda _fd: SimpleNamespace(f_flag=0),
    )
    assert rc_claim == 1
    real_copy_one = qmt_fetch.copy_one

    def plant_fifo_part(sfd_, dfd_, rel_, budget_, **kw):
        if rel_ == "export_log.csv":
            os.mkfifo(dest1 / "export_log.csv.part")
        return real_copy_one(sfd_, dfd_, rel_, budget_, **kw)

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fetch, "copy_one", plant_fifo_part)
        rc1, _o, err1 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx1["norm_src"], "--dest", norm_dest1, "--seed", "s1"],
            **_probe_kwargs(fx1),
        )
    assert rc1 == 1
    assert "FAIL_STAGING_INTEGRITY" in err1 and "staged_export_log_invalid" in err1

    # 2. Invalid .inflight.json -> FAIL_MANIFEST_INVALID + inflight_invalid
    fx2, dest2 = _bootstrap_valid_staging(tmp_path / "bad_inflight", seed="s2")
    (dest2 / qmt_fetch.INFLIGHT).write_text("{not-valid-json", encoding="utf-8")
    rc2, _o, err2 = qmt_fetch_cli._run_cli_for_test(
        ["--source", fx2["norm_src"], "--dest", qmt_fsroot.normalize_abs_path(str(dest2)), "--seed", "s2"],
        **_probe_kwargs(fx2),
    )
    assert rc2 == 1
    assert "FAIL_MANIFEST_INVALID" in err2 and "inflight_invalid" in err2

    # 3. Corrupted/swapped manifest at _assert_recovery_boundary -> FAIL_MANIFEST_INVALID + manifest_state_changed
    fx3, dest3 = _bootstrap_valid_staging(tmp_path / "rec_fence", seed="s3", quota="SH=0,SZ=0,BJ=0")
    rel_1m, _, rel_d, _ = fx3["payloads"]["600000.SH"]
    marker_payload = {
        "code": "600000.SH",
        "universe_idx": 0,
        "targets": [rel_1m, rel_d],
        "parts": [f"{rel_1m}.part", f"{rel_d}.part"],
        "started_at": "2026-12-01T00:00:00Z",
    }
    (dest3 / qmt_fetch.INFLIGHT).write_text(json.dumps(marker_payload), encoding="utf-8")
    real_fence = qmt_fetch_run._fence_inflight_marker_durable

    def swap_manifest_before_recovery_boundary(stg_fd_, marker_digest_):
        real_fence(stg_fd_, marker_digest_)
        m = json.loads((dest3 / MANIFEST_NAME).read_text(encoding="utf-8"))
        m["cursor"]["SH"] = 1
        (dest3 / MANIFEST_NAME).write_text(json.dumps(m), encoding="utf-8")

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fetch_run, "_fence_inflight_marker_durable", swap_manifest_before_recovery_boundary)
        rc3, _o, err3 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx3["norm_src"], "--dest", qmt_fsroot.normalize_abs_path(str(dest3)), "--seed", "s3"],
            **_probe_kwargs(fx3),
        )
    assert rc3 == 1
    assert "FAIL_MANIFEST_INVALID" in err3 and "manifest_state_changed" in err3

    # 4. Unlink .inflight.json right at _fence_inflight_marker_durable -> FAIL_MANIFEST_INVALID + inflight_invalid
    fx4, dest4 = _bootstrap_valid_staging(tmp_path / "fence_unlink_inf", seed="s4", quota="SH=0,SZ=0,BJ=0")
    rel4_1m, _, rel4_d, _ = fx4["payloads"]["600000.SH"]
    marker_payload4 = {
        "code": "600000.SH",
        "universe_idx": 0,
        "targets": [rel4_1m, rel4_d],
        "parts": [f"{rel4_1m}.part", f"{rel4_d}.part"],
        "started_at": "2026-12-01T00:00:00Z",
    }
    (dest4 / qmt_fetch.INFLIGHT).write_text(json.dumps(marker_payload4), encoding="utf-8")

    def unlink_inflight_at_fence(stg_fd_, marker_digest_):
        (dest4 / qmt_fetch.INFLIGHT).unlink()
        return real_fence(stg_fd_, marker_digest_)

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fetch_run, "_fence_inflight_marker_durable", unlink_inflight_at_fence)
        rc4, _o, err4 = qmt_fetch_cli._run_cli_for_test(
            ["--source", fx4["norm_src"], "--dest", qmt_fsroot.normalize_abs_path(str(dest4)), "--seed", "s4"],
            **_probe_kwargs(fx4),
        )
    assert rc4 == 1
    assert "FAIL_MANIFEST_INVALID" in err4 and "inflight_invalid" in err4
