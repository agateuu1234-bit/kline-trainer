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

_OLD_HASHES = ("dead1111", "dead2222", "dead3333")
_NEW_HASHES = ("1111aaaa", "2222bbbb", "3333cccc")


def _repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def _make_rows(
    schema_version: int,
    hashes: tuple[str, ...],
    *,
    file_path_mode: r.FilePathMode = "relative",
) -> list[dict]:
    fp_fn = r.canonical_file_path if file_path_mode == "relative" else r.container_file_path
    return [
        {
            "stock_code": t.stock_code,
            "stock_name": t.stock_code,
            "start_datetime": t.start_datetime,
            "end_datetime": t.expected_end_datetime,
            "schema_version": schema_version,
            "file_path": fp_fn(t.stock_code, t.start_datetime),
            "content_hash": h,
        }
        for t, h in zip(r.PINNED_TARGETS, hashes)
    ]


def _make_valid_manifest_dict(*, file_path_mode: r.FilePathMode = "relative") -> dict:
    counts = {
        "klines.count": 1000,
        "stock_coverage.count": 3,
        "stocks.count": 3,
        "training_sets.count": 3,
        "training_sets.max_id": 3,
    }
    return {
        "old": _make_rows(r.LEGACY_SCHEMA_VERSION, _OLD_HASHES, file_path_mode=file_path_mode),
        "new": _make_rows(g.SCHEMA_VERSION, _NEW_HASHES, file_path_mode=file_path_mode),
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


def test_format_expected_values_matches_p11_indentation_and_rejects_unsafe_literals():
    rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)
    lines = gsql.format_expected_values(rows)
    assert len(lines) == len(r.PINNED_TARGETS) * 2
    assert lines[0] == f"    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, {g.SCHEMA_VERSION},"
    assert lines[1] == "     '000001.SZ_1756656000.zip', '1111aaaa'),"
    assert lines[-1] == "     '000001.SZ_1762099200.zip', '3333cccc');"
    assert all("/data/training-sets/" not in line for line in lines)

    for bad_val in ("000001'; DROP TABLE", "000001\n.SZ", "a--b", "a/*b", "a\\b"):
        bad_rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)
        bad_rows[0]["stock_name"] = bad_val
        with pytest.raises(r.RebuildMismatch):
            gsql.format_expected_values(bad_rows)


def test_render_p11_and_p15_diff_only_in_expected_values():
    import difflib

    runbooks = _repo_root() / "docs" / "runbooks"
    p11_tpl = (runbooks / gsql.P11_FILENAME).read_text(encoding="utf-8")
    p15_tpl = (runbooks / gsql.P15_FILENAME).read_text(encoding="utf-8")
    new_rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)

    for fn, tpl, table_name, expected_unchanged in (
        (gsql.render_p11_sql, p11_tpl, "p11_expected", len(p11_tpl.splitlines()) - 6),
        (gsql.render_p15_sql, p15_tpl, "p15_expected", len(p15_tpl.splitlines()) - 6),
    ):
        kind = "p11" if table_name == "p11_expected" else "p15"
        rendered = fn(tpl, new_rows)
        # AST + 区间逐行等式：VALUES 之外逐字节相等，且 pglast 解析回环精确匹配 new_rows
        gsql.assert_template_diff_only_in_values(
            tpl,
            rendered,
            table_names=(table_name,),
            expected_old_rows=len(r.PINNED_TARGETS),
            expected_new_rows=len(r.PINNED_TARGETS),
        )
        gsql.verify_generated_sql(rendered, kind=kind, expected_new=new_rows)
        diff = list(
            difflib.unified_diff(
                tpl.splitlines(), rendered.splitlines(), lineterm="", n=0
            )
        )
        hunk_headers = [l for l in diff if l.startswith("@@")]
        assert len(hunk_headers) in (1, 3), f"{table_name} diff hunk 数异常: {diff}"
        removed = [l[1:] for l in diff if l.startswith("-") and not l.startswith("---")]
        added = [l[1:] for l in diff if l.startswith("+") and not l.startswith("+++")]
        assert len(removed) in (3, 6) and len(added) == len(removed)
        want_lines = gsql.format_expected_values(new_rows)
        assert added in (want_lines, [want_lines[1], want_lines[3], want_lines[5]])
        same_lines = sum(
            1
            for a, b in zip(tpl.splitlines(), rendered.splitlines())
            if a == b
        )
        assert same_lines == len(tpl.splitlines()) - len(removed)


def test_assert_template_diff_only_in_values_rejects_non_values_edits_and_identical_output():
    p11_tpl = (_repo_root() / "docs" / "runbooks" / gsql.P11_FILENAME).read_text(encoding="utf-8")
    new_rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)
    rendered = gsql.render_p11_sql(p11_tpl, new_rows)

    # 变异 1a：删掉 \set ON_ERROR_STOP on
    mut1 = rendered.replace("\\set ON_ERROR_STOP on\n", "")
    with pytest.raises(r.RebuildMismatch) as ei1:
        gsql.assert_template_diff_only_in_values(
            p11_tpl, mut1, table_names=("p11_expected",)
        )
    assert "VALUES 之外" in str(ei1.value) or "结构 diff" in str(ei1.value)

    # 变异 1b：修改 COMMIT
    mut2 = rendered.replace("COMMIT;", "COMMIT; -- edited")
    with pytest.raises(r.RebuildMismatch) as ei2:
        gsql.assert_template_diff_only_in_values(
            p11_tpl, mut2, table_names=("p11_expected",)
        )
    assert "VALUES 之外" in str(ei2.value) or "结构 diff" in str(ei2.value)

    # 变异 1c：修改空白行
    mut3 = rendered.replace("\n\nBEGIN;", "\nBEGIN;")
    with pytest.raises(r.RebuildMismatch) as ei3:
        gsql.assert_template_diff_only_in_values(
            p11_tpl, mut3, table_names=("p11_expected",)
        )
    assert "VALUES 之外" in str(ei3.value) or "结构 diff" in str(ei3.value)

    # 变异 2：B58 渲染结果与模板完全一致（VALUES 未变化）
    with pytest.raises(r.RebuildMismatch) as ei4:
        gsql.assert_template_diff_only_in_values(
            p11_tpl, p11_tpl, table_names=("p11_expected",)
        )
    assert "未变化" in str(ei4.value)

    # 变异 3：模板缺少或重复 INSERT INTO p11_expected VALUES
    missing_hdr = p11_tpl.replace("INSERT INTO p11_expected VALUES", "-- removed")
    with pytest.raises(r.RebuildMismatch):
        gsql.render_p11_sql(missing_hdr, new_rows)
    dup_hdr = p11_tpl + "\nINSERT INTO p11_expected VALUES\n    ('x');\n"
    with pytest.raises(r.RebuildMismatch):
        gsql.render_p11_sql(dup_hdr, new_rows)


def test_render_p11b_sql_contains_dual_expected_tables_and_lifecycle_preservation():
    old_rows = _make_rows(r.LEGACY_SCHEMA_VERSION, _OLD_HASHES)
    new_rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)
    sql = gsql.render_p11b_sql(old_rows, new_rows)

    for marker in (
        "\\set ON_ERROR_STOP on",
        "BEGIN;",
        "LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;",
        "CREATE TEMP TABLE p11b_old_expected",
        "CREATE TEMP TABLE p11b_new_expected",
        "CREATE TEMP TABLE p11b_targets",
        "ON COMMIT DROP",
        "EXCEPT ALL",
        "UPDATE training_sets",
        "WHERE t.id = x.id",
        "prev_status",
        "prev_lease_id",
        "prev_lease_expires_at",
        "prev_reserved_at",
        "IS DISTINCT FROM",
        "COMMIT;",
    ):
        assert marker in sql, f"P11b 缺少关键标记：{marker}"

    for line in gsql.format_expected_values(old_rows):
        assert line in sql
    for line in gsql.format_expected_values(new_rows):
        assert line in sql


def test_render_p11b_sql_rejects_mismatched_old_new_identities():
    old_rows = _make_rows(r.LEGACY_SCHEMA_VERSION, _OLD_HASHES)
    new_rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)

    # 五元组不匹配
    bad_new = [dict(row) for row in new_rows]
    bad_new[0]["file_path"] = "/data/training-sets/OTHER.zip"
    with pytest.raises(r.RebuildMismatch):
        gsql.render_p11b_sql(old_rows, bad_new)

    # 指纹未变化
    same_hash_new = [dict(row) for row in new_rows]
    same_hash_new[1]["content_hash"] = old_rows[1]["content_hash"]
    with pytest.raises(r.RebuildMismatch):
        gsql.render_p11b_sql(old_rows, same_hash_new)


def test_render_p11b_sql_diff_only_in_dual_expected_values():
    old_rows = _make_rows(r.LEGACY_SCHEMA_VERSION, _OLD_HASHES)
    new_rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)
    rendered = gsql.render_p11b_sql(old_rows, new_rows)

    mutated_tpl = gsql.P11B_TEMPLATE.replace(
        "-- P11b：", "-- P11b（被篡改注释）：", 1
    )
    assert mutated_tpl != gsql.P11B_TEMPLATE
    with pytest.raises(r.RebuildMismatch) as ei:
        gsql.assert_template_diff_only_in_values(
            mutated_tpl,
            rendered,
            table_names=("p11b_old_expected", "p11b_new_expected"),
            expected_old_rows=1,
            expected_new_rows=len(r.PINNED_TARGETS),
        )
    assert "VALUES 之外" in str(ei.value) or "结构 diff" in str(ei.value)


