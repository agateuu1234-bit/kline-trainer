"""Shared source boundary verification, mount binding, and confined traversal (D-S5-2).

Spec: docs/superpowers/specs/2026-12-02-qmt-4b-s5-contract.md (§1 #1, D-S5-2).
"""
from __future__ import annotations

import errno
import hashlib
import os
import posixpath
import re
import stat
import subprocess
import sys
import weakref
from dataclasses import dataclass
from typing import Any, Callable, Literal, Mapping, Sequence

from qmt_fsroot import (
    BoundaryError,
    NotARegularFileError,
    PathDisciplineError,
    PathEscapeError,
    _close_or_note,
    assert_distinct_inodes,
    assert_no_path_overlap,
    normalize_abs_path,
    open_regular_probe,
    open_root,
    split_components,
    split_relative_components,
)
from qmt_manifest import _GMT_TOKEN_RE, check_smb_device

__all__ = [
    "UNSET_MOUNT_ID",
    "SOURCE_BOUNDARY_ERROR_CODES",
    "MountEntry",
    "SourceMountIdentity",
    "SourceMountProof",
    "BoundaryError",
    "SourceBoundaryError",
    "SourceMountForkedError",
    "MountProbeUnavailableError",
    "SourceMountCrossedError",
    "MountIdentityMismatchError",
    "SnapshotTokenMismatchError",
    "normalize_smb_device",
    "parse_mount_output",
    "default_fd_mount_id_reader",
    "resolve_mount_identity",
    "assert_source_fd_still_at",
    "open_source_confined",
    "verify_mount_proof",
    "verify_source_boundary",
]

UNSET_MOUNT_ID = object()

SOURCE_BOUNDARY_ERROR_CODES = frozenset(
    {
        "source_not_found",
        "source_path_escape",
        "source_mount_crossed",
        "source_not_readonly",
        "source_path_overlap",
        "export_log_missing",
        "export_log_mismatch",
        "mount_table_unavailable",
        "mount_identity_mismatch",
        "source_root_mismatch",
        "snapshot_token_mismatch",
        "source_forked",
    }
)

_MOUNTINFO_OCTAL_RUN_RE = re.compile(r"(?:\\[0-7]{3})+")
_READ_CHUNK_BYTES = 65536
_LINUX_MOUNT_BIN = "/bin/mount"
_LINUX_MOUNT_FALLBACK_BIN = "/usr/bin/mount"


class SourceMountForkedError(BoundaryError):
    """Source path reopened fd no longer matches pinned (st_dev, st_ino, mount_id)."""


class MountProbeUnavailableError(BoundaryError):
    """Runtime mount probe (e.g. /proc/self/fdinfo or mountinfo) is unavailable."""


class SourceMountCrossedError(BoundaryError):
    """Traversing under src_fd crossed a filesystem or mount-instance boundary."""


class MountIdentityMismatchError(ValueError):
    """Mount proof failed non-snapshot mount identity, fd, or registry checks."""


class SnapshotTokenMismatchError(ValueError):
    """Mount proof failed snapshot or gmt_token binding verification."""


class SourceBoundaryError(Exception):
    """Fail-closed source boundary gate rejection carrying structured metadata."""

    verdict = "FAIL_SOURCE_BOUNDARY"

    def __init__(
        self,
        detail: str = "",
        *,
        error_code: str,
        gate: str = "",
        escape: dict[str, str] | None = None,
        admitted_source_root: bool = False,
        admitted_src_fd: int | None = None,
        admitted_src_mount_id: int | None = None,
    ) -> None:
        if error_code not in SOURCE_BOUNDARY_ERROR_CODES:
            raise ValueError(f"unknown source boundary error_code: {error_code!r}")
        self.verdict = "FAIL_SOURCE_BOUNDARY"
        self.error_code = error_code
        self.gate = gate
        self.detail = detail
        self.escape = dict(escape) if escape is not None else None
        self.admitted_source_root = bool(admitted_source_root)
        self.admitted_src_fd = admitted_src_fd
        self.admitted_src_mount_id = admitted_src_mount_id
        prefix = f"[{error_code} @ {gate}]" if gate else f"[{error_code}]"
        super().__init__(f"{prefix} {detail}" if detail else prefix)


@dataclass(frozen=True)
class MountEntry:
    """Single parsed mount-table entry."""

    device: str
    mountpoint: str
    fstype: str
    options: tuple[str, ...] = ()
    gmt_token: str | None = None
    dev_id: tuple[int, int] | None = None
    mount_id: int | None = None
    fs_root: str | None = None


@dataclass(frozen=True)
class SourceMountIdentity:
    """Verified source mount metadata emitted by admission gates."""

    fstype: str
    device: str
    canonical_device: str
    mountpoint: str
    source_root: str
    source_root_relative: str
    gmt_token: str | None
    export_log_sha256: str

    def as_manifest_source_mount(self) -> dict[str, Any]:
        """Serialize into manifest ``source_mount`` payload (gmt_token iff non-None)."""
        payload: dict[str, Any] = {
            "fstype": self.fstype,
            "device": self.device,
            "mountpoint": self.mountpoint,
            "source_root": self.source_root,
            "source_root_relative": self.source_root_relative,
        }
        if self.gmt_token is not None:
            payload["gmt_token"] = self.gmt_token
        return payload


@dataclass(frozen=True, slots=True)
class _ProofRecord:
    src_dev: int
    src_ino: int
    src_mnt_id: int | None
    canonical_device: str
    source_root_relative: str
    gmt_token: str | None
    verified_snapshot_against_mount: bool
    system_verified: bool


_PROOF_REGISTRY: weakref.WeakKeyDictionary[SourceMountProof, _ProofRecord] = (
    weakref.WeakKeyDictionary()
)


class SourceMountProof:
    """Opaque credential handle issued only by ``verify_source_boundary``."""

    __slots__ = ("__weakref__",)

    def __init__(self) -> None:
        raise ValueError(
            "SourceMountProof 只能由 verify_source_boundary() 签发，禁止直接构造"
        )

    def _record(self) -> _ProofRecord:
        rec = _PROOF_REGISTRY.get(self)
        if rec is None:
            raise ValueError("SourceMountProof 未在注册表中注册（伪造或已失效）")
        return rec

    @property
    def canonical_device(self) -> str:
        return self._record().canonical_device

    @property
    def source_root_relative(self) -> str:
        return self._record().source_root_relative

    @property
    def gmt_token(self) -> str | None:
        return self._record().gmt_token

    @property
    def verified_snapshot_against_mount(self) -> bool:
        return self._record().verified_snapshot_against_mount

    @property
    def verified_snapshot(self) -> bool:
        return self._record().verified_snapshot_against_mount

    @property
    def system_verified(self) -> bool:
        return self._record().system_verified


