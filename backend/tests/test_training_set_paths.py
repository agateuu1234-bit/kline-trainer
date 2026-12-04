from __future__ import annotations

import builtins
import errno
import os
import socket
import stat
from pathlib import Path
from types import SimpleNamespace

import pytest

from app.training_set_paths import (
    InvalidTrainingSetPathError,
    InvalidTrainingSetRootError,
    NotRegularTrainingSetFileError,
    TrainingSetLeafError,
    TrainingSetLeafNotFoundError,
    TrainingSetPathError,
    TrainingSetPathEscapeError,
    TrainingSetRootAccessError,
    TrainingSetRootError,
    _close_fd_or_note,
    normalize_training_sets_root,
    open_training_sets_root,
    read_training_set_bytes,
    read_training_set_bytes_from_root,
    stat_root_identity,
    validate_relative_file_path,
    verify_training_sets_root,
)


def test_exception_hierarchy() -> None:
    assert issubclass(TrainingSetPathError, ValueError)
    assert issubclass(TrainingSetRootError, TrainingSetPathError)
    assert issubclass(InvalidTrainingSetRootError, TrainingSetRootError)
    assert issubclass(TrainingSetRootAccessError, TrainingSetRootError)
    assert not issubclass(TrainingSetRootAccessError, FileNotFoundError)

    assert issubclass(TrainingSetLeafError, TrainingSetPathError)
    assert issubclass(InvalidTrainingSetPathError, TrainingSetLeafError)
    assert issubclass(TrainingSetPathEscapeError, TrainingSetLeafError)
    assert issubclass(NotRegularTrainingSetFileError, TrainingSetLeafError)
    assert issubclass(TrainingSetLeafNotFoundError, TrainingSetLeafError)
    assert issubclass(TrainingSetLeafNotFoundError, FileNotFoundError)


@pytest.mark.parametrize(
    "valid_name",
    [
        "000001.SZ_1756656000.zip",
        "600519.SH_1762099200.zip",
        "none-a.zip",
        "f.zip",
        "1.zip",
        "a" * 251 + ".zip",
    ],
)
def test_validate_relative_file_path_accepts_valid_names(valid_name: str) -> None:
    assert len("a" * 251 + ".zip") == 255
    assert validate_relative_file_path(valid_name) == valid_name


@pytest.mark.parametrize(
    "invalid_name",
    [
        None,
        123,
        b"a.zip",
        "",
        ".",
        "..",
        ".zip",
        ".hidden.zip",
        "/data/training-sets/000001.SZ_1756656000.zip",
        "sub/a.zip",
        "../a.zip",
        "a\\b.zip",
        "a..b.zip",
        "a.zip\n",
        "a.zip\x00",
        "a.db",
        "f",
        "٠١٢٣٤٥.SZ_1.zip",
        "a" * 252 + ".zip",
    ],
)
def test_validate_relative_file_path_rejects_invalid_inputs(invalid_name: object) -> None:
    assert len("a" * 252 + ".zip") == 256
    with pytest.raises(InvalidTrainingSetPathError):
        validate_relative_file_path(invalid_name)  # type: ignore[arg-type]