def _render_sample_by_kind(kind: str) -> tuple[str, list[dict], list[dict]]:
    runbooks = _repo_root() / "docs" / "runbooks"
    old_rows = _make_rows(r.LEGACY_SCHEMA_VERSION, _OLD_HASHES)
    new_rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)
    if kind == "p11":
        tpl = (runbooks / gsql.P11_FILENAME).read_text(encoding="utf-8")
        return gsql.render_p11_sql(tpl, new_rows), new_rows, old_rows
    if kind == "p15":
        tpl = (runbooks / gsql.P15_FILENAME).read_text(encoding="utf-8")
        return gsql.render_p15_sql(tpl, new_rows), new_rows, old_rows
    if kind == "p11b":
        return gsql.render_p11b_sql(old_rows, new_rows), new_rows, old_rows
    raise AssertionError(f"unknown kind: {kind}")


def test_verify_generated_sql_accepts_all_three_rendered_scripts():
    for kind in ("p11", "p15", "p11b"):
        sql, new_rows, old_rows = _render_sample_by_kind(kind)
        gsql.verify_generated_sql(
            sql,
            kind=kind,
            expected_new=new_rows,
            expected_old=old_rows if kind == "p11b" else None,
        )


@pytest.mark.parametrize("kind", ["p11", "p15", "p11b"])
def test_verify_generated_sql_rejects_missing_or_late_on_error_stop(kind):
    """B61：三份脚本均必须有置于 BEGIN 之前的 \\set ON_ERROR_STOP on。"""
    sql, new_rows, old_rows = _render_sample_by_kind(kind)
    exp_old = old_rows if kind == "p11b" else None

    # 1) 删掉 \set ON_ERROR_STOP on
    missing = sql.replace("\\set ON_ERROR_STOP on\n", "")
    assert missing != sql
    with pytest.raises(r.RebuildMismatch) as ei1:
        gsql.verify_generated_sql(
            missing, kind=kind, expected_new=new_rows, expected_old=exp_old
        )
    assert "ON_ERROR_STOP" in str(ei1.value)

    # 2) 移到 BEGIN; 之后
    late = sql.replace("\\set ON_ERROR_STOP on\n", "").replace(
        "BEGIN;\n", "BEGIN;\n\\set ON_ERROR_STOP on\n", 1
    )
    assert late != sql
    with pytest.raises(r.RebuildMismatch) as ei2:
        gsql.verify_generated_sql(
            late, kind=kind, expected_new=new_rows, expected_old=exp_old
        )
    assert "ON_ERROR_STOP" in str(ei2.value)


@pytest.mark.parametrize("kind", ["p11", "p15", "p11b"])
def test_verify_generated_sql_rejects_missing_begin_or_split_transactions(kind):
    """B44 / B45：必须单事务 BEGIN..COMMIT 包裹，禁止拆成多事务或省略 BEGIN/COMMIT。"""
    sql, new_rows, old_rows = _render_sample_by_kind(kind)
    exp_old = old_rows if kind == "p11b" else None

    # 1) 省略 BEGIN
    no_begin = sql.replace("BEGIN;\n", "", 1)
    with pytest.raises(r.RebuildMismatch) as ei1:
        gsql.verify_generated_sql(
            no_begin, kind=kind, expected_new=new_rows, expected_old=exp_old
        )
    assert "BEGIN" in str(ei1.value)

    # 2) 省略 COMMIT
    no_commit = sql.replace("COMMIT;", "", 1)
    with pytest.raises(r.RebuildMismatch) as ei2:
        gsql.verify_generated_sql(
            no_commit, kind=kind, expected_new=new_rows, expected_old=exp_old
        )
    assert "COMMIT" in str(ei2.value)

    # 3) 中间提前 COMMIT; BEGIN; 拆成两个事务
    anchor = "CREATE TEMP TABLE"
    split = sql.replace(anchor, "COMMIT;\nBEGIN;\n" + anchor, 1)
    with pytest.raises(r.RebuildMismatch) as ei3:
        gsql.verify_generated_sql(
            split, kind=kind, expected_new=new_rows, expected_old=exp_old
        )
    assert "事务" in str(ei3.value) or "COMMIT" in str(ei3.value)

    # 4) B45：LOCK TABLE 排在 BEGIN 之前（总事务节点数仍为 2，专测第一条语句必须是 BEGIN）
    if kind == "p15":
        lock_stmt = (
            "DO $$\n"
            "BEGIN\n"
            "    IF to_regclass('public.user_training_sets') IS NOT NULL THEN\n"
            "        LOCK TABLE public.training_sets, public.user_training_sets IN ACCESS EXCLUSIVE MODE;\n"
            "    ELSE\n"
            "        LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;\n"
            "    END IF;\n"
            "END $$;"
        )
    else:
        lock_stmt = "LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;"
    assert lock_stmt + "\n" in sql, f"{kind} 未匹配到标准锁语句块"
    lock_before_begin = sql.replace(lock_stmt + "\n", "", 1).replace(
        "BEGIN;\n", lock_stmt + "\nBEGIN;\n", 1
    )
    assert lock_before_begin != sql
    with pytest.raises(r.RebuildMismatch) as ei4:
        gsql.verify_generated_sql(
            lock_before_begin, kind=kind, expected_new=new_rows, expected_old=exp_old
        )
    assert "第一条语句必须是 BEGIN" in str(ei4.value)


@pytest.mark.parametrize("kind", ["p11", "p15", "p11b"])
def test_verify_generated_sql_rejects_missing_access_exclusive_lock(kind):
    """三份脚本事务内均必须有首条 ACCESS EXCLUSIVE 表锁。"""
    sql, new_rows, old_rows = _render_sample_by_kind(kind)
    exp_old = old_rows if kind == "p11b" else None

    if kind == "p15":
        lock_block = (
            "DO $$\n"
            "BEGIN\n"
            "    IF to_regclass('public.user_training_sets') IS NOT NULL THEN\n"
            "        LOCK TABLE public.training_sets, public.user_training_sets IN ACCESS EXCLUSIVE MODE;\n"
            "    ELSE\n"
            "        LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;\n"
            "    END IF;\n"
            "END $$;\n"
        )
        no_lock = sql.replace(lock_block, "", 1)
    else:
        no_lock = sql.replace("LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;\n", "")
    assert no_lock != sql
    with pytest.raises(r.RebuildMismatch) as ei1:
        gsql.verify_generated_sql(
            no_lock, kind=kind, expected_new=new_rows, expected_old=exp_old
        )
    assert "ACCESS EXCLUSIVE" in str(ei1.value)

    if kind == "p15":
        weak_lock = sql.replace(
            "LOCK TABLE public.training_sets, public.user_training_sets IN ACCESS EXCLUSIVE MODE;",
            "LOCK TABLE public.training_sets, public.user_training_sets IN SHARE MODE;",
            1,
        )
    else:
        weak_lock = sql.replace(
            "LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;",
            "LOCK TABLE training_sets IN SHARE MODE;",
        )
    assert weak_lock != sql
    with pytest.raises(r.RebuildMismatch) as ei2:
        gsql.verify_generated_sql(
            weak_lock, kind=kind, expected_new=new_rows, expected_old=exp_old
        )
    assert "ACCESS EXCLUSIVE" in str(ei2.value)


def test_verify_generated_sql_rejects_partial_expected_columns_or_wrong_values():
    """B41 / B48 / B58：期望表缺列或期望值与清单不一致均必须被拒。"""
    sql, new_rows, _ = _render_sample_by_kind("p11")

    # 篡改指纹（B48 / B58，使用合法 8 位小写十六进制以直接命中清单不一致判据）
    wrong_hash = sql.replace(_NEW_HASHES[0], "9999ffff")
    with pytest.raises(r.RebuildMismatch) as ei1:
        gsql.verify_generated_sql(wrong_hash, kind="p11", expected_new=new_rows)
    assert "不一致" in str(ei1.value) or "不符" in str(ei1.value)

    # 期望表缺列（B41：比如去掉 file_path 列定义与值）
    partial = sql.replace("    file_path      text,\n", "").replace(
        "'000001.SZ_1756656000.zip', ", ""
    ).replace(
        "'600519.SH_1762099200.zip', ", ""
    ).replace(
        "'000001.SZ_1762099200.zip', ", ""
    )
    assert partial != sql, "变异体未生效：file_path 列或相对路径字面量锚点未命中"
    assert "'000001.SZ_1756656000.zip', " not in partial
    with pytest.raises(r.RebuildMismatch) as ei2:
        gsql.verify_generated_sql(partial, kind="p11", expected_new=new_rows)
    assert "列集合不符" in str(ei2.value)


def test_verify_generated_sql_rejects_p15_identity_by_content_hash_only():
    """B62：P15 不得退回按 content_hash 认身份，必须按完整七元组精确匹配取主键。"""
    sql, new_rows, _ = _render_sample_by_kind("p15")

    bad_join = sql.replace(
        "    ON  e.stock_code     = t.stock_code\n"
        "    AND e.stock_name     = t.stock_name\n"
        "    AND e.start_datetime = t.start_datetime\n"
        "    AND e.end_datetime   = t.end_datetime\n"
        "    AND e.schema_version = t.schema_version\n"
        "    AND e.file_path      = t.file_path\n"
        "    AND e.content_hash   = t.content_hash;",
        "    ON  e.content_hash   = t.content_hash;",
    )
    assert bad_join != sql
    with pytest.raises(r.RebuildMismatch) as ei1:
        gsql.verify_generated_sql(bad_join, kind="p15", expected_new=new_rows)
    assert "七元组" in str(ei1.value) or "连接" in str(ei1.value)

    bad_update = sql.replace(
        " WHERE id IN (SELECT id FROM p15_targets);",
        " WHERE content_hash IN (SELECT content_hash FROM p15_expected);",
    )
    assert bad_update != sql
    with pytest.raises(r.RebuildMismatch) as ei2:
        gsql.verify_generated_sql(bad_update, kind="p15", expected_new=new_rows)
    assert "p15_targets" in str(ei2.value) or "主键" in str(ei2.value)


