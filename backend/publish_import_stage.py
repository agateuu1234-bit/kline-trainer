# backend/publish_import_stage.py
"""Bounded USTAR ``.tar.gz`` and directory staging helpers for Publish Bundles."""
from __future__ import annotations

from contextlib import ExitStack, suppress
from dataclasses import dataclass
import gzip
import json
import os
from pathlib import Path
import shutil
import stat
import tarfile
from typing import Any
from uuid import uuid4
import zlib

from publish_manifest import (
    MANIFEST_FILENAME,
    READ_CHUNK_BYTES,
    ManifestItem,
    PublishImportError,
    PublishManifestError,
    parse_manifest_dict,
)
from qmt_fsroot import (
    BoundaryError,
    CloseFd,
    PathDisciplineError,
    PathEscapeError,
    assert_distinct_inodes,
    close_fd_or_note,
    full_fsync,
    normalize_abs_path,
    open_regular_probe,
    open_root,
    open_under,
    write_all,
)
from training_set_validate import (
    MAX_ZIP_BYTES,
    TrainingSetValidationError,
    parse_zip_filename,
    validate_training_set_zip,
)

INCOMING_DIR_NAME = ".incoming"
_TAR_BLOCK_SIZE = 512
_ZERO_TAR_BLOCK = b"\x00" * _TAR_BLOCK_SIZE


@dataclass(frozen=True)
class StageBudget:
    """Runtime-configurable staging size and member ceilings."""

    max_tar_members: int
    max_tar_total_bytes: int
    max_manifest_bytes: int
    tar_stream_overhead_bytes: int

    @property
    def max_tar_stream_bytes(self) -> int:
        return self.max_tar_total_bytes + self.tar_stream_overhead_bytes


@dataclass(frozen=True)
class _TarMemberSpec:
    name: str
    size: int
    cap: int


class BoundedReadStream:
    """Enforce a hard decompressed byte ceiling before tar header parsing."""

    def __init__(self, inner: Any, max_bytes: int) -> None:
        self._inner = inner
        self._max_bytes = max_bytes
        self._total = 0

    def read(self, size: int | None = -1) -> bytes:
        probe = (self._max_bytes - self._total) + 1
        to_read = probe if size is None or size < 0 else min(size, probe)
        chunk = self._inner.read(to_read)
        if not chunk:
            return b""
        self._total += len(chunk)
        if self._total > self._max_bytes:
            raise PublishImportError(f"tar 解压流字节数超过上限 {self._max_bytes}")
        return chunk


def ensure_incoming_subdir(target_fd: int) -> tuple[int, str]:
    """Create a private ``.incoming/stage-*`` directory under ``target_fd``."""
    with suppress(FileExistsError):
        os.mkdir(INCOMING_DIR_NAME, 0o700, dir_fd=target_fd)
    try:
        flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
        incoming_fd = os.open(INCOMING_DIR_NAME, flags, dir_fd=target_fd)
    except OSError as exc:
        raise PublishImportError(f"无法安全打开 {INCOMING_DIR_NAME} 目录: {exc}") from exc

    stage_name = f"stage-{os.getpid()}-{uuid4().hex[:10]}"
    with CloseFd(incoming_fd):
        try:
            os.mkdir(stage_name, 0o700, dir_fd=incoming_fd)
            stage_fd = os.open(
                stage_name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=incoming_fd
            )
            return stage_fd, stage_name
        except OSError as exc:
            raise PublishImportError(f"无法创建临时解包目录 {stage_name}: {exc}") from exc


def cleanup_stage_dir(stage_dir_path: Path, incoming_root: Path) -> None:
    """Remove temporary stage dir and prune ``.incoming`` if empty."""
    shutil.rmtree(stage_dir_path, ignore_errors=True)
    with suppress(OSError):
        incoming_root.rmdir()


