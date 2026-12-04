# backend/qmt_staging_fs.py
"""Durable filesystem whitelist, staging exceptions, locks, budgeted copy, and POSIX path checks."""
from __future__ import annotations

import contextlib
import ctypes
import errno
import fcntl
import hashlib
import os
import posixpath
import stat
import sys
from collections.abc import Callable
from dataclasses import dataclass
from typing import NoReturn

import qmt_fsroot
import qmt_smb

DEFAULT_MAX_BYTES = 3 * 1024 * 1024 * 1024  # 3 GiB
_READ_CHUNK_BYTES = 65536

LINUX_DURABLE_FS_WHITELIST = frozenset({"ext2", "ext3", "ext4", "xfs", "btrfs", "zfs"})
DARWIN_DURABLE_FS_WHITELIST = frozenset({"apfs", "hfs"})
TEST_EPHEMERAL_FS_ALLOWLIST = frozenset({"tmpfs", "overlay"})

_LINUX_FS_MAGIC: dict[int, str] = {
    0xEF53: "ext4",
    0x58465342: "xfs",
    0x9123683E: "btrfs",
    0x2FC12FC1: "zfs",
    0x01021994: "tmpfs",
    0x794C7630: "overlay",
    0x858458F6: "ramfs",
    0xFF534D42: "cifs",
    0xFE534D42: "smb2",
    0x0000517B: "smbfs",
    0x00006969: "nfs",
    0x65735546: "fuse",
}


class StagingError(Exception):
    """Base error for staging boundary, lock, budget, or integrity failures."""

    def __init__(self, detail: str) -> None:
        super().__init__(qmt_smb.redact_smb_credentials(str(detail)))


class StagingBoundaryError(StagingError):
    """Directory ownership, FS whitelist, symlink, or path discipline failure."""


class StagingLockError(StagingError):
    """Staging lock cannot be acquired or lock discipline is violated."""


class StagingIntegrityError(StagingError):
    """SQLite state, export_log.csv, or committed CSV pair integrity mismatch."""


class StagingBudgetError(StagingError):
    """Requested --max-bytes violates bootstrap or resume committed payload bounds."""


class MaxBytesReached(StagingError):
    """Per-stock streaming write hit the remaining CSV payload byte ceiling."""


def reject_raw_smb_path(raw: object, *, label: str) -> None:
    """Reject direct SMB URI / UNC inputs without ever echoing them."""
    if qmt_smb.has_raw_smb_prefix(raw):
        raise StagingBoundaryError(
            f"{label} 禁止直接传入 SMB/UNC 路径，请先提供宿主机持久本地挂载路径"
        )


def raise_sanitized(
    exc_cls: type[StagingError],
    message: str,
    *,
    notes: tuple[str, ...] = (),
) -> NoReturn:
    """Raise a sanitized staging error with no raw OS cause/context chain attached."""
    err = exc_cls(qmt_smb.redact_smb_credentials(message))
    for note in notes:
        clean_note = qmt_smb.redact_smb_credentials(note)
        if clean_note:
            err.add_note(clean_note)
    raise err from None


@dataclass(frozen=True)
class StagingOptions:
    """Configuration for opening or initializing a SQLite staging session."""

    source: str
    staging_root: str
    seed: str
    max_bytes: int = DEFAULT_MAX_BYTES
    verify_existing: bool = True
    allow_ephemeral_fs_for_test: bool = False
    fs_type_probe: Callable[[int | str], str] | None = None
    source_fd_validator: Callable[[int, int, os.stat_result], None] | None = None


@dataclass(frozen=True)
class PrecheckResult:
    """Read-only precheck result gathered strictly before any staging write."""

    norm_src: str
    norm_dest: str
    export_log_bytes: int
    export_log_sha256: str


class _DarwinStatfs64(ctypes.Structure):
    _fields_ = [
        ("f_bsize", ctypes.c_uint32),
        ("f_iosize", ctypes.c_int32),
        ("f_blocks", ctypes.c_uint64),
        ("f_bfree", ctypes.c_uint64),
        ("f_bavail", ctypes.c_uint64),
        ("f_files", ctypes.c_uint64),
        ("f_ffree", ctypes.c_uint64),
        ("f_fsid", ctypes.c_int32 * 2),
        ("f_owner", ctypes.c_uint32),
        ("f_type", ctypes.c_uint32),
        ("f_flags", ctypes.c_uint32),
        ("f_fssubtype", ctypes.c_uint32),
        ("f_fstypename", ctypes.c_char * 16),
        ("f_mntonname", ctypes.c_char * 1024),
        ("f_mntfromname", ctypes.c_char * 1024),
        ("f_flags_ext", ctypes.c_uint32),
        ("f_reserved", ctypes.c_uint32 * 7),
    ]


