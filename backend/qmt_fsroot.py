# backend/qmt_fsroot.py
"""文件系统路径边界与原子耐久原语（轻量核心）。

依据 Spec §7.2 与 Plan §3：
  - 保留路径规范化、逐分量 O_NOFOLLOW 打开、O_NONBLOCK 探测、
    CloseFd/close_fd_or_note、full_fsync、O_EXCL+os.replace 原子写、
    轻量 flock 锁、以及目录不重叠/inode 唯一性判据；
  - 退役 4b 的目录认领/持锁者标记/运行时句柄防伪仪式。
"""
from __future__ import annotations

import errno as _errno
import fcntl
import json
import os
import stat

__all__ = [
    # 异常
    "BoundaryError",
    "DirectoryExistsError",
    "LockDisciplineError",
    "LockFileMissingError",
    "LockUnavailableError",
    "NotARegularFileError",
    "PathDisciplineError",
    "PathEscapeError",
    # 路径规则
    "normalize_abs_path",
    "split_components",
    "split_relative_components",
    # 描述符清理
    "CloseFd",
    "close_fd_or_note",
    # 无跟随打开
    "open_regular_probe",
    "open_root",
    "open_under",
    "parent_fd_under",
    # 耐久提交与原子写
    "atomic_write_bytes",
    "atomic_write_json",
    "encode_json",
    "fsync_dir",
    "full_fsync",
    "write_all",
    # 轻量锁与边界判据
    "acquire_lock",
    "assert_distinct_inodes",
    "assert_no_path_overlap",
]


class PathDisciplineError(ValueError):
    """路径字符串本身不合规：相对/绝对方向不对，或含空分量、`.`、`..`。"""


class NotARegularFileError(OSError):
    """目标存在但无法作为普通文件打开（如 unix socket）。"""

    def __init__(self, name: str, st: os.stat_result) -> None:
        super().__init__(f"{name!r} 存在但不是普通文件（无法作为文件打开）")
        self.name_probed = name
        self.st = st


class PathEscapeError(Exception):
    """逐段无跟随时撞到非目录分量（符号链接或文件）。"""

    def __init__(self, *, relative_path: str, component: str, errno: int) -> None:
        self.relative_path = relative_path
        self.component = component
        self.errno = errno
        code = _errno.errorcode.get(errno, str(errno))
        super().__init__(
            f"路径 {relative_path!r} 的分量 {component!r} 不是普通目录（{code}）："
            f"可能是符号链接或非目录条目，请改传展开后的路径。"
        )


class DirectoryExistsError(Exception):
    """create_leaf=True 时目标目录已存在。"""


class LockUnavailableError(Exception):
    """非阻塞 flock 取锁失败，锁正被其他活跃进程持有。"""


class LockDisciplineError(Exception):
    """锁文件是符号链接、目录或非普通文件，拒绝启动。"""


class LockFileMissingError(FileNotFoundError):
    """create=False 模式下打开锁文件时发现其不存在。"""


class BoundaryError(Exception):
    """路径重叠、inode 重复或目标类型不合法。"""


def normalize_abs_path(raw: str) -> str:
    """入口纯字符串规范化：去尾斜杠、折叠重复 `/`；不做 `realpath()`。"""
    if not raw.startswith("/"):
        raise PathDisciplineError(f"必须是绝对路径（以 / 开头），收到 {raw!r}")
    parts = [p for p in raw.split("/") if p != ""]
    if any(p in (".", "..") for p in parts):
        raise PathDisciplineError(f"路径不得含 `.` 或 `..` 分量，收到 {raw!r}")
    return "/" + "/".join(parts)


def split_components(path: str) -> list[str]:
    """规范化绝对路径 -> 分量列表；`/` 返回 `[]`。"""
    return [p for p in normalize_abs_path(path).split("/") if p != ""]


def split_relative_components(relpath: str) -> list[str]:
    """相对路径 -> 分量列表；拒绝绝对路径、空分量、`.`、`..`。"""
    if relpath.startswith("/"):
        raise PathDisciplineError(f"必须是相对路径，收到 {relpath!r}")
    parts = relpath.split("/")
    if any(p in ("", ".", "..") for p in parts):
        raise PathDisciplineError(f"相对路径不得含空分量 / `.` / `..`，收到 {relpath!r}")
    return parts