def _validate_tar_member_name(raw_name: str) -> str:
    if (not raw_name or "/" in raw_name or "\\" in raw_name
            or raw_name in (".", "..") or "\x00" in raw_name):
        raise PublishImportError(f"tar 归档包含非法路径条目 {raw_name!r}")
    if raw_name != MANIFEST_FILENAME:
        try:
            parse_zip_filename(raw_name)
        except TrainingSetValidationError as exc:
            raise PublishImportError(f"tar 包含非允许成员 {raw_name!r}: {exc}") from exc
    return raw_name


def _read_exact(stream: BoundedReadStream, n: int, label: str) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = stream.read(min(READ_CHUNK_BYTES, n - len(buf)))
        if not chunk:
            raise PublishImportError(f"{label} 提前截断 (期望 {n} 字节，实得 {len(buf)})")
        buf.extend(chunk)
    return bytes(buf)


def _try_read_tar_header_block(stream: BoundedReadStream) -> bytes:
    buf = bytearray()
    while len(buf) < _TAR_BLOCK_SIZE:
        chunk = stream.read(_TAR_BLOCK_SIZE - len(buf))
        if not chunk:
            if not buf:
                return b""
            raise PublishImportError(f"tar 头部 block 截断 (仅 {len(buf)} 字节)")
        buf.extend(chunk)
    return bytes(buf)


def _drain_tar_eof_and_gzip(stream: BoundedReadStream) -> None:
    eof2 = _read_exact(stream, _TAR_BLOCK_SIZE, "tar EOF 终止块")
    if eof2 != _ZERO_TAR_BLOCK:
        raise PublishImportError("tar 第二 EOF 终止块非全零")
    while chunk := stream.read(READ_CHUNK_BYTES):
        if any(chunk):
            raise PublishImportError("tar EOF 终止块后存在非零脏数据")


def _parse_ustar_header(
    header: bytes, count: int, seen_names: set[str], declared_total: int, budget: StageBudget
) -> tuple[_TarMemberSpec, int]:
    member = tarfile.TarInfo.frombuf(header, encoding="utf-8", errors="strict")
    if count > budget.max_tar_members:
        raise PublishImportError(f"tar 成员数超过上限 {budget.max_tar_members}")
    if member.type not in (tarfile.REGTYPE, tarfile.AREGTYPE):
        raise PublishImportError(
            f"tar 成员 {member.name!r} 非普通文件/类型非法 "
            f"({member.type!r}，仅允许 USTAR 普通文件)"
        )
    name = _validate_tar_member_name(member.name)
    if name in seen_names:
        raise PublishImportError(f"tar 存在重复成员 {name!r}")
    seen_names.add(name)
    cap = budget.max_manifest_bytes if name == MANIFEST_FILENAME else MAX_ZIP_BYTES
    if member.size < 0 or member.size > cap:
        raise PublishImportError(f"tar 成员 {name!r} 声明体积越界: {member.size}")
    next_declared = declared_total + member.size
    if next_declared > budget.max_tar_total_bytes:
        raise PublishImportError(
            f"tar 声明总字节数超过上限 {budget.max_tar_total_bytes}: {next_declared}"
        )
    return _TarMemberSpec(name=name, size=member.size, cap=cap), next_declared


def _discard_tar_padding(stream: BoundedReadStream, size: int, name: str) -> None:
    pad = (-size) % _TAR_BLOCK_SIZE
    if pad:
        _read_exact(stream, pad, f"tar 成员 {name!r} 对齐填充")


def _read_exact_manifest(
    stream: BoundedReadStream, spec: _TarMemberSpec, total_so_far: int, budget: StageBudget
) -> tuple[bytes, int]:
    next_total = total_so_far + spec.size
    if spec.size > spec.cap or next_total > budget.max_tar_total_bytes:
        raise PublishImportError("tar manifest 字节超限")
    data = _read_exact(stream, spec.size, MANIFEST_FILENAME)
    _discard_tar_padding(stream, spec.size, MANIFEST_FILENAME)
    return data, next_total