@pytest.mark.parametrize(
    ("raw_root", "expected"),
    [
        ("/data/training-sets", "/data/training-sets"),
        ("/data/training-sets//", "/data/training-sets"),
        ("/a/b/", "/a/b"),
        ("///a///b///", "/a/b"),
    ],
)
def test_normalize_training_sets_root_accepts_valid_paths(
    raw_root: str,
    expected: str,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    def _forbid_realpath(_path: object) -> str:
        raise AssertionError("normalize_training_sets_root must not call realpath")

    monkeypatch.setattr(os.path, "realpath", _forbid_realpath)
    assert normalize_training_sets_root(raw_root) == expected


@pytest.mark.parametrize(
    "invalid_root",
    [
        None,
        123,
        "",
        "rel/path",
        "/",
        "//",
        "/a/\x00b",
        "/a/./b",
        "/a/../b",
        "/.",
        "/..",
    ],
)
def test_normalize_training_sets_root_rejects_invalid_paths(invalid_root: object) -> None:
    with pytest.raises(InvalidTrainingSetRootError):
        normalize_training_sets_root(invalid_root)  # type: ignore[arg-type]


def test_open_training_sets_root_succeeds_on_real_dir(tmp_path: Path) -> None:
    root = tmp_path.resolve() / "training_sets"
    root.mkdir()
    fd = open_training_sets_root(str(root) + "//")
    try:
        st = os.fstat(fd)
        assert stat.S_ISDIR(st.st_mode)
    finally:
        os.close(fd)


def test_open_training_sets_root_missing_raises_root_access_not_file_not_found(tmp_path: Path) -> None:
    missing = tmp_path.resolve() / "does_not_exist"
    with pytest.raises(TrainingSetRootAccessError) as exc_info:
        open_training_sets_root(str(missing))
    assert not isinstance(exc_info.value, FileNotFoundError)


def test_open_training_sets_root_initial_slash_open_failure_wrapped(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    real_open = os.open

    def _fake_open(path: str, flags: int, *args: object, **kwargs: object) -> int:
        if path == "/":
            raise PermissionError(errno.EACCES, "denied /")
        return real_open(path, flags, *args, **kwargs)  # type: ignore[arg-type]

    monkeypatch.setattr(os, "open", _fake_open)
    with pytest.raises(TrainingSetRootAccessError) as exc_info:
        open_training_sets_root("/data/training-sets")
    assert isinstance(exc_info.value.__cause__, PermissionError)


def test_open_training_sets_root_rejects_symlink_leaf_and_ancestor(tmp_path: Path) -> None:
    base = tmp_path.resolve()
    real_dir = base / "real_dir"
    real_dir.mkdir()
    (real_dir / "sub").mkdir()

    # 根目录末段本身是符号链接（仅 resolve 父目录，保留末段符号链接）
    leaf_link = base / "root_link"
    leaf_link.symlink_to(real_dir)
    with pytest.raises(TrainingSetRootAccessError):
        open_training_sets_root(str(leaf_link))

    # 根目录祖先分量是符号链接
    ancestor_link_target = leaf_link / "sub"
    with pytest.raises(TrainingSetRootAccessError):
        open_training_sets_root(str(ancestor_link_target))


def test_open_training_sets_root_rejects_regular_file(tmp_path: Path) -> None:
    file_root = tmp_path.resolve() / "not_a_dir"
    file_root.write_bytes(b"abc")
    with pytest.raises(TrainingSetRootAccessError):
        open_training_sets_root(str(file_root))


def test_open_training_sets_root_parent_close_failure_closes_next_fd_once(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    opened_fds: list[int] = []
    closed_fds: list[int] = []

    def _fake_open(path: str, flags: int, dir_fd: int | None = None) -> int:
        if path == "/":
            fd = 100
        elif path == "a":
            assert dir_fd == 100
            fd = 101
        else:
            raise AssertionError(f"unexpected open({path!r}, dir_fd={dir_fd!r})")
        opened_fds.append(fd)
        return fd

    def _fake_close(fd: int) -> None:
        closed_fds.append(fd)
        if fd == 100:
            raise OSError(errno.EIO, "close parent failed")

    monkeypatch.setattr(os, "open", _fake_open)
    monkeypatch.setattr(os, "close", _fake_close)

    with pytest.raises(TrainingSetRootAccessError) as exc_info:
        open_training_sets_root("/a/b")

    assert "close parent failed" in str(exc_info.value.__cause__)
    assert opened_fds == [100, 101]
    assert closed_fds.count(100) == 1
    assert closed_fds.count(101) == 1


def test_open_training_sets_root_component_open_failure_closes_cur_fd_and_notes_close_error(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    closed_fds: list[int] = []

    def _fake_open(path: str, flags: int, dir_fd: int | None = None) -> int:
        if path == "/":
            return 200
        if path == "a":
            return 201
        if path == "b":
            raise OSError(errno.ENOENT, "missing b")
        raise AssertionError(f"unexpected open({path!r})")

    def _fake_close(fd: int) -> None:
        closed_fds.append(fd)
        if fd == 201:
            raise OSError(errno.EIO, "close cur failed")

    monkeypatch.setattr(os, "open", _fake_open)
    monkeypatch.setattr(os, "close", _fake_close)

    with pytest.raises(TrainingSetRootAccessError) as exc_info:
        open_training_sets_root("/a/b")

    assert closed_fds == [200, 201]
    cause = exc_info.value.__cause__
    assert isinstance(cause, OSError)
    assert "missing b" in str(cause)
    notes = getattr(cause, "__notes__", [])
    assert any("close cur failed" in note for note in notes)


def test_close_fd_or_note_behavior(monkeypatch: pytest.MonkeyPatch) -> None:
    closed: list[int] = []

    def _ok_close(fd: int) -> None:
        closed.append(fd)

    monkeypatch.setattr(os, "close", _ok_close)
    _close_fd_or_note(10, None)
    assert closed == [10]

    def _fail_close(fd: int) -> None:
        raise OSError(errno.EIO, "close boom")

    monkeypatch.setattr(os, "close", _fail_close)
    with pytest.raises(OSError, match="close boom"):
        _close_fd_or_note(11, None)

    pending = RuntimeError("primary")
    _close_fd_or_note(12, pending)
    assert any("close boom" in n for n in pending.__notes__)


def test_verify_training_sets_root_and_stat_identity_success_and_fstat_failure(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path.resolve() / "ts_root"
    root.mkdir()
    normalized, identity = verify_training_sets_root(str(root) + "//")
    assert normalized == str(root)
    st = os.stat(root)
    assert identity == (st.st_dev, st.st_ino)

    # fstat failure must close internal fd exactly once and propagate original OSError
    real_open = os.open
    real_close = os.close
    tracked_fds: list[int] = []
    closed_fds: list[int] = []

    def _spy_open(path: str, flags: int, dir_fd: int | None = None) -> int:
        fd = real_open(path, flags, dir_fd=dir_fd) if dir_fd is not None else real_open(path, flags)
        if path == "ts_root":
            closed_fds.clear()
            tracked_fds.append(fd)
        return fd

    def _spy_close(fd: int) -> None:
        closed_fds.append(fd)
        real_close(fd)

    def _fail_fstat(fd: int) -> os.stat_result:
        raise OSError(errno.EIO, "verify fstat boom")

    monkeypatch.setattr(os, "open", _spy_open)
    monkeypatch.setattr(os, "close", _spy_close)
    monkeypatch.setattr(os, "fstat", _fail_fstat)

    with pytest.raises(OSError, match="verify fstat boom"):
        verify_training_sets_root(str(root))

    assert len(tracked_fds) == 1
    assert closed_fds.count(tracked_fds[0]) == 1


def test_read_training_set_bytes_borrows_root_fd_and_from_root_owns_it(tmp_path: Path) -> None:
    root = tmp_path.resolve() / "ts_root"
    root.mkdir()
    payload = b"PK\x03\x04sample-zip-payload"
    (root / "000001.SZ_1756656000.zip").write_bytes(payload)

    root_fd = open_training_sets_root(str(root))
    try:
        assert read_training_set_bytes(root_fd, "000001.SZ_1756656000.zip") == payload
        assert stat.S_ISDIR(os.fstat(root_fd).st_mode)

        with pytest.raises(TrainingSetLeafNotFoundError):
            read_training_set_bytes(root_fd, "missing.zip")
        assert stat.S_ISDIR(os.fstat(root_fd).st_mode)
    finally:
        os.close(root_fd)

    assert read_training_set_bytes_from_root(str(root), "000001.SZ_1756656000.zip") == payload


def test_read_training_set_bytes_from_root_closes_fd_and_handles_close_failures(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path.resolve() / "ts_root"
    root.mkdir()
    (root / "a.zip").write_bytes(b"zip-bytes")

    real_open = os.open
    real_close = os.close

    # Case 1: success read, but os.close(root_fd) fails -> propagates OSError (not TrainingSetLeafError)
    root_fds_1: list[int] = []

    def _open_1(path: str, flags: int, dir_fd: int | None = None) -> int:
        fd = real_open(path, flags, dir_fd=dir_fd) if dir_fd is not None else real_open(path, flags)
        if path == "ts_root":
            root_fds_1.append(fd)
        return fd

    def _close_fail_root_1(fd: int) -> None:
        if fd in root_fds_1:
            real_close(fd)
            raise OSError(errno.EIO, "root close boom")
        real_close(fd)

    monkeypatch.setattr(os, "open", _open_1)
    monkeypatch.setattr(os, "close", _close_fail_root_1)

    with pytest.raises(OSError, match="root close boom") as exc_info_1:
        read_training_set_bytes_from_root(str(root), "a.zip")
    assert not isinstance(exc_info_1.value, TrainingSetLeafError)

    # Case 2: missing leaf fails with TrainingSetLeafNotFoundError AND os.close(root_fd) fails -> note added, primary preserved
    root_fds_2: list[int] = []

    def _open_2(path: str, flags: int, dir_fd: int | None = None) -> int:
        fd = real_open(path, flags, dir_fd=dir_fd) if dir_fd is not None else real_open(path, flags)
        if path == "ts_root":
            root_fds_2.append(fd)
        return fd

    def _close_fail_root_2(fd: int) -> None:
        if fd in root_fds_2:
            real_close(fd)
            raise OSError(errno.EIO, "root close secondary")
        real_close(fd)

    monkeypatch.setattr(os, "open", _open_2)
    monkeypatch.setattr(os, "close", _close_fail_root_2)

    with pytest.raises(TrainingSetLeafNotFoundError) as exc_info_2:
        read_training_set_bytes_from_root(str(root), "missing.zip")
    assert any("root close secondary" in note for note in exc_info_2.value.__notes__)


def test_read_training_set_bytes_from_root_identity_mismatch_and_fstat_failure(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    base = tmp_path.resolve()
    root_a = base / "root_a"
    root_b = base / "root_b"
    root_a.mkdir()
    root_b.mkdir()  # empty directory missing target file

    _, identity_a = verify_training_sets_root(str(root_a))

    # Even though root_b lacks target.zip, mismatched identity must raise TrainingSetRootAccessError (not 404)
    with pytest.raises(TrainingSetRootAccessError) as exc_info:
        read_training_set_bytes_from_root(
            str(root_b),
            "target.zip",
            expected_root_identity=identity_a,
        )
    assert not isinstance(exc_info.value, TrainingSetLeafNotFoundError)

    # When stat_root_identity / os.fstat raises OSError("fstat boom"), root_fd is closed exactly once and error preserved
    real_open = os.open
    real_close = os.close
    tracked_root_fds: list[int] = []
    closed_fds: list[int] = []

    def _spy_open(path: str, flags: int, dir_fd: int | None = None) -> int:
        fd = real_open(path, flags, dir_fd=dir_fd) if dir_fd is not None else real_open(path, flags)
        if path == "root_a":
            closed_fds.clear()
            tracked_root_fds.append(fd)
        return fd

    def _spy_close(fd: int) -> None:
        closed_fds.append(fd)
        real_close(fd)

    def _fail_fstat(fd: int) -> os.stat_result:
        raise OSError(errno.EIO, "fstat boom")

    monkeypatch.setattr(os, "open", _spy_open)
    monkeypatch.setattr(os, "close", _spy_close)
    monkeypatch.setattr(os, "fstat", _fail_fstat)

    with pytest.raises(OSError, match="fstat boom") as fstat_exc:
        read_training_set_bytes_from_root(
            str(root_a),
            "target.zip",
            expected_root_identity=(1, 2),
        )
    assert not isinstance(fstat_exc.value, TrainingSetLeafError)
    assert len(tracked_root_fds) == 1
    assert closed_fds.count(tracked_root_fds[0]) == 1


def test_post_open_file_not_found_is_not_wrapped_as_leaf_error(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path.resolve() / "ts_root"
    root.mkdir()
    (root / "a.zip").write_bytes(b"data")

    root_fd = open_training_sets_root(str(root))
    try:
        def _fake_fstat(_fd: int) -> os.stat_result:
            raise FileNotFoundError(errno.ENOENT, "unexpected fstat enoent")

        monkeypatch.setattr(os, "fstat", _fake_fstat)
        with pytest.raises(FileNotFoundError) as exc_info:
            read_training_set_bytes(root_fd, "a.zip")
        assert not isinstance(exc_info.value, TrainingSetLeafError)
    finally:
        os.close(root_fd)


def test_read_training_set_bytes_rejects_symlink_dir_fifo_and_socket(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path.resolve() / "ts_root"
    root.mkdir()
    outside = tmp_path.resolve() / "outside.zip"
    outside.write_bytes(b"secret")

    (root / "link.zip").symlink_to(outside)
    (root / "dir.zip").mkdir()
    os.mkfifo(root / "fifo.zip")

    root_fd = open_training_sets_root(str(root))
    try:
        with pytest.raises(TrainingSetPathEscapeError):
            read_training_set_bytes(root_fd, "link.zip")

        with pytest.raises(NotRegularTrainingSetFileError):
            read_training_set_bytes(root_fd, "dir.zip")

        # FIFO with no writer must return promptly via O_NONBLOCK and fail with NotRegularTrainingSetFileError
        with pytest.raises(NotRegularTrainingSetFileError):
            read_training_set_bytes(root_fd, "fifo.zip")

        # Socket leaf (real AF_UNIX if path fits sun_path, plus simulated ENOTSUP + S_IFSOCK)
        sock_path = root / "sock.zip"
        if len(str(sock_path).encode("utf-8")) < 100:
            srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                srv.bind(str(sock_path))
                with pytest.raises(NotRegularTrainingSetFileError):
                    read_training_set_bytes(root_fd, "sock.zip")
            finally:
                srv.close()

        # Simulate ENOTSUP on open + S_IFSOCK on os.stat
        real_open = os.open
        real_stat = os.stat

        def _open_enotsup(path: str, flags: int, dir_fd: int | None = None) -> int:
            if path == "fake_sock.zip":
                raise OSError(errno.ENOTSUP, "socket open unsupported")
            return real_open(path, flags, dir_fd=dir_fd) if dir_fd is not None else real_open(path, flags)

        def _stat_sock(path: str, *, dir_fd: int | None = None, follow_symlinks: bool = True) -> object:
            if path == "fake_sock.zip":
                return SimpleNamespace(st_mode=stat.S_IFSOCK | 0o600)
            return real_stat(path, dir_fd=dir_fd, follow_symlinks=follow_symlinks)

        monkeypatch.setattr(os, "open", _open_enotsup)
        monkeypatch.setattr(os, "stat", _stat_sock)
        with pytest.raises(NotRegularTrainingSetFileError):
            read_training_set_bytes(root_fd, "fake_sock.zip")
    finally:
        os.close(root_fd)


def test_read_training_set_bytes_preserves_open_exc_when_stat_probe_also_fails(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path.resolve() / "ts_root"
    root.mkdir()
    root_fd = open_training_sets_root(str(root))
    try:
        def _fail_open(path: str, flags: int, dir_fd: int | None = None) -> int:
            raise OSError(errno.ENOTSUP, "original open unsupported leaf type")

        def _fail_stat(path: str, *, dir_fd: int | None = None, follow_symlinks: bool = True) -> os.stat_result:
            raise OSError(errno.EIO, "probe stat failed")

        monkeypatch.setattr(os, "open", _fail_open)
        monkeypatch.setattr(os, "stat", _fail_stat)

        with pytest.raises(OSError, match="original open unsupported leaf type"):
            read_training_set_bytes(root_fd, "a.zip")
    finally:
        os.close(root_fd)


@pytest.mark.parametrize(
    "op_errno",
    [errno.EIO, errno.EACCES, errno.EMFILE],
)
@pytest.mark.parametrize(
    "probe_mode",
    [stat.S_IFIFO | 0o600, stat.S_IFDIR | 0o755, stat.S_IFLNK | 0o777],
)
def test_read_training_set_bytes_never_probes_or_masks_operational_open_errors(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    op_errno: int,
    probe_mode: int,
) -> None:
    root = tmp_path.resolve() / "ts_root"
    root.mkdir()
    root_fd = open_training_sets_root(str(root))
    stat_calls: list[str] = []
    try:
        def _fail_open(path: str, flags: int, dir_fd: int | None = None) -> int:
            raise OSError(op_errno, f"operational error {op_errno}")

        def _nonregular_stat(path: str, *, dir_fd: int | None = None, follow_symlinks: bool = True) -> object:
            stat_calls.append(path)
            return SimpleNamespace(st_mode=probe_mode)

        monkeypatch.setattr(os, "open", _fail_open)
        monkeypatch.setattr(os, "stat", _nonregular_stat)

        with pytest.raises(OSError) as exc_info:
            read_training_set_bytes(root_fd, "a.zip")
        assert not isinstance(exc_info.value, TrainingSetLeafError)
        assert exc_info.value.errno == op_errno
        assert stat_calls == []
    finally:
        os.close(root_fd)


def test_read_training_set_bytes_single_fd_ownership_open_construct_failure_and_triple_error(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path.resolve() / "ts_root"
    root.mkdir()
    (root / "a.zip").write_bytes(b"ok")

    root_fd = open_training_sets_root(str(root))
    try:
        # 1. open(fd, "rb", closefd=False) construction fails -> os.close(fd) called once, original error raised
        real_open = os.open
        real_close = os.close
        leaf_fds_1: list[int] = []
        closed_fds_1: list[int] = []

        def _spy_open_1(path: str, flags: int, dir_fd: int | None = None) -> int:
            fd = real_open(path, flags, dir_fd=dir_fd) if dir_fd is not None else real_open(path, flags)
            if path == "a.zip":
                leaf_fds_1.append(fd)
            return fd

        def _spy_close_1(fd: int) -> None:
            closed_fds_1.append(fd)
            real_close(fd)

        def _fail_builtin_open(*args: object, **kwargs: object) -> object:
            raise OSError(errno.ENOMEM, "buffered open failed")

        with monkeypatch.context() as mp:
            mp.setattr(os, "open", _spy_open_1)
            mp.setattr(os, "close", _spy_close_1)
            mp.setattr(builtins, "open", _fail_builtin_open)
            with pytest.raises(OSError, match="buffered open failed"):
                read_training_set_bytes(root_fd, "a.zip")

        assert len(leaf_fds_1) == 1
        assert closed_fds_1.count(leaf_fds_1[0]) == 1

        # 2. fh.read() + fh.close() + os.close(fd) triple error -> read error wins, both notes attached, os.close called once
        leaf_fds_2: list[int] = []
        closed_fds_2: list[int] = []

        class _BoomStream:
            def read(self) -> bytes:
                raise OSError(errno.EIO, "read boom")

            def close(self) -> None:
                raise OSError(errno.EIO, "flush boom")

        def _spy_open_2(path: str, flags: int, dir_fd: int | None = None) -> int:
            fd = real_open(path, flags, dir_fd=dir_fd) if dir_fd is not None else real_open(path, flags)
            if path == "a.zip":
                leaf_fds_2.append(fd)
            return fd

        def _fail_close_2(fd: int) -> None:
            closed_fds_2.append(fd)
            real_close(fd)
            if fd in leaf_fds_2:
                raise OSError(errno.EIO, "close boom")

        def _fake_builtin_open(fd: int, mode: str, closefd: bool = True) -> _BoomStream:
            assert closefd is False
            return _BoomStream()

        with monkeypatch.context() as mp:
            mp.setattr(os, "open", _spy_open_2)
            mp.setattr(os, "close", _fail_close_2)
            mp.setattr(builtins, "open", _fake_builtin_open)
            with pytest.raises(OSError, match="read boom") as exc_info:
                read_training_set_bytes(root_fd, "a.zip")

        assert len(leaf_fds_2) == 1
        assert closed_fds_2.count(leaf_fds_2[0]) == 1
        notes = getattr(exc_info.value, "__notes__", [])
        assert any("flush boom" in note for note in notes)
        assert any("close boom" in note for note in notes)
    finally:
        os.close(root_fd)
