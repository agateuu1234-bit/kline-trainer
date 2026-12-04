# backend/publish_export.py
"""Immutable Publish Bundle exporter (directory or ``.tar.gz``).

Validates that ``pilot_report.json`` is strictly ship-eligible
(``verdict == "SUCCESS"``, ``ship_eligible is True``, ``threshold_override is False``,
``source_verification == "full"``, ``contract_version == CONTRACT_VERSION``),
re-validates every training-set ZIP against full iOS semantics, and writes
``publish_manifest.json`` last.
"""
from __future__ import annotations

import argparse
from contextlib import ExitStack, suppress
from dataclasses import dataclass
from datetime import UTC, datetime
import fcntl
import gzip
import hashlib
import io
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

from generate_training_sets import SCHEMA_VERSION
from qmt_fsroot import (
    BoundaryError,
    CloseFd,
    DirectoryExistsError,
    NotARegularFileError,
    PathDisciplineError,
    PathEscapeError,
    assert_distinct_inodes,
    assert_no_path_overlap,
    atomic_write_bytes,
    close_fd_or_note,
    encode_json,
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
    PILOT_COMMIT_FILENAME,
    PILOT_LOCK_FILENAME,
    ExpectedTrainingSetSpec,
    TrainingSetValidationError,
    ValidatedTrainingSet,
    parse_zip_filename,
    read_regular_under_fd,
    validate_training_set_zip,
)

REPORT_FILENAME = "pilot_report.json"
MANIFEST_VERSION = MANIFEST_FORMAT_VERSION
_READ_CHUNK_BYTES = 64 * 1024
_BUNDLE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", re.ASCII)


class PublishExportError(Exception):
    """Raised when pilot output fails ship gating or export cannot commit safely."""


@dataclass(frozen=True)
class ExportResult:
    """Summary returned by ``export_publish_bundle``."""

    bundle_id: str
    out_path: str
    format: str
    item_count: int
    manifest: dict[str, Any]


def _default_bundle_id(report: dict[str, Any]) -> str:
    raw = str(report.get("run_id") or "").strip()
    candidate = f"bundle-{raw}" if raw else f"bundle-{uuid4().hex[:12]}"
    if _BUNDLE_ID_RE.fullmatch(candidate):
        return candidate
    return f"bundle-{uuid4().hex[:12]}"


def _validate_bundle_id(bundle_id: str) -> str:
    if not isinstance(bundle_id, str) or _BUNDLE_ID_RE.fullmatch(bundle_id) is None:
        raise PublishExportError(f"非法 bundle_id: {bundle_id!r}")
    return bundle_id


