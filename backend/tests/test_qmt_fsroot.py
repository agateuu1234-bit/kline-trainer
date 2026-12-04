# backend/tests/test_qmt_fsroot.py
"""轻量 `qmt_fsroot` 行为与信任边界测试。"""
from __future__ import annotations

import errno
import fcntl
import json
import os
import socket
import stat
import tempfile
from pathlib import Path

import pytest

import qmt_fsroot
from qmt_fsroot import (
    BoundaryError,
    CloseFd,
    DirectoryExistsError,
    LockDisciplineError,
    LockFileMissingError,
    LockUnavailableError,
    NotARegularFileError,
    PathDisciplineError,
    PathEscapeError,
    _CloseFds,
    acquire_lock,
    assert_distinct_inodes,
    assert_no_path_overlap,
    atomic_write_bytes,
    atomic_write_json,
    close_fd_or_note,
    encode_json,
    fsync_dir,
    full_fsync,
    normalize_abs_path,
    open_regular_probe,
    open_root,
    open_under,
    parent_fd_under,
    split_components,
    split_relative_components,
    write_all,
)


def test_path_normalization_and_component_discipline() -> None:
    assert normalize_abs_path("/") == "/"
    assert normalize_abs_path("/a//b/c/") == "/a/b/c"
    assert split_components("/a/b/") == ["a", "b"]
    assert split_components("/") == []
    assert split_relative_components("sub/file.csv") == ["sub", "file.csv"]

    for bad_abs in ("rel/path", "", "/a/./b", "/a/../b", "/.."):
        with pytest.raises(PathDisciplineError):
            normalize_abs_path(bad_abs)

    for bad_rel in ("/abs", "", "a/", "a//b", "a/./b", "a/../b"):
        with pytest.raises(PathDisciplineError):
            split_relative_components(bad_rel)


def test_open_root_and_create_leaf_rejects_symlinks_and_existing(tmp_path: Path) -> None:
    target = tmp_path / "leaf"
    fd = open_root(str(target), create_leaf=True)
    try:
        st = os.fstat(fd)
        assert stat.S_ISDIR(st.st_mode)
    finally:
        os.close(fd)

    with pytest.raises(DirectoryExistsError):
        open_root(str(target), create_leaf=True)

    with pytest.raises(PathDisciplineError):
        open_root("/", create_leaf=True)

    real_dir = tmp_path / "real"
    real_dir.mkdir()
    link_dir = tmp_path / "link_dir"
    link_dir.symlink_to(real_dir)
    with pytest.raises(PathEscapeError) as exc_info:
        open_root(str(link_dir), create_leaf=False)
    assert exc_info.value.errno in (errno.ELOOP, errno.ENOTDIR)

    fd_existing = open_root(str(real_dir), create_leaf=False)
    os.close(fd_existing)


def test_open_under_and_parent_fd_under_enforce_nofollow(tmp_path: Path) -> None:
    root = tmp_path / "root"
    root.mkdir()
    outside = tmp_path / "outside"
    outside.mkdir()
    (root / "escape").symlink_to(outside)

    root_fd = open_root(str(root), create_leaf=False)
    try:
        fd = open_under(
            root_fd,
            "nested/dir/data.txt",
            flags=os.O_CREAT | os.O_WRONLY,
            create_dirs=True,
        )
        with CloseFd(fd):
            write_all(fd, b"hello")
        assert (root / "nested/dir/data.txt").read_bytes() == b"hello"

        pfd, leaf = parent_fd_under(root_fd, "single.txt")
        with CloseFd(pfd):
            assert leaf == "single.txt"
        assert os.fstat(root_fd).st_ino == (root).stat().st_ino

        pfd_nested, leaf_nested = parent_fd_under(root_fd, "nested/dir/data.txt")
        with CloseFd(pfd_nested):
            assert leaf_nested == "data.txt"

        with pytest.raises(PathEscapeError):
            open_under(root_fd, "escape/file.txt", flags=os.O_RDONLY)
        with pytest.raises(PathEscapeError):
            parent_fd_under(root_fd, "escape/file.txt")
    finally:
        os.close(root_fd)