def _call_statfs_darwin(target: int | str) -> str:
    libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
    buf = _DarwinStatfs64()
    if isinstance(target, int):
        fn = getattr(libc, "fstatfs$INODE64", None) or libc.fstatfs
        rc = fn(target, ctypes.byref(buf))
    else:
        fn = getattr(libc, "statfs$INODE64", None) or libc.statfs
        rc = fn(os.fsencode(target), ctypes.byref(buf))
    if rc != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))
    return buf.f_fstypename.decode("ascii", errors="replace").rstrip("\x00").lower()


def _call_statfs_linux(target: int | str) -> str:
    libc = ctypes.CDLL("libc.so.6", use_errno=True)
    buf = (ctypes.c_byte * 256)()
    if isinstance(target, int):
        rc = libc.fstatfs(target, ctypes.byref(buf))
    else:
        rc = libc.statfs(os.fsencode(target), ctypes.byref(buf))
    if rc != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))
    f_type = ctypes.c_ulong.from_buffer(buf, 0).value
    return _LINUX_FS_MAGIC.get(f_type, f"unknown_0x{f_type:x}")


def detect_fs_type(target: int | str, *, platform_name: str | None = None) -> str:
    """Detect filesystem type via OS statfs/fstatfs without invoking shell tools."""
    plat = (platform_name or sys.platform).lower()
    if plat == "darwin":
        return _call_statfs_darwin(target)
    if plat.startswith("linux"):
        return _call_statfs_linux(target)
    raise StagingBoundaryError(f"不支持的平台文件系统检查：{plat}")


def assert_durable_fs(
    target: int | str,
    *,
    label: str,
    allow_ephemeral_fs_for_test: bool = False,
    fs_type_probe: Callable[[int | str], str] | None = None,
    platform_name: str | None = None,
) -> str:
    """Enforce the positive durable local filesystem whitelist for staging paths/fds."""
    plat = (platform_name or sys.platform).lower()
    if plat == "darwin":
        allowed = set(DARWIN_DURABLE_FS_WHITELIST)
    elif plat.startswith("linux"):
        allowed = set(LINUX_DURABLE_FS_WHITELIST)
        if allow_ephemeral_fs_for_test:
            allowed.update(TEST_EPHEMERAL_FS_ALLOWLIST)
    else:
        raise StagingBoundaryError(f"不支持的运行平台：{plat}")

    err_msg: str | None = None
    fs_raw = ""
    try:
        fs_raw = (
            fs_type_probe(target)
            if fs_type_probe is not None
            else detect_fs_type(target, platform_name=plat)
        )
    except OSError as exc:
        err_msg = f"{label} 文件系统探测失败：{exc}"
    if err_msg is not None:
        raise_sanitized(StagingBoundaryError, err_msg)

    fs_norm = str(fs_raw).strip().lower()
    if fs_norm not in allowed:
        raise StagingBoundaryError(
            f"{label} 所在文件系统 {fs_norm!r} 不在持久本地白名单 {sorted(allowed)} 内"
        )
    return fs_norm


def _hash_and_size_regular_fd(fd: int) -> tuple[int, str]:
    hasher = hashlib.sha256()
    total = 0
    while True:
        chunk = os.read(fd, _READ_CHUNK_BYTES)
        if not chunk:
            break
        total += len(chunk)
        hasher.update(chunk)
    return total, hasher.hexdigest()


def open_regular_probe_rel(dir_fd: int, relpath: str) -> tuple[int, os.stat_result]:
    """Open a relative file path under dir_fd safely without following symlinks or FIFOs."""
    if "/" not in relpath:
        return qmt_fsroot._open_regular_probe(dir_fd, relpath, flags=os.O_RDONLY)
    pfd, leaf = qmt_fsroot.parent_fd_under(dir_fd, relpath)
    try:
        return qmt_fsroot._open_regular_probe(pfd, leaf, flags=os.O_RDONLY)
    finally:
        qmt_fsroot.close_fd_or_note(pfd, None)