def test_verify_generated_sql_rejects_p11b_updating_lifecycle_columns_or_missing_pk_join():
    """P11b 只许按主键 id 更新 schema_version 与 content_hash，严禁动生命周期列或跳过双期望校验。"""
    sql, new_rows, old_rows = _render_sample_by_kind("p11b")

    # 1) UPDATE 偷改 status 列
    touch_status = sql.replace(
        "   SET schema_version = x.new_schema_version,\n"
        "       content_hash   = x.new_content_hash",
        "   SET schema_version = x.new_schema_version,\n"
        "       content_hash   = x.new_content_hash,\n"
        "       status         = 'unsent'",
    )
    with pytest.raises(r.RebuildMismatch) as ei1:
        gsql.verify_generated_sql(
            touch_status, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )
    assert "schema_version" in str(ei1.value) or "仅允许更新" in str(ei1.value)

    # 2) UPDATE 去掉 WHERE t.id = x.id
    no_pk = sql.replace(" WHERE t.id = x.id;", " WHERE t.stock_code = '000001.SZ';")
    with pytest.raises(r.RebuildMismatch) as ei2:
        gsql.verify_generated_sql(
            no_pk, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )
    assert "主键" in str(ei2.value)

    # 3) 删掉 p11b_old_expected 校验（用空 DO 替换第一个 DO 块）
    no_old_gate = sql.replace("p11b_old_expected\n    ) AS x;", "p11b_new_expected\n    ) AS x;")
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            no_old_gate, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )


def test_generate_all_sql_returns_verified_three_files(tmp_path):
    runbooks = _repo_root() / "docs" / "runbooks"
    manifest = gsql.load_rebuild_manifest(
        _write_manifest(tmp_path, _make_valid_manifest_dict())
    )
    rendered = gsql.generate_all_sql(
        manifest,
        p11_template_path=runbooks / gsql.P11_FILENAME,
        p15_template_path=runbooks / gsql.P15_FILENAME,
    )
    assert set(rendered.keys()) == set(gsql.GENERATED_SQL_FILENAMES)
    gsql.verify_generated_sql(
        rendered[gsql.P11_FILENAME], kind="p11", expected_new=manifest.new_rows
    )
    gsql.verify_generated_sql(
        rendered[gsql.P15_FILENAME], kind="p15", expected_new=manifest.new_rows
    )
    gsql.verify_generated_sql(
        rendered[gsql.P11B_FILENAME],
        kind="p11b",
        expected_new=manifest.new_rows,
        expected_old=manifest.old_rows,
    )


def test_write_sql_bundle_refuses_v1_archive_existing_files_and_template_paths(
    tmp_path, monkeypatch
):
    monkeypatch.setenv("HOME", str(tmp_path))
    archive = tmp_path / "qmt_trial_out"
    archive.mkdir()
    (archive / "000001.SZ_1756656000.zip").write_bytes(b"V1")

    rendered = {
        gsql.P11_FILENAME: "p11",
        gsql.P15_FILENAME: "p15",
        gsql.P11B_FILENAME: "p11b",
    }

    # 1) 归档目录与指向归档的 symlink
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(rendered, archive)
    link_dir = tmp_path / "archive-link"
    link_dir.symlink_to(archive, target_is_directory=True)
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(rendered, link_dir)
    assert sorted(p.name for p in archive.iterdir()) == ["000001.SZ_1756656000.zip"]

    # 2) 默认 overwrite=False 拒绝覆盖既有文件且一字节不动
    out_dir = tmp_path / "out"
    out_dir.mkdir()
    existing = out_dir / gsql.P11_FILENAME
    existing.write_bytes(b"KEEP-ME")
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(rendered, out_dir, overwrite=False)
    assert existing.read_bytes() == b"KEEP-ME"

    # 3) protected_template_paths 即使 overwrite=True 也拒绝覆写
    tpl_dir = tmp_path / "tpl"
    tpl_dir.mkdir()
    tpl_p11 = tpl_dir / gsql.P11_FILENAME
    tpl_p11.write_bytes(b"ORIGINAL-TEMPLATE")
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(
            rendered,
            tpl_dir,
            overwrite=True,
            protected_template_paths=(tpl_p11,),
        )
    assert tpl_p11.read_bytes() == b"ORIGINAL-TEMPLATE"

    # 4) protected_dirs 拒绝写入受保护目录及其子目录（即使 overwrite=True）
    prot_sub = gsql.REPO_RUNBOOKS_DIR / "nested_tmp"
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(
            rendered,
            prot_sub,
            overwrite=True,
            protected_dirs=(gsql.REPO_RUNBOOKS_DIR,),
        )
    assert not prot_sub.exists()


def test_write_sql_bundle_overwrite_writes_atomically_and_cleanups_tmp(tmp_path):
    out_dir = tmp_path / "out"
    out_dir.mkdir()
    (out_dir / gsql.P11_FILENAME).write_bytes(b"OLD")
    rendered = {
        gsql.P11_FILENAME: "new-p11",
        gsql.P15_FILENAME: "new-p15",
        gsql.P11B_FILENAME: "new-p11b",
    }
    written = gsql.write_sql_bundle(rendered, out_dir, overwrite=True)
    assert len(written) == 3
    for fname, text in rendered.items():
        assert (out_dir / fname).read_text(encoding="utf-8") == text
    assert not [p for p in out_dir.iterdir() if p.name.startswith(".sql-")]


def test_assert_sql_copies_byte_identical_passes_and_rejects_drift_or_same_dir(tmp_path):
    dir_a = tmp_path / "a"
    dir_b = tmp_path / "b"
    dir_a.mkdir()
    dir_b.mkdir()
    for fname in gsql.GENERATED_SQL_FILENAMES:
        (dir_a / fname).write_text(f"content-{fname}", encoding="utf-8")
        (dir_b / fname).write_text(f"content-{fname}", encoding="utf-8")

    # 正向对照
    gsql.assert_sql_copies_byte_identical(dir_a, dir_b)

    # 同目录自比 / symlink 自比
    with pytest.raises(r.RebuildMismatch) as ei_same:
        gsql.assert_sql_copies_byte_identical(dir_a, dir_a)
    assert "同一目录" in str(ei_same.value)
    sym_a = tmp_path / "sym-a"
    sym_a.symlink_to(dir_a, target_is_directory=True)
    with pytest.raises(r.RebuildMismatch):
        gsql.assert_sql_copies_byte_identical(dir_a, sym_a)

    # 单字节漂移（B48）
    (dir_b / gsql.P15_FILENAME).write_text(f"content-{gsql.P15_FILENAME}!", encoding="utf-8")
    with pytest.raises(r.RebuildMismatch) as ei_drift:
        gsql.assert_sql_copies_byte_identical(dir_a, dir_b)
    assert "不一致" in str(ei_drift.value)

    # 缺失 P11b（B67）
    (dir_b / gsql.P15_FILENAME).write_text(f"content-{gsql.P15_FILENAME}", encoding="utf-8")
    (dir_b / gsql.P11B_FILENAME).unlink()
    with pytest.raises(r.RebuildMismatch) as ei_miss:
        gsql.assert_sql_copies_byte_identical(dir_a, dir_b)
    assert gsql.P11B_FILENAME in str(ei_miss.value)


def test_cli_generates_two_byte_identical_bundles_from_manifest(
    tmp_path, monkeypatch, capsys
):
    monkeypatch.setenv("HOME", str(tmp_path))
    manifest_path = _write_manifest(tmp_path, _make_valid_manifest_dict())
    out_dir = tmp_path / "repo-copy"
    deploy_dir = tmp_path / "deploy-copy"

    rc = gsql.main([
        "--manifest", str(manifest_path),
        "--out-dir", str(out_dir),
        "--deploy-dir", str(deploy_dir),
    ])
    assert rc == 0
    out = capsys.readouterr().out
    for fname in gsql.GENERATED_SQL_FILENAMES:
        assert fname in out
        assert (out_dir / fname).is_file()
        assert (deploy_dir / fname).is_file()
    gsql.assert_sql_copies_byte_identical(out_dir, deploy_dir)


