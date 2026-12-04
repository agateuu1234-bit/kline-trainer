# backend/publish_import.py
"""Transactional, zero-overwrite, idempotent Publish Bundle importer.

Guarantees:
- Host ``--target-dir`` stores single-layer ``<stock_code>_<start_datetime>.zip``
  files matching PostgreSQL ``ck_training_sets_file_path_relative`` and
  ``app.routes.download_training_set``.
- Full ZIP / SQLite / iOS semantics validation under ``B2_GENERATION_LOCK_KEY``
  BEFORE placing final files or inserting DB rows.
- Zero-overwrite placement via ``os.link`` distinguishing ``newly_created_files``
  from ``adopted_orphans``.
- Rollback removes ONLY ``newly_created_files``; unknown ``COMMIT`` outcomes
  reconcile under ``B2_GENERATION_LOCK_KEY`` over ``new_items``.
"""
from __future__ import annotations

import argparse
import asyncio
from collections.abc import Awaitable, Callable
from contextlib import ExitStack, suppress
from dataclasses import dataclass
import gzip
import json
import os
from pathlib import Path
import re
import shutil
import stat
import sys
import tarfile
from typing import Any
from uuid import uuid4
import zlib

from generate_training_sets import B2_GENERATION_LOCK_KEY, SCHEMA_VERSION
from qmt_fsroot import (
    BoundaryError,
    CloseFd,
    LockDisciplineError,
    LockUnavailableError,
    PathDisciplineError,
    PathEscapeError,
    acquire_lock,
    assert_distinct_inodes,
    assert_no_path_overlap,
    close_fd_or_note,
    full_fsync,
    normalize_abs_path,
    open_regular_probe,
    open_root,
    open_under,
    write_all,
)
from qmt_pilot_db import CONTRACT_VERSION
from training_set_validate import (
    MANIFEST_FILENAME,
    MANIFEST_FORMAT_VERSION,
    MAX_BUNDLE_MEMBERS,
    MAX_BUNDLE_TOTAL_BYTES,
    MAX_MANIFEST_BYTES,
    MAX_ZIP_BYTES,
    TAR_STREAM_OVERHEAD_BYTES,
    ExpectedTrainingSetSpec,
    TrainingSetValidationError,
    parse_zip_filename,
    validate_training_set_zip,
)

MANIFEST_VERSION = MANIFEST_FORMAT_VERSION
INCOMING_DIR_NAME = ".incoming"
IMPORT_LOCK_FILENAME = ".publish_import.lock"
_MAX_TAR_MEMBERS = MAX_BUNDLE_MEMBERS
_MAX_TAR_TOTAL_BYTES = MAX_BUNDLE_TOTAL_BYTES
_MAX_MANIFEST_BYTES = MAX_MANIFEST_BYTES
_TAR_STREAM_OVERHEAD_BYTES = TAR_STREAM_OVERHEAD_BYTES
_READ_CHUNK_BYTES = 64 * 1024
_TAR_BLOCK_SIZE = 512
_ZERO_TAR_BLOCK = b"\x00" * _TAR_BLOCK_SIZE
_BUNDLE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", re.ASCII)
_SHA256_RE = re.compile(r"^[0-9a-f]{64}$", re.ASCII)
_CRC32_RE = re.compile(r"^[0-9a-f]{8}$", re.ASCII)

_SELECT_DB_IDENTITY_SQL = """
SELECT
    (SELECT system_identifier::text FROM pg_catalog.pg_control_system())
    || ':' || (SELECT timeline_id::text FROM pg_catalog.pg_control_checkpoint())
    || ':' || pg_catalog.current_database()
    || ':' || (
        SELECT oid::text
        FROM pg_catalog.pg_database
        WHERE datname = pg_catalog.current_database()
    )
    || ':' || ('public.training_sets'::regclass::oid)::text
    || ':' || pg_catalog.pg_postmaster_start_time()::text
"""

_SELECT_TX_PROOF_SQL = """
SELECT
    pg_catalog.pg_is_in_recovery() AS in_recovery,
    pg_catalog.pg_current_xact_id()::text AS tx_xid,
    CASE
        WHEN pg_catalog.pg_is_in_recovery() THEN NULL
        ELSE pg_catalog.pg_current_wal_lsn()::text
    END AS tx_lsn
"""

_SELECT_RECONCILE_AUTHORITY_SQL = """
SELECT
    pg_catalog.pg_is_in_recovery() AS in_recovery,
    CASE
        WHEN pg_catalog.pg_is_in_recovery() THEN NULL
        ELSE pg_catalog.pg_current_wal_lsn()::text
    END AS current_lsn,
    pg_catalog.pg_xact_status(($1::text)::xid8) AS xact_status
"""

_SELECT_SESSION_LOCK_HELD_SQL = """
SELECT EXISTS(
    SELECT 1
    FROM pg_catalog.pg_locks
    WHERE pid = pg_catalog.pg_backend_pid()
      AND database = (
          SELECT oid FROM pg_catalog.pg_database
          WHERE datname = pg_catalog.current_database()
      )
      AND locktype = 'advisory'
      AND objsubid = 1
      AND classid::bigint = (($1::bigint >> 32) & 4294967295)
      AND objid::bigint = ($1::bigint & 4294967295)
      AND granted
)
"""

_SELECT_EXISTING_ROWS_SQL = """
SELECT stock_code, stock_name, start_datetime, end_datetime,
       schema_version, file_path, content_hash
FROM public.training_sets
WHERE stock_code = ANY($1::text[])
   OR file_path = ANY($2::text[])
"""

_SELECT_NEW_ITEMS_SQL = """
SELECT stock_code, stock_name, start_datetime, end_datetime,
       schema_version, file_path, content_hash
FROM public.training_sets
WHERE stock_code = ANY($1::text[])
"""

_INSERT_TRAINING_SET_SQL = """
INSERT INTO public.training_sets(
    stock_code, stock_name, start_datetime, end_datetime,
    schema_version, file_path, content_hash
)
VALUES($1, $2, $3, $4, $5, $6, $7)
"""


class PublishImportError(Exception):
    """Base error for fail-closed Publish Bundle import failures."""


class PublishConflictError(PublishImportError):
    """Existing DB row or target file conflicts with the bundle."""


class PublishLockBusyError(PublishImportError):
    """Session advisory lock B2_GENERATION_LOCK_KEY is held by another writer."""