def _issue_mount_proof(
    *,
    src_dev: int,
    src_ino: int,
    src_mnt_id: int | None,
    canonical_device: str,
    source_root_relative: str,
    gmt_token: str | None,
    verified_snapshot_against_mount: bool,
    system_verified: bool,
) -> SourceMountProof:
    proof = object.__new__(SourceMountProof)
    _PROOF_REGISTRY[proof] = _ProofRecord(
        src_dev=src_dev,
        src_ino=src_ino,
        src_mnt_id=src_mnt_id,
        canonical_device=canonical_device,
        source_root_relative=source_root_relative,
        gmt_token=gmt_token,
        verified_snapshot_against_mount=verified_snapshot_against_mount,
        system_verified=system_verified,
    )
    return proof


def verify_mount_proof(
    proof: object,
    src_fd: int,
    *,
    expected_canonical_device: str,
    expected_source_root_relative: str,
    expected_gmt_token: str | None = None,
    require_snapshot: bool = False,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    allow_test_proof: bool = False,
) -> int | None:
    """Verify all 6 SourceMountProof invariants and return pinned ``src_mnt_id``."""
    if not isinstance(proof, SourceMountProof):
        raise MountIdentityMismatchError(
            f"mount_proof 必须是 SourceMountProof，收到 {type(proof).__name__}"
        )
    rec = _PROOF_REGISTRY.get(proof)
    if rec is None:
        raise MountIdentityMismatchError("mount_proof 不在受信任的签发注册表中")
    if not (allow_test_proof or rec.system_verified):
        raise MountIdentityMismatchError("拒绝未通过真实系统探针签发的测试 SourceMountProof")

    try:
        st = os.fstat(src_fd)
    except OSError as exc:
        raise MountIdentityMismatchError(f"无法检查 src_fd 状态: {exc}") from exc

    if (st.st_dev, st.st_ino) != (rec.src_dev, rec.src_ino):
        raise MountIdentityMismatchError("mount_proof 与当前 src_fd 的 (st_dev, st_ino) 不一致")

    if rec.src_mnt_id is not None:
        reader = default_fd_mount_id_reader if fd_mount_id_reader is None else fd_mount_id_reader
        actual_mnt_id = reader(src_fd)
        if actual_mnt_id != rec.src_mnt_id:
            raise MountIdentityMismatchError(
                f"mount_proof 与当前 src_fd 的 mount_id 不一致"
                f"（expected={rec.src_mnt_id}, actual={actual_mnt_id}）"
            )

    if (
        rec.canonical_device != expected_canonical_device
        or rec.source_root_relative != expected_source_root_relative
    ):
        raise MountIdentityMismatchError(
            "mount_proof 与预期的 canonical_device 或 source_root_relative 不匹配"
        )

    if require_snapshot:
        if (
            not rec.verified_snapshot_against_mount
            or expected_gmt_token is None
            or rec.gmt_token != expected_gmt_token
        ):
            raise SnapshotTokenMismatchError(
                "mount_proof 未完成与挂载条目的 snapshot gmt_token 绑定核验"
            )

    if expected_gmt_token is not None and rec.gmt_token != expected_gmt_token:
        raise SnapshotTokenMismatchError("mount_proof 绑定的 gmt_token 与预期值不一致")

    return rec.src_mnt_id


class _CloseFd:
    """Close fd on exit while preserving any in-flight exception via _close_or_note."""

    __slots__ = ("_fd",)

    def __init__(self, fd: int) -> None:
        self._fd = fd

    def __enter__(self) -> int:
        return self._fd

    def __exit__(self, exc_type, exc, tb) -> bool:
        _close_or_note(self._fd, exc)
        return False


def _close_all_fds(fds: Sequence[int], pending: BaseException | None) -> None:
    first: Exception | None = None
    for fd in reversed(fds):
        try:
            _close_or_note(fd, pending)
        except Exception as close_exc:
            if first is None:
                first = close_exc
            else:
                first.add_note(
                    f"关描述符失败（fd={fd}）——{type(close_exc).__name__}: {close_exc}"
                )
    if first is not None:
        raise first


def _escape_to_dict(pe: PathEscapeError, kind: str = "source_path_escape") -> dict[str, str]:
    if pe.errno == errno.ELOOP:
        err_name = "ELOOP"
    elif pe.errno == errno.ENOTDIR:
        err_name = "ENOTDIR"
    else:
        raise ValueError(f"PathEscapeError.errno 必须为 ELOOP 或 ENOTDIR，收到 {pe.errno!r}")
    return {
        "kind": kind,
        "relative_path": pe.relative_path,
        "component": pe.component,
        "errno": err_name,
    }


def normalize_smb_device(raw_device: str) -> str:
    """Validate passwordless SMB device string and return canonical ``//host/share``."""
    canonical, safe_reason = check_smb_device(raw_device, label="source_mount.device")
    if canonical is None:
        assert safe_reason is not None
        raise SourceBoundaryError(
            error_code="mount_identity_mismatch",
            gate="gate_4",
            detail=safe_reason,
        )
    return canonical


def _extract_snapshot_token(options: Sequence[str]) -> str | None:
    found: list[str] = []
    for opt in options:
        if not opt.startswith("snapshot="):
            continue
        candidate = opt[len("snapshot=") :]
        if _GMT_TOKEN_RE.match(candidate) is None:
            return None
        found.append(candidate)
    if len(set(found)) != 1:
        return None
    return found[0]


def _unescape_mountinfo(text: str) -> str:
    def _replace(match: re.Match[str]) -> str:
        raw_bytes = bytes(
            int(match.group(0)[i + 1 : i + 4], 8)
            for i in range(0, len(match.group(0)), 4)
        )
        return raw_bytes.decode("utf-8", errors="surrogateescape")

    return _MOUNTINFO_OCTAL_RUN_RE.sub(_replace, text)


def _split_trailing_parens(line: str, err_prefix: str) -> tuple[str, str]:
    if not line.endswith(")"):
        raise ValueError(f"{err_prefix}缺少尾部选项括号")
    paren_idx = line.rfind(" (")
    if paren_idx == -1:
        raise ValueError(f"{err_prefix}缺少 ' (' 分隔符")
    return line[:paren_idx], line[paren_idx + 2 : -1]