def _require_single_name(name: str) -> str:
    comps = split_relative_components(name)
    if len(comps) != 1:
        raise PathDisciplineError(f"只允许单个文件名分量，收到 {name!r}")
    return comps[0]


def _raise_walk_error(relative_path: str, component: str, exc: OSError) -> None:
    if exc.errno in (_errno.ELOOP, _errno.ENOTDIR):
        raise PathEscapeError(
            relative_path=relative_path, component=component, errno=exc.errno
        ) from exc
    raise exc


def close_fd_or_note(fd: int, pending: BaseException | None) -> None:
    """关闭描述符；存在在途异常时把关闭失败挂到 `add_note`，绝不顶替原异常。"""
    try:
        os.close(fd)
    except Exception as exc:
        if pending is None:
            raise
        pending.add_note(f"关描述符失败（fd={fd}）——{type(exc).__name__}: {exc}")


_close_or_note = close_fd_or_note


def _close_all_or_note(fds: list[int], pending: BaseException | None) -> None:
    first: Exception | None = None
    for fd in fds:
        try:
            close_fd_or_note(fd, pending)
        except Exception as exc:
            if first is None:
                first = exc
            else:
                first.add_note(f"关描述符失败（fd={fd}）——{type(exc).__name__}: {exc}")
    if first is not None:
        raise first


class CloseFd:
    """上下文管理器：退出时通过 `close_fd_or_note` 关闭单个 fd。"""

    __slots__ = ("_fd",)

    def __init__(self, fd: int) -> None:
        self._fd = fd

    def __enter__(self) -> int:
        return self._fd

    def __exit__(self, _exc_type, exc: BaseException | None, _tb) -> bool:
        close_fd_or_note(self._fd, exc)
        return False


class _CloseFds:
    """内部上下文管理器：退出时逐个独立关闭中间目录 fd 列表。"""

    __slots__ = ("_fds",)

    def __init__(self) -> None:
        self._fds: list[int] = []

    def __enter__(self) -> list[int]:
        return self._fds

    def __exit__(self, _exc_type, exc: BaseException | None, _tb) -> bool:
        _close_all_or_note(self._fds, exc)
        return False


def _open_dir_step(parent_fd: int, comp: str, full_path: str) -> int:
    try:
        return os.open(comp, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)
    except OSError as exc:
        _raise_walk_error(full_path, comp, exc)
        raise  # pragma: no cover


def _fsync_and_close_parent(parent_fd: int) -> None:
    pending: BaseException | None = None
    try:
        os.fsync(parent_fd)
    except BaseException as exc:
        pending = exc
        raise
    finally:
        close_fd_or_note(parent_fd, pending)


def open_root(abs_path: str, *, create_leaf: bool = False) -> int:
    """从 `/` 起逐分量 `O_DIRECTORY|O_NOFOLLOW` 打开目录并返回叶子 fd。"""
    comps = split_components(abs_path)
    if create_leaf and not comps:
        raise PathDisciplineError("create_leaf 需要至少一个分量，不能对 `/` 用")
    dirs = comps[:-1] if create_leaf else comps
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for comp in dirs:
            nxt = _open_dir_step(fd, comp, abs_path)
            old_fd, fd = fd, nxt
            os.close(old_fd)
        if not create_leaf:
            return fd
        leaf = comps[-1]
        try:
            os.mkdir(leaf, 0o700, dir_fd=fd)
        except FileExistsError as exc:
            raise DirectoryExistsError(f"路径已存在：{abs_path}") from exc
        leaf_fd = _open_dir_step(fd, leaf, abs_path)
        parent_fd, fd = fd, leaf_fd
        _fsync_and_close_parent(parent_fd)
        return fd
    except BaseException as exc:
        close_fd_or_note(fd, exc)
        raise


def _maybe_mkdir_sync(parent_fd: int, comp: str) -> None:
    try:
        os.mkdir(comp, 0o700, dir_fd=parent_fd)
    except FileExistsError:
        return
    os.fsync(parent_fd)