def _write_exact_tar_zip(
    stream: BoundedReadStream,
    stage_fd: int,
    spec: _TarMemberSpec,
    total_so_far: int,
    budget: StageBudget,
) -> int:
    next_total = total_so_far + spec.size
    if spec.size > spec.cap or next_total > budget.max_tar_total_bytes:
        raise PublishImportError(f"tar 成员 {spec.name!r} 解压超限")
    dst_fd = open_under(
        stage_fd, spec.name, flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY, mode=0o600
    )
    remaining = spec.size
    with CloseFd(dst_fd):
        while remaining > 0:
            chunk = _read_exact(stream, min(READ_CHUNK_BYTES, remaining), spec.name)
            write_all(dst_fd, chunk)
            remaining -= len(chunk)
        full_fsync(dst_fd)
    _discard_tar_padding(stream, spec.size, spec.name)
    return next_total


def _extract_tar_entries(
    stream: BoundedReadStream, stage_fd: int, budget: StageBudget
) -> tuple[bytes, set[str]]:
    extracted_zips: set[str] = set()
    manifest_bytes: bytes | None = None
    total_extracted = 0
    declared_total = 0
    seen_names: set[str] = set()
    count = 0

    while True:
        header = _try_read_tar_header_block(stream)
        if not header:
            raise PublishImportError("tar 归档缺少 EOF 终止块")
        if header == _ZERO_TAR_BLOCK:
            _drain_tar_eof_and_gzip(stream)
            break
        count += 1
        spec, declared_total = _parse_ustar_header(
            header, count, seen_names, declared_total, budget
        )
        if spec.name == MANIFEST_FILENAME:
            manifest_bytes, total_extracted = _read_exact_manifest(
                stream, spec, total_extracted, budget
            )
        else:
            total_extracted = _write_exact_tar_zip(
                stream, stage_fd, spec, total_extracted, budget
            )
            extracted_zips.add(spec.name)

    if manifest_bytes is None:
        raise PublishImportError(f"bundle 缺少 {MANIFEST_FILENAME}")
    return manifest_bytes, extracted_zips


def _parse_and_check_manifest(
    manifest_raw: bytes, actual_zips: set[str], budget: StageBudget, source_label: str
) -> tuple[str, list[ManifestItem]]:
    try:
        manifest_obj = json.loads(manifest_raw.decode("utf-8"))
        bundle_id, items = parse_manifest_dict(
            manifest_obj, max_bundle_members=budget.max_tar_members,
            max_bundle_total_bytes=budget.max_tar_total_bytes,
        )
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PublishImportError(f"{MANIFEST_FILENAME} JSON 无效: {exc}") from exc
    except PublishManifestError as exc:
        raise PublishImportError(str(exc)) from exc

    expected_zips = {item.relative_path for item in items}
    if actual_zips != expected_zips:
        raise PublishImportError(
            f"{source_label}与 manifest 不一致: "
            f"missing={sorted(expected_zips - actual_zips)}, "
            f"extra={sorted(actual_zips - expected_zips)}"
        )
    return bundle_id, items


def _read_targz_in_parent(
    parent_fd: int, bundle_name: str, norm_bundle: str, stage_fd: int, budget: StageBudget
) -> tuple[bytes, set[str]]:
    tar_fd, tar_st = open_regular_probe(parent_fd, bundle_name, flags=os.O_RDONLY)
    with CloseFd(tar_fd):
        if not stat.S_ISREG(tar_st.st_mode):
            raise PublishImportError(f"bundle {norm_bundle} 不是普通文件")
        stream_limit = budget.max_tar_stream_bytes
        if tar_st.st_size > stream_limit:
            raise PublishImportError(
                f"bundle 归档体积超过上限 {stream_limit}: {tar_st.st_size}"
            )
        with (
            os.fdopen(os.dup(tar_fd), "rb") as raw_stream,
            gzip.GzipFile(fileobj=raw_stream, mode="rb") as gz_stream,
        ):
            bounded_stream = BoundedReadStream(gz_stream, stream_limit)
            return _extract_tar_entries(bounded_stream, stage_fd, budget)