def _parse_darwin_mount_line(line: str) -> MountEntry:
    left, opts_raw = _split_trailing_parens(line, "macOS mount 输出行")
    if " on " not in left:
        raise ValueError("macOS mount 输出行缺少 ' on ' 分隔符")
    device, mountpoint = left.split(" on ", 1)
    if not device or not mountpoint:
        raise ValueError("macOS mount 输出行设备或挂载点为空")
    parts = [p.strip() for p in opts_raw.split(",") if p.strip()]
    if not parts:
        raise ValueError("macOS mount 输出行缺少 fstype")
    fstype, options = parts[0], tuple(parts[1:])
    return MountEntry(
        device=device,
        mountpoint=mountpoint,
        fstype=fstype,
        options=options,
        gmt_token=_extract_snapshot_token(options),
    )


def _parse_linux_mountinfo_line(line: str) -> MountEntry:
    fields = line.split(" ")
    if len(fields) < 10 or "-" not in fields[6:]:
        raise ValueError("Linux mountinfo 行格式非法")
    dash_idx = fields.index("-", 6)
    if len(fields) < dash_idx + 4:
        raise ValueError("Linux mountinfo 行 '-' 后缺少必要字段")
    mount_id = int(fields[0], 10)
    dev_parts = fields[2].split(":")
    if len(dev_parts) != 2:
        raise ValueError("Linux mountinfo major:minor 字段非法")
    dev_id = (int(dev_parts[0], 10), int(dev_parts[1], 10))
    fs_root = _unescape_mountinfo(fields[3])
    mountpoint = _unescape_mountinfo(fields[4])
    fstype = _unescape_mountinfo(fields[dash_idx + 1])
    device = _unescape_mountinfo(fields[dash_idx + 2])
    super_opts_raw = _unescape_mountinfo(" ".join(fields[dash_idx + 3 :]))
    options = tuple(opt for opt in super_opts_raw.split(",") if opt)
    return MountEntry(
        device=device,
        mountpoint=mountpoint,
        fstype=fstype,
        options=options,
        gmt_token=_extract_snapshot_token(options),
        dev_id=dev_id,
        mount_id=mount_id,
        fs_root=fs_root,
    )


def _parse_linux_mount_cmd_line(line: str) -> MountEntry:
    left, opts_raw = _split_trailing_parens(line, "Linux mount 输出行")
    type_marker = " type "
    type_idx = left.rfind(type_marker)
    if type_idx == -1:
        raise ValueError("Linux mount 输出行缺少 ' type ' 分隔符")
    fstype = left[type_idx + len(type_marker) :].strip()
    dev_mp = left[:type_idx]
    if " on " not in dev_mp or not fstype:
        raise ValueError("Linux mount 输出行缺少 ' on ' 或 fstype")
    device, mountpoint = dev_mp.split(" on ", 1)
    options = tuple(p.strip() for p in opts_raw.split(",") if p.strip())
    return MountEntry(
        device=device,
        mountpoint=mountpoint,
        fstype=fstype,
        options=options,
        gmt_token=_extract_snapshot_token(options),
    )


def parse_mount_output(
    raw: str,
    *,
    platform_kind: Literal["darwin", "linux"],
) -> list[MountEntry]:
    """Parse macOS ``/sbin/mount`` or Linux ``/proc/self/mountinfo`` output."""
    if platform_kind not in ("darwin", "linux"):
        raise ValueError(f"unsupported platform_kind: {platform_kind!r}")
    parser = (
        _parse_darwin_mount_line
        if platform_kind == "darwin"
        else _parse_linux_mountinfo_line
    )
    return [
        parser(line)
        for raw_line in raw.splitlines()
        if (line := raw_line.rstrip("\r\n")).strip()
    ]


def _default_mount_table_reader() -> list[MountEntry]:
    if sys.platform == "darwin":
        try:
            proc = subprocess.run(
                ["/sbin/mount"], capture_output=True, text=True, check=True
            )
            return parse_mount_output(proc.stdout, platform_kind="darwin")
        except (OSError, subprocess.SubprocessError, ValueError) as exc:
            raise MountProbeUnavailableError(
                f"无法读取或解析 macOS /sbin/mount: {exc}"
            ) from exc

    try:
        with open("/proc/self/mountinfo", "r", encoding="utf-8", errors="replace") as fh:
            raw = fh.read()
        return parse_mount_output(raw, platform_kind="linux")
    except OSError:
        mount_bin = (
            _LINUX_MOUNT_BIN
            if os.path.exists(_LINUX_MOUNT_BIN)
            else (
                _LINUX_MOUNT_FALLBACK_BIN
                if os.path.exists(_LINUX_MOUNT_FALLBACK_BIN)
                else _LINUX_MOUNT_BIN
            )
        )
        try:
            proc = subprocess.run([mount_bin], capture_output=True, text=True, check=True)
            return [
                _parse_linux_mount_cmd_line(line)
                for raw_line in proc.stdout.splitlines()
                if (line := raw_line.rstrip("\r\n")).strip()
            ]
        except (OSError, subprocess.SubprocessError, ValueError) as exc:
            raise MountProbeUnavailableError(
                f"无法读取或解析 Linux 挂载表: {exc}"
            ) from exc
    except ValueError as exc:
        raise MountProbeUnavailableError(
            f"无法解析 /proc/self/mountinfo: {exc}"
        ) from exc


def _read_mount_entries(
    mount_table_reader: Callable[[], Sequence[MountEntry] | str] | None,
) -> list[MountEntry]:
    if mount_table_reader is None:
        return _default_mount_table_reader()
    try:
        raw_or_entries = mount_table_reader()
        if isinstance(raw_or_entries, str):
            kind: Literal["darwin", "linux"] = (
                "darwin" if sys.platform == "darwin" else "linux"
            )
            return parse_mount_output(raw_or_entries, platform_kind=kind)
        entries = list(raw_or_entries)
        if not all(isinstance(item, MountEntry) for item in entries):
            raise MountProbeUnavailableError("mount_table_reader 返回了非法挂载条目类型")
        return entries
    except MountProbeUnavailableError:
        raise
    except (OSError, subprocess.SubprocessError, ValueError, TypeError) as exc:
        raise MountProbeUnavailableError(f"挂载表探针不可用: {exc}") from exc


def default_fd_mount_id_reader(fd: int) -> int | None:
    """Read kernel ``mnt_id`` from ``/proc/self/fdinfo/<fd>`` on Linux; None on macOS."""
    if sys.platform == "darwin":
        return None
    path = f"/proc/self/fdinfo/{fd}"
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            content = fh.read()
    except OSError as exc:
        raise MountProbeUnavailableError(f"无法读取 {path}: {exc}") from exc

    for line in content.splitlines():
        if line.startswith("mnt_id:"):
            raw_val = line[len("mnt_id:") :].strip()
            try:
                return int(raw_val, 10)
            except ValueError as exc:
                raise MountProbeUnavailableError(
                    f"{path} 中的 mnt_id 非法: {raw_val!r}"
                ) from exc
    raise MountProbeUnavailableError(f"{path} 缺少 mnt_id 字段")


