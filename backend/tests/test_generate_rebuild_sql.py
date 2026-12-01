# backend/tests/test_generate_rebuild_sql.py
"""切片一 P4 片 2：R3 三份 SQL 生成器的常驻测试（纯离线 pglast AST + 结构 diff + 逐字节一致性）。"""
from __future__ import annotations

import ast
import json
from pathlib import Path

import pytest

import generate_rebuild_sql as gsql
import generate_training_sets as g
import rebuild_training_sets as r

_OLD_HASHES = ("851f9444", "32892a5f", "150d8d6c")
_NEW_HASHES = ("1111aaaa", "2222bbbb", "3333cccc")


def _repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def _make_rows(schema_version: int, hashes: tuple[str, ...]) -> list[dict]:
    return [
        {
            "stock_code": t.stock_code,
            "stock_name": t.stock_code,
            "start_datetime": t.start_datetime,
            "end_datetime": t.expected_end_datetime,
            "schema_version": schema_version,
            "file_path": r.container_file_path(t.stock_code, t.start_datetime),
            "content_hash": h,
        }
        for t, h in zip(r.PINNED_TARGETS, hashes)
    ]


def _make_valid_manifest_dict() -> dict:
    counts = {
        "klines.count": 1000,
        "stock_coverage.count": 3,
        "stocks.count": 3,
        "training_sets.count": 3,
        "training_sets.max_id": 3,
    }
    return {
        "old": _make_rows(r.LEGACY_SCHEMA_VERSION, _OLD_HASHES),
        "new": _make_rows(g.SCHEMA_VERSION, _NEW_HASHES),
        "source_counts_before": dict(counts),
        "source_counts_after": dict(counts),
        "determinism_verified_against": "/tmp/scratch/rebuild-verify-abc",
        "statements_issued": 21,
        "scratch_root": "/tmp/scratch",
    }


def _write_manifest(tmp_path: Path, data: dict, name: str = "manifest.json") -> Path:
    p = tmp_path / name
    p.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    return p


def test_load_rebuild_manifest_accepts_valid_seven_key_json_and_normalizes_order(tmp_path):
    data = _make_valid_manifest_dict()
    # 打乱 old / new 的顺序，校验 loader 会按 PINNED_TARGETS 规范排序
    data["old"] = list(reversed(data["old"]))
    data["new"] = [data["new"][1], data["new"][2], data["new"][0]]
    p = _write_manifest(tmp_path, data)

    manifest = gsql.load_rebuild_manifest(p)
    assert isinstance(manifest, gsql.RebuildManifest)
    assert [(x["stock_code"], x["start_datetime"]) for x in manifest.old_rows] == [
        (t.stock_code, t.start_datetime) for t in r.PINNED_TARGETS
    ]
    assert [(x["stock_code"], x["start_datetime"]) for x in manifest.new_rows] == [
        (t.stock_code, t.start_datetime) for t in r.PINNED_TARGETS
    ]
    assert [x["content_hash"] for x in manifest.old_rows] == list(_OLD_HASHES)
    assert [x["content_hash"] for x in manifest.new_rows] == list(_NEW_HASHES)
    assert manifest.statements_issued == 21


@pytest.mark.parametrize("missing_key", sorted(gsql.MANIFEST_REQUIRED_KEYS))
def test_load_rebuild_manifest_rejects_missing_top_key(tmp_path, missing_key):
    data = _make_valid_manifest_dict()
    data.pop(missing_key)
    p = _write_manifest(tmp_path, data)
    with pytest.raises(r.RebuildMismatch) as ei:
        gsql.load_rebuild_manifest(p)
    assert "7 个键" in str(ei.value) or missing_key in str(ei.value)


def test_load_rebuild_manifest_rejects_extra_top_key(tmp_path):
    data = _make_valid_manifest_dict()
    data["unexpected"] = 123
    p = _write_manifest(tmp_path, data)
    with pytest.raises(r.RebuildMismatch) as ei:
        gsql.load_rebuild_manifest(p)
    assert "7 个键" in str(ei.value)


def test_load_rebuild_manifest_rejects_changed_source_counts(tmp_path):
    data = _make_valid_manifest_dict()
    data["source_counts_after"]["klines.count"] += 1
    p = _write_manifest(tmp_path, data)
    with pytest.raises(r.RebuildMismatch) as ei:
        gsql.load_rebuild_manifest(p)
    assert "源库计数" in str(ei.value)


@pytest.mark.parametrize(
    "field,bad_value,reason",
    [
        ("determinism_verified_against", "", "determinism_verified_against"),
        ("scratch_root", "", "scratch_root"),
        ("statements_issued", 0, "statements_issued"),
        ("statements_issued", True, "statements_issued"),
        ("source_counts_before", {}, "source_counts"),
    ],
)
def test_load_rebuild_manifest_rejects_invalid_proof_fields(tmp_path, field, bad_value, reason):
    data = _make_valid_manifest_dict()
    data[field] = bad_value
    if field == "source_counts_before":
        data["source_counts_after"] = bad_value
    p = _write_manifest(tmp_path, data)
    with pytest.raises(r.RebuildMismatch) as ei:
        gsql.load_rebuild_manifest(p)
    assert reason in str(ei.value)


def test_load_rebuild_manifest_rejects_wrong_generation_and_unchanged_hash(tmp_path):
    # old 变成第 2 代
    d1 = _make_valid_manifest_dict()
    for row in d1["old"]:
        row["schema_version"] = g.SCHEMA_VERSION
    with pytest.raises(r.RebuildMismatch) as ei1:
        gsql.load_rebuild_manifest(_write_manifest(tmp_path, d1, "m1.json"))
    assert "schema_version" in str(ei1.value)

    # new 变成第 1 代
    d2 = _make_valid_manifest_dict()
    for row in d2["new"]:
        row["schema_version"] = r.LEGACY_SCHEMA_VERSION
    with pytest.raises(r.RebuildMismatch) as ei2:
        gsql.load_rebuild_manifest(_write_manifest(tmp_path, d2, "m2.json"))
    assert "schema_version" in str(ei2.value)

    # 同一目标指纹未变
    d3 = _make_valid_manifest_dict()
    d3["new"][0]["content_hash"] = d3["old"][0]["content_hash"]
    with pytest.raises(r.RebuildMismatch) as ei3:
        gsql.load_rebuild_manifest(_write_manifest(tmp_path, d3, "m3.json"))
    assert "未变化" in str(ei3.value)

    # 缺失文件 / 非法 JSON
    with pytest.raises(r.RebuildMismatch):
        gsql.load_rebuild_manifest(tmp_path / "missing.json")
    bad = tmp_path / "bad.json"
    bad.write_text("{not json", encoding="utf-8")
    with pytest.raises(r.RebuildMismatch):
        gsql.load_rebuild_manifest(bad)


def test_generator_module_never_imports_or_calls_read_legacy_rows():
    """⛔ B68 / 硬性约束：SQL 生成器只能读清单 JSON，绝不导入或调用 read_legacy_rows 解析 p11 SQL。"""
    src = (_repo_root() / "backend" / "generate_rebuild_sql.py").read_text(encoding="utf-8")
    tree = ast.parse(src)
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom):
            names = [alias.name for alias in node.names]
            assert "read_legacy_rows" not in names, "禁止从外部导入 read_legacy_rows"
        elif isinstance(node, ast.Name):
            assert node.id != "read_legacy_rows", "禁止引用 read_legacy_rows"
        elif isinstance(node, ast.Attribute):
            assert node.attr != "read_legacy_rows", "禁止调用 .read_legacy_rows"