def read_regular_file_digest(
    dir_fd: int,
    relpath: str,
    *,
    fd_validator: Callable[[int, os.stat_result], None] | None = None,
) -> tuple[int, str]:
    """Open relpath with O_NOFOLLOW|O_NONBLOCK, verify S_ISREG, return (size, sha256)."""
    fd = -1
    err_msg: str | None = None
    try:
        fd, st = open_regular_probe_rel(dir_fd, relpath)
        if not stat.S_ISREG(st.st_mode):
            err_msg = f"{relpath!r} 不是普通文件"
        else:
            if fd_validator is not None:
                fd_validator(fd, st)
            return _hash_and_size_regular_fd(fd)
    except (OSError, qmt_fsroot.BoundaryError, qmt_fsroot.PathEscapeError) as exc:
        err_msg = f"读取 {relpath!r} 失败：{exc}"
    finally:
        if fd >= 0:
            qmt_fsroot.close_fd_or_note(fd, None)
    raise_sanitized(StagingIntegrityError, err_msg or f"读取 {relpath!r} 失败")


def stream_copy_with_budget(
    src_dir_fd: int,
    src_rel: str,
    dst_dir_fd: int,
    dst_name: str,
    *,
    max_chunk_total: int,
    src_validator: Callable[[int, os.stat_result], None] | None = None,
) -> tuple[int, str]:
    """Stream-copy src_rel to new O_EXCL dst_name, never writing past max_chunk_total."""
    src_fd = -1
    dst_fd = -1
    written = 0
    hasher = hashlib.sha256()
    try:
        src_fd, src_st = open_regular_probe_rel(src_dir_fd, src_rel)
        if not stat.S_ISREG(src_st.st_mode):
            raise StagingBoundaryError(f"源文件 {src_rel!r} 不是普通文件")
        if src_validator is not None:
            src_validator(src_fd, src_st)

        dst_fd = qmt_fsroot.open_under(
            dst_dir_fd,
            dst_name,
            flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY,
            mode=0o600,
        )
        while True:
            chunk = os.read(src_fd, _READ_CHUNK_BYTES)
            if not chunk:
                break
            if written + len(chunk) > max_chunk_total:
                raise MaxBytesReached(
                    f"写入 {dst_name!r} 超出剩余 CSV 载荷预算（{max_chunk_total} bytes）"
                )
            qmt_fsroot._write_all(dst_fd, chunk)
            written += len(chunk)
            hasher.update(chunk)
        qmt_fsroot.full_fsync(dst_fd)
        return written, hasher.hexdigest()
    except BaseException:
        if dst_fd >= 0:
            qmt_fsroot.close_fd_or_note(dst_fd, None)
            dst_fd = -1
            with contextlib.suppress(FileNotFoundError):
                os.unlink(dst_name, dir_fd=dst_dir_fd)
            qmt_fsroot.full_fsync(dst_dir_fd)
        raise
    finally:
        if dst_fd >= 0:
            qmt_fsroot.close_fd_or_note(dst_fd, None)
        if src_fd >= 0:
            qmt_fsroot.close_fd_or_note(src_fd, None)


def _format_component_open_err(label: str, comp: str, exc: OSError) -> str:
    if exc.errno == errno.ELOOP:
        return f"{label} 路径包含符号链接分量：{comp!r}"
    if exc.errno == errno.ENOTDIR:
        return f"{label} 路径分量不是目录（或为符号链接）：{comp!r}"
    return f"检查 {label} 路径失败：{exc}"


def collect_existing_ancestor_ids(
    norm_path: str, *, label: str
) -> tuple[bool, str, list[tuple[int, int]]]:
    """Open existing directory components with O_NOFOLLOW; return (exists, deepest, ids)."""
    parts = qmt_fsroot.split_components(norm_path)
    cur_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    deepest = "/"
    ids: list[tuple[int, int]] = []
    err_msg: str | None = None
    try:
        root_st = os.fstat(cur_fd)
        ids.append((root_st.st_dev, root_st.st_ino))
        for comp in parts:
            try:
                nxt_fd = os.open(
                    comp, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur_fd
                )
            except FileNotFoundError:
                return False, deepest, ids
            except OSError as exc:
                err_msg = _format_component_open_err(label, comp, exc)
                break
            qmt_fsroot.close_fd_or_note(cur_fd, None)
            cur_fd = nxt_fd
            st = os.fstat(cur_fd)
            ids.append((st.st_dev, st.st_ino))
            deepest = posixpath.join(deepest, comp)
        if err_msg is None:
            return True, deepest, ids
    finally:
        qmt_fsroot.close_fd_or_note(cur_fd, None)
    raise_sanitized(StagingBoundaryError, err_msg)