def _stage_from_targz(
    norm_bundle: str, stage_fd: int, budget: StageBudget
) -> tuple[str, list[ManifestItem]]:
    bundle_path = Path(norm_bundle)
    try:
        parent_fd = open_root(normalize_abs_path(str(bundle_path.parent)), create_leaf=False)
    except (OSError, BoundaryError, PathDisciplineError, PathEscapeError) as exc:
        raise PublishImportError(f"无法打开 bundle 父目录: {exc}") from exc

    with CloseFd(parent_fd):
        try:
            manifest_bytes, extracted_zips = _read_targz_in_parent(
                parent_fd, bundle_path.name, norm_bundle, stage_fd, budget
            )
        except PublishImportError:
            raise
        except (OSError, tarfile.TarError, UnicodeDecodeError, EOFError,
                zlib.error, BoundaryError, PathEscapeError) as exc:
            raise PublishImportError(f"读取或解包 .tar.gz 失败: {exc}") from exc

    return _parse_and_check_manifest(manifest_bytes, extracted_zips, budget, "tar 内容")


def _scan_bundle_dir_names(bundle_fd: int, budget: StageBudget) -> set[str]:
    names: set[str] = set()
    for count, entry in enumerate(os.scandir(bundle_fd), start=1):
        if count > budget.max_tar_members:
            raise PublishImportError(f"bundle 目录成员数超过上限 {budget.max_tar_members}")
        st = entry.stat(follow_symlinks=False)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            raise PublishImportError(f"bundle 目录包含非普通文件或符号链接: {entry.name!r}")
        if st.st_nlink != 1:
            raise PublishImportError(
                f"bundle 目录拒绝硬链接成员 {entry.name!r} (st_nlink={st.st_nlink})"
            )
        names.add(entry.name)
    return names


def _open_unlinked_regular_bundle_file(
    bundle_fd: int, name: str, *, max_bytes: int, label: str
) -> tuple[int, os.stat_result]:
    src_fd, st = open_regular_probe(bundle_fd, name, flags=os.O_RDONLY)
    try:
        if not stat.S_ISREG(st.st_mode):
            raise PublishImportError(f"{label} 非普通文件")
        if st.st_nlink != 1:
            raise PublishImportError(f"拒绝硬链接 {label} (st_nlink={st.st_nlink})")
        if st.st_size > max_bytes:
            raise PublishImportError(f"{label} 体积超限: {st.st_size}")
    except BaseException as exc:
        close_fd_or_note(src_fd, exc)
        raise
    return src_fd, st


def _read_manifest_under_bundle_fd(bundle_fd: int, budget: StageBudget) -> bytes:
    src_fd, _ = _open_unlinked_regular_bundle_file(
        bundle_fd, MANIFEST_FILENAME, max_bytes=budget.max_manifest_bytes, label=MANIFEST_FILENAME
    )
    with CloseFd(src_fd):
        buf = bytearray()
        while chunk := os.read(src_fd, READ_CHUNK_BYTES):
            if len(buf) + len(chunk) > budget.max_manifest_bytes:
                raise PublishImportError(f"{MANIFEST_FILENAME} 实际读取字节超限")
            buf.extend(chunk)
        return bytes(buf)


def _stream_fd_to_stage(
    src_fd: int, dst_fd: int, rel_path: str, total_so_far: int, budget: StageBudget
) -> int:
    member_total = 0
    total = total_so_far
    while chunk := os.read(src_fd, READ_CHUNK_BYTES):
        member_total += len(chunk)
        total += len(chunk)
        if member_total > MAX_ZIP_BYTES or total > budget.max_tar_total_bytes:
            raise PublishImportError(f"bundle 成员 {rel_path!r} 拷贝字节超限")
        write_all(dst_fd, chunk)
    full_fsync(dst_fd)
    return total