def _safe_split_components(path: str) -> list[str] | None:
    try:
        return split_components(path)
    except PathDisciplineError:
        return None


def _is_prefix(prefix: Sequence[str], full: Sequence[str]) -> bool:
    return len(prefix) <= len(full) and list(full[: len(prefix)]) == list(prefix)


def _stat_mountpoint_dev(
    mountpoint: str, stat_fn: Callable[[str], os.stat_result] | None
) -> int | None:
    try:
        if stat_fn is not None:
            return stat_fn(mountpoint).st_dev
        mp_fd = open_root(mountpoint, create_leaf=False)
        with _CloseFd(mp_fd):
            return os.fstat(mp_fd).st_dev
    except (OSError, PathEscapeError, PathDisciplineError):
        return None


def resolve_mount_identity(
    src_fd: int,
    *,
    norm_src: str,
    mount_entries: Sequence[MountEntry] | None = None,
    mount_table_reader: Callable[[], Sequence[MountEntry] | str] | None = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    stat_fn: Callable[[str], os.stat_result] | None = None,
) -> tuple[MountEntry, int | None]:
    """Bind opened ``src_fd`` to a unique mount entry and reject subtree/submounts."""
    norm_src_clean = normalize_abs_path(norm_src)
    src_comps = split_components(norm_src_clean)
    entries = (
        list(mount_entries)
        if mount_entries is not None
        else _read_mount_entries(mount_table_reader)
    )

    src_st = os.fstat(src_fd)
    src_dev_pair = (os.major(src_st.st_dev), os.minor(src_st.st_dev))
    reader = default_fd_mount_id_reader if fd_mount_id_reader is None else fd_mount_id_reader
    src_mnt_id = reader(src_fd)

    if src_mnt_id is not None:
        if entries and not any(e.mount_id is not None for e in entries):
            raise MountProbeUnavailableError(
                "挂载表缺少 mount_id 字段（可能回退到了不含 mountinfo 元数据的 mount 输出），无法完成内核挂载实例绑定"
            )
        matches = [e for e in entries if e.mount_id == src_mnt_id]
        if len(matches) != 1:
            raise SourceBoundaryError(
                error_code="mount_identity_mismatch",
                gate="gate_4",
                detail=(
                    f"挂载表中与 mount_id={src_mnt_id} 匹配的条目数为 {len(matches)}，必须唯一"
                ),
            )
        matched = matches[0]
        if matched.dev_id is not None and matched.dev_id != src_dev_pair:
            raise SourceBoundaryError(
                error_code="mount_identity_mismatch",
                gate="gate_4",
                detail=(
                    f"挂载条目的 dev_id={matched.dev_id} 与 src_fd 的 {src_dev_pair} 不一致"
                ),
            )
        if matched.fs_root != "/":
            raise SourceBoundaryError(
                error_code="mount_identity_mismatch",
                gate="gate_4",
                detail=(
                    f"源挂载必须是完整共享根（fs_root='/'），拒绝子树绑定挂载 fs_root={matched.fs_root!r}"
                ),
            )
    else:
        matches = [
            e
            for e in entries
            if _stat_mountpoint_dev(e.mountpoint, stat_fn) == src_st.st_dev
        ]
        if len(matches) != 1:
            raise SourceBoundaryError(
                error_code="mount_identity_mismatch",
                gate="gate_4",
                detail=(
                    f"挂载表中与 src_fd st_dev={src_st.st_dev} 匹配的条目数为 {len(matches)}，必须唯一"
                ),
            )
        matched = matches[0]

    mp_comps = _safe_split_components(matched.mountpoint)
    if mp_comps is None or not _is_prefix(mp_comps, src_comps):
        raise SourceBoundaryError(
            error_code="mount_identity_mismatch",
            gate="gate_4",
            detail="绑定挂载点路径不是 --source 的合法前缀",
        )

    # Both platforms: reject any nested submount strictly underneath --source.
    for other in entries:
        other_comps = _safe_split_components(other.mountpoint)
        if other_comps is not None and len(other_comps) > len(src_comps) and _is_prefix(src_comps, other_comps):
            raise SourceBoundaryError(
                error_code="source_mount_crossed",
                gate="gate_4",
                detail=f"在源目录 {norm_src_clean!r} 下检测到嵌套子挂载 {other.mountpoint!r}",
            )

    return matched, src_mnt_id


def assert_source_fd_still_at(
    norm_src: str,
    src_fd: int,
    *,
    expected_mount_id: int | None = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    label: str = "--source",
) -> None:
    """Mount-aware non-following re-open check of ``--source`` identity."""
    try:
        re_fd = open_root(norm_src, create_leaf=False)
    except (OSError, PathEscapeError, PathDisciplineError) as exc:
        raise SourceMountForkedError(
            f"{label} 在运行中途重开失败，已不在原挂载根位置: {exc}"
        ) from exc

    with _CloseFd(re_fd):
        try:
            st_re = os.fstat(re_fd)
            st_src = os.fstat(src_fd)
        except OSError as exc:
            raise SourceMountForkedError(
                f"{label} 在运行中途无法 fstat: {exc}"
            ) from exc

        if (st_re.st_dev, st_re.st_ino) != (st_src.st_dev, st_src.st_ino):
            raise SourceMountForkedError(
                f"{label} 在运行中途发生分叉：重新打开的 (st_dev, st_ino) 与已钉住 fd 不一致"
            )

        if expected_mount_id is not None:
            reader = (
                default_fd_mount_id_reader
                if fd_mount_id_reader is None
                else fd_mount_id_reader
            )
            src_mnt_id = reader(src_fd)
            re_mnt_id = reader(re_fd)
            if src_mnt_id != expected_mount_id or re_mnt_id != expected_mount_id:
                raise SourceMountForkedError(
                    f"{label} 在运行中途发生 mount_id 漂移"
                    f"（expected={expected_mount_id}, src={src_mnt_id}, re={re_mnt_id}）"
                )


def _open_dir_component_nofollow(dir_fd: int, comp: str, relpath: str) -> int:
    try:
        return os.open(comp, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=dir_fd)
    except OSError as exc:
        if exc.errno in (errno.ELOOP, errno.ENOTDIR):
            pe = PathEscapeError(relative_path=relpath, component=comp, errno=exc.errno)
            pe.escape_kind = "source_path_escape"
            raise pe from exc
        raise