def open_under(
    root_fd: int,
    relpath: str,
    *,
    flags: int,
    mode: int = 0o600,
    create_dirs: bool = False,
) -> int:
    """相对 `root_fd` 逐分量无跟随打开目标并返回其 fd。"""
    *dirs, leaf = split_relative_components(relpath)
    cur = root_fd
    res_fd: int | None = None
    try:
        with _CloseFds() as opened:
            for comp in dirs:
                if create_dirs:
                    _maybe_mkdir_sync(cur, comp)
                nxt = _open_dir_step(cur, comp, relpath)
                opened.append(nxt)
                cur = nxt
            try:
                res_fd = os.open(leaf, flags | os.O_NOFOLLOW, mode, dir_fd=cur)
            except OSError as exc:
                _raise_walk_error(relpath, leaf, exc)
                raise  # pragma: no cover
    except BaseException as exc:
        if res_fd is not None:
            close_fd_or_note(res_fd, exc)
        raise
    return res_fd


def parent_fd_under(root_fd: int, relpath: str) -> tuple[int, str]:
    """逐分量无跟随走到 `relpath` 的父目录，返回 `(parent_fd, leaf)`。"""
    *dirs, leaf = split_relative_components(relpath)
    cur = root_fd
    dup_fd: int | None = None
    try:
        with _CloseFds() as opened:
            for comp in dirs:
                nxt = _open_dir_step(cur, comp, relpath)
                opened.append(nxt)
                cur = nxt
            dup_fd = os.dup(cur)
    except BaseException as exc:
        if dup_fd is not None:
            close_fd_or_note(dup_fd, exc)
        raise
    return dup_fd, leaf


def fsync_dir(dir_fd: int) -> None:
    """刷盘目录项元数据。"""
    os.fsync(dir_fd)


def full_fsync(fd: int) -> None:
    """macOS 使用 `F_FULLFSYNC`，其余平台使用 `os.fsync`。"""
    cmd = getattr(fcntl, "F_FULLFSYNC", None)
    if cmd is None:
        os.fsync(fd)
        return
    fcntl.fcntl(fd, cmd)


def _lstat_or_none(dir_fd: int, name: str) -> os.stat_result | None:
    try:
        return os.stat(name, dir_fd=dir_fd, follow_symlinks=False)
    except OSError:
        return None


def open_regular_probe(
    dir_fd: int, name: str, *, flags: int, mode: int = 0o600
) -> tuple[int, os.stat_result]:
    """以 `O_NONBLOCK` 无跟随打开目标；确认普通文件后清除 `O_NONBLOCK` 并返回 `(fd, st)`。"""
    name = _require_single_name(name)
    try:
        fd = open_under(dir_fd, name, flags=flags | os.O_NONBLOCK, mode=mode)
    except (FileNotFoundError, IsADirectoryError):
        raise
    except OSError as exc:
        probed = _lstat_or_none(dir_fd, name)
        if probed is not None and not stat.S_ISREG(probed.st_mode):
            raise NotARegularFileError(name, probed) from exc
        raise
    try:
        st = os.fstat(fd)
        if stat.S_ISREG(st.st_mode):
            cur = fcntl.fcntl(fd, fcntl.F_GETFL)
            fcntl.fcntl(fd, fcntl.F_SETFL, cur & ~os.O_NONBLOCK)
        return fd, st
    except BaseException as exc:
        close_fd_or_note(fd, exc)
        raise


_open_regular_probe = open_regular_probe


def _write_all(fd: int, data: bytes) -> None:
    view = memoryview(data)
    while view:
        written = os.write(fd, view)
        if written <= 0:
            raise OSError(f"写入未推进（返回 {written}），拒绝发布可能截断的内容")
        view = view[written:]


def write_all(fd: int, data: bytes) -> None:
    """把 `data` 完整写入 `fd`，处理短写。"""
    _write_all(fd, data)


def encode_json(payload: dict) -> bytes:
    """统一 JSON 编码入口。"""
    return json.dumps(payload, ensure_ascii=False).encode("utf-8")


def _check_atomic_target(dir_fd: int, name: str) -> None:
    try:
        st = os.lstat(name, dir_fd=dir_fd)
    except FileNotFoundError:
        return
    if stat.S_ISLNK(st.st_mode):
        raise PathEscapeError(relative_path=name, component=name, errno=_errno.ELOOP)
    if not stat.S_ISREG(st.st_mode):
        raise BoundaryError(f"{name!r} 已存在但不是普通文件——拒绝写入。")