def assert_no_inode_overlap(
    norm_src: str, src_fd: int, dest_exists: bool, dest_ids: list[tuple[int, int]]
) -> None:
    """Verify source and staging directory trees do not share or nest by inode."""
    src_exists, _src_deepest, src_ids = collect_existing_ancestor_ids(norm_src, label="source")
    src_st = os.fstat(src_fd)
    src_leaf = (src_st.st_dev, src_st.st_ino)
    if not src_exists:
        raise StagingBoundaryError("源目录不存在或无法解析")
    if src_leaf in dest_ids:
        raise StagingBoundaryError("源与目标目录存在节点重叠（staging 落在 source 目录树之内）")
    if dest_exists and dest_ids and dest_ids[-1] in src_ids:
        raise StagingBoundaryError("源与目标目录存在节点重叠（source 落在 staging 目录树之内）")


def _open_lock_fd(
    stg_fd: int, lock_name: str, *, flags: int, create: bool
) -> tuple[int, os.stat_result, bool]:
    open_err: str | None = None
    try:
        lock_fd, st = qmt_fsroot._open_regular_probe(stg_fd, lock_name, flags=flags)
        return lock_fd, st, False
    except FileNotFoundError:
        if not create:
            open_err = "staging 缺少 .staging.lock，拒绝只读消费"
    except (OSError, qmt_fsroot.NotARegularFileError, qmt_fsroot.PathEscapeError) as exc:
        open_err = f"打开 .staging.lock 失败：{exc}"
    if open_err is not None:
        raise_sanitized(StagingLockError, open_err)

    try:
        lock_fd, st = qmt_fsroot._open_regular_probe(
            stg_fd, lock_name, flags=flags | os.O_CREAT | os.O_EXCL, mode=0o600
        )
        return lock_fd, st, True
    except (OSError, qmt_fsroot.NotARegularFileError, qmt_fsroot.PathEscapeError) as exc:
        open_err = f"创建 .staging.lock 失败：{exc}"
    raise_sanitized(StagingLockError, open_err or "创建 .staging.lock 失败")


def _flock_and_recheck(
    stg_fd: int, lock_fd: int, lock_name: str, st: os.stat_result, mode: int
) -> None:
    err_msg: str | None = None
    try:
        fcntl.flock(lock_fd, mode)
    except OSError as exc:
        err_msg = (
            ".staging.lock 已被其他进程持有"
            if exc.errno in (errno.EAGAIN, errno.EWOULDBLOCK, errno.EACCES)
            else f"获取 .staging.lock 失败：{exc}"
        )
    if err_msg is None:
        try:
            cur_st = os.stat(lock_name, dir_fd=stg_fd, follow_symlinks=False)
            if (cur_st.st_dev, cur_st.st_ino) != (st.st_dev, st.st_ino) or not stat.S_ISREG(
                cur_st.st_mode
            ):
                err_msg = ".staging.lock 在加锁期间发生变化"
        except OSError as exc:
            err_msg = f"复核 .staging.lock 失败：{exc}"
    if err_msg is not None:
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        raise_sanitized(StagingLockError, err_msg)


def acquire_staging_lock(
    stg_fd: int, lock_name: str, *, exclusive: bool, create: bool
) -> tuple[int, bool]:
    """Acquire non-blocking flock on 0-byte .staging.lock without following symlinks."""
    flags = os.O_RDWR if exclusive else os.O_RDONLY
    lock_fd, st, created = _open_lock_fd(stg_fd, lock_name, flags=flags, create=create)
    if not stat.S_ISREG(st.st_mode):
        qmt_fsroot.close_fd_or_note(lock_fd, None)
        raise StagingLockError(".staging.lock 不是普通文件")
    mode = (fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH) | fcntl.LOCK_NB
    _flock_and_recheck(stg_fd, lock_fd, lock_name, st, mode)
    if created:
        try:
            qmt_fsroot.full_fsync(stg_fd)
        except BaseException:
            qmt_fsroot.close_fd_or_note(lock_fd, None)
            raise
    return lock_fd, created