def _check_confined_fd(
    fd: int,
    relpath: str,
    component: str,
    *,
    expected_dev: int,
    expected_mount_id: int | None,
    reader: Callable[[int], int | None],
) -> os.stat_result:
    st = os.fstat(fd)
    if st.st_dev != expected_dev:
        raise SourceMountCrossedError(
            f"源路径 {relpath!r} 的分量 {component!r} 跨越设备边界"
            f"（expected st_dev={expected_dev}, got {st.st_dev}）"
        )
    if expected_mount_id is not None:
        actual_mnt_id = reader(fd)
        if actual_mnt_id != expected_mount_id:
            raise SourceMountCrossedError(
                f"源路径 {relpath!r} 的分量 {component!r} 跨越挂载实例边界"
                f"（expected mount_id={expected_mount_id}, got {actual_mnt_id}）"
            )
    return st


def open_source_confined(
    src_fd: int,
    relpath: str,
    *,
    expected_dev: int | None = None,
    expected_mount_id: int | None | object = UNSET_MOUNT_ID,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    is_dir: bool = False,
) -> tuple[int, os.stat_result]:
    """Open ``relpath`` under ``src_fd`` without following symlinks or crossing mounts."""
    if (
        expected_mount_id is not UNSET_MOUNT_ID
        and expected_mount_id is not None
        and (isinstance(expected_mount_id, bool) or not isinstance(expected_mount_id, int))
    ):
        raise TypeError(
            f"expected_mount_id 必须是 int、None 或 UNSET_MOUNT_ID，收到 {expected_mount_id!r}"
        )

    *dirs, leaf = split_relative_components(relpath)
    if expected_dev is None:
        expected_dev = os.fstat(src_fd).st_dev

    reader = default_fd_mount_id_reader if fd_mount_id_reader is None else fd_mount_id_reader
    resolved_mount_id = (
        reader(src_fd) if expected_mount_id is UNSET_MOUNT_ID else expected_mount_id
    )

    opened_dirs: list[int] = []
    leaf_fd: int | None = None
    cur = src_fd
    try:
        for comp in dirs:
            nxt = _open_dir_component_nofollow(cur, comp, relpath)
            opened_dirs.append(nxt)
            _check_confined_fd(
                nxt,
                relpath,
                comp,
                expected_dev=expected_dev,
                expected_mount_id=resolved_mount_id,
                reader=reader,
            )
            cur = nxt

        if is_dir:
            leaf_fd = _open_dir_component_nofollow(cur, leaf, relpath)
        else:
            try:
                leaf_fd, _ = open_regular_probe(cur, leaf, flags=os.O_RDONLY)
            except PathEscapeError as exc:
                exc.relative_path = relpath
                exc.escape_kind = "source_path_escape"
                raise

        leaf_st = _check_confined_fd(
            leaf_fd,
            relpath,
            leaf,
            expected_dev=expected_dev,
            expected_mount_id=resolved_mount_id,
            reader=reader,
        )
    except BaseException as exc:
        if leaf_fd is not None:
            _close_or_note(leaf_fd, exc)
        if opened_dirs:
            try:
                _close_all_fds(opened_dirs, exc)
            except Exception:
                pass
        raise

    try:
        _close_all_fds(opened_dirs, None)
    except BaseException as close_exc:
        _close_or_note(leaf_fd, close_exc)
        raise
    return leaf_fd, leaf_st


def _recheck_source_fd_for_gate(
    norm_src: str,
    src_fd: int,
    *,
    gate: str,
    expected_mount_id: int | None,
    fd_mount_id_reader: Callable[[int], int | None] | None,
) -> None:
    """Re-verify --source fd binding, converting ONLY SourceMountForkedError."""
    try:
        assert_source_fd_still_at(
            norm_src,
            src_fd,
            expected_mount_id=expected_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
            label="--source",
        )
    except SourceMountForkedError as exc:
        raise SourceBoundaryError(
            error_code="source_forked",
            gate=gate,
            detail=str(exc),
        ) from exc


def _validate_comparison_manifest_and_token(
    *,
    entry: MountEntry,
    canonical_device: str,
    manifest: Mapping[str, Any],
    snapshot_gmt_token: str | None,
) -> tuple[Mapping[str, Any], Mapping[str, Any], str | None, bool]:
    manifest_sm = manifest.get("source_mount")
    manifest_ss = manifest.get("source_snapshot")
    if not isinstance(manifest_sm, Mapping) or not isinstance(manifest_ss, Mapping):
        raise SourceBoundaryError(
            error_code="mount_identity_mismatch",
            gate="gate_4",
            detail="comparison 模式的 manifest 缺少合法的 source_mount 或 source_snapshot",
        )
    if manifest_sm.get("fstype") != entry.fstype:
        raise SourceBoundaryError(
            error_code="mount_identity_mismatch",
            gate="gate_4",
            detail=(
                f"源挂载 fstype={entry.fstype!r} 与 manifest.source_mount.fstype="
                f"{manifest_sm.get('fstype')!r} 不一致"
            ),
        )

    manifest_canon, safe_reason = check_smb_device(
        manifest_sm.get("device"), label="manifest.source_mount.device"
    )
    if manifest_canon is None:
        assert safe_reason is not None
        raise SourceBoundaryError(
            error_code="mount_identity_mismatch", gate="gate_4", detail=safe_reason
        )
    if manifest_canon != canonical_device:
        raise SourceBoundaryError(
            error_code="mount_identity_mismatch",
            gate="gate_4",
            detail="源挂载设备与 manifest.source_mount.device 不一致",
        )

    has_sm_tok = "gmt_token" in manifest_sm
    has_ss_tok = "gmt_token" in manifest_ss
    if has_sm_tok != has_ss_tok:
        raise SourceBoundaryError(
            error_code="snapshot_token_mismatch",
            gate="gate_4",
            detail="manifest 中 source_mount.gmt_token 与 source_snapshot.gmt_token 存在性不对称",
        )

    expected_tok = manifest_ss.get("gmt_token")
    if has_ss_tok and (
        not isinstance(expected_tok, str)
        or _GMT_TOKEN_RE.match(expected_tok) is None
        or manifest_sm.get("gmt_token") != expected_tok
    ):
        raise SourceBoundaryError(
            error_code="snapshot_token_mismatch",
            gate="gate_4",
            detail="manifest 中 gmt_token 格式非法或 source_mount/source_snapshot 不一致",
        )

    actual_token = entry.gmt_token
    if expected_tok is not None:
        assert isinstance(expected_tok, str)
        if actual_token is None or actual_token != expected_tok:
            raise SourceBoundaryError(
                error_code="snapshot_token_mismatch",
                gate="gate_4",
                detail=(
                    f"当前挂载 snapshot token ({actual_token!r}) 与冻结账本 ({expected_tok!r}) 不一致"
                ),
            )
        if snapshot_gmt_token is not None:
            if snapshot_gmt_token != expected_tok:
                raise SourceBoundaryError(
                    error_code="snapshot_token_mismatch",
                    gate="gate_4",
                    detail=(
                        f"请求 --snapshot-gmt-token ({snapshot_gmt_token!r}) 与冻结账本 "
                        f"({expected_tok!r}) 不一致"
                    ),
                )
            return manifest_sm, manifest_ss, expected_tok, True
        return manifest_sm, manifest_ss, expected_tok, False

    if snapshot_gmt_token is not None:
        raise SourceBoundaryError(
            error_code="snapshot_token_mismatch",
            gate="gate_4",
            detail="冻结账本未绑定 snapshot gmt_token，禁止以 --snapshot-gmt-token 复核",
        )
    return manifest_sm, manifest_ss, None, False


