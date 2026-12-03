"""Tests for backend/qmt_source_boundary.py (D-S5-2).

Zero-skip, stdlib + pytest only, compatible with both macOS and Linux CI.
"""
from __future__ import annotations

import errno
import hashlib
import inspect
import os
import socket
import stat
from pathlib import Path
from types import SimpleNamespace

import pytest

import qmt_fsroot
import qmt_manifest
import qmt_source_boundary
from qmt_fsroot import BoundaryError, PathEscapeError, open_root
from qmt_source_boundary import (
    SOURCE_BOUNDARY_ERROR_CODES,
    UNSET_MOUNT_ID,
    MountEntry,
    MountProbeUnavailableError,
    SourceBoundaryError,
    SourceMountCrossedError,
    SourceMountForkedError,
    SourceMountIdentity,
    SourceMountProof,
    _verify_source_boundary_with_probes,
    assert_source_fd_still_at,
    default_fd_mount_id_reader,
    normalize_smb_device,
    open_source_confined,
    parse_mount_output,
    resolve_mount_identity,
    verify_mount_proof,
    verify_source_boundary,
)


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _make_statvfs(flags: int) -> SimpleNamespace:
    return SimpleNamespace(f_flag=flags)


def _make_manifest(
    *,
    device: str = "//agate@192.168.5.151/QMT_Export",
    source_root_relative: str = "export_root",
    export_log_sha256: str,
    gmt_token: str | None = None,
    include_sm_token: bool | None = None,
    include_ss_token: bool | None = None,
    sm_token_override: object = UNSET_MOUNT_ID,
    ss_token_override: object = UNSET_MOUNT_ID,
    fstype: str = "smbfs",
) -> dict:
    sm: dict = {
        "fstype": fstype,
        "device": device,
        "source_root_relative": source_root_relative,
    }
    ss: dict = {
        "export_log_sha256": export_log_sha256,
        "universe": {"SH": ["600000.SH"], "SZ": [], "BJ": []},
    }
    if include_sm_token is None:
        include_sm_token = gmt_token is not None
    if include_ss_token is None:
        include_ss_token = gmt_token is not None
    if include_sm_token:
        sm["gmt_token"] = gmt_token if sm_token_override is UNSET_MOUNT_ID else sm_token_override
    if include_ss_token:
        ss["gmt_token"] = gmt_token if ss_token_override is UNSET_MOUNT_ID else ss_token_override
    return {
        "manifest_version": qmt_manifest.MANIFEST_VERSION,
        "seed": "seed-1",
        "source_mount": sm,
        "source_snapshot": ss,
    }


def _setup_fixture_tree(tmp_path: Path, *, export_bytes: bytes = b"code,name\n600000.SH,PF\n"):
    mp = tmp_path / "mnt"
    src = mp / "export_root"
    stg = tmp_path / "staging"
    src.mkdir(parents=True)
    stg.mkdir(parents=True)
    export_log = src / "export_log.csv"
    export_log.write_bytes(export_bytes)

    src_st = os.stat(src)
    dev_pair = (os.major(src_st.st_dev), os.minor(src_st.st_dev))
    return {
        "mp": mp,
        "src": src,
        "stg": stg,
        "export_log": export_log,
        "export_sha": _sha256_bytes(export_bytes),
        "src_st": src_st,
        "dev_pair": dev_pair,
    }


def _make_linux_entry(
    mp: Path,
    dev_pair: tuple[int, int],
    *,
    device: str = "//agate@192.168.5.151/QMT_Export",
    fstype: str = "smbfs",
    mount_id: int = 101,
    fs_root: str = "/",
    gmt_token: str | None = None,
) -> MountEntry:
    opts = ("ro",) if gmt_token is None else ("ro", f"snapshot={gmt_token}")
    return MountEntry(
        device=device,
        mountpoint=str(mp),
        fstype=fstype,
        options=opts,
        gmt_token=gmt_token,
        dev_id=dev_pair,
        mount_id=mount_id,
        fs_root=fs_root,
    )


def _assert_no_secret_in_exc(exc: BaseException, secret: str) -> None:
    seen: set[int] = set()
    stack: list[BaseException] = [exc]
    while stack:
        cur = stack.pop()
        if id(cur) in seen:
            continue
        seen.add(id(cur))
        assert secret not in str(cur)
        for arg in getattr(cur, "args", ()):
            assert secret not in repr(arg)
        detail = getattr(cur, "detail", None)
        if detail is not None:
            assert secret not in repr(detail)
        for note in getattr(cur, "__notes__", ()) or ():
            assert secret not in note
        if cur.__cause__ is not None:
            stack.append(cur.__cause__)
        if cur.__context__ is not None:
            stack.append(cur.__context__)


# ── 1. Mount Table Parsers ───────────────────────────────────────────────────


