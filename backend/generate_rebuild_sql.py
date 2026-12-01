# backend/generate_rebuild_sql.py
"""切片一 P4 片 2（R3）：由 P4-1 产出的 7 键清单 JSON 生成 P11 / P15 / P11b 三份 SQL。

⛔ 唯一旧值来源：本模块**只读取** P4-1 产出的 7 键清单 JSON（`old` 与 `new` 七元组），
   ⛔ 严禁自行解析既有 `p11` SQL 取旧值。
⛔ 严禁触碰生产环境、NAS 或仓库内现有第 1 代 `p11` / `p15` SQL 文件。
"""
from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path

from generate_training_sets import SCHEMA_VERSION
from rebuild_training_sets import (
    LEGACY_SCHEMA_VERSION,
    PINNED_TARGETS,
    RebuildMismatch,
    assert_matches_pinned_targets,
    assert_seven_tuple_shape,
)

P11_FILENAME = "2026-08-24-qmt-nas-p11-insert-training-sets.sql"
P15_FILENAME = "2026-08-24-qmt-nas-p15-reset-training-sets.sql"
P11B_FILENAME = "2026-08-24-qmt-nas-p11b-update-training-sets.sql"
GENERATED_SQL_FILENAMES: tuple[str, ...] = (
    P11_FILENAME,
    P15_FILENAME,
    P11B_FILENAME,
)

MANIFEST_REQUIRED_KEYS: frozenset[str] = frozenset({
    "new",
    "old",
    "source_counts_before",
    "source_counts_after",
    "determinism_verified_against",
    "statements_issued",
    "scratch_root",
})


@dataclass(frozen=True)
class RebuildManifest:
    """已校验并按 `PINNED_TARGETS` 规范排序的 P4-1 重建清单。"""

    old_rows: tuple[dict, ...]
    new_rows: tuple[dict, ...]
    source_counts_before: dict
    source_counts_after: dict
    determinism_verified_against: str
    statements_issued: int
    scratch_root: str


def _order_by_pinned_targets(rows: list[dict]) -> tuple[dict, ...]:
    by_key = {(row["stock_code"], int(row["start_datetime"])): dict(row) for row in rows}
    ordered: list[dict] = []
    for target in PINNED_TARGETS:
        key = (target.stock_code, int(target.start_datetime))
        if key not in by_key:
            raise RebuildMismatch(f"清单缺少钉死目标 {key}")
        ordered.append(by_key[key])
    return tuple(ordered)


def load_rebuild_manifest(manifest_path: Path | str) -> RebuildManifest:
    """加载并严格校验 P4-1 产出的 7 键清单 JSON。"""
    path = Path(manifest_path)
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise RebuildMismatch(f"清单 {path} 读不出来或不是合法 JSON：{exc}") from None

    if not isinstance(data, dict) or set(data.keys()) != MANIFEST_REQUIRED_KEYS:
        got = sorted(data.keys()) if isinstance(data, dict) else type(data).__name__
        raise RebuildMismatch(
            f"清单 {path} 顶层必须精确包含 7 个键 {sorted(MANIFEST_REQUIRED_KEYS)}，实际为：{got}"
        )

    before = data["source_counts_before"]
    after = data["source_counts_after"]
    if not isinstance(before, dict) or not before or not isinstance(after, dict) or not after:
        raise RebuildMismatch(f"清单 {path} 的 source_counts_before/after 必须为非空对象")
    if before != after:
        raise RebuildMismatch(
            f"清单 {path} 的源库计数在重建前后不一致：{before} != {after}"
        )

    det_dir = data["determinism_verified_against"]
    if not isinstance(det_dir, str) or not det_dir.strip():
        raise RebuildMismatch(
            f"清单 {path} 缺少有效的 determinism_verified_against 确定性验证目录"
        )

    scratch_root = data["scratch_root"]
    if not isinstance(scratch_root, str) or not scratch_root.strip():
        raise RebuildMismatch(f"清单 {path} 缺少有效的 scratch_root 路径")

    stmts_issued = data["statements_issued"]
    if isinstance(stmts_issued, bool) or not isinstance(stmts_issued, int) or stmts_issued <= 0:
        raise RebuildMismatch(
            f"清单 {path} 的 statements_issued 必须为正整数，实际为：{stmts_issued!r}"
        )

    old_raw = data["old"]
    new_raw = data["new"]
    assert_seven_tuple_shape(
        old_raw, where=f"{path} 的 old 段", expect_schema_version=LEGACY_SCHEMA_VERSION
    )
    assert_matches_pinned_targets(old_raw, where=f"{path} 的 old 段")

    assert_seven_tuple_shape(
        new_raw, where=f"{path} 的 new 段", expect_schema_version=SCHEMA_VERSION
    )
    assert_matches_pinned_targets(new_raw, where=f"{path} 的 new 段")

    old_rows = _order_by_pinned_targets(old_raw)
    new_rows = _order_by_pinned_targets(new_raw)

    for old_r, new_r in zip(old_rows, new_rows):
        if old_r["content_hash"] == new_r["content_hash"]:
            raise RebuildMismatch(
                f"清单 {path} 中 {old_r['stock_code']}@{old_r['start_datetime']} 的 "
                f"new content_hash ({new_r['content_hash']}) 与 old 未变化 —— 拒绝生成"
            )

    return RebuildManifest(
        old_rows=old_rows,
        new_rows=new_rows,
        source_counts_before=dict(before),
        source_counts_after=dict(after),
        determinism_verified_against=det_dir,
        statements_issued=stmts_issued,
        scratch_root=scratch_root,
    )