def test_cli_refuses_same_out_dir_and_deploy_dir(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    manifest_path = _write_manifest(tmp_path, _make_valid_manifest_dict())
    same_dir = tmp_path / "same"

    rc = gsql.main([
        "--manifest", str(manifest_path),
        "--out-dir", str(same_dir),
        "--deploy-dir", str(same_dir),
    ])
    assert rc != 0
    assert not same_dir.exists()


def test_cli_refuses_when_template_and_out_dir_overlap_protecting_repo_v1_sql(
    tmp_path, monkeypatch
):
    monkeypatch.setenv("HOME", str(tmp_path))
    manifest_path = _write_manifest(tmp_path, _make_valid_manifest_dict())
    tpl_dir = tmp_path / "tpl"
    tpl_dir.mkdir()
    runbooks = _repo_root() / "docs" / "runbooks"
    p11_copy = tpl_dir / gsql.P11_FILENAME
    p15_copy = tpl_dir / gsql.P15_FILENAME
    p11_orig = (runbooks / gsql.P11_FILENAME).read_bytes()
    p15_orig = (runbooks / gsql.P15_FILENAME).read_bytes()
    p11_copy.write_bytes(p11_orig)
    p15_copy.write_bytes(p15_orig)

    rc = gsql.main([
        "--manifest", str(manifest_path),
        "--out-dir", str(tpl_dir),
        "--p11-template", str(p11_copy),
        "--p15-template", str(p15_copy),
        "--overwrite",
    ])
    assert rc != 0
    assert p11_copy.read_bytes() == p11_orig
    assert p15_copy.read_bytes() == p15_orig


def test_cli_refuses_writing_into_repo_runbooks_dir(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    manifest_path = _write_manifest(tmp_path, _make_valid_manifest_dict())
    runbooks = gsql.REPO_RUNBOOKS_DIR
    p11_orig = (runbooks / gsql.P11_FILENAME).read_bytes()
    p15_orig = (runbooks / gsql.P15_FILENAME).read_bytes()
    p11b_orig = (runbooks / gsql.P11B_FILENAME).read_bytes()

    for args in (
        ["--manifest", str(manifest_path), "--out-dir", str(runbooks), "--overwrite"],
        [
            "--manifest", str(manifest_path),
            "--out-dir", str(tmp_path / "ok"),
            "--deploy-dir", str(runbooks / "sub"),
            "--overwrite",
        ],
    ):
        rc = gsql.main(args)
        assert rc != 0

    assert (runbooks / gsql.P11_FILENAME).read_bytes() == p11_orig
    assert (runbooks / gsql.P15_FILENAME).read_bytes() == p15_orig
    assert (runbooks / gsql.P11B_FILENAME).read_bytes() == p11b_orig
    assert not (runbooks / "sub").exists()


def test_cli_refuses_writing_into_v1_archive(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    archive = tmp_path / "qmt_trial_out"
    archive.mkdir()
    (archive / "000001.SZ_1756656000.zip").write_bytes(b"V1")
    manifest_path = _write_manifest(tmp_path, _make_valid_manifest_dict())

    assert gsql.main(["--manifest", str(manifest_path), "--out-dir", str(archive)]) != 0
    assert gsql.main([
        "--manifest", str(manifest_path),
        "--out-dir", str(tmp_path / "ok"),
        "--deploy-dir", str(archive),
    ]) != 0
    assert sorted(p.name for p in archive.iterdir()) == ["000001.SZ_1756656000.zip"]


def test_generate_all_sql_rejects_template_override_differing_outside_values(tmp_path):
    """Fix 1：即使外部传入自定义模板路径，非 VALUES 部分偏离仓库基准模板也必须被拒。"""
    runbooks = _repo_root() / "docs" / "runbooks"
    manifest = gsql.load_rebuild_manifest(
        _write_manifest(tmp_path, _make_valid_manifest_dict())
    )
    bad_p15 = tmp_path / gsql.P15_FILENAME
    p15_text = (runbooks / gsql.P15_FILENAME).read_bytes().decode("utf-8")
    tampered = p15_text.replace(
        "   SET status = 'unsent',",
        "   SET schema_version = 1,\n       status = 'unsent',",
        1,
    )
    assert tampered != p15_text
    bad_p15.write_bytes(tampered.encode("utf-8"))

    with pytest.raises(r.RebuildMismatch) as ei:
        gsql.generate_all_sql(
            manifest,
            p11_template_path=runbooks / gsql.P11_FILENAME,
            p15_template_path=bad_p15,
        )
    assert "基准" in str(ei.value) or "VALUES 之外" in str(ei.value)


def test_verify_generated_sql_rejects_p15_extra_set_column_or_non_null_lease():
    """Fix 1：P15 UPDATE 只能置 status='unsent' 且三列 lease 全 NULL，且 WHERE 严禁被放宽。"""
    sql, new_rows, _ = _render_sample_by_kind("p15")

    bad_set = sql.replace(
        "   SET status = 'unsent',",
        "   SET schema_version = 1,\n       status = 'unsent',",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(bad_set, kind="p15", expected_new=new_rows)

    bad_lease = sql.replace("lease_id = NULL,", "lease_id = gen_random_uuid(),", 1)
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(bad_lease, kind="p15", expected_new=new_rows)

    bad_where = sql.replace(
        " WHERE id IN (SELECT id FROM p15_targets);",
        " WHERE id IN (SELECT id FROM p15_targets) OR TRUE;",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(bad_where, kind="p15", expected_new=new_rows)

    bad_any_ne = sql.replace(
        " WHERE id IN (SELECT id FROM p15_targets);",
        " WHERE id <> ANY (SELECT id FROM p15_targets);",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(bad_any_ne, kind="p15", expected_new=new_rows)

    bad_limit_sub = sql.replace(
        " WHERE id IN (SELECT id FROM p15_targets);",
        " WHERE id IN (SELECT id FROM p15_targets LIMIT 1);",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(bad_limit_sub, kind="p15", expected_new=new_rows)

    bad_distinct_sub = sql.replace(
        " WHERE id IN (SELECT id FROM p15_targets);",
        " WHERE id IN (SELECT DISTINCT ON (id IS NOT NULL) id FROM p15_targets);",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(bad_distinct_sub, kind="p15", expected_new=new_rows)

    bad_upd_from = sql.replace(
        " WHERE id IN (SELECT id FROM p15_targets);",
        " FROM p15_expected WHERE id IN (SELECT id FROM p15_targets);",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(bad_upd_from, kind="p15", expected_new=new_rows)

    bad_tgt_cols = sql.replace(
        "INSERT INTO p15_targets (id)",
        "INSERT INTO p15_targets",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(bad_tgt_cols, kind="p15", expected_new=new_rows)


def test_verify_generated_sql_rejects_p11_unsafe_trailing_select():
    """Fix 1：P11 末尾只读 SELECT 不得带 INTO / FOR UPDATE / 异库表。"""
    sql, new_rows, _ = _render_sample_by_kind("p11")
    tail = "SELECT id, stock_code, content_hash, status, file_path FROM training_sets ORDER BY id;"
    assert tail in sql

    for bad_tail in (
        "SELECT id, stock_code INTO evil_copy FROM training_sets ORDER BY id;",
        "SELECT id, stock_code FROM training_sets ORDER BY id FOR UPDATE;",
        "SELECT id, stock_code FROM other_schema.training_sets ORDER BY id;",
        "SELECT id, sneaky_write() FROM training_sets ORDER BY id;",
        "SELECT id, stock_code FROM training_sets ORDER BY (id + 1);",
        "SELECT id, stock_code FROM training_sets ORDER BY id USING >;",
        "SELECT id, stock_code FROM training_sets ORDER BY id DESC;",
        "SELECT id, stock_code FROM training_sets ORDER BY id LIMIT 1;",
        "SELECT id, stock_code FROM training_sets ORDER BY id OFFSET 1;",
    ):
        mutated = sql.replace(tail, bad_tail, 1)
        with pytest.raises(r.RebuildMismatch):
            gsql.verify_generated_sql(mutated, kind="p11", expected_new=new_rows)


def test_verify_generated_sql_rejects_schema_qualified_relation_or_non_temp_expected_table():
    """Fix 2：拒绝带 schema 前缀的表（如 other.training_sets）、非 TEMP 表、无 ON COMMIT DROP 或改列类型。"""
    sql, new_rows, old_rows = _render_sample_by_kind("p11b")

    bad_lock = sql.replace(
        "LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;",
        "LOCK TABLE other_schema.training_sets IN ACCESS EXCLUSIVE MODE;",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            bad_lock, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )

    no_temp = sql.replace("CREATE TEMP TABLE p11b_old_expected", "CREATE TABLE p11b_old_expected", 1)
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            no_temp, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )

    no_drop = sql.replace(") ON COMMIT DROP;\n\nINSERT INTO p11b_old_expected", ");\n\nINSERT INTO p11b_old_expected", 1)
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            no_drop, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )

    bad_type = sql.replace("    stock_code     varchar(10),", "    stock_code     text,", 1)
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            bad_type, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )


def test_verify_generated_sql_rejects_p11b_or_true_where_disabled_do_or_reordered_stmts():
    """Fix 2：拦截 WHERE OR TRUE、失效的 IF 条件、空置生命周期检查与语句乱序。"""
    sql, new_rows, old_rows = _render_sample_by_kind("p11b")

    # 1) WHERE t.id = x.id OR TRUE
    or_true = sql.replace(" WHERE t.id = x.id;", " WHERE t.id = x.id OR TRUE;", 1)
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            or_true, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )

    # 2) UPDATE 右值改字面量 1（不再从 x.new_schema_version 取）
    bad_rhs = sql.replace("SET schema_version = x.new_schema_version,", "SET schema_version = 1,", 1)
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            bad_rhs, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )

    # 3) 保留 prev_* 标识符但把生命周期中止条件改成 IF FALSE
    disabled_lc = sql.replace("IF n_lifecycle_changed <> 0 THEN", "IF FALSE AND n_lifecycle_changed <> 0 THEN", 1)
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            disabled_lc, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )

    # 3b) 保留完整 IF 语句不改，但在 IF 前把结果变量清零（defeats check while leaving IF intact）
    reset_lc = sql.replace(
        "    IF n_lifecycle_changed <> 0 THEN",
        "    n_lifecycle_changed := 0;\n    IF n_lifecycle_changed <> 0 THEN",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            reset_lc, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )

    reset_extra = sql.replace(
        "    IF n_total <> 3 OR n_extra <> 0 OR n_missing <> 0 THEN",
        "    n_extra := 0;\n    IF n_total <> 3 OR n_extra <> 0 OR n_missing <> 0 THEN",
        1,
    )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            reset_extra, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )

    # 4) 把第 3 个 DO（新复核）挪到 UPDATE 之前（乱序）
    upd_stmt = (
        "UPDATE training_sets t\n"
        "   SET schema_version = x.new_schema_version,\n"
        "       content_hash   = x.new_content_hash\n"
        "  FROM p11b_targets x\n"
        " WHERE t.id = x.id;"
    )
    assert upd_stmt in sql
    reordered = sql.replace(upd_stmt + "\n\n", "", 1).replace("\nCOMMIT;", f"\n{upd_stmt}\n\nCOMMIT;", 1)
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            reordered, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )


def test_template_diff_preserves_crlf_and_rejects_line_ending_drift():
    """Fix 3：VALUES 之外仅行尾符从 LF 变 CRLF 也必须被结构 diff 拒绝。"""
    p11_tpl = (_repo_root() / "docs" / "runbooks" / gsql.P11_FILENAME).read_bytes().decode("utf-8")
    new_rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)
    rendered = gsql.render_p11_sql(p11_tpl, new_rows)

    crlf_drift = rendered.replace("BEGIN;\n", "BEGIN;\r\n", 1)
    with pytest.raises(r.RebuildMismatch) as ei:
        gsql.assert_template_diff_only_in_values(
            p11_tpl, crlf_drift, table_names=("p11_expected",)
        )
    assert "VALUES 之外" in str(ei.value) or "换行" in str(ei.value)

    # 纯 CRLF 模板在 render_p11_sql 中应保持 VALUES 之外全部 CRLF 不变
    p11_crlf = p11_tpl.replace("\n", "\r\n")
    rendered_crlf = gsql.render_p11_sql(p11_crlf, new_rows)
    assert "BEGIN;\r\n" in rendered_crlf
    assert "\r\nCOMMIT;" in rendered_crlf


def test_load_rebuild_manifest_rejects_duplicate_json_keys_bad_count_keys_and_trailing_newline(
    tmp_path,
):
    """Fix 4：拒绝 JSON 重键、非法 source_counts 键/类型、以及带尾随换行符的 hash。"""
    # 1) JSON 重键
    dup_json = tmp_path / "dup.json"
    raw = json.dumps(_make_valid_manifest_dict(), ensure_ascii=False)
    dup_raw = raw[:-1] + ', "statements_issued": 99}'
    dup_json.write_text(dup_raw, encoding="utf-8")
    with pytest.raises(r.RebuildMismatch) as ei_dup:
        gsql.load_rebuild_manifest(dup_json)
    assert "重复键" in str(ei_dup.value)

    # 2) source_counts 键不合法 / bool / 负值
    d_bad_keys = _make_valid_manifest_dict()
    d_bad_keys["source_counts_before"] = {"arbitrary": 1}
    d_bad_keys["source_counts_after"] = {"arbitrary": 1}
    with pytest.raises(r.RebuildMismatch):
        gsql.load_rebuild_manifest(_write_manifest(tmp_path, d_bad_keys, "bad_keys.json"))

    d_bool = _make_valid_manifest_dict()
    d_bool["source_counts_before"]["klines.count"] = True
    d_bool["source_counts_after"]["klines.count"] = True
    with pytest.raises(r.RebuildMismatch):
        gsql.load_rebuild_manifest(_write_manifest(tmp_path, d_bool, "bad_bool.json"))

    # 3) 带尾随 \n 的 content_hash（re.match + $ 的经典绕过）
    d_nl = _make_valid_manifest_dict()
    d_nl["new"][0]["content_hash"] = "1111aaaa\n"
    with pytest.raises(r.RebuildMismatch):
        gsql.load_rebuild_manifest(_write_manifest(tmp_path, d_nl, "bad_nl.json"))

    bad_rows = _make_rows(g.SCHEMA_VERSION, _NEW_HASHES)
    bad_rows[0]["content_hash"] = "1111aaaa\n"
    with pytest.raises(r.RebuildMismatch):
        gsql.format_expected_values(bad_rows)


def test_write_sql_bundle_unconditionally_protects_runbooks_and_cli_protects_manifest(
    tmp_path, monkeypatch
):
    """Fix 5：write_sql_bundle 无条件拒绝写入 docs/runbooks；CLI 禁止 --overwrite 覆写清单。"""
    monkeypatch.setenv("HOME", str(tmp_path))
    rendered = {
        gsql.P11_FILENAME: "p11",
        gsql.P15_FILENAME: "p15",
        gsql.P11B_FILENAME: "p11b",
    }

    # 不传 protected_dirs 时也必须无条件拒写 REPO_RUNBOOKS_DIR（含祖先 symlink 别名与大小写别名）
    prot_sub = gsql.REPO_RUNBOOKS_DIR / "unconditional_guard_test"
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(rendered, prot_sub, overwrite=True)
    assert not prot_sub.exists()

    anc_sym = tmp_path / "runbooks_anc_sym"
    anc_sym.symlink_to(gsql.REPO_RUNBOOKS_DIR, target_is_directory=True)
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(rendered, anc_sym / "sub", overwrite=True)
    assert not (gsql.REPO_RUNBOOKS_DIR / "sub").exists()

    case_alias = Path(str(gsql.REPO_RUNBOOKS_DIR).replace("/runbooks", "/Runbooks"))
    if case_alias.exists():
        with pytest.raises(r.RebuildMismatch) as ei_case:
            gsql.write_sql_bundle(rendered, case_alias / "case_sub", overwrite=True)
        assert "受保护目录" in str(ei_case.value)
        assert not (gsql.REPO_RUNBOOKS_DIR / "case_sub").exists()

        case_sym = tmp_path / "runbooks_case_sym_alias"
        case_sym.symlink_to(case_alias / "case_sym_target", target_is_directory=True)
        child_through_case_sym = case_sym / "child_not_symlink"
        assert not child_through_case_sym.is_symlink()
        with pytest.raises(r.RebuildMismatch) as ei_csym:
            gsql.write_sql_bundle(rendered, child_through_case_sym, overwrite=True)
        assert "受保护目录" in str(ei_csym.value)
        assert not (gsql.REPO_RUNBOOKS_DIR / "case_sym_target").exists()

    # 符号链接指向受保护目录，并通过其下非符号链接子路径写入（验证祖先检查而非 out_dir.is_symlink()）
    sym_nonexistent = tmp_path / "runbooks_sym_nonexistent"
    sym_nonexistent.symlink_to(gsql.REPO_RUNBOOKS_DIR / "sym_target", target_is_directory=True)
    child_through_sym = sym_nonexistent / "child"
    assert not child_through_sym.is_symlink()
    with pytest.raises(r.RebuildMismatch) as ei_sym:
        gsql.write_sql_bundle(rendered, child_through_sym, overwrite=True)
    assert "受保护目录" in str(ei_sym.value)
    assert not (gsql.REPO_RUNBOOKS_DIR / "sym_target").exists()

    # 清单路径正好命名在 --out-dir/<P11_FILENAME> 下时，即使 --overwrite 也必须拒写
    out_dir = tmp_path / "out"
    out_dir.mkdir()
    manifest_as_p11 = _write_manifest(
        out_dir, _make_valid_manifest_dict(), name=gsql.P11_FILENAME
    )
    orig_bytes = manifest_as_p11.read_bytes()
    rc = gsql.main([
        "--manifest", str(manifest_as_p11),
        "--out-dir", str(out_dir),
        "--overwrite",
    ])
    assert rc != 0
    assert manifest_as_p11.read_bytes() == orig_bytes


def test_write_sql_bundle_rollback_leaves_no_partial_bundle_on_mid_write_failure(
    tmp_path, monkeypatch
):
    """Fix 6：中途写盘失败不得留下半包（新建目录不残留、既有目录清理已挂文件）。"""
    import os as _os

    rendered = {
        gsql.P11_FILENAME: "p11",
        gsql.P15_FILENAME: "p15",
        gsql.P11B_FILENAME: "p11b",
    }
    new_dir = tmp_path / "brand-new-dir"
    real_fsync = _os.fsync
    calls = {"n": 0}

    def boom_fsync(fd):
        calls["n"] += 1
        if calls["n"] == 2:
            raise OSError("simulated disk error on 2nd file")
        return real_fsync(fd)

    monkeypatch.setattr(_os, "fsync", boom_fsync)
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(rendered, new_dir, overwrite=False)
    assert not new_dir.exists(), "整包暂存发布失败时不该留下半截输出目录"

    # 对已存在目录（overwrite=False），第 2 个文件挂载失败时必须清理第 1 个文件
    existing_dir = tmp_path / "existing"
    existing_dir.mkdir()
    calls["n"] = 0
    real_link = _os.link
    link_calls = {"n": 0}

    def boom_link(src, dst, **kw):
        link_calls["n"] += 1
        if link_calls["n"] == 2:
            raise OSError("simulated link failure on 2nd file")
        return real_link(src, dst, **kw)

    monkeypatch.setattr(_os, "fsync", real_fsync)
    monkeypatch.setattr(_os, "link", boom_link)
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(rendered, existing_dir, overwrite=False)
    assert list(existing_dir.iterdir()) == [], "已存在目录写入半途失败应回滚已挂文件"

    # 3) 对已存在目录在 staging 阶段（第 2 个文件 fsync 失败）也不得残留 .sql-*.tmp
    calls["n"] = 0
    monkeypatch.setattr(_os, "link", real_link)
    monkeypatch.setattr(_os, "fsync", boom_fsync)
    with pytest.raises(r.RebuildMismatch):
        gsql.write_sql_bundle(rendered, existing_dir, overwrite=False)
    assert list(existing_dir.iterdir()) == [], "已存在目录暂存第 2 个文件失败不应残留 .sql-*.tmp"


def test_assert_sql_copies_byte_identical_rejects_hardlink_symlink_and_stale_expected_content(
    tmp_path,
):
    """Fix 7：拒绝硬链接别名、符号链接别名，以及双副本一致但与已校验渲染内容不符。"""
    import os as _os

    dir_a = tmp_path / "a"
    dir_b = tmp_path / "b"
    dir_a.mkdir()
    dir_b.mkdir()
    expected = {fname: f"fresh-{fname}" for fname in gsql.GENERATED_SQL_FILENAMES}
    for fname, content in expected.items():
        (dir_a / fname).write_text(content, encoding="utf-8")
        (dir_b / fname).write_text(content, encoding="utf-8")

    # 正向对照
    gsql.assert_sql_copies_byte_identical(dir_a, dir_b, expected_contents=expected)

    # 1) 硬链接别名
    (dir_b / gsql.P11_FILENAME).unlink()
    _os.link(dir_a / gsql.P11_FILENAME, dir_b / gsql.P11_FILENAME)
    with pytest.raises(r.RebuildMismatch) as ei_hl:
        gsql.assert_sql_copies_byte_identical(dir_a, dir_b, expected_contents=expected)
    assert "硬链接" in str(ei_hl.value) or "同一文件" in str(ei_hl.value)

    # 2) 符号链接别名
    (dir_b / gsql.P11_FILENAME).unlink()
    (dir_b / gsql.P11_FILENAME).symlink_to(dir_a / gsql.P11_FILENAME)
    with pytest.raises(r.RebuildMismatch) as ei_sl:
        gsql.assert_sql_copies_byte_identical(dir_a, dir_b, expected_contents=expected)
    assert "符号链接" in str(ei_sl.value)

    # 3) 两副本互相同步但与 expected_contents 不一致
    (dir_b / gsql.P11_FILENAME).unlink()
    (dir_a / gsql.P11_FILENAME).write_text("stale", encoding="utf-8")
    (dir_b / gsql.P11_FILENAME).write_text("stale", encoding="utf-8")
    with pytest.raises(r.RebuildMismatch) as ei_stale:
        gsql.assert_sql_copies_byte_identical(dir_a, dir_b, expected_contents=expected)
    assert "不一致" in str(ei_stale.value)


def test_verify_and_diff_reject_insert_returning_with_and_on_conflict():
    """Fix A：期望表及业务表 INSERT 均拒绝 RETURNING / WITH / ON CONFLICT / LIMIT 注入。"""
    import pglast

    sql, new_rows, old_rows = _render_sample_by_kind("p11b")
    target = f"     '000001.SZ_1762099200.zip', '{_NEW_HASHES[2]}');"
    assert sql.count(target) == 1
    with_ret = sql.replace(target, target.replace(";", "\n     RETURNING stock_code;", 1), 1)
    assert with_ret != sql
    assert len(pglast.parse_sql(gsql._strip_and_verify_psql_meta(with_ret))) > 0
    with pytest.raises(r.RebuildMismatch):
        gsql.assert_template_diff_only_in_values(
            gsql.P11B_TEMPLATE,
            with_ret,
            table_names=("p11b_old_expected", "p11b_new_expected"),
            expected_old_rows=1,
            expected_new_rows=len(r.PINNED_TARGETS),
        )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            with_ret, kind="p11b", expected_new=new_rows, expected_old=old_rows
        )