def test_parse_mount_output_macos_and_linux_mountinfo() -> None:
    macos_raw = "\n".join(
        [
            "/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)",
            "//agate@192.168.5.151/QMT_Export on /Volumes/QMT Export (2) (smbfs, nodev, nosuid, read-only, mounted by agate, snapshot=@GMT-2026.12.01-12.00.00)",
            "//user@host/plain_share on /Volumes/Plain Share (smbfs, read-only, snapshot=invalid-token)",
            "//user@host/no_snap on /Volumes/No Snap (smbfs, read-only)",
        ]
    )
    mac_entries = parse_mount_output(macos_raw, platform_kind="darwin")
    assert len(mac_entries) == 4
    assert mac_entries[0] == MountEntry(
        device="/dev/disk3s1s1",
        mountpoint="/",
        fstype="apfs",
        options=("sealed", "local", "read-only", "journaled"),
        gmt_token=None,
        dev_id=None,
        mount_id=None,
        fs_root=None,
    )
    assert mac_entries[1].device == "//agate@192.168.5.151/QMT_Export"
    assert mac_entries[1].mountpoint == "/Volumes/QMT Export (2)"
    assert mac_entries[1].fstype == "smbfs"
    assert mac_entries[1].gmt_token == "@GMT-2026.12.01-12.00.00"
    assert mac_entries[2].gmt_token is None
    assert mac_entries[3].gmt_token is None

    linux_raw = "\n".join(
        [
            "22 1 8:1 / / rw,relatime shared:1 - ext4 /dev/sda1 rw,errors=remount-ro",
            r"47 29 0:42 / /mnt/QMT\040Export ro,relatime,snapshot=@GMT-1999.01.01-00.00.00 shared:23 - smbfs //agate@192.168.5.151/QMT_Export ro,snapshot=@GMT-2026.12.01-12.00.00",
            r"48 29 0:42 /sub\134dir /mnt/Bind\040Sub ro,relatime - smbfs //agate@192.168.5.151/QMT_Export ro",
            r"49 29 0:43 / /mnt/BadTok ro - smbfs //h/s ro,snapshot=not-gmt",
            r"50 29 0:44 / /mnt/Conflict ro shared:1 master:2 - smbfs //h/s ro,snapshot=@GMT-2026.12.01-12.00.00,snapshot=@GMT-2026.12.02-12.00.00",
        ]
    )
    lin_entries = parse_mount_output(linux_raw, platform_kind="linux")
    assert len(lin_entries) == 5
    assert lin_entries[1] == MountEntry(
        device="//agate@192.168.5.151/QMT_Export",
        mountpoint="/mnt/QMT Export",
        fstype="smbfs",
        options=("ro", "snapshot=@GMT-2026.12.01-12.00.00"),
        gmt_token="@GMT-2026.12.01-12.00.00",
        dev_id=(0, 42),
        mount_id=47,
        fs_root="/",
    )
    assert lin_entries[2].mount_id == 48
    assert lin_entries[2].fs_root == r"/sub\dir"
    assert lin_entries[2].mountpoint == "/mnt/Bind Sub"
    assert lin_entries[2].gmt_token is None
    assert lin_entries[3].gmt_token is None
    assert lin_entries[4].gmt_token is None

    assert parse_mount_output("", platform_kind="darwin") == []
    assert parse_mount_output("", platform_kind="linux") == []
    with pytest.raises(ValueError):
        parse_mount_output("", platform_kind="win32")  # type: ignore[arg-type]