def _run_gate_1_and_2(
    norm_src: str,
    src_fd: int,
    *,
    stg_fd: int,
    norm_stg: str,
    out_fd: int | None,
    norm_out: str | None,
    fstatvfs_fn: Callable[[int], Any] | None,
) -> None:
    vfs_callable = os.fstatvfs if fstatvfs_fn is None else fstatvfs_fn
    try:
        vfs = vfs_callable(src_fd)
    except OSError as exc:
        raise SourceBoundaryError(
            error_code="source_not_readonly",
            gate="gate_1",
            detail=f"无法读取 {norm_src!r} 的挂载只读属性: {exc}",
        ) from exc
    if not (vfs.f_flag & os.ST_RDONLY):
        raise SourceBoundaryError(
            error_code="source_not_readonly",
            gate="gate_1",
            detail=f"{norm_src!r} 不是只读挂载（缺少 ST_RDONLY）",
        )

    labeled_paths: dict[str, str] = {"--source": norm_src, "--dest": norm_stg}
    labeled_fds: dict[str, int] = {"--source": src_fd, "--dest": stg_fd}
    if norm_out is not None:
        assert out_fd is not None
        labeled_paths["--output"] = norm_out
        labeled_fds["--output"] = out_fd
    try:
        assert_no_path_overlap(labeled_paths)
        assert_distinct_inodes(labeled_fds)
    except (BoundaryError, OSError) as exc:
        raise SourceBoundaryError(
            error_code="source_path_overlap",
            gate="gate_2",
            detail=str(exc),
        ) from exc


def _run_gate_4b(
    norm_src: str,
    src_fd: int,
    src_st: os.stat_result,
    *,
    entry: MountEntry,
    src_mnt_id: int | None,
    canonical_device: str,
    mode: Literal["baseline", "comparison"],
    manifest_sm: Mapping[str, Any] | None,
    mount_table_reader: Callable[[], Sequence[MountEntry] | str] | None,
    fd_mount_id_reader: Callable[[int], int | None] | None,
    stat_fn: Callable[[str], os.stat_result] | None,
) -> tuple[str, str]:
    mp_norm = normalize_abs_path(entry.mountpoint)
    mp_comps = split_components(mp_norm)
    src_comps = split_components(norm_src)
    source_root_relative = "/".join(src_comps[len(mp_comps) :])

    if mode == "comparison":
        assert manifest_sm is not None
        manifest_rel = manifest_sm.get("source_root_relative")
        if not isinstance(manifest_rel, str) or manifest_rel != source_root_relative:
            raise SourceBoundaryError(
                error_code="source_root_mismatch",
                gate="gate_4b",
                detail=(
                    f"source_root_relative 不一致（actual={source_root_relative!r}, "
                    f"expected={manifest_rel!r}）"
                ),
            )

    rev_path = posixpath.normpath(posixpath.join(mp_norm, source_root_relative))
    try:
        rev_fd = open_root(rev_path, create_leaf=False)
    except (OSError, PathEscapeError, PathDisciplineError) as exc:
        raise SourceBoundaryError(
            error_code="source_root_mismatch",
            gate="gate_4b",
            detail=f"反向校验打开 {rev_path!r} 失败: {exc}",
        ) from exc

    with _CloseFd(rev_fd):
        rev_st = os.fstat(rev_fd)
        if (rev_st.st_dev, rev_st.st_ino) != (src_st.st_dev, src_st.st_ino):
            raise SourceBoundaryError(
                error_code="source_root_mismatch",
                gate="gate_4b",
                detail="反向校验 open_root(mountpoint/rel) 的 (st_dev, st_ino) 与 src_fd 不一致",
            )
        if src_mnt_id is not None:
            reader = (
                default_fd_mount_id_reader
                if fd_mount_id_reader is None
                else fd_mount_id_reader
            )
            rev_mnt_id = reader(rev_fd)
            if rev_mnt_id != src_mnt_id:
                raise SourceBoundaryError(
                    error_code="source_root_mismatch",
                    gate="gate_4b",
                    detail=(
                        f"反向校验 open_root(mountpoint/rel) 的 mount_id={rev_mnt_id} "
                        f"与 src_fd 的 {src_mnt_id} 不一致"
                    ),
                )

    entries_recheck = _read_mount_entries(mount_table_reader)
    try:
        entry_recheck, mnt_id_recheck = resolve_mount_identity(
            src_fd,
            norm_src=norm_src,
            mount_entries=entries_recheck,
            fd_mount_id_reader=fd_mount_id_reader,
            stat_fn=stat_fn,
        )
    except SourceBoundaryError as exc:
        if exc.error_code == "source_mount_crossed":
            raise
        raise SourceBoundaryError(
            error_code="source_forked",
            gate="gate_4b",
            detail=f"反向校验后挂载表复核失败: {exc.detail}",
        ) from exc

    if entry_recheck.fstype != entry.fstype:
        raise SourceBoundaryError(
            error_code="source_forked",
            gate="gate_4b",
            detail="反向校验后源挂载 fstype 发生变化",
        )
    try:
        canon_recheck = normalize_smb_device(entry_recheck.device)
    except SourceBoundaryError as exc:
        raise SourceBoundaryError(
            error_code="source_forked",
            gate="gate_4b",
            detail=f"反向校验后源挂载设备不合法: {exc.detail}",
        ) from exc

    stable_before = (
        mp_norm,
        entry.mount_id,
        entry.fs_root,
        entry.fstype,
        canonical_device,
        entry.gmt_token,
        src_mnt_id,
    )
    stable_after = (
        normalize_abs_path(entry_recheck.mountpoint),
        entry_recheck.mount_id,
        entry_recheck.fs_root,
        entry_recheck.fstype,
        canon_recheck,
        entry_recheck.gmt_token,
        mnt_id_recheck,
    )
    if stable_after != stable_before:
        raise SourceBoundaryError(
            error_code="source_forked",
            gate="gate_4b",
            detail="反向校验后挂载属性发生漂移",
        )

    _recheck_source_fd_for_gate(
        norm_src,
        src_fd,
        gate="gate_4b",
        expected_mount_id=src_mnt_id,
        fd_mount_id_reader=fd_mount_id_reader,
    )
    return mp_norm, source_root_relative


