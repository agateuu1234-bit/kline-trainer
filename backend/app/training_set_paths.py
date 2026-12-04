from __future__ import annotations

import errno
import fcntl
import os
import re
import stat
from typing import IO

# 与 PostgreSQL CHECK 约束严格等价的单层 .zip 文件名正则（全 ASCII）
_RELATIVE_FILE_PATH_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*\.zip", re.ASCII)
_MAX_FILE_PATH_LENGTH = 255
_LEAF_PROBE_ERRNOS = frozenset(
    code
    for code in (
        errno.ENXIO,
        errno.EOPNOTSUPP,
        getattr(errno, "ENOTSUP", None),
        errno.ENODEV,
        errno.EISDIR,
        getattr(errno, "EMLINK", None),
    )
    if code is not None
)


class TrainingSetPathError(ValueError):
    """训练组路径校验与安全打开边界异常基类。"""


class TrainingSetRootError(TrainingSetPathError):
    """训练组根目录配置或运行期访问异常（不得映射为叶子 404）。"""


class InvalidTrainingSetRootError(TrainingSetRootError):
    """训练组根目录词法不合法（非绝对路径、含 NUL、`.`/`..` 或裸 `/`）。"""


class TrainingSetRootAccessError(TrainingSetRootError):
    """训练组根目录运行期无跟随打开或身份校验失败。"""


class TrainingSetLeafError(TrainingSetPathError):
    """训练组单层叶子文件校验、读取或类型异常。"""


class InvalidTrainingSetPathError(TrainingSetLeafError):
    """训练组相对文件名不符合规范单层 `.zip` 契约。"""


class TrainingSetPathEscapeError(TrainingSetLeafError):
    """训练组叶子打开命中符号链接或非目录边界（`ELOOP`/`ENOTDIR`）。"""


class NotRegularTrainingSetFileError(TrainingSetLeafError):
    """训练组叶子目标存在但非普通文件（目录、FIFO、socket 等）。"""


class TrainingSetLeafNotFoundError(TrainingSetLeafError, FileNotFoundError):
    """仅在 `root_fd` 下打开目标叶子文件命中 `ENOENT` 时抛出。"""


def _close_fd_or_note(fd: int, pending: BaseException | None) -> None:
    """关闭文件描述符，且在已有在途异常时不顶替主异常。"""
    try:
        os.close(fd)
    except Exception as close_exc:
        if pending is None:
            raise
        pending.add_note(f"关描述符失败（fd={fd}）——{type(close_exc).__name__}: {close_exc}")


def validate_relative_file_path(file_path: str) -> str:
    """校验单层 `.zip` 相对文件名；合法原样返回，非法抛 `InvalidTrainingSetPathError`。"""
    if not isinstance(file_path, str):
        raise InvalidTrainingSetPathError(f"训练组文件名必须为字符串: {type(file_path).__name__}")
    if not (1 <= len(file_path) <= _MAX_FILE_PATH_LENGTH):
        raise InvalidTrainingSetPathError(f"训练组文件名长度越界: {len(file_path)}")
    if ".." in file_path:
        raise InvalidTrainingSetPathError(f"训练组文件名禁止包含 '..': {file_path!r}")
    if _RELATIVE_FILE_PATH_RE.fullmatch(file_path) is None:
        raise InvalidTrainingSetPathError(f"训练组文件名不符合规范格式: {file_path!r}")
    return file_path


def normalize_training_sets_root(root_dir: str) -> str:
    """纯字符串规范化绝对根目录路径，绝不触碰文件系统或解析符号链接。"""
    if not isinstance(root_dir, str):
        raise InvalidTrainingSetRootError(f"训练组根目录必须为字符串: {type(root_dir).__name__}")
    if "\x00" in root_dir:
        raise InvalidTrainingSetRootError("训练组根目录禁止包含 NUL 字节")
    if not root_dir.startswith("/"):
        raise InvalidTrainingSetRootError(f"训练组根目录必须为绝对路径: {root_dir!r}")

    parts = [part for part in root_dir.split("/") if part]
    if not parts:
        raise InvalidTrainingSetRootError(f"训练组根目录不能为裸 '/': {root_dir!r}")
    if any(part in (".", "..") for part in parts):
        raise InvalidTrainingSetRootError(f"训练组根目录禁止包含 '.' 或 '..' 分量: {root_dir!r}")
    return "/" + "/".join(parts)


def open_training_sets_root(root_dir: str) -> int:
    """从 `/` 起逐分量无跟随打开训练组根目录，成功返回调用方持有的 `root_fd`。"""
    normalized = normalize_training_sets_root(root_dir)
    parts = normalized.split("/")[1:]

    try:
        cur_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    except OSError as exc:
        raise TrainingSetRootAccessError(f"无法打开文件系统根目录: {exc}") from exc

    for part in parts:
        try:
            next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur_fd)
        except OSError as exc:
            _close_fd_or_note(cur_fd, exc)
            raise TrainingSetRootAccessError(
                f"无法无跟随打开训练组根目录 {normalized!r} 分量 {part!r}: {exc}"
            ) from exc
        except BaseException as exc:
            _close_fd_or_note(cur_fd, exc)
            raise

        old_fd = cur_fd
        cur_fd = next_fd
        try:
            _close_fd_or_note(old_fd, None)
        except OSError as close_exc:
            _close_fd_or_note(cur_fd, close_exc)
            raise TrainingSetRootAccessError(
                f"关闭已交接的根目录上级描述符失败 ({normalized!r}): {close_exc}"
            ) from close_exc
        except BaseException as close_exc:
            _close_fd_or_note(cur_fd, close_exc)
            raise

    return cur_fd