def atomic_write_bytes(
    dir_fd: int, name: str, data: bytes, *, full_sync: bool = False
) -> None:
    """经 `O_EXCL` 临时文件写入、`fsync`/`full_fsync` 后原子 `os.replace` 发布。"""
    name = _require_single_name(name)
    _check_atomic_target(dir_fd, name)
    tmp_name = f"{name}.{os.getpid()}.{os.urandom(6).hex()}.tmp"
    fd = open_under(
        dir_fd, tmp_name, flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY, mode=0o600
    )
    try:
        with CloseFd(fd):
            _write_all(fd, data)
            if full_sync:
                full_fsync(fd)
            else:
                os.fsync(fd)
        os.replace(tmp_name, name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
    except BaseException as exc:
        try:
            os.unlink(tmp_name, dir_fd=dir_fd)
        except FileNotFoundError:
            pass
        except OSError as unlink_exc:
            exc.add_note(f"清理临时文件 {tmp_name!r} 失败：{unlink_exc}")
        raise
    if full_sync:
        full_fsync(dir_fd)
    else:
        fsync_dir(dir_fd)


def atomic_write_json(
    dir_fd: int, name: str, payload: dict, *, full_sync: bool = False
) -> None:
    """序列化并原子写入 JSON 文件。"""
    atomic_write_bytes(dir_fd, name, encode_json(payload), full_sync=full_sync)


def _open_lock_fd(
    dir_fd: int, lock_name: str, *, create: bool
) -> tuple[int, os.stat_result]:
    flags = (os.O_CREAT | os.O_RDWR) if create else os.O_RDWR
    try:
        return open_regular_probe(dir_fd, lock_name, flags=flags, mode=0o600)
    except FileNotFoundError as exc:
        if not create:
            raise LockFileMissingError(lock_name) from exc
        raise
    except (PathEscapeError, IsADirectoryError, NotARegularFileError) as exc:
        raise LockDisciplineError(
            f"锁文件 {lock_name!r} 不是普通文件（{exc}）——拒绝启动。"
        ) from exc


def acquire_lock(
    dir_fd: int,
    lock_name: str,
    *,
    exclusive: bool = True,
    create: bool = True,
) -> int:
    """获取目录锁并返回锁 fd（非阻塞 `flock`）。"""
    lock_fd, lock_st = _open_lock_fd(dir_fd, lock_name, create=create)
    try:
        if not stat.S_ISREG(lock_st.st_mode):
            raise LockDisciplineError(f"锁文件 {lock_name!r} 不是普通文件——拒绝启动。")
        mode = (fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH) | fcntl.LOCK_NB
        try:
            fcntl.flock(lock_fd, mode)
        except OSError as exc:
            if exc.errno in (_errno.EAGAIN, _errno.EWOULDBLOCK):
                raise LockUnavailableError(f"{lock_name!r} 正被其他进程持有") from exc
            raise
        return lock_fd
    except BaseException as exc:
        close_fd_or_note(lock_fd, exc)
        raise


def assert_no_path_overlap(labeled: dict[str, str]) -> None:
    """规范化后检查任意两路径既不相等也不互为子树。"""
    items = [(lab, split_components(p)) for lab, p in labeled.items()]
    for idx, (label_a, comp_a) in enumerate(items):
        for label_b, comp_b in items[idx + 1 :]:
            if comp_a == comp_b:
                raise BoundaryError(f"{label_a} 与 {label_b} 是同一个目录")
            short_c, long_c, short_l, long_l = (
                (comp_a, comp_b, label_a, label_b)
                if len(comp_a) < len(comp_b)
                else (comp_b, comp_a, label_b, label_a)
            )
            if long_c[: len(short_c)] == short_c:
                raise BoundaryError(f"{long_l} 落在 {short_l} 的目录树之内")


def assert_distinct_inodes(labeled_fds: dict[str, int]) -> None:
    """检查各已打开目录 fd 的 `(st_dev, st_ino)` 互不相同。"""
    seen: dict[tuple[int, int], str] = {}
    for label, fd in labeled_fds.items():
        st = os.fstat(fd)
        key = (st.st_dev, st.st_ino)
        if key in seen:
            raise BoundaryError(f"{label} 与 {seen[key]} 指向同一个 inode")
        seen[key] = label