def _run_gate_3_export_log(
    norm_src: str,
    src_fd: int,
    src_st: os.stat_result,
    *,
    src_mnt_id: int | None,
    mode: Literal["baseline", "comparison"],
    manifest_ss: Mapping[str, Any] | None,
    keep_src_fd_on_admitted_escape: bool,
    fd_mount_id_reader: Callable[[int], int | None] | None,
    mark_keep_src_fd: Callable[[], None],
) -> str:
    try:
        log_fd, log_st = open_source_confined(
            src_fd,
            "export_log.csv",
            expected_dev=src_st.st_dev,
            expected_mount_id=src_mnt_id,
            fd_mount_id_reader=fd_mount_id_reader,
            is_dir=False,
        )
    except MountProbeUnavailableError:
        raise
    except SourceMountCrossedError as exc:
        raise SourceBoundaryError(
            error_code="source_mount_crossed", gate="gate_3", detail=str(exc)
        ) from exc
    except PathEscapeError as exc:
        escape_dict = _escape_to_dict(exc, "source_path_escape")
        if mode == "comparison" and keep_src_fd_on_admitted_escape:
            _recheck_source_fd_for_gate(
                norm_src,
                src_fd,
                gate="gate_3",
                expected_mount_id=src_mnt_id,
                fd_mount_id_reader=fd_mount_id_reader,
            )
            mark_keep_src_fd()
            raise SourceBoundaryError(
                error_code="source_path_escape",
                gate="gate_3",
                detail=str(exc),
                escape=escape_dict,
                admitted_source_root=True,
                admitted_src_fd=src_fd,
                admitted_src_mount_id=src_mnt_id,
            ) from exc
        raise SourceBoundaryError(
            error_code="source_path_escape",
            gate="gate_3",
            detail=str(exc),
            escape=escape_dict,
            admitted_source_root=False,
        ) from exc
    except (FileNotFoundError, IsADirectoryError, NotARegularFileError, OSError) as exc:
        raise SourceBoundaryError(
            error_code="export_log_missing",
            gate="gate_3",
            detail=f"源目录缺少或无法打开普通文件 export_log.csv: {exc}",
        ) from exc

    with _CloseFd(log_fd):
        if not stat.S_ISREG(log_st.st_mode):
            raise SourceBoundaryError(
                error_code="export_log_missing",
                gate="gate_3",
                detail="export_log.csv 存在但不是普通文件（FIFO/目录等），拒绝读取或哈希",
            )
        hasher = hashlib.sha256()
        try:
            while chunk := os.read(log_fd, _READ_CHUNK_BYTES):
                hasher.update(chunk)
        except OSError as exc:
            raise SourceBoundaryError(
                error_code="export_log_missing",
                gate="gate_3",
                detail=f"读取 export_log.csv 失败: {exc}",
            ) from exc
        actual_sha256 = hasher.hexdigest()

    if mode == "comparison":
        assert manifest_ss is not None
        expected_sha256 = manifest_ss.get("export_log_sha256")
        if not isinstance(expected_sha256, str) or actual_sha256 != expected_sha256:
            raise SourceBoundaryError(
                error_code="export_log_mismatch",
                gate="gate_3",
                detail=(
                    f"源 export_log.csv sha256 ({actual_sha256}) 与 manifest "
                    f"({expected_sha256!r}) 不一致"
                ),
            )
    return actual_sha256