def stat_root_identity(root_fd: int) -> tuple[int, int]:
    """返回已打开根目录描述符的 `(st_dev, st_ino)` 身份元组。"""
    st = os.fstat(root_fd)
    return (st.st_dev, st.st_ino)


def verify_training_sets_root(root_dir: str) -> tuple[str, tuple[int, int]]:
    """无跟随打开并验证训练组根目录，返回 `(normalized_root, (st_dev, st_ino))`。"""
    normalized = normalize_training_sets_root(root_dir)
    fd = open_training_sets_root(normalized)
    try:
        identity = stat_root_identity(fd)
    except BaseException as exc:
        _close_fd_or_note(fd, exc)
        raise
    _close_fd_or_note(fd, None)
    return normalized, identity


def _probe_nonregular_leaf(root_fd: int, valid_name: str, open_exc: OSError) -> None:
    """仅对白名单叶节点类型错误码执行一次不跟随 stat 探测，区分 symlink 与非普通文件。"""
    try:
        probed = os.stat(valid_name, dir_fd=root_fd, follow_symlinks=False)
    except OSError:
        return
    if stat.S_ISLNK(probed.st_mode):
        raise TrainingSetPathEscapeError(f"训练组目标为符号链接: {valid_name!r}") from open_exc
    if not stat.S_ISREG(probed.st_mode):
        raise NotRegularTrainingSetFileError(
            f"训练组目标不是普通文件: {valid_name!r}"
        ) from open_exc


def _open_leaf_fd(root_fd: int, valid_name: str) -> int:
    """在已打开根目录描述符下无跟随非阻塞打开叶子文件，按边界规则翻译 OS 异常。"""
    try:
        return os.open(valid_name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=root_fd)
    except FileNotFoundError as exc:
        raise TrainingSetLeafNotFoundError(f"训练组文件不存在: {valid_name!r}") from exc
    except IsADirectoryError as exc:
        raise NotRegularTrainingSetFileError(
            f"训练组目标为目录而非普通文件: {valid_name!r}"
        ) from exc
    except OSError as exc:
        if exc.errno in (errno.ELOOP, errno.ENOTDIR):
            raise TrainingSetPathEscapeError(
                f"训练组目标路径拒绝跟随或越界: {valid_name!r} ({exc})"
            ) from exc
        if exc.errno in _LEAF_PROBE_ERRNOS:
            _probe_nonregular_leaf(root_fd, valid_name, exc)
        raise


def _close_stream_or_note(
    fh: IO[bytes] | None, fd: int, pending: BaseException | None
) -> BaseException | None:
    """关闭只读包装流（不关闭底层 fd），有主异常时挂附注，否则上抛关闭异常。"""
    if fh is None:
        return pending
    try:
        fh.close()
    except Exception as close_fh_exc:
        if pending is None:
            return close_fh_exc
        pending.add_note(
            f"关闭文件流失败（fd={fd}）——{type(close_fh_exc).__name__}: {close_fh_exc}"
        )
    return pending


def read_training_set_bytes(root_fd: int, file_path: str) -> bytes:
    """借用已验证的 `root_fd`（绝不关闭它），无跟随且非阻塞探测后读取普通文件字节。"""
    valid_name = validate_relative_file_path(file_path)
    fd = _open_leaf_fd(root_fd, valid_name)

    pending: BaseException | None = None
    fh: IO[bytes] | None = None
    data = b""
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise NotRegularTrainingSetFileError(f"训练组目标不是普通文件: {valid_name!r}")
        flags = fcntl.fcntl(fd, fcntl.F_GETFL)
        fcntl.fcntl(fd, fcntl.F_SETFL, flags & ~os.O_NONBLOCK)
        # 保留单一 FD 所有权，禁止使用 os.fdopen(fd, ...) 或 with 自动关闭（需适配 _BoomStream 与三重异常附注）
        fh = open(fd, "rb", closefd=False)
        data = fh.read()
    except BaseException as exc:
        pending = exc
    finally:
        pending = _close_stream_or_note(fh, fd, pending)
        _close_fd_or_note(fd, pending)
        if pending is not None:
            raise pending

    return data


def read_training_set_bytes_from_root(
    root_dir: str,
    file_path: str,
    *,
    expected_root_identity: tuple[int, int] | None = None,
) -> bytes:
    """无跟随打开根目录、可选核验 `(st_dev, st_ino)` 身份并读取叶子字节，托管关闭 `root_fd`。"""
    root_fd = open_training_sets_root(root_dir)
    try:
        if expected_root_identity is not None:
            actual_identity = stat_root_identity(root_fd)
            if actual_identity != expected_root_identity:
                raise TrainingSetRootAccessError(
                    "训练组根目录设备或 inode 发生变化: "
                    f"expected={expected_root_identity}, actual={actual_identity}"
                )
        data = read_training_set_bytes(root_fd, file_path)
    except BaseException as exc:
        _close_fd_or_note(root_fd, exc)
        raise
    _close_fd_or_note(root_fd, None)
    return data