class PublishUnknownCommitError(PublishImportError):
    """COMMIT outcome remained unknown after reconciliation; new files kept safely."""


@dataclass(frozen=True)
class ManifestItem:
    """Validated item metadata from ``publish_manifest.json``."""

    relative_path: str
    stock_code: str
    stock_name: str
    start_datetime: int
    end_datetime: int
    size_bytes: int
    sha256: str
    crc32: str

    def as_expected_spec(self) -> ExpectedTrainingSetSpec:
        return ExpectedTrainingSetSpec(
            relative_path=self.relative_path,
            stock_code=self.stock_code,
            stock_name=self.stock_name,
            start_datetime=self.start_datetime,
            end_datetime=self.end_datetime,
            size_bytes=self.size_bytes,
            sha256=self.sha256,
            crc32=self.crc32,
        )


@dataclass(frozen=True)
class PublishImportResult:
    """Summary of one ``import_publish_bundle`` execution."""

    bundle_id: str
    inserted: int
    replayed: int
    newly_created_files: tuple[str, ...]
    adopted_orphans: tuple[str, ...]
    reconciled_after_commit_error: bool = False


def _require_strict_int(raw: Any, label: str) -> int:
    if isinstance(raw, bool) or not isinstance(raw, int):
        raise PublishImportError(f"{label} 必须是整数，实得 {raw!r}")
    return raw


def _require_strict_str(raw: Any, label: str) -> str:
    if not isinstance(raw, str):
        raise PublishImportError(f"{label} 必须是字符串，实得 {raw!r}")
    return raw


def _parse_manifest_item(idx: int, entry: Any) -> ManifestItem:
    if not isinstance(entry, dict):
        raise PublishImportError(f"manifest.items[{idx}] 必须是对象")
    try:
        rel_path = _require_strict_str(
            entry["relative_path"], f"manifest.items[{idx}].relative_path"
        )
        code_from_name, start_from_name = parse_zip_filename(rel_path)
        stock_code = _require_strict_str(
            entry["stock_code"], f"manifest.items[{idx}].stock_code"
        )
        stock_name = _require_strict_str(
            entry["stock_name"], f"manifest.items[{idx}].stock_name"
        )
        start_dt = _require_strict_int(
            entry["start_datetime"], f"manifest.items[{idx}].start_datetime"
        )
        end_dt = _require_strict_int(
            entry["end_datetime"], f"manifest.items[{idx}].end_datetime"
        )
        schema_ver = _require_strict_int(
            entry["schema_version"], f"manifest.items[{idx}].schema_version"
        )
        size_bytes = _require_strict_int(
            entry["bytes"], f"manifest.items[{idx}].bytes"
        )
        sha256_hex = _require_strict_str(entry["sha256"], f"manifest.items[{idx}].sha256")
        crc_hex = _require_strict_str(
            entry["content_hash"], f"manifest.items[{idx}].content_hash"
        )
    except (KeyError, TrainingSetValidationError) as exc:
        raise PublishImportError(f"manifest.items[{idx}] 字段非法: {exc}") from exc

    if schema_ver != SCHEMA_VERSION:
        raise PublishImportError(
            f"manifest.items[{idx}].schema_version={schema_ver} != {SCHEMA_VERSION}"
        )
    if _SHA256_RE.fullmatch(sha256_hex) is None or _CRC32_RE.fullmatch(crc_hex) is None:
        raise PublishImportError(f"manifest.items[{idx}] sha256 或 content_hash 格式非法")
    if (stock_code, start_dt) != (code_from_name, start_from_name):
        raise PublishImportError(
            f"manifest.items[{idx}] 元数据与文件名 {rel_path!r} 不一致"
        )
    if not stock_name or end_dt < start_dt or not (0 < size_bytes <= MAX_ZIP_BYTES):
        raise PublishImportError(f"manifest.items[{idx}] 数值边界非法")
    return ManifestItem(
        relative_path=rel_path,
        stock_code=stock_code,
        stock_name=stock_name,
        start_datetime=start_dt,
        end_datetime=end_dt,
        size_bytes=size_bytes,
        sha256=sha256_hex,
        crc32=crc_hex,
    )


def _validate_manifest_header(raw_obj: Any) -> tuple[str, list[Any]]:
    if not isinstance(raw_obj, dict):
        raise PublishImportError("publish_manifest.json 顶层必须是 JSON 对象")
    format_ver = _require_strict_int(raw_obj.get("format_version"), "format_version")
    if format_ver != MANIFEST_FORMAT_VERSION:
        raise PublishImportError(
            f"format_version 不匹配: 期望 {MANIFEST_FORMAT_VERSION}，实得 {format_ver!r}"
        )
    if raw_obj.get("contract_version") != CONTRACT_VERSION:
        raise PublishImportError(
            f"contract_version 不匹配: 期望 {CONTRACT_VERSION!r}，"
            f"实得 {raw_obj.get('contract_version')!r}"
        )
    if _require_strict_int(raw_obj.get("schema_version"), "schema_version") != SCHEMA_VERSION:
        raise PublishImportError("schema_version 不匹配")
    bundle_id = raw_obj.get("bundle_id")
    if not isinstance(bundle_id, str) or _BUNDLE_ID_RE.fullmatch(bundle_id) is None:
        raise PublishImportError(f"非法 bundle_id: {bundle_id!r}")
    created_at = raw_obj.get("created_at")
    if not isinstance(created_at, str) or not created_at.strip():
        raise PublishImportError(f"非法 created_at: {created_at!r}")
    raw_items = raw_obj.get("items")
    if not isinstance(raw_items, list) or not raw_items:
        raise PublishImportError("manifest items 必须是非空数组")
    if len(raw_items) > MAX_BUNDLE_MEMBERS - 1:
        raise PublishImportError(
            f"manifest items 数量 ({len(raw_items)}) 超过上限 ({MAX_BUNDLE_MEMBERS - 1})"
        )
    return bundle_id, raw_items