def _copy_dir_zip_bounded(
    bundle_fd: int, stage_fd: int, rel_path: str, total_so_far: int, budget: StageBudget
) -> int:
    src_fd, _ = _open_unlinked_regular_bundle_file(
        bundle_fd, rel_path, max_bytes=MAX_ZIP_BYTES, label=f"bundle 成员 {rel_path!r}"
    )
    with CloseFd(src_fd):
        dst_fd = open_under(
            stage_fd, rel_path, flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY, mode=0o600
        )
        with CloseFd(dst_fd):
            return _stream_fd_to_stage(src_fd, dst_fd, rel_path, total_so_far, budget)


def _stage_from_directory(
    norm_bundle: str, target_fd: int, stage_fd: int, budget: StageBudget
) -> tuple[str, list[ManifestItem]]:
    try:
        bundle_fd = open_root(norm_bundle, create_leaf=False)
    except (OSError, BoundaryError, PathDisciplineError, PathEscapeError) as exc:
        raise PublishImportError(f"无法打开 bundle 目录 {norm_bundle}: {exc}") from exc

    with CloseFd(bundle_fd):
        try:
            assert_distinct_inodes({"bundle": bundle_fd, "target_dir": target_fd})
            names = _scan_bundle_dir_names(bundle_fd, budget)
            if MANIFEST_FILENAME not in names:
                raise PublishImportError(f"bundle 目录缺少 {MANIFEST_FILENAME}")

            manifest_raw = _read_manifest_under_bundle_fd(bundle_fd, budget)
            bundle_id, items = _parse_and_check_manifest(
                manifest_raw, names - {MANIFEST_FILENAME}, budget, "bundle 目录文件"
            )
            total_staged = len(manifest_raw)
            if total_staged > budget.max_tar_total_bytes:
                raise PublishImportError("bundle 目录总字节数超限")
            for item in items:
                total_staged = _copy_dir_zip_bounded(
                    bundle_fd, stage_fd, item.relative_path, total_staged, budget
                )
            return bundle_id, items
        except PublishImportError:
            raise
        except (OSError, BoundaryError, PathEscapeError, TrainingSetValidationError) as exc:
            raise PublishImportError(f"读取目录 bundle 失败: {exc}") from exc


def _validate_all_staged_zips(
    stage_path: Path, stage_fd: int, items: list[ManifestItem]
) -> None:
    for item in items:
        try:
            validate_training_set_zip(
                stage_path / item.relative_path, dir_fd=stage_fd, expected=item.as_expected_spec()
            )
        except TrainingSetValidationError as exc:
            raise PublishImportError(
                f"bundle 成员 {item.relative_path!r} 未通过出货语义校验: {exc}"
            ) from exc


def _is_regular_bundle_file(norm_bundle: str) -> bool:
    try:
        st = os.lstat(norm_bundle)
    except OSError as exc:
        raise PublishImportError(f"无法访问 bundle {norm_bundle}: {exc}") from exc
    if stat.S_ISLNK(st.st_mode):
        raise PublishImportError(f"bundle 路径禁止为符号链接: {norm_bundle}")
    return stat.S_ISREG(st.st_mode)


def stage_bundle_under_target(
    stack: ExitStack,
    target_fd: int,
    norm_target: str,
    norm_bundle: str,
    *,
    budget: StageBudget,
) -> tuple[str, list[ManifestItem], int]:
    """Unpack/copy bundle into ``.incoming``, validate manifest & every ZIP, return stage fd."""
    stage_fd, stage_name = ensure_incoming_subdir(target_fd)
    incoming_root = Path(norm_target) / INCOMING_DIR_NAME
    stage_dir_path = incoming_root / stage_name
    stack.callback(cleanup_stage_dir, stage_dir_path, incoming_root)
    stack.callback(close_fd_or_note, stage_fd, None)

    if _is_regular_bundle_file(norm_bundle):
        bundle_id, items = _stage_from_targz(norm_bundle, stage_fd, budget)
    else:
        bundle_id, items = _stage_from_directory(norm_bundle, target_fd, stage_fd, budget)
    _validate_all_staged_zips(stage_dir_path, stage_fd, items)
    return bundle_id, items, stage_fd
