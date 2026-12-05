# backend/publish_manifest.py
"""Single-source Publish Bundle manifest schema, limits, and shared exceptions."""
from __future__ import annotations

from dataclasses import dataclass
from datetime import UTC, datetime
import re
from typing import Any

from generate_training_sets import SCHEMA_VERSION
from qmt_pilot_db import CONTRACT_VERSION
from training_set_validate import (
    MAX_ZIP_BYTES,
    ExpectedTrainingSetSpec,
    TrainingSetValidationError,
    ValidatedTrainingSet,
    parse_zip_filename,
)

MANIFEST_FILENAME = "publish_manifest.json"
MANIFEST_FORMAT_VERSION = 1
MANIFEST_VERSION = MANIFEST_FORMAT_VERSION
PILOT_LOCK_FILENAME = ".pilot.lock"
PILOT_COMMIT_FILENAME = ".pilot_commit.json"
MAX_BUNDLE_MEMBERS = 10_000
MAX_BUNDLE_TOTAL_BYTES = 2 * 1024 * 1024 * 1024
MAX_MANIFEST_BYTES = 16 * 1024 * 1024
TAR_STREAM_OVERHEAD_BYTES = MAX_BUNDLE_MEMBERS * 1024 + 1024 * 1024
READ_CHUNK_BYTES = 64 * 1024
BUNDLE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$", re.ASCII)

_SHA256_RE = re.compile(r"^[0-9a-f]{64}$", re.ASCII)
_CRC32_RE = re.compile(r"^[0-9a-f]{8}$", re.ASCII)


class PublishManifestError(ValueError):
    """Raised when a Publish Bundle manifest or bundle_id violates contract."""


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


def validate_bundle_id(bundle_id: str) -> str:
    """Validate bundle_id against the ASCII Publish Bundle identifier contract."""
    if not isinstance(bundle_id, str) or BUNDLE_ID_RE.fullmatch(bundle_id) is None:
        raise PublishManifestError(f"非法 bundle_id: {bundle_id!r}")
    return bundle_id


def build_manifest(
    *,
    bundle_id: str,
    verified: list[ValidatedTrainingSet],
) -> dict[str, Any]:
    """Construct an immutable ``publish_manifest.json`` payload.

    C1 过渡注：v3 训练包（``schema_version=3``，1m 原子轴 / 9 周期）在轨道 C1 期间暂与
    ``contract_version="1.18"`` 并行配对；待后续轨道 A ``A3 (v3-iOS)`` 接棒升级 Swift 端后，
    由 A3 统一切至 ``"1.19"``。
    """
    validate_bundle_id(bundle_id)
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


def _require_strict_int(raw: Any, label: str) -> int:
    if isinstance(raw, bool) or not isinstance(raw, int):
        raise PublishManifestError(f"{label} 必须是整数，实得 {raw!r}")
    return raw


def _require_strict_str(raw: Any, label: str) -> str:
    if not isinstance(raw, str):
        raise PublishManifestError(f"{label} 必须是字符串，实得 {raw!r}")
    return raw


def _parse_manifest_item(idx: int, entry: Any) -> ManifestItem:
    if not isinstance(entry, dict):
        raise PublishManifestError(f"manifest.items[{idx}] 必须是对象")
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
        raise PublishManifestError(f"manifest.items[{idx}] 字段非法: {exc}") from exc

    if schema_ver != SCHEMA_VERSION:
        raise PublishManifestError(
            f"manifest.items[{idx}].schema_version={schema_ver} != {SCHEMA_VERSION}"
        )
    if _SHA256_RE.fullmatch(sha256_hex) is None or _CRC32_RE.fullmatch(crc_hex) is None:
        raise PublishManifestError(f"manifest.items[{idx}] sha256 或 content_hash 格式非法")
    if (stock_code, start_dt) != (code_from_name, start_from_name):
        raise PublishManifestError(
            f"manifest.items[{idx}] 元数据与文件名 {rel_path!r} 不一致"
        )
    if not stock_name or end_dt < start_dt or not (0 < size_bytes <= MAX_ZIP_BYTES):
        raise PublishManifestError(f"manifest.items[{idx}] 数值边界非法")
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


def _validate_manifest_versions(raw_obj: dict[str, Any]) -> None:
    format_ver = _require_strict_int(raw_obj.get("format_version"), "format_version")
    if format_ver != MANIFEST_FORMAT_VERSION:
        raise PublishManifestError(
            f"format_version 不匹配: 期望 {MANIFEST_FORMAT_VERSION}，实得 {format_ver!r}"
        )
    if raw_obj.get("contract_version") != CONTRACT_VERSION:
        raise PublishManifestError(
            f"contract_version 不匹配: 期望 {CONTRACT_VERSION!r}，"
            f"实得 {raw_obj.get('contract_version')!r}"
        )
    if _require_strict_int(raw_obj.get("schema_version"), "schema_version") != SCHEMA_VERSION:
        raise PublishManifestError("schema_version 不匹配")


def _validate_manifest_header(
    raw_obj: Any, *, max_bundle_members: int
) -> tuple[str, list[Any]]:
    if not isinstance(raw_obj, dict):
        raise PublishManifestError("publish_manifest.json 顶层必须是 JSON 对象")
    _validate_manifest_versions(raw_obj)
    bundle_id = raw_obj.get("bundle_id")
    if not isinstance(bundle_id, str) or BUNDLE_ID_RE.fullmatch(bundle_id) is None:
        raise PublishManifestError(f"非法 bundle_id: {bundle_id!r}")
    created_at = raw_obj.get("created_at")
    if not isinstance(created_at, str) or not created_at.strip():
        raise PublishManifestError(f"非法 created_at: {created_at!r}")
    raw_items = raw_obj.get("items")
    if not isinstance(raw_items, list) or not raw_items:
        raise PublishManifestError("manifest items 必须是非空数组")
    if len(raw_items) > max_bundle_members - 1:
        raise PublishManifestError(
            f"manifest items 数量 ({len(raw_items)}) 超过上限 ({max_bundle_members - 1})"
        )
    return bundle_id, raw_items


def parse_manifest_dict(
    raw_obj: Any,
    *,
    max_bundle_members: int = MAX_BUNDLE_MEMBERS,
    max_bundle_total_bytes: int = MAX_BUNDLE_TOTAL_BYTES,
) -> tuple[str, list[ManifestItem]]:
    """Validate and parse a decoded ``publish_manifest.json`` payload."""
    bundle_id, raw_items = _validate_manifest_header(
        raw_obj, max_bundle_members=max_bundle_members
    )
    items: list[ManifestItem] = []
    seen_paths: set[str] = set()
    prev_key: tuple[str, int] | None = None
    total_bytes = 0
    for idx, entry in enumerate(raw_items):
        item = _parse_manifest_item(idx, entry)
        key = (item.stock_code, item.start_datetime)
        if item.relative_path in seen_paths:
            raise PublishManifestError(f"manifest 存在重复条目: {item.relative_path!r}")
        if prev_key is not None and key <= prev_key:
            raise PublishManifestError(
                "manifest items 未按 (stock_code, start_datetime) 严格升序排列: "
                f"{prev_key!r} -> {key!r}"
            )
        prev_key = key
        seen_paths.add(item.relative_path)
        total_bytes += item.size_bytes
        if total_bytes > max_bundle_total_bytes:
            raise PublishManifestError(
                f"manifest 总字节数超限: {total_bytes} > {max_bundle_total_bytes}"
            )
        items.append(item)
    return bundle_id, items