def _validate_manifest_dict(raw_obj: Any) -> tuple[str, list[ManifestItem]]:
    bundle_id, raw_items = _validate_manifest_header(raw_obj)
    items: list[ManifestItem] = []
    seen_paths: set[str] = set()
    prev_key: tuple[str, int] | None = None
    total_bytes = 0
    for idx, entry in enumerate(raw_items):
        item = _parse_manifest_item(idx, entry)
        key = (item.stock_code, item.start_datetime)
        if item.relative_path in seen_paths:
            raise PublishImportError(f"manifest 存在重复条目: {item.relative_path!r}")
        if prev_key is not None and key <= prev_key:
            raise PublishImportError(
                "manifest items 未按 (stock_code, start_datetime) 严格升序排列: "
                f"{prev_key!r} -> {key!r}"
            )
        prev_key = key
        seen_paths.add(item.relative_path)
        total_bytes += item.size_bytes
        if total_bytes > MAX_BUNDLE_TOTAL_BYTES:
            raise PublishImportError(
                f"manifest 总字节数超限: {total_bytes} > {MAX_BUNDLE_TOTAL_BYTES}"
            )
        items.append(item)
    return bundle_id, items


def _ensure_incoming_subdir(target_fd: int) -> tuple[int, str]:
    with suppress(FileExistsError):
        os.mkdir(INCOMING_DIR_NAME, 0o700, dir_fd=target_fd)
    try:
        incoming_fd = os.open(
            INCOMING_DIR_NAME,
            os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
            dir_fd=target_fd,
        )
    except OSError as exc:
        raise PublishImportError(f"无法安全打开 {INCOMING_DIR_NAME} 目录: {exc}") from exc

    stage_name = f"stage-{os.getpid()}-{uuid4().hex[:10]}"
    try:
        os.mkdir(stage_name, 0o700, dir_fd=incoming_fd)
        stage_fd = os.open(
            stage_name,
            os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
            dir_fd=incoming_fd,
        )
        return stage_fd, stage_name
    except OSError as exc:
        raise PublishImportError(f"无法创建临时解包目录 {stage_name}: {exc}") from exc
    finally:
        close_fd_or_note(incoming_fd, None)


def _validate_tar_member_name(raw_name: str) -> str:
    if (
        not raw_name
        or "/" in raw_name
        or "\\" in raw_name
        or raw_name in (".", "..")
        or "\x00" in raw_name
    ):
        raise PublishImportError(f"tar 归档包含非法路径条目 {raw_name!r}")
    if raw_name != MANIFEST_FILENAME:
        try:
            parse_zip_filename(raw_name)
        except TrainingSetValidationError as exc:
            raise PublishImportError(f"tar 包含非允许成员 {raw_name!r}: {exc}") from exc
    return raw_name


def _max_tar_stream_bytes() -> int:
    return _MAX_TAR_TOTAL_BYTES + _TAR_STREAM_OVERHEAD_BYTES


class _BoundedReadStream:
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
            raise PublishImportError(
                f"tar 解压流字节数超过上限 {self._max_bytes}"
            )
        return chunk


def _read_exact(stream: _BoundedReadStream, n: int, label: str) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = stream.read(min(_READ_CHUNK_BYTES, n - len(buf)))
        if not chunk:
            raise PublishImportError(f"{label} 提前截断 (期望 {n} 字节，实得 {len(buf)})")
        buf.extend(chunk)
    return bytes(buf)


def _try_read_tar_header_block(stream: _BoundedReadStream) -> bytes:
    buf = bytearray()
    while len(buf) < _TAR_BLOCK_SIZE:
        chunk = stream.read(_TAR_BLOCK_SIZE - len(buf))
        if not chunk:
            if not buf:
                return b""
            raise PublishImportError(f"tar 头部 block 截断 (仅 {len(buf)} 字节)")
        buf.extend(chunk)
    return bytes(buf)


def _drain_tar_eof_and_gzip(stream: _BoundedReadStream) -> None:
    eof2 = _read_exact(stream, _TAR_BLOCK_SIZE, "tar EOF 终止块")
    if eof2 != _ZERO_TAR_BLOCK:
        raise PublishImportError("tar 第二 EOF 终止块非全零")
    while chunk := stream.read(_READ_CHUNK_BYTES):
        if any(chunk):
            raise PublishImportError("tar EOF 终止块后存在非零脏数据")


def _parse_ustar_header(
    header: bytes, count: int, seen_names: set[str], declared_total: int
) -> tuple[str, int, int, int]:
    member = tarfile.TarInfo.frombuf(header, encoding="utf-8", errors="strict")
    if count > _MAX_TAR_MEMBERS:
        raise PublishImportError(f"tar 成员数超过上限 {_MAX_TAR_MEMBERS}")
    if member.type not in (tarfile.REGTYPE, tarfile.AREGTYPE):
        raise PublishImportError(
            f"tar 成员 {member.name!r} 非普通文件/类型非法 ({member.type!r}，仅允许 USTAR 普通文件)"
        )
    name = _validate_tar_member_name(member.name)
    if name in seen_names:
        raise PublishImportError(f"tar 存在重复成员 {name!r}")
    seen_names.add(name)
    cap = _MAX_MANIFEST_BYTES if name == MANIFEST_FILENAME else MAX_ZIP_BYTES
    if member.size < 0 or member.size > cap:
        raise PublishImportError(f"tar 成员 {name!r} 声明体积越界: {member.size}")
    next_declared = declared_total + member.size
    if next_declared > _MAX_TAR_TOTAL_BYTES:
        raise PublishImportError(
            f"tar 声明总字节数超过上限 {_MAX_TAR_TOTAL_BYTES}: {next_declared}"
        )
    return name, member.size, cap, next_declared


def _discard_tar_padding(stream: _BoundedReadStream, size: int, name: str) -> None:
    pad = (-size) % _TAR_BLOCK_SIZE
    if pad:
        _read_exact(stream, pad, f"tar 成员 {name!r} 对齐填充")


def _read_exact_manifest(
    stream: _BoundedReadStream, size: int, cap: int, total_so_far: int
) -> tuple[bytes, int]:
    next_total = total_so_far + size
    if size > cap or next_total > _MAX_TAR_TOTAL_BYTES:
        raise PublishImportError("tar manifest 字节超限")
    data = _read_exact(stream, size, MANIFEST_FILENAME)
    _discard_tar_padding(stream, size, MANIFEST_FILENAME)
    return data, next_total


def _write_exact_tar_zip(
    stream: _BoundedReadStream,
    stage_fd: int,
    name: str,
    size: int,
    cap: int,
    total_so_far: int,
) -> int:
    next_total = total_so_far + size
    if size > cap or next_total > _MAX_TAR_TOTAL_BYTES:
        raise PublishImportError(f"tar 成员 {name!r} 解压超限")
    dst_fd = open_under(
        stage_fd, name, flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY, mode=0o600
    )
    remaining = size
    with CloseFd(dst_fd):
        while remaining > 0:
            chunk = _read_exact(stream, min(_READ_CHUNK_BYTES, remaining), name)
            write_all(dst_fd, chunk)
            remaining -= len(chunk)
        full_fsync(dst_fd)
    _discard_tar_padding(stream, size, name)
    return next_total