def test_container_mode_verifies_historical_p11b_and_fixture(tmp_path):
    """显式 file_path_mode='container' 校验历史 P4-3 p11b SQL、夹具与容器模式清单。"""
    fx = json.loads(
        (_repo_root() / "backend" / "tests" / "fixtures" / "p4_3_v2_manifest_tuples.json").read_text(
            encoding="utf-8"
        )
    )
    p11b_hist = (
        _repo_root() / "docs" / "runbooks" / "2026-08-24-qmt-nas-p11b-update-training-sets.sql"
    ).read_text(encoding="utf-8")

    # 历史容器视图通过（显式声明 HISTORICAL_V2_SCHEMA_VERSION）
    gsql.verify_generated_sql(
        p11b_hist,
        kind="p11b",
        expected_new=fx["new"],
        expected_old=fx["old"],
        file_path_mode="container",
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
    )
    # 现行默认相对视图必须拒绝历史容器 p11b
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            p11b_hist,
            kind="p11b",
            expected_new=fx["new"],
            expected_old=fx["old"],
        )

    # load_rebuild_manifest 在 container 模式下接受历史容器清单，默认 relative 模式下拒绝
    cont_manifest_path = _write_manifest(
        tmp_path, _make_valid_manifest_dict(file_path_mode="container"), name="cont.json"
    )
    cont_manifest = gsql.load_rebuild_manifest(cont_manifest_path, file_path_mode="container")
    assert all(row["file_path"].startswith("/data/training-sets/") for row in cont_manifest.new_rows)
    with pytest.raises(r.RebuildMismatch):
        gsql.load_rebuild_manifest(cont_manifest_path)