def ensure_subdir(stg_fd: int, name: str, options: StagingOptions) -> int:
    """Open or create a subdirectory under stg_fd, verifying st_dev and durable FS."""
    created = False
    err_msg: str | None = None
    fd = -1
    stg_dev = os.fstat(stg_fd).st_dev
    try:
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=stg_fd)
    except FileNotFoundError:
        os.mkdir(name, mode=0o755, dir_fd=stg_fd)
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=stg_fd)
        created = True
    except OSError as exc:
        err_msg = f"打开子目录 {name!r} 失败：{exc}"
    if err_msg is not None:
        return raise_sanitized(StagingBoundaryError, err_msg)
    try:
        if os.fstat(fd).st_dev != stg_dev:
            raise StagingBoundaryError(f"子目录 {name!r} 跨越文件系统挂载边界")
        assert_durable_fs(
            fd,
            label=name,
            allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
            fs_type_probe=options.fs_type_probe,
        )
        if created:
            qmt_fsroot.full_fsync(stg_fd)
    except BaseException:
        qmt_fsroot.close_fd_or_note(fd, None)
        raise
    return fd


def _read_linux_mount_id(fd: int) -> str:
    err_msg: str | None = None
    try:
        with open(f"/proc/self/fdinfo/{fd}", encoding="utf-8") as handle:
            for line in handle:
                if line.startswith("mnt_id:"):
                    val = line.split(":", 1)[1].strip()
                    if val:
                        return val
        err_msg = f"/proc/self/fdinfo/{fd} 缺少 mnt_id，无法确认是否跨越同设备绑定挂载"
    except OSError as exc:
        err_msg = f"无法读取 /proc/self/fdinfo/{fd} mount_id（{exc}），拒绝跨边界操作"
    return raise_sanitized(StagingBoundaryError, err_msg)


def assert_child_dir_same_dev(
    fds: tuple[int, int],
    *,
    label: str,
    expected_dev: int,
) -> None:
    """Verify child_fd is on expected_dev, its '..' matches parent_fd, and same Linux mount."""
    parent_fd, child_fd = fds
    parent_st = os.fstat(parent_fd)
    child_st = os.fstat(child_fd)
    if parent_st.st_dev != expected_dev or child_st.st_dev != expected_dev:
        raise StagingBoundaryError(f"{label} 跨越文件系统挂载边界，拒绝操作")
    dotdot_fd = os.open(
        "..", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=child_fd
    )
    try:
        dotdot_st = os.fstat(dotdot_fd)
    finally:
        qmt_fsroot.close_fd_or_note(dotdot_fd, None)
    if (dotdot_st.st_dev, dotdot_st.st_ino) != (parent_st.st_dev, parent_st.st_ino):
        raise StagingBoundaryError(f"{label} 跨越绑定挂载边界（父目录不匹配），拒绝操作")
    if sys.platform.startswith("linux") and (
        _read_linux_mount_id(parent_fd) != _read_linux_mount_id(child_fd)
    ):
        raise StagingBoundaryError(
            f"{label} 跨越同设备绑定挂载边界（mount_id 不匹配），拒绝操作"
        )


def _clean_subdir_entry(
    dir_fd: int, name: str, *, label: str, expected_dev: int
) -> None:
    sub_fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=dir_fd)
    try:
        child_label = f"{label}/{name}"
        assert_child_dir_same_dev((dir_fd, sub_fd), label=child_label, expected_dev=expected_dev)
        clean_dir_contents(sub_fd, label=child_label, expected_dev=expected_dev)
    finally:
        qmt_fsroot.close_fd_or_note(sub_fd, None)
    os.rmdir(name, dir_fd=dir_fd)


def clean_dir_contents(dir_fd: int, *, label: str, expected_dev: int) -> None:
    """Safely remove all entries inside dir_fd without crossing mounts or symlinks."""
    if os.fstat(dir_fd).st_dev != expected_dev:
        raise StagingBoundaryError(f"{label} 跨越文件系统挂载边界，拒绝清理")
    if sys.platform.startswith("linux"):
        _read_linux_mount_id(dir_fd)
    with os.scandir(dir_fd) as it:
        entries = list(it)
    for entry in entries:
        st = entry.stat(follow_symlinks=False)
        if st.st_dev != expected_dev:
            raise StagingBoundaryError(f"{label}/{entry.name} 跨越文件系统挂载边界，拒绝清理")
        if stat.S_ISLNK(st.st_mode):
            raise StagingBoundaryError(f"{label} 下发现符号链接：{entry.name!r}")
        if stat.S_ISDIR(st.st_mode):
            _clean_subdir_entry(dir_fd, entry.name, label=label, expected_dev=expected_dev)
        else:
            os.unlink(entry.name, dir_fd=dir_fd)
    if entries:
        qmt_fsroot.full_fsync(dir_fd)