def _extract_tar_entries(
    stream: _BoundedReadStream, stage_fd: int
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
        name, size, cap, declared_total = _parse_ustar_header(
            header, count, seen_names, declared_total
        )
        if name == MANIFEST_FILENAME:
            manifest_bytes, total_extracted = _read_exact_manifest(
                stream, size, cap, total_extracted
            )
        else:
            total_extracted = _write_exact_tar_zip(
                stream, stage_fd, name, size, cap, total_extracted
            )
            extracted_zips.add(name)

    if manifest_bytes is None:
        raise PublishImportError(f"bundle 缺少 {MANIFEST_FILENAME}")
    return manifest_bytes, extracted_zips


def _stage_from_targz(norm_bundle: str, stage_fd: int) -> tuple[str, list[ManifestItem]]:
    bundle_path = Path(norm_bundle)
    try:
        parent_fd = open_root(normalize_abs_path(str(bundle_path.parent)), create_leaf=False)
    except (OSError, BoundaryError, PathDisciplineError, PathEscapeError) as exc:
        raise PublishImportError(f"无法打开 bundle 父目录: {exc}") from exc

    try:
        tar_fd, tar_st = open_regular_probe(
            parent_fd, bundle_path.name, flags=os.O_RDONLY
        )
        with CloseFd(tar_fd):
            if not stat.S_ISREG(tar_st.st_mode):
                raise PublishImportError(f"bundle {norm_bundle} 不是普通文件")
            stream_limit = _max_tar_stream_bytes()
            if tar_st.st_size > stream_limit:
                raise PublishImportError(
                    f"bundle 归档体积超过上限 {stream_limit}: {tar_st.st_size}"
                )
            with (
                os.fdopen(os.dup(tar_fd), "rb") as raw_stream,
                gzip.GzipFile(fileobj=raw_stream, mode="rb") as gz_stream,
            ):
                bounded_stream = _BoundedReadStream(gz_stream, stream_limit)
                manifest_bytes, extracted_zips = _extract_tar_entries(
                    bounded_stream, stage_fd
                )
    except PublishImportError:
        raise
    except (
        OSError,
        tarfile.TarError,
        UnicodeDecodeError,
        EOFError,
        zlib.error,
        BoundaryError,
        PathEscapeError,
    ) as exc:
        raise PublishImportError(f"读取或解包 .tar.gz 失败: {exc}") from exc
    finally:
        close_fd_or_note(parent_fd, None)

    try:
        manifest_obj = json.loads(manifest_bytes.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PublishImportError(f"{MANIFEST_FILENAME} JSON 无效: {exc}") from exc
    bundle_id, items = _validate_manifest_dict(manifest_obj)

    expected_zips = {item.relative_path for item in items}
    if extracted_zips != expected_zips:
        raise PublishImportError(
            f"tar 内容与 manifest 不一致: missing={sorted(expected_zips - extracted_zips)}, "
            f"extra={sorted(extracted_zips - expected_zips)}"
        )
    return bundle_id, items


def _scan_bundle_dir_names(bundle_fd: int) -> set[str]:
    names: set[str] = set()
    for count, entry in enumerate(os.scandir(bundle_fd), start=1):
        if count > _MAX_TAR_MEMBERS:
            raise PublishImportError(f"bundle 目录成员数超过上限 {_MAX_TAR_MEMBERS}")
        st = entry.stat(follow_symlinks=False)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            raise PublishImportError(
                f"bundle 目录包含非普通文件或符号链接: {entry.name!r}"
            )
        if st.st_nlink != 1:
            raise PublishImportError(
                f"bundle 目录拒绝硬链接成员 {entry.name!r} (st_nlink={st.st_nlink})"
            )
        names.add(entry.name)
    return names


def _read_manifest_under_bundle_fd(bundle_fd: int) -> bytes:
    src_fd, st = open_regular_probe(bundle_fd, MANIFEST_FILENAME, flags=os.O_RDONLY)
    with CloseFd(src_fd):
        if not stat.S_ISREG(st.st_mode):
            raise PublishImportError(f"{MANIFEST_FILENAME} 非普通文件")
        if st.st_nlink != 1:
            raise PublishImportError(
                f"拒绝硬链接 {MANIFEST_FILENAME} (st_nlink={st.st_nlink})"
            )
        if st.st_size > _MAX_MANIFEST_BYTES:
            raise PublishImportError(f"{MANIFEST_FILENAME} 体积超限: {st.st_size}")
        buf = bytearray()
        while chunk := os.read(src_fd, _READ_CHUNK_BYTES):
            if len(buf) + len(chunk) > _MAX_MANIFEST_BYTES:
                raise PublishImportError(f"{MANIFEST_FILENAME} 实际读取字节超限")
            buf.extend(chunk)
        return bytes(buf)


def _copy_dir_zip_bounded(
    bundle_fd: int, stage_fd: int, rel_path: str, total_so_far: int
) -> int:
    src_fd, st = open_regular_probe(bundle_fd, rel_path, flags=os.O_RDONLY)
    with CloseFd(src_fd):
        if not stat.S_ISREG(st.st_mode):
            raise PublishImportError(f"bundle 成员 {rel_path!r} 非普通文件")
        if st.st_nlink != 1:
            raise PublishImportError(
                f"bundle 拒绝硬链接成员 {rel_path!r} (st_nlink={st.st_nlink})"
            )
        if st.st_size > MAX_ZIP_BYTES:
            raise PublishImportError(f"bundle 成员 {rel_path!r} 体积超限: {st.st_size}")
        dst_fd = open_under(
            stage_fd,
            rel_path,
            flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY,
            mode=0o600,
        )
        member_total = 0
        total = total_so_far
        with CloseFd(dst_fd):
            while chunk := os.read(src_fd, _READ_CHUNK_BYTES):
                member_total += len(chunk)
                total += len(chunk)
                if member_total > MAX_ZIP_BYTES or total > _MAX_TAR_TOTAL_BYTES:
                    raise PublishImportError(f"bundle 成员 {rel_path!r} 拷贝字节超限")
                write_all(dst_fd, chunk)
            full_fsync(dst_fd)
        return total


def _stage_from_directory(
    norm_bundle: str, target_fd: int, stage_fd: int
) -> tuple[str, list[ManifestItem]]:
    try:
        bundle_fd = open_root(norm_bundle, create_leaf=False)
    except (OSError, BoundaryError, PathDisciplineError, PathEscapeError) as exc:
        raise PublishImportError(f"无法打开 bundle 目录 {norm_bundle}: {exc}") from exc

    try:
        assert_distinct_inodes({"bundle": bundle_fd, "target_dir": target_fd})
        names = _scan_bundle_dir_names(bundle_fd)
        if MANIFEST_FILENAME not in names:
            raise PublishImportError(f"bundle 目录缺少 {MANIFEST_FILENAME}")

        manifest_raw = _read_manifest_under_bundle_fd(bundle_fd)
        bundle_id, items = _validate_manifest_dict(json.loads(manifest_raw.decode("utf-8")))
        expected_zips = {item.relative_path for item in items}
        actual_zips = names - {MANIFEST_FILENAME}
        if actual_zips != expected_zips:
            missing = sorted(expected_zips - actual_zips)
            extra = sorted(actual_zips - expected_zips)
            raise PublishImportError(
                f"bundle 目录文件与 manifest 不一致: missing={missing}, extra={extra}"
            )

        total_staged = len(manifest_raw)
        if total_staged > _MAX_TAR_TOTAL_BYTES:
            raise PublishImportError("bundle 目录总字节数超限")
        for item in items:
            total_staged = _copy_dir_zip_bounded(
                bundle_fd, stage_fd, item.relative_path, total_staged
            )
        return bundle_id, items
    except PublishImportError:
        raise
    except (
        OSError,
        BoundaryError,
        PathEscapeError,
        TrainingSetValidationError,
        UnicodeDecodeError,
        json.JSONDecodeError,
    ) as exc:
        raise PublishImportError(f"读取目录 bundle 失败: {exc}") from exc
    finally:
        close_fd_or_note(bundle_fd, None)


def _validate_all_staged_zips(
    stage_path: Path, stage_fd: int, items: list[ManifestItem]
) -> None:
    for item in items:
        try:
            validate_training_set_zip(
                stage_path / item.relative_path,
                dir_fd=stage_fd,
                expected=item.as_expected_spec(),
            )
        except TrainingSetValidationError as exc:
            raise PublishImportError(
                f"bundle 成员 {item.relative_path!r} 未通过出货语义校验: {exc}"
            ) from exc


def _row_matches_item(row: Any, item: ManifestItem) -> bool:
    return (
        str(row["stock_code"]) == item.stock_code
        and str(row["stock_name"]) == item.stock_name
        and int(row["start_datetime"]) == item.start_datetime
        and int(row["end_datetime"]) == item.end_datetime
        and int(row["schema_version"]) == SCHEMA_VERSION
        and str(row["file_path"]) == item.relative_path
        and str(row["content_hash"]) == item.crc32
    )


def _validate_existing_replay_item(
    item: ManifestItem,
    existing_row: Any,
    path_owners: list[Any],
    target_path: Path,
    target_fd: int,
) -> None:
    key = (item.stock_code, item.start_datetime)
    if not _row_matches_item(existing_row, item) or len(path_owners) != 1:
        raise PublishConflictError(
            f"PG 已存在 {key!r} 但元数据或 file_path 归属冲突，拒绝覆盖"
        )
    owner = path_owners[0]
    if (str(owner["stock_code"]), int(owner["start_datetime"])) != key:
        raise PublishConflictError(
            f"file_path {item.relative_path!r} 被其他键占用，拒绝覆盖"
        )
    try:
        validate_training_set_zip(
            target_path / item.relative_path,
            dir_fd=target_fd,
            expected=item.as_expected_spec(),
        )
    except TrainingSetValidationError as exc:
        raise PublishConflictError(
            f"重放校验失败: {item.relative_path!r} 缺失或不一致: {exc}"
        ) from exc


async def _partition_replay_vs_new(
    conn: Any,
    *,
    items: list[ManifestItem],
    norm_target: str,
    target_fd: int,
) -> tuple[list[ManifestItem], list[ManifestItem]]:
    stock_codes = sorted({item.stock_code for item in items})
    rel_paths = [item.relative_path for item in items]
    rows = await conn.fetch(_SELECT_EXISTING_ROWS_SQL, stock_codes, rel_paths)
    by_key = {(str(r["stock_code"]), int(r["start_datetime"])): r for r in rows}
    by_path: dict[str, list[Any]] = {}
    for row in rows:
        by_path.setdefault(str(row["file_path"]), []).append(row)

    replay_items: list[ManifestItem] = []
    new_items: list[ManifestItem] = []
    target_path = Path(norm_target)

    for item in items:
        key = (item.stock_code, item.start_datetime)
        path_owners = by_path.get(item.relative_path, [])
        existing_row = by_key.get(key)
        if existing_row is not None:
            _validate_existing_replay_item(
                item, existing_row, path_owners, target_path, target_fd
            )
            replay_items.append(item)
            continue
        if path_owners:
            raise PublishConflictError(
                f"file_path {item.relative_path!r} 已被其他 training_sets 行占用，拒绝覆盖"
            )
        new_items.append(item)

    return replay_items, new_items


def _fsync_ancestor_chain(target_fd: int, rel_path: str) -> None:
    """Fsync parent directories of ``rel_path`` back up to ``target_fd``."""
    parts = [p for p in rel_path.split("/")[:-1] if p]
    if not parts:
        full_fsync(target_fd)
        return
    opened: list[int] = [target_fd]
    try:
        cur = target_fd
        for part in parts:
            nxt = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur)
            opened.append(nxt)
            cur = nxt
        for fd in reversed(opened):
            full_fsync(fd)
    finally:
        for fd in opened[1:]:
            close_fd_or_note(fd, None)


def _unlink_newly_created(target_fd: int, newly_created: list[str]) -> None:
    if not newly_created:
        return
    for rel_path in newly_created:
        with suppress(FileNotFoundError):
            os.unlink(rel_path, dir_fd=target_fd)
    full_fsync(target_fd)


def _place_single_item(
    *,
    target_path: Path,
    target_fd: int,
    stage_fd: int,
    item: ManifestItem,
    newly_created: list[str],
    adopted_orphans: list[str],
) -> None:
    try:
        os.link(
            item.relative_path,
            item.relative_path,
            src_dir_fd=stage_fd,
            dst_dir_fd=target_fd,
        )
        newly_created.append(item.relative_path)
    except FileExistsError as exists_exc:
        try:
            validate_training_set_zip(
                target_path / item.relative_path,
                dir_fd=target_fd,
                expected=item.as_expected_spec(),
            )
        except TrainingSetValidationError as val_exc:
            raise PublishConflictError(
                f"目标文件 {item.relative_path!r} 已存在且内容不匹配，拒绝覆盖: {val_exc}"
            ) from exists_exc
        adopted_orphans.append(item.relative_path)

    probe_fd, _ = open_regular_probe(target_fd, item.relative_path, flags=os.O_RDONLY)
    with CloseFd(probe_fd):
        full_fsync(probe_fd)
    _fsync_ancestor_chain(target_fd, item.relative_path)


def _place_new_files_zero_overwrite(
    *,
    norm_target: str,
    target_fd: int,
    stage_fd: int,
    new_items: list[ManifestItem],
    newly_created: list[str],
) -> list[str]:
    adopted_orphans: list[str] = []
    target_path = Path(norm_target)

    for item in new_items:
        _place_single_item(
            target_path=target_path,
            target_fd=target_fd,
            stage_fd=stage_fd,
            item=item,
            newly_created=newly_created,
            adopted_orphans=adopted_orphans,
        )
    return adopted_orphans


async def _acquire_session_lock(conn: Any) -> None:
    locked = bool(
        await conn.fetchval(
            "SELECT pg_catalog.pg_try_advisory_lock($1)", B2_GENERATION_LOCK_KEY
        )
    )
    if not locked:
        raise PublishLockBusyError("B2_GENERATION_LOCK_KEY 正被其他写入方持有")


async def _release_session_lock(conn: Any) -> None:
    await conn.fetchval(
        "SELECT pg_catalog.pg_advisory_unlock($1)", B2_GENERATION_LOCK_KEY
    )


async def _open_reconcile_conn(
    dsn: str | None, reconnect_factory: Callable[[], Awaitable[Any]] | None
) -> Any:
    if reconnect_factory is not None:
        return await reconnect_factory()
    if not dsn:
        raise RuntimeError("缺少用于对账重连的 DSN")
    import asyncpg

    return await asyncpg.connect(dsn)


def _count_committed_new_items(rows: list[Any], new_items: list[ManifestItem]) -> int:
    by_key = {(str(r["stock_code"]), int(r["start_datetime"])): r for r in rows}
    matched = 0
    for item in new_items:
        row = by_key.get((item.stock_code, item.start_datetime))
        if row is None:
            continue
        if not _row_matches_item(row, item):
            raise PublishUnknownCommitError(
                f"COMMIT 后对账发现 {item.stock_code}_{item.start_datetime} 元数据不匹配"
            )
        matched += 1
    return matched


def _assert_connection_idle(conn: Any) -> None:
    check = getattr(conn, "is_in_transaction", None)
    if callable(check) and check():
        raise PublishImportError(
            "数据库连接已处于未提交事务中，拒绝在嵌套保存点中执行发布导入"
        )


async def _fetch_db_identity(conn: Any) -> str:
    identity = await conn.fetchval(_SELECT_DB_IDENTITY_SQL)
    if not isinstance(identity, str) or not identity.strip():
        raise PublishImportError("无法获取目标 PostgreSQL 数据库身份标识")
    return identity


def _parse_pg_lsn(raw: Any) -> tuple[int, int]:
    if not isinstance(raw, str) or "/" not in raw:
        raise PublishImportError(f"无效 PostgreSQL WAL LSN: {raw!r}")
    hi_s, lo_s = raw.split("/", 1)
    try:
        return int(hi_s, 16), int(lo_s, 16)
    except ValueError as exc:
        raise PublishImportError(f"无效 PostgreSQL WAL LSN: {raw!r}") from exc


async def _capture_tx_proof(active_conn: Any) -> tuple[str, str]:
    row = await active_conn.fetchrow(_SELECT_TX_PROOF_SQL)
    if row is None or bool(row["in_recovery"]):
        raise PublishImportError("目标 PostgreSQL 处于恢复模式或无法采集事务证明")
    tx_xid = str(row["tx_xid"] or "").strip()
    tx_lsn = str(row["tx_lsn"] or "").strip()
    if not tx_xid:
        raise PublishImportError("无法获取当前写入事务 XID")
    _parse_pg_lsn(tx_lsn)
    return tx_xid, tx_lsn


async def _verify_reconcile_authority(
    recon_conn: Any,
    *,
    expected_db_identity: str,
    tx_xid: str,
    tx_lsn: str,
    newly_created_count: int,
) -> str:
    recon_identity = await _fetch_db_identity(recon_conn)
    if recon_identity != expected_db_identity:
        raise PublishUnknownCommitError(
            f"COMMIT 后对账连接目标数据库身份不匹配 "
            f"({recon_identity!r} != {expected_db_identity!r})；"
            f"已保留 {newly_created_count} 个新文件"
        )
    auth = await recon_conn.fetchrow(_SELECT_RECONCILE_AUTHORITY_SQL, tx_xid)
    if auth is None or bool(auth["in_recovery"]):
        raise PublishUnknownCommitError(
            f"COMMIT 后对账连接落在只读恢复备库（非主库）；"
            f"已保留 {newly_created_count} 个新文件"
        )
    if _parse_pg_lsn(auth["current_lsn"]) < _parse_pg_lsn(tx_lsn):
        raise PublishUnknownCommitError(
            f"COMMIT 后对账连接 WAL LSN 落后于原事务位置；"
            f"已保留 {newly_created_count} 个新文件"
        )
    xact_status = auth["xact_status"]
    if xact_status not in ("committed", "aborted"):
        raise PublishUnknownCommitError(
            f"COMMIT 后对账事务状态未决 ({xact_status!r})；"
            f"已保留 {newly_created_count} 个新文件"
        )
    return str(xact_status)


async def _reconcile_unknown_commit(
    *,
    commit_exc: BaseException,
    ctx: _ImportExecContext,
    new_items: list[ManifestItem],
    newly_created: list[str],
    tx_xid: str,
    tx_lsn: str,
) -> bool:
    """Verify whether COMMIT landed after an error on ``tx.commit()``."""
    recon_conn: Any = None
    locked = False
    try:
        try:
            recon_conn = await _open_reconcile_conn(
                ctx.resolved_dsn, ctx.reconnect_factory
            )
            _assert_connection_idle(recon_conn)
            xact_status = await _verify_reconcile_authority(
                recon_conn,
                expected_db_identity=ctx.db_identity,
                tx_xid=tx_xid,
                tx_lsn=tx_lsn,
                newly_created_count=len(newly_created),
            )
            await _acquire_session_lock(recon_conn)
            locked = True
            codes = sorted({item.stock_code for item in new_items})
            rows = await recon_conn.fetch(_SELECT_NEW_ITEMS_SQL, codes)
            matched = _count_committed_new_items(rows, new_items)
        except PublishUnknownCommitError:
            raise
        except Exception as recon_exc:
            raise PublishUnknownCommitError(
                f"COMMIT 失败 ({commit_exc}) 且对账失败 ({recon_exc})；"
                f"已保留 {len(newly_created)} 个新文件"
            ) from recon_exc

        if xact_status == "committed" and matched == len(new_items):
            return True
        if xact_status == "aborted" and matched == 0:
            _unlink_newly_created(ctx.target_fd, newly_created)
            raise commit_exc
        raise PublishUnknownCommitError(
            "COMMIT 对账状态冲突 "
            f"(xact_status={xact_status!r}, matched={matched}/{len(new_items)})；"
            "保留已落地文件以防破坏数据"
        )
    finally:
        if recon_conn is not None:
            if locked:
                with suppress(Exception):
                    await _release_session_lock(recon_conn)
            with suppress(Exception):
                await recon_conn.close()


def _cleanup_stage_dir(stage_dir_path: Path, incoming_root: Path) -> None:
    shutil.rmtree(stage_dir_path, ignore_errors=True)
    with suppress(OSError):
        incoming_root.rmdir()


async def _connect_import_db(dsn: str | None, injected_conn: Any) -> tuple[Any, bool]:
    if injected_conn is not None:
        _assert_connection_idle(injected_conn)
        return injected_conn, False
    if not dsn:
        raise PublishImportError("必须传入 --dsn 或设置 DATABASE_URL 才能导入发布包")
    import asyncpg

    conn = await asyncpg.connect(dsn)
    _assert_connection_idle(conn)
    return conn, True


@dataclass(frozen=True)
class _CommitDetails:
    replay_items: list[ManifestItem]
    new_items: list[ManifestItem]
    newly_created: list[str]
    adopted_orphans: list[str]
    tx_xid: str
    tx_lsn: str


class _CommitPhaseError(Exception):
    def __init__(self, original: BaseException, details: _CommitDetails) -> None:
        super().__init__(str(original))
        self.original = original
        self.details = details


async def _insert_all_new_items(
    active_conn: Any, new_items: list[ManifestItem]
) -> None:
    for item in new_items:
        await active_conn.execute(
            _INSERT_TRAINING_SET_SQL,
            item.stock_code,
            item.stock_name,
            item.start_datetime,
            item.end_datetime,
            SCHEMA_VERSION,
            item.relative_path,
            item.crc32,
        )


@dataclass(frozen=True)
class _ImportExecContext:
    bundle_id: str
    items: list[ManifestItem]
    norm_target: str
    target_fd: int
    stage_fd: int
    resolved_dsn: str | None
    owns_conn: bool
    reconnect_factory: Callable[[], Awaitable[Any]] | None
    db_identity: str


@dataclass
class _ConnState:
    locked: bool = False
    needs_close: bool = False


async def _rollback_and_confirm_lock_held(active_conn: Any, tx: Any) -> bool:
    try:
        await tx.rollback()
        return bool(
            await active_conn.fetchval(
                _SELECT_SESSION_LOCK_HELD_SQL, B2_GENERATION_LOCK_KEY
            )
        )
    except Exception:
        return False


async def _run_transactional_import(
    active_conn: Any, ctx: _ImportExecContext
) -> PublishImportResult:
    tx = active_conn.transaction()
    await tx.start()
    newly_created: list[str] = []
    try:
        replay_items, new_items = await _partition_replay_vs_new(
            active_conn,
            items=ctx.items,
            norm_target=ctx.norm_target,
            target_fd=ctx.target_fd,
        )
        if not new_items:
            await tx.rollback()
            return PublishImportResult(
                bundle_id=ctx.bundle_id,
                inserted=0,
                replayed=len(replay_items),
                newly_created_files=(),
                adopted_orphans=(),
            )
        adopted_orphans = _place_new_files_zero_overwrite(
            norm_target=ctx.norm_target,
            target_fd=ctx.target_fd,
            stage_fd=ctx.stage_fd,
            new_items=new_items,
            newly_created=newly_created,
        )
        await _insert_all_new_items(active_conn, new_items)
        tx_xid, tx_lsn = await _capture_tx_proof(active_conn)
    except BaseException:
        if newly_created:
            if await _rollback_and_confirm_lock_held(active_conn, tx):
                _unlink_newly_created(ctx.target_fd, newly_created)
        else:
            with suppress(Exception):
                await tx.rollback()
        raise

    try:
        await tx.commit()
    except BaseException as exc:
        raise _CommitPhaseError(
            exc,
            _CommitDetails(
                replay_items=replay_items,
                new_items=new_items,
                newly_created=newly_created,
                adopted_orphans=adopted_orphans,
                tx_xid=tx_xid,
                tx_lsn=tx_lsn,
            ),
        ) from exc

    return PublishImportResult(
        bundle_id=ctx.bundle_id,
        inserted=len(new_items),
        replayed=len(replay_items),
        newly_created_files=tuple(newly_created),
        adopted_orphans=tuple(adopted_orphans),
    )


async def _execute_locked_import(
    active_conn: Any, ctx: _ImportExecContext, conn_state: _ConnState
) -> PublishImportResult:
    """Run partition, placement, insert, and unknown-COMMIT reconciliation under lock."""
    try:
        return await _run_transactional_import(active_conn, ctx)
    except _CommitPhaseError as wrapper:
        conn_state.locked = False
        conn_state.needs_close = False
        with suppress(Exception):
            await _release_session_lock(active_conn)
        if ctx.owns_conn:
            with suppress(Exception):
                await active_conn.close()
        details = wrapper.details
        reconciled = await _reconcile_unknown_commit(
            commit_exc=wrapper.original,
            ctx=ctx,
            new_items=details.new_items,
            newly_created=details.newly_created,
            tx_xid=details.tx_xid,
            tx_lsn=details.tx_lsn,
        )
        return PublishImportResult(
            bundle_id=ctx.bundle_id,
            inserted=len(details.new_items),
            replayed=len(details.replay_items),
            newly_created_files=tuple(details.newly_created),
            adopted_orphans=tuple(details.adopted_orphans),
            reconciled_after_commit_error=reconciled,
        )


def _is_regular_bundle_file(norm_bundle: str) -> bool:
    try:
        st = os.lstat(norm_bundle)
    except OSError as exc:
        raise PublishImportError(f"无法访问 bundle {norm_bundle}: {exc}") from exc
    if stat.S_ISLNK(st.st_mode):
        raise PublishImportError(f"bundle 路径禁止为符号链接: {norm_bundle}")
    return stat.S_ISREG(st.st_mode)


def _acquire_target_import_lock(target_fd: int) -> int:
    try:
        return acquire_lock(
            target_fd, IMPORT_LOCK_FILENAME, exclusive=True, create=True
        )
    except LockUnavailableError as exc:
        raise PublishLockBusyError(
            f"目标目录发布锁 {IMPORT_LOCK_FILENAME!r} 正被其他导入进程持有"
        ) from exc
    except (LockDisciplineError, OSError) as exc:
        raise PublishImportError(
            f"无法获取目标目录发布锁 {IMPORT_LOCK_FILENAME!r}: {exc}"
        ) from exc


def _open_and_lock_target(stack: ExitStack, norm_target: str) -> int:
    try:
        target_fd = open_root(norm_target, create_leaf=False)
        stack.callback(close_fd_or_note, target_fd, None)
    except (OSError, BoundaryError, PathDisciplineError, PathEscapeError) as exc:
        raise PublishImportError(f"无法打开 target_dir {norm_target}: {exc}") from exc
    import_lock_fd = _acquire_target_import_lock(target_fd)
    stack.callback(close_fd_or_note, import_lock_fd, None)
    return target_fd


def _stage_bundle_under_target(
    stack: ExitStack, target_fd: int, norm_target: str, norm_bundle: str
) -> tuple[str, list[ManifestItem], int]:
    stage_fd, stage_name = _ensure_incoming_subdir(target_fd)
    incoming_root = Path(norm_target) / INCOMING_DIR_NAME
    stage_dir_path = incoming_root / stage_name
    stack.callback(_cleanup_stage_dir, stage_dir_path, incoming_root)
    stack.callback(close_fd_or_note, stage_fd, None)

    if _is_regular_bundle_file(norm_bundle):
        bundle_id, items = _stage_from_targz(norm_bundle, stage_fd)
    else:
        bundle_id, items = _stage_from_directory(norm_bundle, target_fd, stage_fd)
    _validate_all_staged_zips(stage_dir_path, stage_fd, items)
    return bundle_id, items, stage_fd


async def _finalize_import_conn(
    active_conn: Any, conn_state: _ConnState, pending: BaseException | None
) -> None:
    if conn_state.locked:
        with suppress(Exception):
            await _release_session_lock(active_conn)
    if conn_state.needs_close:
        try:
            await active_conn.close()
        except Exception as close_exc:
            if pending is None:
                raise
            pending.add_note(f"关闭数据库连接失败: {close_exc}")


async def import_publish_bundle(
    bundle_path: str | Path,
    target_dir: str | Path,
    *,
    dsn: str | None = None,
    conn: Any = None,
    reconnect_factory: Callable[[], Awaitable[Any]] | None = None,
) -> PublishImportResult:
    """Import an immutable Publish Bundle into PostgreSQL and host ``target_dir``."""
    try:
        norm_bundle = normalize_abs_path(str(bundle_path))
        norm_target = normalize_abs_path(str(target_dir))
        assert_no_path_overlap({"bundle": norm_bundle, "target_dir": norm_target})
    except (BoundaryError, PathDisciplineError) as exc:
        raise PublishImportError(f"路径边界校验失败: {exc}") from exc

    if conn is not None:
        _assert_connection_idle(conn)
        active_dsn = None
        reconcile_dsn = dsn
    else:
        active_dsn = dsn if dsn is not None else os.environ.get("DATABASE_URL")
        reconcile_dsn = active_dsn

    with ExitStack() as stack:
        target_fd = _open_and_lock_target(stack, norm_target)
        active_conn, owns_conn = await _connect_import_db(active_dsn, conn)
        conn_state = _ConnState(locked=False, needs_close=owns_conn)
        pending: BaseException | None = None
        try:
            await _acquire_session_lock(active_conn)
            conn_state.locked = True
            db_identity = await _fetch_db_identity(active_conn)
            bundle_id, items, stage_fd = _stage_bundle_under_target(
                stack, target_fd, norm_target, norm_bundle
            )
            ctx = _ImportExecContext(
                bundle_id=bundle_id,
                items=items,
                norm_target=norm_target,
                target_fd=target_fd,
                stage_fd=stage_fd,
                resolved_dsn=reconcile_dsn,
                owns_conn=owns_conn,
                reconnect_factory=reconnect_factory,
                db_identity=db_identity,
            )
            return await _execute_locked_import(active_conn, ctx, conn_state)
        except BaseException as exc:
            pending = exc
            raise
        finally:
            await _finalize_import_conn(active_conn, conn_state, pending)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="导入 Publish Bundle 到生产数据库与目标目录")
    parser.add_argument(
        "--bundle", required=True, help="Publish Bundle 路径（绝对路径，目录或 .tar.gz）"
    )
    parser.add_argument(
        "--target-dir", required=True, help="宿主机可写 TRAINING_SETS_DIR（绝对路径）"
    )
    parser.add_argument(
        "--dsn",
        default=None,
        help="目标 PostgreSQL DSN（默认读取 DATABASE_URL）",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)
    try:
        res = asyncio.run(
            import_publish_bundle(args.bundle, args.target_dir, dsn=args.dsn)
        )
    except PublishImportError as exc:
        print(f"导入失败: {exc}", file=sys.stderr)
        return 1
    print(
        f"imported bundle_id={res.bundle_id} inserted={res.inserted} "
        f"replayed={res.replayed} orphans_adopted={len(res.adopted_orphans)}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