def test_default_render_and_verify_reject_historical_v2_schema_version():
    """默认未显式传入 expect_schema_version 时，render/verify 必须拒绝历史 v2 行。"""
    p11c_sql, _, expected_old, expected_new = _live_p11c_inputs()
    fx = json.loads(
        (_repo_root() / "backend" / "tests" / "fixtures" / "p4_3_v2_manifest_tuples.json").read_text(
            encoding="utf-8"
        )
    )
    p11b_hist = (
        _repo_root() / "docs" / "runbooks" / "2026-08-24-qmt-nas-p11b-update-training-sets.sql"
    ).read_text(encoding="utf-8")

    with pytest.raises(r.RebuildMismatch):
        gsql.render_p11b_sql(fx["old"], fx["new"], file_path_mode="container")
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(
            p11b_hist,
            kind="p11b",
            expected_new=fx["new"],
            expected_old=fx["old"],
            file_path_mode="container",
        )
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_p11c_sql(p11c_sql, expected_old=expected_old, expected_new=expected_new)


def _live_p11c_inputs() -> tuple[str, str, list[dict], list[dict]]:
    runbooks = _repo_root() / "docs" / "runbooks"
    fx = json.loads(
        (_repo_root() / "backend" / "tests" / "fixtures" / "p4_3_v2_manifest_tuples.json").read_text(
            encoding="utf-8"
        )
    )
    expected_old = fx["new"]  # 容器路径 v2 三行
    expected_new = r.project_rows_to_relative(expected_old, source_mode="container")
    p11c_sql = (runbooks / "2026-12-02-qmt-nas-p11c-relativize-file-path.sql").read_text(
        encoding="utf-8"
    )
    p11c_rb_sql = (runbooks / "2026-12-02-qmt-nas-p11c-rollback-file-path.sql").read_text(
        encoding="utf-8"
    )
    return p11c_sql, p11c_rb_sql, expected_old, expected_new


def test_verify_p11c_and_p11c_rollback_accept_live_scripts():
    """正向对照：仓库真实 p11c 与 p11c-rollback 脚本通过 AST 校验。"""
    p11c_sql, p11c_rb_sql, expected_old, expected_new = _live_p11c_inputs()
    gsql.verify_p11c_sql(
        p11c_sql,
        expected_old=expected_old,
        expected_new=expected_new,
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
    )
    gsql.verify_p11c_rollback_sql(
        p11c_rb_sql,
        expected_old=expected_old,
        expected_new=expected_new,
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
    )


def test_verify_p11c_and_rollback_reject_missing_on_error_stop_and_split_tx():
    """变异 1 & 2：缺 \\set ON_ERROR_STOP on 与分裂事务/缺 BEGIN/COMMIT 均必拒。"""
    p11c_sql, p11c_rb_sql, expected_old, expected_new = _live_p11c_inputs()
    for fn, sql in (
        (gsql.verify_p11c_sql, p11c_sql),
        (gsql.verify_p11c_rollback_sql, p11c_rb_sql),
    ):
        no_stop = sql.replace("\\set ON_ERROR_STOP on\n", "")
        assert no_stop != sql
        with pytest.raises(r.RebuildMismatch, match="ON_ERROR_STOP"):
            fn(
                no_stop,
                expected_old=expected_old,
                expected_new=expected_new,
                expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
            )

        split_tx = sql.replace(
            "CREATE TEMP TABLE p11c_old_expected",
            "COMMIT;\nBEGIN;\nCREATE TEMP TABLE p11c_old_expected",
            1,
        )
        assert split_tx != sql
        with pytest.raises(r.RebuildMismatch):
            fn(
                split_tx,
                expected_old=expected_old,
                expected_new=expected_new,
                expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
            )


def test_verify_p11c_and_rollback_reject_missing_or_weak_lock():
    """变异 3：缺失或降级 LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE 必拒。"""
    p11c_sql, p11c_rb_sql, expected_old, expected_new = _live_p11c_inputs()
    for fn, sql in (
        (gsql.verify_p11c_sql, p11c_sql),
        (gsql.verify_p11c_rollback_sql, p11c_rb_sql),
    ):
        no_lock = sql.replace("LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;\n", "")
        assert no_lock != sql
        with pytest.raises(r.RebuildMismatch, match="ACCESS EXCLUSIVE"):
            fn(
                no_lock,
                expected_old=expected_old,
                expected_new=expected_new,
                expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
            )

        weak_lock = sql.replace(
            "LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;",
            "LOCK TABLE public.training_sets IN SHARE MODE;",
        )
        assert weak_lock != sql
        with pytest.raises(r.RebuildMismatch, match="ACCESS EXCLUSIVE"):
            fn(
                weak_lock,
                expected_old=expected_old,
                expected_new=expected_new,
                expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
            )


def test_verify_p11c_and_rollback_reject_broken_six_col_prefix_pairing():
    """变异 4：p11c_old_expected 与 p11c_new_expected 非 6 列+prefix 配对必拒。"""
    p11c_sql, p11c_rb_sql, expected_old, expected_new = _live_p11c_inputs()
    for fn, sql in (
        (gsql.verify_p11c_sql, p11c_sql),
        (gsql.verify_p11c_rollback_sql, p11c_rb_sql),
    ):
        # 4a) DO#1 去掉 prefix 校验
        no_prefix_do = sql.replace(
            "WHERE o.file_path = '/data/training-sets/' || n.file_path;",
            "WHERE o.file_path <> '';",
            1,
        )
        assert no_prefix_do != sql
        with pytest.raises(r.RebuildMismatch):
            fn(
                no_prefix_do,
                expected_old=expected_old,
                expected_new=expected_new,
                expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
            )

        # 4b) DO#1 少连接一列（content_hash）
        missing_col_do = sql.replace(
            "        AND o.content_hash   = n.content_hash\n     WHERE o.file_path",
            "     WHERE o.file_path",
            1,
        )
        assert missing_col_do != sql
        with pytest.raises(r.RebuildMismatch):
            fn(
                missing_col_do,
                expected_old=expected_old,
                expected_new=expected_new,
                expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
            )

        # 4c) INSERT INTO p11c_targets 少连接 prefix
        no_prefix_ins = sql.replace(
            "   AND o.file_path       = '/data/training-sets/' || n.file_path;",
            ";",
            1,
        )
        assert no_prefix_ins != sql
        with pytest.raises(r.RebuildMismatch):
            fn(
                no_prefix_ins,
                expected_old=expected_old,
                expected_new=expected_new,
                expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
            )