def test_default_mount_table_reader_linux_fallback(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(qmt_source_boundary.sys, "platform", "linux")
    real_open = open

    def no_mountinfo(path, *args, **kwargs):
        if path == "/proc/self/mountinfo":
            raise FileNotFoundError(path)
        return real_open(path, *args, **kwargs)

    monkeypatch.setattr("builtins.open", no_mountinfo)

    def fake_run(cmd, **kwargs):
        assert cmd in (["/bin/mount"], ["/usr/bin/mount"])
        return SimpleNamespace(
            stdout="//agate@192.168.5.151/QMT_Export on /mnt/QMT Export type smbfs (ro,snapshot=@GMT-2026.12.01-12.00.00)\n"
        )

    monkeypatch.setattr(qmt_source_boundary.subprocess, "run", fake_run)
    entries = qmt_source_boundary._default_mount_table_reader()
    assert len(entries) == 1
    assert entries[0].mountpoint == "/mnt/QMT Export"
    assert entries[0].fstype == "smbfs"
    assert entries[0].gmt_token == "@GMT-2026.12.01-12.00.00"
    assert entries[0].mount_id is None


def test_default_fd_mount_id_reader_platform_and_unavailable(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    sample = tmp_path / "probe.txt"
    sample.write_text("ok", encoding="utf-8")
    fd = os.open(sample, os.O_RDONLY)
    try:
        monkeypatch.setattr(qmt_source_boundary.sys, "platform", "darwin")
        assert default_fd_mount_id_reader(fd) is None

        monkeypatch.setattr(qmt_source_boundary.sys, "platform", "linux")
        fdinfo_file = tmp_path / "fdinfo"
        fdinfo_file.write_text("pos:\t0\nflags:\t02100000\nmnt_id:\t77\n", encoding="utf-8")
        real_open = open

        def fake_open_ok(path, *args, **kwargs):
            if path == f"/proc/self/fdinfo/{fd}":
                return real_open(fdinfo_file, *args, **kwargs)
            return real_open(path, *args, **kwargs)

        monkeypatch.setattr("builtins.open", fake_open_ok)
        assert default_fd_mount_id_reader(fd) == 77

        fdinfo_no_mnt = tmp_path / "fdinfo_nomnt"
        fdinfo_no_mnt.write_text("pos:\t0\nflags:\t0\n", encoding="utf-8")

        def fake_open_nomnt(path, *args, **kwargs):
            if path == f"/proc/self/fdinfo/{fd}":
                return real_open(fdinfo_no_mnt, *args, **kwargs)
            return real_open(path, *args, **kwargs)

        monkeypatch.setattr("builtins.open", fake_open_nomnt)
        with pytest.raises(MountProbeUnavailableError):
            default_fd_mount_id_reader(fd)

        def fake_open_missing(path, *args, **kwargs):
            if path == f"/proc/self/fdinfo/{fd}":
                raise FileNotFoundError(path)
            return real_open(path, *args, **kwargs)

        monkeypatch.setattr("builtins.open", fake_open_missing)
        with pytest.raises(MountProbeUnavailableError):
            default_fd_mount_id_reader(fd)
    finally:
        os.close(fd)


# ── 2. Seven Gates Independent Failures & Error Codes ────────────────────────


def test_seven_gates_independent_failures_and_error_codes(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    assert len(SOURCE_BOUNDARY_ERROR_CODES) == 12
    fx = _setup_fixture_tree(tmp_path)
    mp: Path = fx["mp"]
    src: Path = fx["src"]
    stg: Path = fx["stg"]
    dev_pair: tuple[int, int] = fx["dev_pair"]
    export_sha: str = fx["export_sha"]
    entry = _make_linux_entry(mp, dev_pair, mount_id=101, gmt_token="@GMT-2026.12.01-12.00.00")

    opened_src_fds: list[int] = []
    real_open_root = qmt_source_boundary.open_root

    def spy_open_root(abs_path: str, *, create_leaf: bool = False) -> int:
        fd = real_open_root(abs_path, create_leaf=create_leaf)
        if abs_path == str(src):
            opened_src_fds.append(fd)
        return fd

    monkeypatch.setattr(qmt_source_boundary, "open_root", spy_open_root)

    def assert_all_src_fds_closed() -> None:
        for fd in opened_src_fds:
            with pytest.raises(OSError) as exc_info:
                os.fstat(fd)
            assert exc_info.value.errno == errno.EBADF
        opened_src_fds.clear()

    stg_fd = os.open(stg, os.O_RDONLY | os.O_DIRECTORY)
    try:
        # Gate 0: missing --source -> source_not_found
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(tmp_path / "missing_src"),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_not_found"
        assert exc_info.value.verdict == "FAIL_SOURCE_BOUNDARY"

        # Gate 0: symlink component at --source -> source_path_escape (unadmitted)
        sym_src = tmp_path / "sym_src"
        sym_src.symlink_to(src)
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(sym_src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_path_escape"
        assert exc_info.value.admitted_source_root is False
        assert exc_info.value.admitted_src_fd is None

        # Gate 1: writable mount (no ST_RDONLY) -> source_not_readonly
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(0),
            )
        assert exc_info.value.error_code == "source_not_readonly"
        assert_all_src_fds_closed()

        # Gate 2: path overlap (--source inside --dest) -> source_path_overlap
        nested_in_stg = stg / "sub_src"
        nested_in_stg.mkdir()
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(nested_in_stg),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_path_overlap"

        # Gate 2: distinct paths, same inode -> source_path_overlap
        alias_out_fd = os.open(src, os.O_RDONLY | os.O_DIRECTORY)
        try:
            with pytest.raises(SourceBoundaryError) as exc_info:
                _verify_source_boundary_with_probes(
                    str(src),
                    stg_fd=stg_fd,
                    stg_abs_path=str(tmp_path / "other_path_for_src"),
                    mode="baseline",
                    mount_table_reader=lambda: [entry],
                    fd_mount_id_reader=lambda _fd: 101,
                    fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
                    out_fd=alias_out_fd,
                    out_abs_path=str(tmp_path / "out_alias"),
                )
            assert exc_info.value.error_code == "source_path_overlap"
        finally:
            os.close(alias_out_fd)
        assert_all_src_fds_closed()

        # Gate 4: non-smbfs fstype -> mount_identity_mismatch
        non_smb = _make_linux_entry(mp, dev_pair, fstype="ext4", mount_id=101)
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [non_smb],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "mount_identity_mismatch"
        assert_all_src_fds_closed()

        # Gate 4: missing mount entry -> mount_identity_mismatch
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [_make_linux_entry(mp, dev_pair, mount_id=999)],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "mount_identity_mismatch"
        assert_all_src_fds_closed()

        # Gate 4: fs_root != "/" subtree bind mount -> mount_identity_mismatch
        subtree_entry = _make_linux_entry(mp, dev_pair, mount_id=101, fs_root="/backup_2026")
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [subtree_entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "mount_identity_mismatch"
        assert_all_src_fds_closed()

        # Gate 4: duplicate st_dev on macOS (src_mnt_id is None) -> mount_identity_mismatch
        mp2 = tmp_path / "mnt2"
        mp2.mkdir()
        mac1 = MountEntry(device="//h/s1", mountpoint=str(mp), fstype="smbfs")
        mac2 = MountEntry(device="//h/s2", mountpoint=str(mp2), fstype="smbfs")
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [mac1, mac2],
                fd_mount_id_reader=lambda _fd: None,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "mount_identity_mismatch"
        assert_all_src_fds_closed()

        # Gate 4: nested submount under --source -> source_mount_crossed
        submount = _make_linux_entry(
            src / "nested_dir", dev_pair, mount_id=202, fs_root="/"
        )
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry, submount],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_mount_crossed"
        assert_all_src_fds_closed()

        # Gate 4: single-file nested bind mount under --source -> source_mount_crossed
        file_submount = _make_linux_entry(
            src / "export_log.csv", dev_pair, mount_id=203, fs_root="/"
        )
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry, file_submount],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_mount_crossed"
        assert_all_src_fds_closed()

        # Gate 4: baseline snapshot_gmt_token when mount lacks snapshot= -> snapshot_token_mismatch (no smbutil fallback)
        no_tok_entry = _make_linux_entry(mp, dev_pair, mount_id=101, gmt_token=None)
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                snapshot_gmt_token="@GMT-2026.12.01-12.00.00",
                mount_table_reader=lambda: [no_tok_entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "snapshot_token_mismatch"
        assert_all_src_fds_closed()

        # Gate 4: comparison canonical_device mismatch -> mount_identity_mismatch
        bad_dev_manifest = _make_manifest(
            device="//192.168.5.99/OTHER",
            export_log_sha256=export_sha,
            gmt_token="@GMT-2026.12.01-12.00.00",
        )
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="comparison",
                manifest=bad_dev_manifest,
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "mount_identity_mismatch"
        assert_all_src_fds_closed()

        # Gate 4: comparison asymmetric gmt_token in manifest -> snapshot_token_mismatch
        asym_manifest = _make_manifest(
            export_log_sha256=export_sha,
            include_sm_token=True,
            include_ss_token=False,
            sm_token_override="@GMT-2026.12.01-12.00.00",
        )
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="comparison",
                manifest=asym_manifest,
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "snapshot_token_mismatch"
        assert_all_src_fds_closed()

        # Gate 4b: source_root_relative mismatch -> source_root_mismatch
        bad_rel_manifest = _make_manifest(
            source_root_relative="other_root",
            export_log_sha256=export_sha,
            gmt_token="@GMT-2026.12.01-12.00.00",
        )
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="comparison",
                manifest=bad_rel_manifest,
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_root_mismatch"
        assert_all_src_fds_closed()

        # Gate 4b: empty source_root_relative == "" succeeds
        share_root_log = mp / "export_log.csv"
        share_root_log.write_bytes(b"root-log")
        root_entry = _make_linux_entry(mp, dev_pair, mount_id=101, gmt_token=None)
        r_fd, r_id, _r_proof = _verify_source_boundary_with_probes(
            str(mp),
            stg_fd=stg_fd,
            stg_abs_path=str(stg),
            mode="baseline",
            mount_table_reader=lambda: [root_entry],
            fd_mount_id_reader=lambda _fd: 101,
            fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
        )
        os.close(r_fd)
        assert r_id.source_root_relative == ""
        opened_src_fds.clear()

        # Gate 4b(iii): R91-F1 clone swap on reverse open_root(mountpoint/rel) -> source_root_mismatch
        clone_src = tmp_path / "clone_src"
        clone_src.mkdir()
        (clone_src / "export_log.csv").write_bytes(b"x")
        call_n = {"n": 0}

        def swap_on_reverse(abs_path: str, *, create_leaf: bool = False) -> int:
            call_n["n"] += 1
            if call_n["n"] == 2:
                # Reverse open_root sees a different inode (clone directory)
                return real_open_root(str(clone_src), create_leaf=False)
            return real_open_root(abs_path, create_leaf=create_leaf)

        monkeypatch.setattr(qmt_source_boundary, "open_root", swap_on_reverse)
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_root_mismatch"
        monkeypatch.setattr(qmt_source_boundary, "open_root", spy_open_root)
        assert_all_src_fds_closed()

        # Gate 4b(iv): mount table instability on post-reverse recheck -> source_forked
        mt_calls = {"n": 0}

        def unstable_mount_table():
            mt_calls["n"] += 1
            if mt_calls["n"] == 1:
                return [entry]
            return [_make_linux_entry(mp, dev_pair, mount_id=101, device="//agate@192.168.5.151/DIFFERENT")]

        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=unstable_mount_table,
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_forked"
        assert_all_src_fds_closed()

        # Gate 4c: forked --source with same (st_dev, st_ino) but different mount_id -> source_forked
        # Gate 4 calls reader(src_fd)=1, Gate 4b(iii) reader(rev_fd)=2, Gate 4b(iv) reader(src_fd)=3,
        # Gate 4b(iv) assert_source_fd_still_at reader(src_fd)=4, reader(re_fd)=5;
        # Gate 4c assert_source_fd_still_at calls reader(src_fd)=6, reader(re_fd)=7 -> return 999!
        mnt_calls = {"n": 0}

        def fork_on_gate_4c(_fd: int) -> int:
            mnt_calls["n"] += 1
            if mnt_calls["n"] == 7:
                return 999
            return 101

        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=fork_on_gate_4c,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_forked"
        assert_all_src_fds_closed()

        # Gate 3: FIFO at export_log.csv caught by S_ISREG -> export_log_missing (does not block!)
        log_path = src / "export_log.csv"
        log_path.unlink()
        os.mkfifo(log_path)
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "export_log_missing"
        assert_all_src_fds_closed()

        # Gate 3: directory at export_log.csv -> export_log_missing
        log_path.unlink()
        log_path.mkdir()
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "export_log_missing"
        assert_all_src_fds_closed()
        log_path.rmdir()

        # Gate 3: Unix domain socket at export_log.csv (NotARegularFileError) -> export_log_missing
        orig_cwd = os.getcwd()
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            os.chdir(src)
            srv.bind("export_log.csv")
        finally:
            os.chdir(orig_cwd)
            srv.close()
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "export_log_missing"
        assert_all_src_fds_closed()
        log_path.unlink()

        # Gate 3: single-file bind mount on export_log.csv (same st_dev, diff mount_id) -> source_mount_crossed
        log_path.write_bytes(b"code,name\n600000.SH,PF\n")
        log_ino = os.stat(log_path).st_ino

        def crossed_on_export_log(fd: int) -> int:
            return 888 if os.fstat(fd).st_ino == log_ino else 101

        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=crossed_on_export_log,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "source_mount_crossed"
        assert_all_src_fds_closed()

        # Gate 3: hash mismatch in comparison mode -> export_log_mismatch
        log_path.write_bytes(b"different content")
        valid_manifest = _make_manifest(
            export_log_sha256=export_sha,
            gmt_token="@GMT-2026.12.01-12.00.00",
        )
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="comparison",
                manifest=valid_manifest,
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "export_log_mismatch"
        assert_all_src_fds_closed()

        # Gate 3: admitted comparison escape keeps src_fd open and records admitted_src_mount_id
        log_path.unlink()
        outside = tmp_path / "outside.csv"
        outside.write_bytes(b"evil")
        log_path.symlink_to(outside)

        # In baseline mode, PathEscapeError closes src_fd and sets admitted_source_root=False
        with pytest.raises(SourceBoundaryError) as base_esc:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                keep_src_fd_on_admitted_escape=True,
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert base_esc.value.error_code == "source_path_escape"
        assert base_esc.value.admitted_source_root is False
        assert base_esc.value.admitted_src_fd is None
        assert_all_src_fds_closed()

        # In comparison mode with keep_src_fd_on_admitted_escape=True, keeps src_fd open!
        with pytest.raises(SourceBoundaryError) as cmp_esc:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="comparison",
                manifest=valid_manifest,
                keep_src_fd_on_admitted_escape=True,
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        err = cmp_esc.value
        assert err.error_code == "source_path_escape"
        assert err.admitted_source_root is True
        assert err.admitted_src_fd is not None
        assert err.admitted_src_mount_id == 101
        assert err.escape == {
            "kind": "source_path_escape",
            "relative_path": "export_log.csv",
            "component": "export_log.csv",
            "errno": "ELOOP",
        }
        # src_fd must still be alive and pointing to src
        assert os.fstat(err.admitted_src_fd).st_ino == fx["src_st"].st_ino
        os.close(err.admitted_src_fd)
        opened_src_fds.clear()
    finally:
        os.close(stg_fd)


def test_assert_source_fd_still_at_raises_source_mount_forked_and_preserves_probe_error(
    tmp_path: Path,
) -> None:
    d1 = tmp_path / "d1"
    d2 = tmp_path / "d2"
    d1.mkdir()
    d2.mkdir()
    fd1 = open_root(str(d1), create_leaf=False)
    try:
        # Clean check passes
        assert_source_fd_still_at(
            str(d1), fd1, expected_mount_id=55, fd_mount_id_reader=lambda _fd: 55
        )
        # Path swapped to d2
        with pytest.raises(SourceMountForkedError) as fork_exc:
            assert_source_fd_still_at(
                str(d2), fd1, expected_mount_id=55, fd_mount_id_reader=lambda _fd: 55
            )
        assert isinstance(fork_exc.value, BoundaryError)

        # Same (st_dev, st_ino) but reopened fd has different mount_id
        calls = {"n": 0}

        def diff_re_mnt(_fd: int) -> int:
            calls["n"] += 1
            return 55 if calls["n"] == 1 else 66

        with pytest.raises(SourceMountForkedError):
            assert_source_fd_still_at(
                str(d1), fd1, expected_mount_id=55, fd_mount_id_reader=diff_re_mnt
            )

        # MountProbeUnavailableError propagates without turning into SourceMountForkedError
        def fail_probe(_fd: int) -> int:
            raise MountProbeUnavailableError("fdinfo missing")

        with pytest.raises(MountProbeUnavailableError):
            assert_source_fd_still_at(
                str(d1), fd1, expected_mount_id=55, fd_mount_id_reader=fail_probe
            )
    finally:
        os.close(fd1)


# ── 3. MountProbeUnavailableError Never Downgrades Across All 4 Recheck Points ──


def test_mount_probe_unavailable_never_downgrades_across_all_4_recheck_points(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    fx = _setup_fixture_tree(tmp_path)
    mp: Path = fx["mp"]
    src: Path = fx["src"]
    stg: Path = fx["stg"]
    dev_pair: tuple[int, int] = fx["dev_pair"]
    export_sha: str = fx["export_sha"]
    entry = _make_linux_entry(mp, dev_pair, mount_id=101, gmt_token="@GMT-2026.12.01-12.00.00")
    manifest = _make_manifest(export_log_sha256=export_sha, gmt_token="@GMT-2026.12.01-12.00.00")

    opened_src_fds: list[int] = []
    real_open_root = qmt_source_boundary.open_root

    def spy_open_root(abs_path: str, *, create_leaf: bool = False) -> int:
        fd = real_open_root(abs_path, create_leaf=create_leaf)
        if abs_path == str(src):
            opened_src_fds.append(fd)
        return fd

    monkeypatch.setattr(qmt_source_boundary, "open_root", spy_open_root)

    stg_fd = os.open(stg, os.O_RDONLY | os.O_DIRECTORY)
    try:
        # Call sequence of fd_mount_id_reader on a normal run:
        # 1: Gate 4 resolve_mount_identity(src_fd)
        # 2: Gate 4b(iii) reverse open_root(rev_fd)
        # 3: Gate 4b(iv) resolve_mount_identity(src_fd)
        # 4: Gate 4b(iv) assert_source_fd_still_at(src_fd)
        # 5: Gate 4b(iv) assert_source_fd_still_at(re_fd)
        # 6: Gate 4c assert_source_fd_still_at(src_fd)
        # 7: Gate 4c assert_source_fd_still_at(re_fd)
        # 8: Gate 3 open_source_confined(export_log_fd)  (or if PathEscapeError, admitted-escape recheck src_fd!)
        # 9: Final gate assert_source_fd_still_at(src_fd)
        # 10: Final gate assert_source_fd_still_at(re_fd)

        # Point 1: Gate 4b(iv) stability recheck (call 4 inside assert_source_fd_still_at)
        # Point 2: Gate 4c (call 6 inside assert_source_fd_still_at)
        # Point 4: Final admission gate (call 9 inside assert_source_fd_still_at)
        for fail_on_call, expected_gate in ((4, "gate_4b"), (6, "gate_4c"), (9, "final_gate")):
            counter = {"n": 0}

            def failing_reader(_fd: int, target: int = fail_on_call) -> int:
                counter["n"] += 1
                if counter["n"] == target:
                    raise MountProbeUnavailableError(f"probe unavailable at {target}")
                return 101

            with pytest.raises(SourceBoundaryError) as exc_info:
                _verify_source_boundary_with_probes(
                    str(src),
                    stg_fd=stg_fd,
                    stg_abs_path=str(stg),
                    mode="comparison",
                    manifest=manifest,
                    mount_table_reader=lambda: [entry],
                    fd_mount_id_reader=failing_reader,
                    fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
                )
            assert exc_info.value.error_code == "mount_table_unavailable"
            assert exc_info.value.gate == expected_gate
            assert exc_info.value.admitted_source_root is False
            for fd in opened_src_fds:
                with pytest.raises(OSError) as fd_err:
                    os.fstat(fd)
                assert fd_err.value.errno == errno.EBADF
            opened_src_fds.clear()

        # Point 3: Gate 3 admitted-escape pre-handoff assert_source_fd_still_at
        log_path = src / "export_log.csv"
        log_path.unlink()
        outside = tmp_path / "outside.csv"
        outside.write_bytes(b"evil")
        log_path.symlink_to(outside)

        esc_counter = {"n": 0}

        def failing_on_admitted_recheck(_fd: int) -> int:
            esc_counter["n"] += 1
            # Calls 1..7 are Gate 4, 4b, 4c; call 8 is Gate 3 admitted-escape assert_source_fd_still_at
            if esc_counter["n"] == 8:
                raise MountProbeUnavailableError("probe unavailable during admitted escape recheck")
            return 101

        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="comparison",
                manifest=manifest,
                keep_src_fd_on_admitted_escape=True,
                mount_table_reader=lambda: [entry],
                fd_mount_id_reader=failing_on_admitted_recheck,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "mount_table_unavailable"
        assert exc_info.value.gate == "gate_3"
        assert exc_info.value.admitted_source_root is False
        assert exc_info.value.admitted_src_fd is None
        for fd in opened_src_fds:
            with pytest.raises(OSError) as fd_err:
                os.fstat(fd)
            assert fd_err.value.errno == errno.EBADF
        opened_src_fds.clear()
    finally:
        os.close(stg_fd)


# ── 4. open_source_confined Sentinel vs Explicit None ────────────────────────


def test_open_source_confined_sentinel_vs_explicit_none(tmp_path: Path) -> None:
    src = tmp_path / "src"
    sub = src / "1m"
    sub.mkdir(parents=True)
    leaf = sub / "000001.SZ.csv"
    leaf.write_bytes(b"data")

    outside = tmp_path / "outside.csv"
    outside.write_bytes(b"escape")
    sym_dir = src / "sym_dir"
    sym_dir.symlink_to(tmp_path)
    sym_leaf = sub / "sym.csv"
    sym_leaf.symlink_to(outside)

    src_fd = open_root(str(src), create_leaf=False)
    try:
        # 1. Default expected_mount_id=UNSET_MOUNT_ID probes reader(src_fd) and checks every dir + leaf
        src_ino = os.fstat(src_fd).st_ino
        sub_ino = os.stat(sub).st_ino
        leaf_ino = os.stat(leaf).st_ino
        probed_inos: list[int] = []

        def reader_ok(fd: int) -> int:
            probed_inos.append(os.fstat(fd).st_ino)
            return 101

        fd, st = open_source_confined(
            src_fd, "1m/000001.SZ.csv", fd_mount_id_reader=reader_ok
        )
        os.close(fd)
        assert stat.S_ISREG(st.st_mode)
        assert probed_inos == [src_ino, sub_ino, leaf_ino]

        # 2. Intermediate directory bind mount (same st_dev, different mount_id) -> SourceMountCrossedError
        def reader_dir_crossed(fd: int) -> int:
            return 202 if os.fstat(fd).st_ino == sub_ino else 101

        with pytest.raises(SourceMountCrossedError):
            open_source_confined(
                src_fd, "1m/000001.SZ.csv", fd_mount_id_reader=reader_dir_crossed
            )

        # is_dir=True also catches bind-mounted directory on same st_dev
        with pytest.raises(SourceMountCrossedError):
            open_source_confined(
                src_fd, "1m", is_dir=True, fd_mount_id_reader=reader_dir_crossed
            )

        # 3. Single-file bind mount at leaf (same st_dev, different mount_id) -> SourceMountCrossedError
        def reader_leaf_crossed(fd: int) -> int:
            return 303 if os.fstat(fd).st_ino == leaf_ino else 101

        with pytest.raises(SourceMountCrossedError):
            open_source_confined(
                src_fd, "1m/000001.SZ.csv", fd_mount_id_reader=reader_leaf_crossed
            )

        # 4. Explicit expected_mount_id=None disables ONLY mount_id probing while preserving st_dev check
        def reader_must_not_run(_fd: int) -> int:
            raise AssertionError("fd_mount_id_reader should not be called when expected_mount_id=None")

        fd2, _ = open_source_confined(
            src_fd,
            "1m/000001.SZ.csv",
            expected_mount_id=None,
            fd_mount_id_reader=reader_must_not_run,
        )
        os.close(fd2)

        with pytest.raises(SourceMountCrossedError):
            open_source_confined(
                src_fd,
                "1m/000001.SZ.csv",
                expected_dev=os.fstat(src_fd).st_dev + 9999,
                expected_mount_id=None,
                fd_mount_id_reader=reader_must_not_run,
            )

        # 5. ELOOP / ENOTDIR tags PathEscapeError with relative_path and escape_kind
        with pytest.raises(PathEscapeError) as dir_esc:
            open_source_confined(
                src_fd, "sym_dir/outside.csv", expected_mount_id=None
            )
        assert dir_esc.value.relative_path == "sym_dir/outside.csv"
        assert dir_esc.value.component == "sym_dir"
        # macOS returns ENOTDIR for O_DIRECTORY|O_NOFOLLOW on directory symlink; Linux returns ELOOP.
        assert dir_esc.value.errno in (errno.ELOOP, errno.ENOTDIR)
        assert getattr(dir_esc.value, "escape_kind", None) == "source_path_escape"

        with pytest.raises(PathEscapeError) as leaf_esc:
            open_source_confined(
                src_fd, "1m/sym.csv", expected_mount_id=None
            )
        assert leaf_esc.value.relative_path == "1m/sym.csv"
        assert leaf_esc.value.component == "sym.csv"
        assert leaf_esc.value.errno == errno.ELOOP
        assert getattr(leaf_esc.value, "escape_kind", None) == "source_path_escape"

        with pytest.raises(PathEscapeError) as enotdir_esc:
            open_source_confined(
                src_fd, "1m/000001.SZ.csv/child.csv", expected_mount_id=None
            )
        assert enotdir_esc.value.relative_path == "1m/000001.SZ.csv/child.csv"
        assert enotdir_esc.value.component == "000001.SZ.csv"
        assert enotdir_esc.value.errno == errno.ENOTDIR
        assert getattr(enotdir_esc.value, "escape_kind", None) == "source_path_escape"
    finally:
        os.close(src_fd)


# ── 5. SourceMountProof 6 Invariants & Prod/Test Physical Split ──────────────


def test_source_mount_proof_6_invariants_and_system_vs_test_split(
    tmp_path: Path,
) -> None:
    # Public vs private isolation checks
    sig = inspect.signature(verify_source_boundary)
    for forbidden_param in ("mount_table_reader", "fd_mount_id_reader", "stat_fn", "fstatvfs_fn"):
        assert forbidden_param not in sig.parameters
    assert "_verify_source_boundary_with_probes" not in qmt_source_boundary.__all__
    assert not hasattr(qmt_source_boundary, "proof_mount_id")

    # Direct construction / forged proof fails
    with pytest.raises(ValueError):
        SourceMountProof()
    forged = object.__new__(SourceMountProof)

    fx = _setup_fixture_tree(tmp_path)
    mp: Path = fx["mp"]
    src: Path = fx["src"]
    stg: Path = fx["stg"]
    dev_pair: tuple[int, int] = fx["dev_pair"]
    export_sha: str = fx["export_sha"]
    tok = "@GMT-2026.12.01-12.00.00"
    entry = _make_linux_entry(mp, dev_pair, mount_id=101, gmt_token=tok)
    manifest = _make_manifest(export_log_sha256=export_sha, gmt_token=tok)

    other_dir = tmp_path / "other"
    other_dir.mkdir()
    other_fd = open_root(str(other_dir), create_leaf=False)
    stg_fd = os.open(stg, os.O_RDONLY | os.O_DIRECTORY)
    try:
        with pytest.raises(ValueError):
            verify_mount_proof(
                forged,
                other_fd,
                expected_canonical_device="//192.168.5.151/QMT_Export",
                expected_source_root_relative="export_root",
                allow_test_proof=True,
            )

        # 1. Baseline without token omits gmt_token from manifest dict & proof
        base_fd, base_id, base_proof = _verify_source_boundary_with_probes(
            str(src),
            stg_fd=stg_fd,
            stg_abs_path=str(stg),
            mode="baseline",
            mount_table_reader=lambda: [_make_linux_entry(mp, dev_pair, mount_id=101, gmt_token=None)],
            fd_mount_id_reader=lambda _fd: 101,
            fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
        )
        try:
            assert base_id.gmt_token is None
            assert base_proof.gmt_token is None
            assert base_proof.verified_snapshot_against_mount is False
            assert "gmt_token" not in base_id.as_manifest_source_mount()

            # Invariant 2: synthetic test proof fails allow_test_proof=False
            with pytest.raises(ValueError):
                verify_mount_proof(
                    base_proof,
                    base_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=False,
                )

            assert (
                verify_mount_proof(
                    base_proof,
                    base_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
                == 101
            )

            # Invariant 3: swapped fd (inode or mount_id mismatch)
            with pytest.raises(ValueError):
                verify_mount_proof(
                    base_proof,
                    other_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
            with pytest.raises(ValueError):
                verify_mount_proof(
                    base_proof,
                    base_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    fd_mount_id_reader=lambda _fd: 999,
                    allow_test_proof=True,
                )

            # Invariant 4: wrong canonical_device / source_root_relative
            with pytest.raises(ValueError):
                verify_mount_proof(
                    base_proof,
                    base_fd,
                    expected_canonical_device="//192.168.5.151/OTHER",
                    expected_source_root_relative="export_root",
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
            with pytest.raises(ValueError):
                verify_mount_proof(
                    base_proof,
                    base_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="wrong",
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )

            # Invariant 5 & 6: snapshot/token checks fail when proof has None
            with pytest.raises(ValueError):
                verify_mount_proof(
                    base_proof,
                    base_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    expected_gmt_token=tok,
                    require_snapshot=False,
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
            with pytest.raises(ValueError):
                verify_mount_proof(
                    base_proof,
                    base_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    expected_gmt_token=tok,
                    require_snapshot=True,
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
        finally:
            os.close(base_fd)

        # 2. Comparison WITHOUT snapshot_gmt_token preserves identity.gmt_token & proof.gmt_token
        #    while verified_snapshot_against_mount stays False
        cmp_fd, cmp_id, cmp_proof = _verify_source_boundary_with_probes(
            str(src),
            stg_fd=stg_fd,
            stg_abs_path=str(stg),
            mode="comparison",
            manifest=manifest,
            snapshot_gmt_token=None,
            mount_table_reader=lambda: [entry],
            fd_mount_id_reader=lambda _fd: 101,
            fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
        )
        try:
            assert isinstance(cmp_id, SourceMountIdentity)
            assert cmp_id.gmt_token == tok
            assert cmp_proof.gmt_token == tok
            assert cmp_proof.verified_snapshot_against_mount is False
            assert cmp_id.as_manifest_source_mount()["gmt_token"] == tok

            # Passes non-snapshot verification with frozen token
            assert (
                verify_mount_proof(
                    cmp_proof,
                    cmp_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    expected_gmt_token=tok,
                    require_snapshot=False,
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
                == 101
            )
            # Fails require_snapshot=True and fails wrong expected_gmt_token
            with pytest.raises(ValueError):
                verify_mount_proof(
                    cmp_proof,
                    cmp_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    expected_gmt_token=tok,
                    require_snapshot=True,
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
            with pytest.raises(ValueError):
                verify_mount_proof(
                    cmp_proof,
                    cmp_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    expected_gmt_token="@GMT-2026.12.01-13.00.00",
                    require_snapshot=False,
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
        finally:
            os.close(cmp_fd)

        # 3. Comparison WITH snapshot_gmt_token sets verified_snapshot_against_mount=True
        snap_fd, snap_id, snap_proof = _verify_source_boundary_with_probes(
            str(src),
            stg_fd=stg_fd,
            stg_abs_path=str(stg),
            mode="comparison",
            manifest=manifest,
            snapshot_gmt_token=tok,
            mount_table_reader=lambda: [entry],
            fd_mount_id_reader=lambda _fd: 101,
            fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
        )
        try:
            assert snap_id.gmt_token == tok
            assert snap_proof.gmt_token == tok
            assert snap_proof.verified_snapshot_against_mount is True
            assert (
                verify_mount_proof(
                    snap_proof,
                    snap_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    expected_gmt_token=tok,
                    require_snapshot=True,
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
                == 101
            )
        finally:
            os.close(snap_fd)
    finally:
        os.close(other_fd)
        os.close(stg_fd)


# ── 6. Zero Credential Leak in normalize_smb_device ──────────────────────────


def test_normalize_smb_device_zero_credential_leak() -> None:
    assert normalize_smb_device("//agate@192.168.5.151/QMT_Export/") == "//192.168.5.151/QMT_Export"
    assert normalize_smb_device("//CORP;agate@NAS.LOCAL/QMT_Export") == "//nas.local/QMT_Export"

    bad_inputs = [
        "//u:secret@h/s",
        "//DOM;u:secret@h/s",
        "smb://u:secret@h/s",
        r"\\u:secret@h\s",
        12345,
    ]
    for bad in bad_inputs:
        with pytest.raises(SourceBoundaryError) as exc_info:
            normalize_smb_device(bad)  # type: ignore[arg-type]
        err = exc_info.value
        assert err.error_code == "mount_identity_mismatch"
        assert err.gate == "gate_4"
        assert err.__cause__ is None
        _assert_no_secret_in_exc(err, "secret")


def test_macos_mount_binding_stat_fn_and_prod_entrypoint(tmp_path: Path) -> None:
    fx = _setup_fixture_tree(tmp_path)
    mp: Path = fx["mp"]
    src: Path = fx["src"]
    stg: Path = fx["stg"]
    other_mp = tmp_path / "other_mp"
    other_mp.mkdir()

    tok = "@GMT-2026.12.01-12.00.00"
    mac_src = MountEntry(
        device="//agate@192.168.5.151/QMT_Export",
        mountpoint=str(mp),
        fstype="smbfs",
        options=("read-only", f"snapshot={tok}"),
        gmt_token=tok,
    )
    mac_other = MountEntry(
        device="//agate@192.168.5.151/OTHER",
        mountpoint=str(other_mp),
        fstype="smbfs",
        options=("read-only",),
    )

    def fake_stat(p: str) -> SimpleNamespace:
        if p == str(mp):
            return SimpleNamespace(st_dev=fx["src_st"].st_dev)
        return SimpleNamespace(st_dev=fx["src_st"].st_dev + 77)

    stg_fd = os.open(stg, os.O_RDONLY | os.O_DIRECTORY)
    try:
        src_fd, identity, proof = _verify_source_boundary_with_probes(
            str(src),
            stg_fd=stg_fd,
            stg_abs_path=str(stg),
            mode="baseline",
            snapshot_gmt_token=tok,
            mount_table_reader=lambda: [mac_src, mac_other],
            fd_mount_id_reader=lambda _fd: None,
            stat_fn=fake_stat,
            fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
        )
        try:
            assert identity.canonical_device == "//192.168.5.151/QMT_Export"
            assert identity.gmt_token == tok
            assert proof.verified_snapshot is True
            assert (
                verify_mount_proof(
                    proof,
                    src_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    expected_gmt_token=tok,
                    require_snapshot=True,
                    allow_test_proof=True,
                )
                is None
            )
        finally:
            os.close(src_fd)

        # Credentialed device inside Gate 4 mount entry & manifest never leaks secret
        cred_entry = _make_linux_entry(
            mp, fx["dev_pair"], device="//u:secret@192.168.5.151/QMT_Export", mount_id=101
        )
        with pytest.raises(SourceBoundaryError) as cred_err:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [cred_entry],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert cred_err.value.error_code == "mount_identity_mismatch"
        _assert_no_secret_in_exc(cred_err.value, "secret")

        # Production verify_source_boundary uses system probes only and rejects tmp_path cleanly
        with pytest.raises(SourceBoundaryError) as prod_err:
            verify_source_boundary(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
            )
        assert prod_err.value.error_code in SOURCE_BOUNDARY_ERROR_CODES
    finally:
        os.close(stg_fd)


def test_linux_mount_fallback_missing_mountinfo_with_fdinfo_fails_mount_table_unavailable(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Finding 5: /proc/self/mountinfo missing + /proc/self/fdinfo mnt_id present -> mount_table_unavailable."""
    fx = _setup_fixture_tree(tmp_path)
    mp: Path = fx["mp"]
    src: Path = fx["src"]
    stg: Path = fx["stg"]

    monkeypatch.setattr(qmt_source_boundary.sys, "platform", "linux")
    real_open = open
    fdinfo_file = tmp_path / "fdinfo_101"
    fdinfo_file.write_text("pos:\t0\nflags:\t02100000\nmnt_id:\t101\n", encoding="utf-8")

    def fake_open(path, *args, **kwargs):
        if path == "/proc/self/mountinfo":
            raise FileNotFoundError(path)
        if isinstance(path, str) and path.startswith("/proc/self/fdinfo/"):
            return real_open(fdinfo_file, *args, **kwargs)
        return real_open(path, *args, **kwargs)

    monkeypatch.setattr("builtins.open", fake_open)
    monkeypatch.setattr(
        qmt_source_boundary.subprocess,
        "run",
        lambda cmd, **kw: (
            SimpleNamespace(
                stdout=f"//agate@192.168.5.151/QMT_Export on {mp} type smbfs (ro)\n"
            )
            if cmd in (["/bin/mount"], ["/usr/bin/mount"])
            else (_ for _ in ()).throw(AssertionError(f"unexpected cmd: {cmd!r}"))
        ),
    )

    stg_fd = os.open(stg, os.O_RDONLY | os.O_DIRECTORY)
    try:
        with pytest.raises(SourceBoundaryError) as exc_info:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=None,
                fd_mount_id_reader=None,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert exc_info.value.error_code == "mount_table_unavailable"
        assert exc_info.value.gate == "gate_4"

        # Empty /bin/mount stdout when /proc/self/mountinfo missing & fdinfo mnt_id present -> mount_table_unavailable
        with monkeypatch.context() as mc:
            mc.setattr(
                qmt_source_boundary.subprocess,
                "run",
                lambda cmd, **kw: (
                    SimpleNamespace(stdout="")
                    if cmd in (["/bin/mount"], ["/usr/bin/mount"])
                    else (_ for _ in ()).throw(AssertionError(f"unexpected cmd: {cmd!r}"))
                ),
            )
            with pytest.raises(SourceBoundaryError) as empty_exc:
                _verify_source_boundary_with_probes(
                    str(src),
                    stg_fd=stg_fd,
                    stg_abs_path=str(stg),
                    mode="baseline",
                    mount_table_reader=None,
                    fd_mount_id_reader=None,
                    fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
                )
        assert empty_exc.value.error_code == "mount_table_unavailable"
        assert empty_exc.value.gate == "gate_4"

        # Real mountinfo entries carrying mount_id that do not match src_mnt_id still emit mount_identity_mismatch
        with pytest.raises(SourceBoundaryError) as mis_exc:
            _verify_source_boundary_with_probes(
                str(src),
                stg_fd=stg_fd,
                stg_abs_path=str(stg),
                mode="baseline",
                mount_table_reader=lambda: [_make_linux_entry(mp, fx["dev_pair"], mount_id=999)],
                fd_mount_id_reader=lambda _fd: 101,
                fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
            )
        assert mis_exc.value.error_code == "mount_identity_mismatch"
    finally:
        os.close(stg_fd)


def test_verify_mount_proof_typed_exceptions(tmp_path: Path) -> None:
    """Finding 9: verify_mount_proof raises SnapshotTokenMismatchError / MountIdentityMismatchError (both ValueError)."""
    from qmt_source_boundary import MountIdentityMismatchError, SnapshotTokenMismatchError

    assert "MountIdentityMismatchError" in qmt_source_boundary.__all__
    assert "SnapshotTokenMismatchError" in qmt_source_boundary.__all__
    assert issubclass(MountIdentityMismatchError, ValueError)
    assert issubclass(SnapshotTokenMismatchError, ValueError)

    fx = _setup_fixture_tree(tmp_path)
    mp: Path = fx["mp"]
    src: Path = fx["src"]
    stg: Path = fx["stg"]
    tok = "@GMT-2026.12.01-12.00.00"
    entry = _make_linux_entry(mp, fx["dev_pair"], mount_id=101, gmt_token=tok)

    stg_fd = os.open(stg, os.O_RDONLY | os.O_DIRECTORY)
    try:
        src_fd, _id, proof = _verify_source_boundary_with_probes(
            str(src),
            stg_fd=stg_fd,
            stg_abs_path=str(stg),
            mode="baseline",
            snapshot_gmt_token=tok,
            mount_table_reader=lambda: [entry],
            fd_mount_id_reader=lambda _fd: 101,
            fstatvfs_fn=lambda _fd: _make_statvfs(os.ST_RDONLY),
        )
        try:
            with pytest.raises(MountIdentityMismatchError):
                verify_mount_proof(
                    proof,
                    src_fd,
                    expected_canonical_device="//192.168.5.151/WRONG",
                    expected_source_root_relative="export_root",
                    expected_gmt_token=tok,
                    require_snapshot=True,
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )

            with pytest.raises(SnapshotTokenMismatchError):
                verify_mount_proof(
                    proof,
                    src_fd,
                    expected_canonical_device="//192.168.5.151/QMT_Export",
                    expected_source_root_relative="export_root",
                    expected_gmt_token="@GMT-2026.12.01-13.00.00",
                    require_snapshot=True,
                    fd_mount_id_reader=lambda _fd: 101,
                    allow_test_proof=True,
                )
        finally:
            os.close(src_fd)
    finally:
        os.close(stg_fd)