def test_open_regular_probe_handles_fifo_and_socket(tmp_path: Path) -> None:
    root = tmp_path / "probe"
    root.mkdir()
    os.mkfifo(root / "pipe")

    with tempfile.TemporaryDirectory(prefix="qmt_s_") as short_dir:
        real_short = Path(short_dir).resolve()
        sock_path = real_short / "s"
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(str(sock_path))
        try:
            short_fd = open_root(str(real_short), create_leaf=False)
            try:
                with pytest.raises(NotARegularFileError) as exc_info:
                    open_regular_probe(short_fd, "s", flags=os.O_RDONLY)
                assert exc_info.value.name_probed == "s"
                assert stat.S_ISSOCK(exc_info.value.st.st_mode)
            finally:
                os.close(short_fd)
        finally:
            srv.close()

    root_fd = open_root(str(root), create_leaf=False)
    try:
        fd, st = open_regular_probe(root_fd, "pipe", flags=os.O_RDONLY)
        with CloseFd(fd):
            assert stat.S_ISFIFO(st.st_mode)

        (root / "normal.txt").write_bytes(b"ok")
        reg_fd, reg_st = open_regular_probe(root_fd, "normal.txt", flags=os.O_RDONLY)
        with CloseFd(reg_fd):
            assert stat.S_ISREG(reg_st.st_mode)
            assert (fcntl.fcntl(reg_fd, fcntl.F_GETFL) & os.O_NONBLOCK) == 0

        with pytest.raises(PathDisciplineError):
            open_regular_probe(root_fd, "sub/file", flags=os.O_RDONLY)
    finally:
        os.close(root_fd)


def test_close_fd_or_note_preserves_pending_exception(monkeypatch) -> None:
    orig_close = os.close

    def _boom_close(fd: int) -> None:
        orig_close(fd)
        raise OSError(errno.EIO, "simulated close failure")

    r_fd, w_fd = os.pipe()
    os.close(w_fd)
    monkeypatch.setattr(os, "close", _boom_close)

    with pytest.raises(BoundaryError, match="primary") as exc_info, CloseFd(r_fd):
        raise BoundaryError("primary")
    assert any("关描述符失败" in note for note in getattr(exc_info.value, "__notes__", []))

    r_fd2, w_fd2 = os.pipe()
    orig_close(w_fd2)
    with pytest.raises(OSError, match="simulated close failure"):
        close_fd_or_note(r_fd2, None)

    p1_r, p1_w = os.pipe()
    p2_r, p2_w = os.pipe()
    orig_close(p1_w)
    orig_close(p2_w)
    with pytest.raises(OSError, match="simulated close failure") as multi_exc, _CloseFds() as fds:
        fds.extend([p1_r, p2_r])
    assert len(getattr(multi_exc.value, "__notes__", [])) == 1


def _install_fd_close_fault(monkeypatch, *, fail_on_call: int):
    orig_open, orig_dup, orig_close = os.open, os.dup, os.close
    live_fds: set[int] = set()
    double_closed: list[int] = []
    calls = 0

    def _track_open(path, flags, mode=0o777, *, dir_fd=None):
        fd = (
            orig_open(path, flags, mode, dir_fd=dir_fd)
            if dir_fd is not None
            else orig_open(path, flags, mode)
        )
        live_fds.add(fd)
        return fd

    def _track_dup(fd: int) -> int:
        dup_fd = orig_dup(fd)
        live_fds.add(dup_fd)
        return dup_fd

    def _fail_close(fd: int) -> None:
        nonlocal calls
        calls += 1
        if fd not in live_fds:
            double_closed.append(fd)
        else:
            live_fds.remove(fd)
        orig_close(fd)
        if calls == fail_on_call:
            raise OSError(errno.EIO, "boom close")

    monkeypatch.setattr(os, "open", _track_open)
    monkeypatch.setattr(os, "dup", _track_dup)
    monkeypatch.setattr(os, "close", _fail_close)
    return live_fds, double_closed


def test_directory_walkers_do_not_leak_or_double_close_on_close_error(
    tmp_path: Path, monkeypatch
) -> None:
    nested = tmp_path / "a" / "b"
    nested.mkdir(parents=True)
    (nested / "file.txt").write_bytes(b"ok")

    orig_open, orig_close = os.open, os.close
    live_fds, double_closed = _install_fd_close_fault(monkeypatch, fail_on_call=2)
    with pytest.raises(OSError, match="boom close"):
        open_root(str(nested), create_leaf=False)
    assert double_closed == []
    assert live_fds == set()

    monkeypatch.setattr(os, "close", orig_close)
    leaf_target = tmp_path / "new_leaf"
    parent_close_call = len(split_components(str(leaf_target)))
    live_fds, double_closed = _install_fd_close_fault(
        monkeypatch, fail_on_call=parent_close_call
    )
    with pytest.raises(OSError, match="boom close"):
        open_root(str(leaf_target), create_leaf=True)
    assert double_closed == []
    assert live_fds == set()

    monkeypatch.setattr(os, "close", orig_close)
    root_fd = orig_open(str(tmp_path), os.O_RDONLY | os.O_DIRECTORY)
    try:
        for action in (
            lambda: open_under(root_fd, "a/b/file.txt", flags=os.O_RDONLY),
            lambda: parent_fd_under(root_fd, "a/b/file.txt"),
        ):
            live_fds, double_closed = _install_fd_close_fault(monkeypatch, fail_on_call=1)
            with pytest.raises(OSError, match="boom close"):
                action()
            assert double_closed == []
            assert live_fds == set()
    finally:
        monkeypatch.setattr(os, "close", orig_close)
        orig_close(root_fd)