def _verify_source_boundary_core(
    src_abs_path: str,
    *,
    stg_fd: int,
    stg_abs_path: str,
    mode: Literal["baseline", "comparison"],
    manifest: Mapping[str, Any] | None = None,
    out_fd: int | None = None,
    out_abs_path: str | None = None,
    snapshot_gmt_token: str | None = None,
    keep_src_fd_on_admitted_escape: bool = False,
    mount_table_reader: Callable[[], Sequence[MountEntry] | str] | None = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    stat_fn: Callable[[str], os.stat_result] | None = None,
    fstatvfs_fn: Callable[[int], Any] | None = None,
    _system_verified: bool,
) -> tuple[int, SourceMountIdentity, SourceMountProof]:
    if mode not in ("baseline", "comparison"):
        raise ValueError(f"mode 必须是 'baseline' 或 'comparison'，收到 {mode!r}")
    if mode == "comparison" and manifest is None:
        raise ValueError("comparison 模式必须提供 manifest")
    if (out_fd is None) != (out_abs_path is None):
        raise ValueError("out_fd 与 out_abs_path 必须同时提供或同时为 None")

    norm_src = normalize_abs_path(src_abs_path)
    norm_stg = normalize_abs_path(stg_abs_path)
    norm_out = normalize_abs_path(out_abs_path) if out_abs_path is not None else None

    try:
        src_fd = open_root(norm_src, create_leaf=False)
    except PathEscapeError as exc:
        raise SourceBoundaryError(
            error_code="source_path_escape",
            gate="gate_0",
            detail=str(exc),
            escape=_escape_to_dict(exc, "source_path_escape"),
            admitted_source_root=False,
        ) from exc
    except OSError as exc:
        raise SourceBoundaryError(
            error_code="source_not_found",
            gate="gate_0",
            detail=f"无法打开源目录 {norm_src!r}: {exc}",
        ) from exc

    keep_src_fd = False
    current_gate = "gate_1"

    def _mark_keep_src_fd() -> None:
        nonlocal keep_src_fd
        keep_src_fd = True

    try:
        _run_gate_1_and_2(
            norm_src,
            src_fd,
            stg_fd=stg_fd,
            norm_stg=norm_stg,
            out_fd=out_fd,
            norm_out=norm_out,
            fstatvfs_fn=fstatvfs_fn,
        )

        current_gate = "gate_4"
        entries = _read_mount_entries(mount_table_reader)
        entry, src_mnt_id = resolve_mount_identity(
            src_fd,
            norm_src=norm_src,
            mount_entries=entries,
            fd_mount_id_reader=fd_mount_id_reader,
            stat_fn=stat_fn,
        )
        if entry.fstype != "smbfs":
            raise SourceBoundaryError(
                error_code="mount_identity_mismatch",
                gate="gate_4",
                detail=f"源挂载文件系统类型为 {entry.fstype!r}，必须为 'smbfs'",
            )
        canonical_device = normalize_smb_device(entry.device)
        actual_token = entry.gmt_token

        manifest_sm: Mapping[str, Any] | None = None
        manifest_ss: Mapping[str, Any] | None = None
        if mode == "baseline":
            if snapshot_gmt_token is not None:
                if (
                    not isinstance(snapshot_gmt_token, str)
                    or _GMT_TOKEN_RE.match(snapshot_gmt_token) is None
                    or actual_token is None
                    or actual_token != snapshot_gmt_token
                ):
                    raise SourceBoundaryError(
                        error_code="snapshot_token_mismatch",
                        gate="gate_4",
                        detail=(
                            f"请求 snapshot token ({snapshot_gmt_token!r}) 与当前挂载条目的 "
                            f"显式 snapshot token ({actual_token!r}) 不匹配"
                        ),
                    )
                identity_gmt_token: str | None = snapshot_gmt_token
                verified_snapshot = True
            else:
                identity_gmt_token = None
                verified_snapshot = False
        else:
            assert manifest is not None
            manifest_sm, manifest_ss, identity_gmt_token, verified_snapshot = (
                _validate_comparison_manifest_and_token(
                    entry=entry,
                    canonical_device=canonical_device,
                    manifest=manifest,
                    snapshot_gmt_token=snapshot_gmt_token,
                )
            )

        current_gate = "gate_4b"
        src_st = os.fstat(src_fd)
        mp_norm, source_root_relative = _run_gate_4b(
            norm_src,
            src_fd,
            src_st,
            entry=entry,
            src_mnt_id=src_mnt_id,
            canonical_device=canonical_device,
            mode=mode,
            manifest_sm=manifest_sm,
            mount_table_reader=mount_table_reader,
            fd_mount_id_reader=fd_mount_id_reader,
            stat_fn=stat_fn,
        )

        current_gate = "gate_4c"
        _recheck_source_fd_for_gate(
            norm_src,
            src_fd,
            gate="gate_4c",
            expected_mount_id=src_mnt_id,
            fd_mount_id_reader=fd_mount_id_reader,
        )

        current_gate = "gate_3"
        actual_sha256 = _run_gate_3_export_log(
            norm_src,
            src_fd,
            src_st,
            src_mnt_id=src_mnt_id,
            mode=mode,
            manifest_ss=manifest_ss,
            keep_src_fd_on_admitted_escape=keep_src_fd_on_admitted_escape,
            fd_mount_id_reader=fd_mount_id_reader,
            mark_keep_src_fd=_mark_keep_src_fd,
        )

        current_gate = "final_gate"
        _recheck_source_fd_for_gate(
            norm_src,
            src_fd,
            gate="final_gate",
            expected_mount_id=src_mnt_id,
            fd_mount_id_reader=fd_mount_id_reader,
        )

        identity = SourceMountIdentity(
            fstype=entry.fstype,
            device=entry.device,
            canonical_device=canonical_device,
            mountpoint=mp_norm,
            source_root=norm_src,
            source_root_relative=source_root_relative,
            gmt_token=identity_gmt_token,
            export_log_sha256=actual_sha256,
        )
        proof = _issue_mount_proof(
            src_dev=src_st.st_dev,
            src_ino=src_st.st_ino,
            src_mnt_id=src_mnt_id,
            canonical_device=canonical_device,
            source_root_relative=source_root_relative,
            gmt_token=identity_gmt_token,
            verified_snapshot_against_mount=verified_snapshot,
            system_verified=_system_verified,
        )
        keep_src_fd = True
        return src_fd, identity, proof
    except MountProbeUnavailableError as exc:
        err = SourceBoundaryError(
            error_code="mount_table_unavailable",
            gate=current_gate,
            detail=str(exc),
        )
        err.__cause__ = exc
        _close_or_note(src_fd, err)
        raise err
    except BaseException as exc:
        if not keep_src_fd:
            _close_or_note(src_fd, exc)
        raise


def verify_source_boundary(
    src_abs_path: str,
    *,
    stg_fd: int,
    stg_abs_path: str,
    mode: Literal["baseline", "comparison"],
    manifest: Mapping[str, Any] | None = None,
    out_fd: int | None = None,
    out_abs_path: str | None = None,
    snapshot_gmt_token: str | None = None,
    keep_src_fd_on_admitted_escape: bool = False,
) -> tuple[int, SourceMountIdentity, SourceMountProof]:
    """Production source boundary verification (system probes only, system_verified=True)."""
    return _verify_source_boundary_core(
        src_abs_path,
        stg_fd=stg_fd,
        stg_abs_path=stg_abs_path,
        mode=mode,
        manifest=manifest,
        out_fd=out_fd,
        out_abs_path=out_abs_path,
        snapshot_gmt_token=snapshot_gmt_token,
        keep_src_fd_on_admitted_escape=keep_src_fd_on_admitted_escape,
        mount_table_reader=None,
        fd_mount_id_reader=None,
        stat_fn=None,
        fstatvfs_fn=None,
        _system_verified=True,
    )


def _verify_source_boundary_with_probes(
    src_abs_path: str,
    *,
    stg_fd: int,
    stg_abs_path: str,
    mode: Literal["baseline", "comparison"],
    manifest: Mapping[str, Any] | None = None,
    out_fd: int | None = None,
    out_abs_path: str | None = None,
    snapshot_gmt_token: str | None = None,
    keep_src_fd_on_admitted_escape: bool = False,
    mount_table_reader: Callable[[], Sequence[MountEntry] | str] | None = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    stat_fn: Callable[[str], os.stat_result] | None = None,
    fstatvfs_fn: Callable[[int], Any] | None = None,
) -> tuple[int, SourceMountIdentity, SourceMountProof]:
    """Test-only probe-injectable entrypoint (issues system_verified=False proofs)."""
    return _verify_source_boundary_core(
        src_abs_path,
        stg_fd=stg_fd,
        stg_abs_path=stg_abs_path,
        mode=mode,
        manifest=manifest,
        out_fd=out_fd,
        out_abs_path=out_abs_path,
        snapshot_gmt_token=snapshot_gmt_token,
        keep_src_fd_on_admitted_escape=keep_src_fd_on_admitted_escape,
        mount_table_reader=mount_table_reader,
        fd_mount_id_reader=fd_mount_id_reader,
        stat_fn=stat_fn,
        fstatvfs_fn=fstatvfs_fn,
        _system_verified=False,
    )