def _verify_pilot_commit_marker(
    pilot_fd: int, report: dict[str, Any], raw: bytes
) -> None:
    report_sha256 = hashlib.sha256(raw).hexdigest()
    try:
        commit_raw = read_regular_under_fd(
            pilot_fd, PILOT_COMMIT_FILENAME, max_bytes=64 * 1024, label="pilot_commit"
        )
        commit_obj = json.loads(commit_raw.decode("utf-8"))
    except (TrainingSetValidationError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PublishExportError(
            f"读取或解析 {PILOT_COMMIT_FILENAME} 失败（出货报告尚未完成落盘确认）: {exc}"
        ) from exc
    if (
        not isinstance(commit_obj, dict)
        or commit_obj.get("run_id") != report.get("run_id")
        or commit_obj.get("report_sha256") != report_sha256
    ):
        raise PublishExportError(
            f"{PILOT_COMMIT_FILENAME} 与 {REPORT_FILENAME} 不匹配，拒绝导出未定稿产物"
        )


def _load_and_gate_pilot_report(pilot_fd: int) -> dict[str, Any]:
    try:
        raw = read_regular_under_fd(
            pilot_fd, REPORT_FILENAME, max_bytes=16 * 1024 * 1024, label="pilot_report"
        )
        report = json.loads(raw.decode("utf-8"))
    except (TrainingSetValidationError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise PublishExportError(f"读取或解析 {REPORT_FILENAME} 失败: {exc}") from exc

    if not isinstance(report, dict):
        raise PublishExportError(f"{REPORT_FILENAME} 顶层必须是 JSON 对象")
    actual_cv = report.get("contract_version")
    if actual_cv != CONTRACT_VERSION:
        raise PublishExportError(
            f"contract_version 不匹配: 期望 {CONTRACT_VERSION!r}，实得 {actual_cv!r}"
        )
    if report.get("verdict") != "SUCCESS":
        raise PublishExportError(
            f"pilot verdict={report.get('verdict')!r}，仅 SUCCESS 允许导出 Publish Bundle"
        )
    if report.get("ship_eligible") is not True:
        raise PublishExportError("pilot report ship_eligible 必须为 true")
    if report.get("threshold_override") is not False:
        raise PublishExportError("存在 threshold_override 的非标准门槛产物禁止出货")
    if report.get("source_verification") != "full":
        raise PublishExportError(
            f"source_verification={report.get('source_verification')!r}，必须为 'full'"
        )
    items = report.get("items")
    if not isinstance(items, list) or not items:
        raise PublishExportError(f"{REPORT_FILENAME} items 必须为非空数组")
    _verify_pilot_commit_marker(pilot_fd, report, raw)
    return report


def _parse_report_item(idx: int, entry: Any) -> ExpectedTrainingSetSpec:
    if not isinstance(entry, dict):
        raise PublishExportError(f"items[{idx}] 必须是对象")
    rel_path = entry.get("relative_path")
    if not isinstance(rel_path, str):
        raise PublishExportError(f"items[{idx}].relative_path 缺失或非字符串")
    try:
        parse_zip_filename(rel_path)
        stock_code = str(entry["stock_code"])
        stock_name = str(entry["stock_name"])
        start_dt = int(entry["start_datetime"])
        end_dt = int(entry["end_datetime"])
        size_bytes = int(entry["size_bytes"])
        sha256_hex = str(entry["sha256"])
        crc_hex = str(entry["crc32"])
    except (KeyError, TypeError, ValueError, TrainingSetValidationError) as exc:
        raise PublishExportError(f"items[{idx}] 元数据非法: {exc}") from exc

    if size_bytes <= 0 or size_bytes > MAX_ZIP_BYTES:
        raise PublishExportError(f"items[{idx}] size_bytes 越界: {size_bytes}")
    return ExpectedTrainingSetSpec(
        relative_path=rel_path,
        stock_code=stock_code,
        stock_name=stock_name,
        start_datetime=start_dt,
        end_datetime=end_dt,
        size_bytes=size_bytes,
        sha256=sha256_hex,
        crc32=crc_hex,
    )


def _verify_all_items(
    pilot_dir: str, pilot_fd: int, raw_items: list[Any]
) -> list[ValidatedTrainingSet]:
    if len(raw_items) > MAX_BUNDLE_MEMBERS - 1:
        raise PublishExportError(
            f"items 数量 ({len(raw_items)}) 超过 bundle 成员上限 ({MAX_BUNDLE_MEMBERS - 1})"
        )
    seen_paths: set[str] = set()
    seen_keys: set[tuple[str, int]] = set()
    verified: list[ValidatedTrainingSet] = []
    total_bytes = 0

    for idx, entry in enumerate(raw_items):
        spec = _parse_report_item(idx, entry)
        assert spec.relative_path is not None
        assert spec.stock_code is not None
        assert spec.start_datetime is not None
        key = (spec.stock_code, spec.start_datetime)
        if spec.relative_path in seen_paths or key in seen_keys:
            raise PublishExportError(
                f"pilot_report 存在重复条目: {spec.relative_path!r} / {key!r}"
            )
        seen_paths.add(spec.relative_path)
        seen_keys.add(key)

        try:
            validated = validate_training_set_zip(
                Path(pilot_dir) / spec.relative_path,
                dir_fd=pilot_fd,
                expected=spec,
                return_bytes=False,
            )
            assert isinstance(validated, ValidatedTrainingSet)
        except TrainingSetValidationError as exc:
            raise PublishExportError(
                f"训练组 {spec.relative_path!r} 未通过出货校验: {exc}"
            ) from exc

        total_bytes += validated.size_bytes
        if total_bytes > MAX_BUNDLE_TOTAL_BYTES:
            raise PublishExportError(
                f"bundle 总字节数超限: {total_bytes} > {MAX_BUNDLE_TOTAL_BYTES}"
            )
        verified.append(validated)

    verified.sort(key=lambda v: (v.stock_code, v.start_datetime))
    return verified


def _build_manifest(
    *,
    bundle_id: str,
    verified: list[ValidatedTrainingSet],
) -> dict[str, Any]:
    return {
        "format_version": MANIFEST_FORMAT_VERSION,
        "contract_version": CONTRACT_VERSION,
        "schema_version": SCHEMA_VERSION,
        "bundle_id": bundle_id,
        "created_at": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "items": [
            {
                "stock_code": v.stock_code,
                "stock_name": v.stock_name,
                "start_datetime": v.start_datetime,
                "end_datetime": v.end_datetime,
                "schema_version": SCHEMA_VERSION,
                "content_hash": v.crc32,
                "relative_path": v.relative_path,
                "sha256": v.sha256,
                "bytes": v.size_bytes,
            }
            for v in verified
        ],
    }


class _VerifiedFdStream:
    """Bounded chunked reader verifying size, SHA-256, and CRC32 while streaming."""

    def __init__(self, pilot_fd: int, expected: ValidatedTrainingSet) -> None:
        self._expected = expected
        self._fd, st = open_regular_probe(
            pilot_fd, expected.relative_path, flags=os.O_RDONLY
        )
        self._closed = False
        try:
            if not stat.S_ISREG(st.st_mode):
                raise PublishExportError(f"{expected.relative_path!r} 非普通文件")
            if st.st_size != expected.size_bytes:
                raise PublishExportError(
                    f"{expected.relative_path!r} 导出期间体积变化: "
                    f"{st.st_size} != {expected.size_bytes}"
                )
        except BaseException:
            self.close()
            raise
        self._sha = hashlib.sha256()
        self._crc = 0
        self._read_bytes = 0

    def read(self, size: int = -1) -> bytes:
        to_read = _READ_CHUNK_BYTES if size < 0 else min(size, _READ_CHUNK_BYTES)
        if to_read == 0:
            return b""
        chunk = os.read(self._fd, to_read)
        if not chunk:
            return b""
        self._read_bytes += len(chunk)
        if self._read_bytes > self._expected.size_bytes:
            raise PublishExportError(
                f"{self._expected.relative_path!r} 导出流超出预期字节数"
            )
        self._sha.update(chunk)
        self._crc = zlib.crc32(chunk, self._crc)
        return chunk

    def verify_complete(self) -> None:
        if self._read_bytes != self._expected.size_bytes:
            raise PublishExportError(
                f"{self._expected.relative_path!r} 实际读取 {self._read_bytes} "
                f"!= 预期 {self._expected.size_bytes}"
            )
        if self._sha.hexdigest() != self._expected.sha256:
            raise PublishExportError(f"{self._expected.relative_path!r} 导出期间 SHA-256 变化")
        if f"{self._crc & 0xFFFFFFFF:08x}" != self._expected.crc32:
            raise PublishExportError(f"{self._expected.relative_path!r} 导出期间 CRC32 变化")

    def close(self) -> None:
        if not self._closed:
            self._closed = True
            close_fd_or_note(self._fd, None)

    def __enter__(self) -> _VerifiedFdStream:
        return self

    def __exit__(self, *_: object) -> None:
        self.close()


def _copy_verified_zip_to_dir(
    pilot_fd: int, out_fd: int, validated: ValidatedTrainingSet
) -> None:
    try:
        with _VerifiedFdStream(pilot_fd, validated) as stream:
            dst_fd = open_under(
                out_fd,
                validated.relative_path,
                flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY,
                mode=0o600,
            )
            with CloseFd(dst_fd):
                while chunk := stream.read(_READ_CHUNK_BYTES):
                    write_all(dst_fd, chunk)
                stream.verify_complete()
                full_fsync(dst_fd)
    except (OSError, BoundaryError, PathEscapeError) as exc:
        raise PublishExportError(
            f"拷贝训练组 {validated.relative_path!r} 失败: {exc}"
        ) from exc


def _export_to_directory(
    *,
    pilot_fd: int,
    norm_out: str,
    verified: list[ValidatedTrainingSet],
    manifest_bytes: bytes,
) -> None:
    try:
        out_fd = open_root(norm_out, create_leaf=True)
    except DirectoryExistsError as exc:
        raise PublishExportError(f"输出目录已存在（禁止覆盖）: {norm_out}") from exc
    except (OSError, BoundaryError, PathDisciplineError, PathEscapeError) as exc:
        raise PublishExportError(f"创建输出目录失败 {norm_out}: {exc}") from exc

    committed = False
    pending: BaseException | None = None
    try:
        assert_distinct_inodes({"pilot_dir": pilot_fd, "out_dir": out_fd})
        for validated in verified:
            _copy_verified_zip_to_dir(pilot_fd, out_fd, validated)
        full_fsync(out_fd)
        atomic_write_bytes(out_fd, MANIFEST_FILENAME, manifest_bytes, full_sync=True)
        committed = True
    except BaseException as exc:
        pending = exc
        raise
    finally:
        close_fd_or_note(out_fd, pending)
        if not committed:
            shutil.rmtree(norm_out, ignore_errors=True)


def _tar_info_regular(name: str, size: int) -> tarfile.TarInfo:
    info = tarfile.TarInfo(name=name)
    info.type = tarfile.REGTYPE
    info.size = size
    info.mode = 0o644
    info.mtime = 0
    info.uid = 0
    info.gid = 0
    return info


def _add_tar_regular_bytes(tf: tarfile.TarFile, name: str, data: bytes) -> None:
    tf.addfile(_tar_info_regular(name, len(data)), io.BytesIO(data))


def _write_targz_archive(
    raw_handle: Any,
    *,
    pilot_fd: int,
    verified: list[ValidatedTrainingSet],
    manifest_bytes: bytes,
) -> None:
    with (
        gzip.GzipFile(fileobj=raw_handle, mode="wb", mtime=0) as gz,
        tarfile.TarFile(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as tf,
    ):
        for validated in verified:
            try:
                with _VerifiedFdStream(pilot_fd, validated) as stream:
                    tf.addfile(
                        _tar_info_regular(validated.relative_path, validated.size_bytes),
                        stream,
                    )
                    stream.verify_complete()
            except (OSError, BoundaryError, PathEscapeError) as exc:
                raise PublishExportError(
                    f"写入 tar 成员 {validated.relative_path!r} 失败: {exc}"
                ) from exc
        _add_tar_regular_bytes(tf, MANIFEST_FILENAME, manifest_bytes)
    raw_handle.flush()
    full_fsync(raw_handle.fileno())


def _export_to_targz(
    *,
    pilot_fd: int,
    norm_out: str,
    verified: list[ValidatedTrainingSet],
    manifest_bytes: bytes,
) -> None:
    out_path = Path(norm_out)
    parent_str = normalize_abs_path(str(out_path.parent))
    leaf_name = out_path.name
    try:
        os.lstat(norm_out)
        raise PublishExportError(f"输出归档已存在（禁止覆盖）: {norm_out}")
    except FileNotFoundError:
        pass

    try:
        parent_fd = open_root(parent_str, create_leaf=False)
    except (OSError, BoundaryError, PathDisciplineError, PathEscapeError) as exc:
        raise PublishExportError(f"打开归档父目录失败 {parent_str}: {exc}") from exc

    tmp_name = f".{leaf_name}.{os.getpid()}.{uuid4().hex[:8]}.tmp"
    pending: BaseException | None = None
    linked = False
    try:
        tmp_fd = open_under(
            parent_fd,
            tmp_name,
            flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY,
            mode=0o600,
        )
        try:
            with os.fdopen(tmp_fd, "wb") as raw_handle:
                _write_targz_archive(
                    raw_handle,
                    pilot_fd=pilot_fd,
                    verified=verified,
                    manifest_bytes=manifest_bytes,
                )
            try:
                os.link(tmp_name, leaf_name, src_dir_fd=parent_fd, dst_dir_fd=parent_fd)
            except FileExistsError as exc:
                raise PublishExportError(
                    f"输出归档已存在（禁止覆盖）: {norm_out}"
                ) from exc
            linked = True
            full_fsync(parent_fd)
        except BaseException as exc:
            pending = exc
            raise
        finally:
            with suppress(FileNotFoundError):
                os.unlink(tmp_name, dir_fd=parent_fd)
            if linked:
                full_fsync(parent_fd)
    finally:
        close_fd_or_note(parent_fd, pending)


def _acquire_readonly_pilot_lock(pilot_fd: int) -> int:
    try:
        lock_fd, lock_st = open_regular_probe(
            pilot_fd, PILOT_LOCK_FILENAME, flags=os.O_RDONLY
        )
    except (
        FileNotFoundError,
        PathEscapeError,
        IsADirectoryError,
        NotARegularFileError,
        OSError,
    ) as exc:
        raise PublishExportError(f"无法打开 pilot 只读出货门锁: {exc}") from exc
    try:
        if not stat.S_ISREG(lock_st.st_mode):
            raise PublishExportError(
                f"锁文件 {PILOT_LOCK_FILENAME!r} 不是普通文件"
            )
        fcntl.flock(lock_fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
        return lock_fd
    except BaseException as exc:
        close_fd_or_note(lock_fd, exc)
        if isinstance(exc, PublishExportError):
            raise
        raise PublishExportError(f"无法获取 pilot 只读出货门锁: {exc}") from exc


def export_publish_bundle(
    pilot_dir: str | Path,
    out_path: str | Path,
    *,
    bundle_id: str | None = None,
) -> ExportResult:
    """Export a verified ship-eligible Pilot output into an immutable bundle."""
    try:
        norm_pilot = normalize_abs_path(str(pilot_dir))
        norm_out = normalize_abs_path(str(out_path))
        assert_no_path_overlap({"pilot_dir": norm_pilot, "out_path": norm_out})
    except (BoundaryError, PathDisciplineError) as exc:
        raise PublishExportError(f"路径边界校验失败: {exc}") from exc

    is_targz = norm_out.endswith(".tar.gz")
    stack = ExitStack()
    with stack:
        try:
            pilot_fd = open_root(norm_pilot, create_leaf=False)
            stack.callback(close_fd_or_note, pilot_fd, None)
        except (OSError, BoundaryError, PathDisciplineError, PathEscapeError) as exc:
            raise PublishExportError(f"无法打开 pilot 目录 {norm_pilot}: {exc}") from exc

        pilot_lock_fd = _acquire_readonly_pilot_lock(pilot_fd)
        stack.callback(close_fd_or_note, pilot_lock_fd, None)

        report = _load_and_gate_pilot_report(pilot_fd)
        resolved_id = _validate_bundle_id(
            bundle_id if bundle_id is not None else _default_bundle_id(report)
        )
        verified = _verify_all_items(norm_pilot, pilot_fd, report["items"])
        manifest = _build_manifest(bundle_id=resolved_id, verified=verified)
        manifest_bytes = encode_json(manifest)
        if len(manifest_bytes) > MAX_MANIFEST_BYTES:
            raise PublishExportError(
                f"{MANIFEST_FILENAME} 字节数超限: {len(manifest_bytes)} > {MAX_MANIFEST_BYTES}"
            )
        bundle_payload_bytes = sum(v.size_bytes for v in verified) + len(manifest_bytes)
        if bundle_payload_bytes > MAX_BUNDLE_TOTAL_BYTES:
            raise PublishExportError(
                f"bundle 总字节数超限: {bundle_payload_bytes} > {MAX_BUNDLE_TOTAL_BYTES}"
            )

        if is_targz:
            _export_to_targz(
                pilot_fd=pilot_fd,
                norm_out=norm_out,
                verified=verified,
                manifest_bytes=manifest_bytes,
            )
            fmt = "tar.gz"
        else:
            _export_to_directory(
                pilot_fd=pilot_fd,
                norm_out=norm_out,
                verified=verified,
                manifest_bytes=manifest_bytes,
            )
            fmt = "directory"

        return ExportResult(
            bundle_id=resolved_id,
            out_path=norm_out,
            format=fmt,
            item_count=len(verified),
            manifest=manifest,
        )


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="导出不可变 Publish Bundle")
    parser.add_argument("--pilot-dir", required=True, help="qmt_pilot 输出目录（绝对路径）")
    parser.add_argument(
        "--out",
        required=True,
        help="Publish Bundle 输出路径（绝对路径，新目录或 .tar.gz）",
    )
    parser.add_argument("--bundle-id", default=None, help="可选 bundle_id")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)
    try:
        res = export_publish_bundle(args.pilot_dir, args.out, bundle_id=args.bundle_id)
    except PublishExportError as exc:
        print(f"导出失败: {exc}", file=sys.stderr)
        return 1
    print(
        f"exported bundle_id={res.bundle_id} format={res.format} "
        f"items={res.item_count} out={res.out_path}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