def test_verify_p11c_and_rollback_reject_non_file_path_update_or_missing_lifecycle_check():
    """变异 5 & 6：UPDATE 更新非 file_path 列，或缺 4 个生命周期列不变校验必拒。"""
    p11c_sql, p11c_rb_sql, expected_old, expected_new = _live_p11c_inputs()
    for fn, sql, rhs_col in (
        (gsql.verify_p11c_sql, p11c_sql, "new_file_path"),
        (gsql.verify_p11c_rollback_sql, p11c_rb_sql, "old_file_path"),
    ):
        # 变异 5：UPDATE 偷改 status
        bad_upd = sql.replace(
            f"   SET file_path = x.{rhs_col}",
            f"   SET file_path = x.{rhs_col},\n       status = 'unsent'",
            1,
        )
        assert bad_upd != sql
        with pytest.raises(r.RebuildMismatch, match="file_path"):
            fn(
                bad_upd,
                expected_old=expected_old,
                expected_new=expected_new,
                expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
            )

        # 变异 6：DO#3 缺任一生命周期列不变校验（分别删掉 4 列中的一列）
        for lc_col in ("prev_status", "prev_lease_id", "prev_lease_expires_at", "prev_reserved_at"):
            mut_lc = sql.replace(f"x.{lc_col}", "NULL", 1)
            assert mut_lc != sql
            with pytest.raises(r.RebuildMismatch):
                fn(
                    mut_lc,
                    expected_old=expected_old,
                    expected_new=expected_new,
                    expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
                )


def test_verify_p11c_rollback_rejects_missing_constraint_absence_guard_and_except_all():
    """变异 7 & 8：p11c-rollback 未检 ck_training_sets_file_path_relative 不存在，或双向 EXCEPT ALL 被破坏必拒。"""
    p11c_sql, p11c_rb_sql, expected_old, expected_new = _live_p11c_inputs()

    # 变异 7：p11c-rollback 删掉 pg_constraint 检查（仅保留 n_constraint := 0 或移除检查）
    no_con_guard = p11c_rb_sql.replace(
        "IF n_constraint <> 0 THEN",
        "IF FALSE AND n_constraint <> 0 THEN",
        1,
    )
    assert no_con_guard != p11c_rb_sql
    with pytest.raises(r.RebuildMismatch, match="ck_training_sets_file_path_relative"):
        gsql.verify_p11c_rollback_sql(
            no_con_guard,
            expected_old=expected_old,
            expected_new=expected_new,
            expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
        )

    no_con_name = p11c_rb_sql.replace(
        "con.conname = 'ck_training_sets_file_path_relative'",
        "con.conname = 'some_other_constraint'",
        1,
    )
    assert no_con_name != p11c_rb_sql
    with pytest.raises(r.RebuildMismatch, match="ck_training_sets_file_path_relative"):
        gsql.verify_p11c_rollback_sql(
            no_con_name,
            expected_old=expected_old,
            expected_new=expected_new,
            expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
        )

    # 变异 8：破坏双向 EXCEPT ALL（把新期望替换成旧期望）
    broken_except = p11c_sql.replace("FROM p11c_new_expected\n    ) AS x;", "FROM p11c_old_expected\n    ) AS x;", 1)
    assert broken_except != p11c_sql
    with pytest.raises(r.RebuildMismatch, match="EXCEPT ALL"):
        gsql.verify_p11c_sql(
            broken_except,
            expected_old=expected_old,
            expected_new=expected_new,
            expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
        )


def test_verify_generated_sql_p15_includes_2table_lock_0007_guards_and_child_cleanup():
    """P15 模板须具备 0007 双表排他锁、kline.legacy_tenant 校验、多租户/completed 阻断及子表先删。"""
    sql, new_rows, _ = _render_sample_by_kind("p15")
    gsql.verify_generated_sql(sql, kind="p15", expected_new=new_rows)
    assert "LOCK TABLE public.training_sets, public.user_training_sets IN ACCESS EXCLUSIVE MODE;" in sql
    assert "LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;" in sql
    assert "current_setting('kline.legacy_tenant', true)" in sql
    assert r"^[A-Za-z0-9._:@-]{1,128}$" in sql
    assert "user_id <>" in sql
    assert "status = 'completed'" in sql
    del_pos = sql.find("DELETE FROM public.user_training_sets")
    upd_pos = sql.find("UPDATE public.training_sets")
    assert del_pos != -1 and upd_pos != -1 and del_pos < upd_pos


def test_verify_generated_sql_rejects_p15_missing_or_weak_2table_lock():
    """P15 缺失 user_training_sets 联合锁、降级或删掉 0006 兼容分支锁均必拒。"""
    sql, new_rows, _ = _render_sample_by_kind("p15")

    single_table_only = sql.replace(
        "LOCK TABLE public.training_sets, public.user_training_sets IN ACCESS EXCLUSIVE MODE;",
        "LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;",
        1,
    )
    assert single_table_only != sql
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(single_table_only, kind="p15", expected_new=new_rows)

    weak_else = sql.replace(
        "        LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;",
        "        LOCK TABLE public.training_sets IN SHARE MODE;",
        1,
    )
    assert weak_else != sql
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(weak_else, kind="p15", expected_new=new_rows)


def test_verify_generated_sql_rejects_p15_missing_legacy_tenant_or_state_guards():
    """P15 缺失 kline.legacy_tenant 校验、非遗留租户阻断或 completed 阻断均必拒。"""
    sql, new_rows, _ = _render_sample_by_kind("p15")

    no_regex = sql.replace(r"^[A-Za-z0-9._:@-]{1,128}$", ".*", 1)
    assert no_regex != sql
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(no_regex, kind="p15", expected_new=new_rows)

    no_tenant_guard = sql.replace("user_id <> v_legacy_tenant", "FALSE", 1)
    assert no_tenant_guard != sql
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(no_tenant_guard, kind="p15", expected_new=new_rows)

    no_completed_guard = sql.replace("status = 'completed'", "FALSE", 1)
    assert no_completed_guard != sql
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(no_completed_guard, kind="p15", expected_new=new_rows)


def test_verify_generated_sql_rejects_p15_missing_or_late_child_cleanup():
    """P15 缺失子表清理、子表清理晚于父表 UPDATE 或缺少 WHERE 子句均必拒。"""
    sql, new_rows, _ = _render_sample_by_kind("p15")

    no_where_del = sql.replace(
        "DELETE FROM public.user_training_sets\n         WHERE training_set_id IN (SELECT id FROM p15_targets);",
        "DELETE FROM public.user_training_sets;",
        1,
    )
    assert no_where_del != sql
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(no_where_del, kind="p15", expected_new=new_rows)

    child_block = (
        "DO $$\n"
        "DECLARE left_cnt int;\n"
        "BEGIN\n"
        "    IF to_regclass('public.user_training_sets') IS NOT NULL THEN\n"
        "        DELETE FROM public.user_training_sets\n"
        "         WHERE training_set_id IN (SELECT id FROM p15_targets);\n"
        "        SELECT count(*) INTO left_cnt\n"
        "          FROM public.user_training_sets\n"
        "         WHERE training_set_id IN (SELECT id FROM p15_targets);\n"
        "        IF left_cnt <> 0 THEN\n"
        "            RAISE EXCEPTION 'P15 GATE FAIL: public.user_training_sets 清理后仍有 % 行残留', left_cnt;\n"
        "        END IF;\n"
        "    END IF;\n"
        "END $$;\n\n"
    )
    assert child_block in sql
    upd_stmt = (
        "UPDATE public.training_sets\n"
        "   SET status = 'unsent',\n"
        "       lease_id = NULL,\n"
        "       lease_expires_at = NULL,\n"
        "       reserved_at = NULL\n"
        " WHERE id IN (SELECT id FROM p15_targets);\n\n"
    )
    assert upd_stmt in sql
    late_child = sql.replace(child_block + upd_stmt, upd_stmt + child_block, 1)
    assert late_child != sql
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(late_child, kind="p15", expected_new=new_rows)

    no_post_uts = sql.replace("SELECT count(*) INTO uts_bad FROM public.user_training_sets;", "uts_bad := 0;", 1)
    assert no_post_uts != sql
    with pytest.raises(r.RebuildMismatch):
        gsql.verify_generated_sql(no_post_uts, kind="p15", expected_new=new_rows)