def test_atomic_write_and_write_all_short_writes(tmp_path: Path, monkeypatch) -> None:
    root = tmp_path / "atomic"
    root.mkdir()
    root_fd = open_root(str(root), create_leaf=False)
    try:
        orig_write = os.write
        calls = 0

        def _short_write(fd: int, buf) -> int:
            nonlocal calls
            calls += 1
            return orig_write(fd, bytes(buf[:2]))

        monkeypatch.setattr(os, "write", _short_write)
        target = root / "config.json"
        target.write_bytes(b"old")
        hardlink = root / "external_link.json"
        os.link(target, hardlink)

        payload = {"工具": "qmt", "count": 2}
        atomic_write_json(root_fd, "config.json", payload, full_sync=True)
        assert calls >= 2
        assert json.loads(target.read_text(encoding="utf-8")) == payload
        assert hardlink.read_bytes() == b"old"
        fsync_dir(root_fd)
        full_fsync(root_fd)

        monkeypatch.setattr(
            qmt_fsroot,
            "_write_all",
            lambda _fd, _data: (_ for _ in ()).throw(OSError("disk full")),
        )
        with pytest.raises(OSError, match="disk full"):
            atomic_write_bytes(root_fd, "failed.bin", encode_json({"a": 1}))
        assert not [p for p in root.iterdir() if p.name.startswith("failed.bin")]

        (root / "sym").symlink_to(target)
        with pytest.raises(PathEscapeError):
            atomic_write_bytes(root_fd, "sym", b"x")
        (root / "subdir").mkdir()
        with pytest.raises(BoundaryError):
            atomic_write_bytes(root_fd, "subdir", b"x")
        with pytest.raises(PathDisciplineError):
            atomic_write_bytes(root_fd, "sub/file", b"x")
    finally:
        os.close(root_fd)


def test_acquire_lock_semantics_and_discipline(tmp_path: Path) -> None:
    root = tmp_path / "lockdir"
    root.mkdir()
    root_fd = open_root(str(root), create_leaf=False)
    try:
        with pytest.raises(LockFileMissingError):
            acquire_lock(root_fd, ".missing.lock", create=False)

        lock_fd = acquire_lock(root_fd, ".stg.lock", exclusive=True, create=True)
        try:
            with pytest.raises(LockUnavailableError):
                acquire_lock(root_fd, ".stg.lock", exclusive=True, create=False)
            with pytest.raises(LockUnavailableError):
                acquire_lock(root_fd, ".stg.lock", exclusive=False, create=False)
        finally:
            os.close(lock_fd)

        sh1 = acquire_lock(root_fd, ".stg.lock", exclusive=False, create=False)
        sh2 = acquire_lock(root_fd, ".stg.lock", exclusive=False, create=False)
        try:
            with pytest.raises(LockUnavailableError):
                acquire_lock(root_fd, ".stg.lock", exclusive=True, create=False)
        finally:
            os.close(sh1)
            os.close(sh2)

        (root / ".dir.lock").mkdir()
        with pytest.raises(LockDisciplineError):
            acquire_lock(root_fd, ".dir.lock", create=True)

        (root / ".sym.lock").symlink_to(root / ".stg.lock")
        with pytest.raises(LockDisciplineError):
            acquire_lock(root_fd, ".sym.lock", create=True)

        os.mkfifo(root / ".fifo.lock")
        with pytest.raises(LockDisciplineError):
            acquire_lock(root_fd, ".fifo.lock", create=True)
    finally:
        os.close(root_fd)


def test_overlap_and_distinct_inodes(tmp_path: Path) -> None:
    a = tmp_path / "src"
    b = tmp_path / "srcx"
    c = tmp_path / "src" / "sub"
    a.mkdir()
    b.mkdir()
    c.mkdir()

    assert_no_path_overlap({"src": str(a), "dst": str(b)})
    with pytest.raises(BoundaryError):
        assert_no_path_overlap({"src": str(a), "dst": str(a)})
    with pytest.raises(BoundaryError):
        assert_no_path_overlap({"src": str(a), "dst": str(c)})

    fd_a = open_root(str(a), create_leaf=False)
    fd_b = open_root(str(b), create_leaf=False)
    fd_a_dup = os.dup(fd_a)
    try:
        assert_distinct_inodes({"a": fd_a, "b": fd_b})
        with pytest.raises(BoundaryError):
            assert_distinct_inodes({"a": fd_a, "a_dup": fd_a_dup})
    finally:
        os.close(fd_a)
        os.close(fd_b)
        os.close(fd_a_dup)
