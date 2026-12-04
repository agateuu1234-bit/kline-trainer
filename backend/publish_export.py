# backend/publish_export.py
"""Immutable Publish Bundle exporter (directory or ``.tar.gz``).

Validates that ``pilot_report.json`` is strictly ship-eligible
(``verdict == "SUCCESS"``, ``ship_eligible is True``, ``threshold_override is False``,
``source_verification == "verified"``, ``contract_version == CONTRACT_VERSION``),
re-validates every training-set ZIP against full iOS semantics, and writes
``publish_manifest.json`` last.
"""
from __future__ import annotations

import argparse
from contextlib import ExitStack, suppress
from dataclasses import dataclass
from datetime import UTC, datetime
import gzip
import io
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tarfile
from typing import Any
from uuid import uuid4

from qmt_fsroot import (
    BoundaryError,
    CloseFd,
    DirectoryExistsError,
    PathDisciplineError,
    PathEscapeError,
    assert_distinct_inodes,
    assert_no_path_overlap,
    atomic_write_json,
    close_fd_or_note,
    encode_json,
    full_fsync,
    normalize_abs_path,
    open_root,
    open_under,
    write_all,
)
from qmt_pilot_db import CONTRACT_VERSION
from training_set_validate import (
    MAX_ZIP_BYTES,
    ExpectedTrainingSetSpec,
    TrainingSetValidationError,
    ValidatedTrainingSet,
    parse_zip_filename,
    read_regular_under_fd,
    validate_training_set_zip,
)

REPORT_FILENAME = "pilot_report.json"
MANIFEST_FILENAME = "publish_manifest.json"
MANIFEST_VERSION = 1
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
    if report.get("source_verification") != "verified":
        raise PublishExportError(
            f"source_verification={report.get('source_verification')!r}，必须为 'verified'"
        )
    items = report.get("items")
    if not isinstance(items, list) or not items:
        raise PublishExportError(f"{REPORT_FILENAME} items 必须为非空数组")
    return report


def _verify_all_items(
    pilot_dir: str, pilot_fd: int, raw_items: list[Any]
) -> list[tuple[ValidatedTrainingSet, bytes]]:
    seen_paths: set[str] = set()
    seen_keys: set[tuple[str, int]] = set()
    verified: list[tuple[ValidatedTrainingSet, bytes]] = []

    for idx, entry in enumerate(raw_items):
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

        key = (stock_code, start_dt)
        if rel_path in seen_paths or key in seen_keys:
            raise PublishExportError(
                f"pilot_report 存在重复条目: {rel_path!r} / {key!r}"
            )
        seen_paths.add(rel_path)
        seen_keys.add(key)

        try:
            validated, raw_bytes = validate_training_set_zip(
                Path(pilot_dir) / rel_path,
                dir_fd=pilot_fd,
                expected=ExpectedTrainingSetSpec(
                    relative_path=rel_path,
                    stock_code=stock_code,
                    stock_name=stock_name,
                    start_datetime=start_dt,
                    end_datetime=end_dt,
                    size_bytes=size_bytes,
                    sha256=sha256_hex,
                    crc32=crc_hex,
                ),
                return_bytes=True,
            )
        except TrainingSetValidationError as exc:
            raise PublishExportError(
                f"训练组 {rel_path!r} 未通过出货校验: {exc}"
            ) from exc
        verified.append((validated, raw_bytes))

    verified.sort(key=lambda pair: pair[0].relative_path)
    return verified


def _build_manifest(
    *,
    bundle_id: str,
    pilot_run_id: str,
    verified: list[tuple[ValidatedTrainingSet, bytes]],
) -> dict[str, Any]:
    return {
        "manifest_version": MANIFEST_VERSION,
        "contract_version": CONTRACT_VERSION,
        "bundle_id": bundle_id,
        "pilot_run_id": pilot_run_id,
        "exported_at": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "item_count": len(verified),
        "items": [
            {
                "relative_path": v.relative_path,
                "stock_code": v.stock_code,
                "stock_name": v.stock_name,
                "start_datetime": v.start_datetime,
                "end_datetime": v.end_datetime,
                "size_bytes": v.size_bytes,
                "sha256": v.sha256,
                "crc32": v.crc32,
            }
            for v, _ in verified
        ],
    }


def _export_to_directory(
    *,
    pilot_fd: int,
    norm_out: str,
    verified: list[tuple[ValidatedTrainingSet, bytes]],
    manifest: dict[str, Any],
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
        for validated, raw_bytes in verified:
            fd = open_under(
                out_fd,
                validated.relative_path,
                flags=os.O_CREAT | os.O_EXCL | os.O_WRONLY,
                mode=0o600,
            )
            with CloseFd(fd):
                write_all(fd, raw_bytes)
                full_fsync(fd)
        full_fsync(out_fd)
        atomic_write_json(out_fd, MANIFEST_FILENAME, manifest, full_sync=True)
        committed = True
    except BaseException as exc:
        pending = exc
        raise
    finally:
        close_fd_or_note(out_fd, pending)
        if not committed:
            shutil.rmtree(norm_out, ignore_errors=True)


def _add_tar_regular_bytes(tf: tarfile.TarFile, name: str, data: bytes) -> None:
    info = tarfile.TarInfo(name=name)
    info.type = tarfile.REGTYPE
    info.size = len(data)
    info.mode = 0o644
    info.mtime = 0
    info.uid = 0
    info.gid = 0
    tf.addfile(info, io.BytesIO(data))


def _export_to_targz(
    *,
    norm_out: str,
    verified: list[tuple[ValidatedTrainingSet, bytes]],
    manifest: dict[str, Any],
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
    manifest_bytes = encode_json(manifest)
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
                with (
                    gzip.GzipFile(fileobj=raw_handle, mode="wb", mtime=0) as gz,
                    tarfile.TarFile(fileobj=gz, mode="w") as tf,
                ):
                    for validated, raw_bytes in verified:
                        _add_tar_regular_bytes(tf, validated.relative_path, raw_bytes)
                    _add_tar_regular_bytes(tf, MANIFEST_FILENAME, manifest_bytes)
                raw_handle.flush()
                full_fsync(raw_handle.fileno())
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

        report = _load_and_gate_pilot_report(pilot_fd)
        resolved_id = _validate_bundle_id(
            bundle_id if bundle_id is not None else _default_bundle_id(report)
        )
        verified = _verify_all_items(norm_pilot, pilot_fd, report["items"])
        manifest = _build_manifest(
            bundle_id=resolved_id,
            pilot_run_id=str(report.get("run_id") or ""),
            verified=verified,
        )

        if is_targz:
            _export_to_targz(norm_out=norm_out, verified=verified, manifest=manifest)
            fmt = "tar.gz"
        else:
            _export_to_directory(
                pilot_fd=pilot_fd, norm_out=norm_out, verified=verified, manifest=manifest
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