def test_verify_generated_sql_rejects_p15_unqualified_training_sets_and_do_tampering():
    """Major #3：P15 所有 training_sets 引用必须限定 public.training_sets，且 DO 块不得注入 RETURN 或隐藏语句。"""
    sql, new_rows, _ = _render_sample_by_kind("p15")

    # 1. 顶级语句或 DO 块内退化为未限定 training_sets 均必拒
    for qualified, unqualified in (
        ("SELECT count(*) INTO n_total FROM public.training_sets;", "SELECT count(*) INTO n_total FROM training_sets;"),
        ("schema_version, file_path, content_hash FROM public.training_sets\n        EXCEPT ALL", "schema_version, file_path, content_hash FROM training_sets\n        EXCEPT ALL"),
        ("EXCEPT ALL\n        SELECT stock_code, stock_name, start_datetime, end_datetime,\n               schema_version, file_path, content_hash FROM public.training_sets",
         "EXCEPT ALL\n        SELECT stock_code, stock_name, start_datetime, end_datetime,\n               schema_version, file_path, content_hash FROM training_sets"),
        ("FROM public.training_sets t", "FROM training_sets t"),
        ("UPDATE public.training_sets", "UPDATE training_sets"),
        ("SELECT count(*) INTO bad FROM public.training_sets", "SELECT count(*) INTO bad FROM training_sets"),
    ):
        assert qualified in sql, f"P15 尚未将 {qualified!r} 限定为 public.training_sets"
        mutated = sql.replace(qualified, unqualified, 1)
        assert mutated != sql
        with pytest.raises(r.RebuildMismatch):
            gsql.verify_generated_sql(mutated, kind="p15", expected_new=new_rows)

    # 2. 任意 P15 DO 块内注入 RETURN;（含带注释伪装）必拒
    for anchor, injected in (
        (
            "    IF to_regclass('public.user_training_sets') IS NOT NULL THEN\n",
            "    RETURN;\n    IF to_regclass('public.user_training_sets') IS NOT NULL THEN\n",
        ),
        (
            "    SELECT count(*) INTO n_expected FROM p15_expected;\n",
            "    RETURN; -- skip gate\n    SELECT count(*) INTO n_expected FROM p15_expected;\n",
        ),
        (
            "    SELECT count(*) INTO n FROM p15_targets;\n",
            "    RETURN;\n    SELECT count(*) INTO n FROM p15_targets;\n",
        ),
        (
            "        DELETE FROM public.user_training_sets\n",
            "        RETURN;\n        DELETE FROM public.user_training_sets\n",
        ),
        (
            "    SELECT count(*) INTO bad FROM public.training_sets\n",
            "    RETURN;\n    SELECT count(*) INTO bad FROM public.training_sets\n",
        ),
    ):
        assert anchor in sql, f"未找到锚点 {anchor!r}"
        mutated_ret = sql.replace(anchor, injected, 1)
        with pytest.raises(r.RebuildMismatch):
            gsql.verify_generated_sql(mutated_ret, kind="p15", expected_new=new_rows)

    # 3. P15 DO 块内追加隐藏语句必拒
    for end_anchor, extra_stmt in (
        (
            "        LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;\n    END IF;\nEND $$;",
            "        LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;\n    END IF;\n    DELETE FROM public.training_sets;\nEND $$;",
        ),
        (
            "        IF EXISTS (SELECT 1 FROM public.user_training_sets WHERE status = 'completed') THEN\n"
            "            RAISE EXCEPTION\n"
            "                'P15 GATE FAIL: public.user_training_sets 存在 status = completed 终态记录，拒绝复位';\n"
            "        END IF;\n"
            "    END IF;\n"
            "END $$;",
            "        IF EXISTS (SELECT 1 FROM public.user_training_sets WHERE status = 'completed') THEN\n"
            "            RAISE EXCEPTION\n"
            "                'P15 GATE FAIL: public.user_training_sets 存在 status = completed 终态记录，拒绝复位';\n"
            "        END IF;\n"
            "    END IF;\n"
            "    n_extra := 0;\n"
            "END $$;",
        ),
        (
            "        IF left_cnt <> 0 THEN\n"
            "            RAISE EXCEPTION 'P15 GATE FAIL: public.user_training_sets 清理后仍有 % 行残留', left_cnt;\n"
            "        END IF;\n"
            "    END IF;\n"
            "END $$;",
            "        IF left_cnt <> 0 THEN\n"
            "            RAISE EXCEPTION 'P15 GATE FAIL: public.user_training_sets 清理后仍有 % 行残留', left_cnt;\n"
            "        END IF;\n"
            "    END IF;\n"
            "    RAISE NOTICE 'sneaky';\n"
            "END $$;",
        ),
        (
            "    RAISE NOTICE 'P15 GATE PASS: 3 行全部 unsent 且 lease 三列全 NULL';\nEND $$;",
            "    RAISE NOTICE 'P15 GATE PASS: 3 行全部 unsent 且 lease 三列全 NULL';\n    DELETE FROM public.training_sets;\nEND $$;",
        ),
    ):
        assert end_anchor in sql, f"未找到结束锚点 {end_anchor!r}"
        mutated_extra = sql.replace(end_anchor, extra_stmt, 1)
        with pytest.raises(r.RebuildMismatch):
            gsql.verify_generated_sql(mutated_extra, kind="p15", expected_new=new_rows)


def test_verify_generated_sql_rejects_p15_except_all_limit_offset_and_target_spoofing():
    """Major #2：P15 双向 EXCEPT ALL 与外层 count(*) 均必须拒绝 LIMIT / OFFSET / 排序 / 伪造投影列。"""
    sql, new_rows, _ = _render_sample_by_kind("p15")

    extra_block = (
        "    SELECT count(*) INTO n_extra FROM (\n"
        "        SELECT stock_code, stock_name, start_datetime, end_datetime,\n"
        "               schema_version, file_path, content_hash FROM public.training_sets\n"
        "        EXCEPT ALL\n"
        "        SELECT stock_code, stock_name, start_datetime, end_datetime,\n"
        "               schema_version, file_path, content_hash FROM p15_expected\n"
        "    ) AS x;"
    )
    assert extra_block in sql

    mutations = [
        # 1. EXCEPT ALL ... LIMIT 0
        extra_block.replace(
            "FROM p15_expected\n    ) AS x;",
            "FROM p15_expected LIMIT 0\n    ) AS x;",
        ),
        # 2. EXCEPT ALL ... OFFSET 10
        extra_block.replace(
            "FROM p15_expected\n    ) AS x;",
            "FROM p15_expected OFFSET 10\n    ) AS x;",
        ),
        # 3. (SELECT ... FROM public.training_sets LIMIT 0) EXCEPT ALL ...
        extra_block.replace(
            "        SELECT stock_code, stock_name, start_datetime, end_datetime,\n"
            "               schema_version, file_path, content_hash FROM public.training_sets\n"
            "        EXCEPT ALL",
            "        (SELECT stock_code, stock_name, start_datetime, end_datetime,\n"
            "                schema_version, file_path, content_hash FROM public.training_sets LIMIT 0)\n"
            "        EXCEPT ALL",
        ),
        # 4. ... EXCEPT ALL (SELECT ... FROM p15_expected OFFSET 1)
        extra_block.replace(
            "        SELECT stock_code, stock_name, start_datetime, end_datetime,\n"
            "               schema_version, file_path, content_hash FROM p15_expected\n",
            "        (SELECT stock_code, stock_name, start_datetime, end_datetime,\n"
            "                schema_version, file_path, content_hash FROM p15_expected OFFSET 1)\n",
        ),
        # 5. Outer SELECT count(*) FROM (...) AS d OFFSET 1 / LIMIT 0 / ORDER BY 1 / FOR UPDATE
        extra_block.replace(") AS x;", ") AS d OFFSET 1;"),
        extra_block.replace(") AS x;", ") AS d LIMIT 0;"),
        extra_block.replace(") AS x;", ") AS d ORDER BY 1;"),
        extra_block.replace(") AS x;", ") AS d FOR UPDATE;"),
        # 6. Spoofed projection list: extra literal, cast, alias spoof
        extra_block.replace(
            "SELECT stock_code, stock_name,",
            "SELECT stock_code, 'spoof', stock_name,",
            1,
        ),
        extra_block.replace(
            "SELECT stock_code, stock_name,",
            "SELECT stock_code::text, stock_name,",
            1,
        ),
        extra_block.replace(
            "SELECT stock_code, stock_name,",
            "SELECT 'spoof' AS stock_code, stock_name,",
            1,
        ),
        extra_block.replace(
            "SELECT stock_code, stock_name,",
            "SELECT stock_name AS stock_code, stock_name,",
            1,
        ),
        # 7. Relation alias or column alias list swapping columns in EXCEPT ALL
        extra_block.replace(
            "FROM public.training_sets\n",
            "FROM public.training_sets AS t(stock_code, stock_name, end_datetime, start_datetime, schema_version, file_path, content_hash)\n",
        ),
        extra_block.replace(
            "FROM public.training_sets\n",
            "FROM public.training_sets AS t\n",
        ),
    ]

    for idx, mut_block in enumerate(mutations, start=1):
        assert mut_block != extra_block, f"mutation #{idx} did not change block"
        mut_sql = sql.replace(extra_block, mut_block, 1)
        with pytest.raises(r.RebuildMismatch, match=r".+"):
            gsql.verify_generated_sql(mut_sql, kind="p15", expected_new=new_rows)

    # Also test q_missing outer OFFSET 1, inner LIMIT 0, and column alias list
    missing_block = (
        "    SELECT count(*) INTO n_missing FROM (\n"
        "        SELECT stock_code, stock_name, start_datetime, end_datetime,\n"
        "               schema_version, file_path, content_hash FROM p15_expected\n"
        "        EXCEPT ALL\n"
        "        SELECT stock_code, stock_name, start_datetime, end_datetime,\n"
        "               schema_version, file_path, content_hash FROM public.training_sets\n"
        "    ) AS x;"
    )
    assert missing_block in sql
    for bad_missing in (
        missing_block.replace(") AS x;", ") AS d OFFSET 1;"),
        missing_block.replace("FROM public.training_sets\n", "FROM public.training_sets LIMIT 0\n"),
        missing_block.replace(
            "FROM public.training_sets\n",
            "FROM public.training_sets AS t(stock_code, stock_name, end_datetime, start_datetime, schema_version, file_path, content_hash)\n",
        ),
    ):
        with pytest.raises(r.RebuildMismatch):
            gsql.verify_generated_sql(
                sql.replace(missing_block, bad_missing, 1), kind="p15", expected_new=new_rows
            )

