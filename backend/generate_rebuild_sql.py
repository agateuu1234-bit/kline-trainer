# backend/generate_rebuild_sql.py
"""切片一 P4 片 2（R3）：由 P4-1 产出的 7 键清单 JSON 生成 P11 / P15 / P11b 三份 SQL。

⛔ 唯一旧值来源：本模块**只读取** P4-1 产出的 7 键清单 JSON（`old` 与 `new` 七元组），
   ⛔ 严禁自行解析既有 `p11` SQL 取旧值。
⛔ 严禁触碰生产环境、NAS 或仓库内现有第 1 代 `p11` / `p15` SQL 文件。
"""
from __future__ import annotations

import json
import re
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path

from pglast import parse_sql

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


_SAFE_SQL_STR_RE = re.compile(r"^[A-Za-z0-9._:/-]+$")


def _validate_safe_sql_literal(value: str, *, field: str) -> str:
    if not isinstance(value, str) or not value or not _SAFE_SQL_STR_RE.match(value):
        raise RebuildMismatch(
            f"字段 {field} 包含不允许的 SQL 字面量字符：{value!r}"
        )
    if "--" in value or "/*" in value or "*/" in value:
        raise RebuildMismatch(
            f"字段 {field} 包含 SQL 注释界定符：{value!r}"
        )
    return value


def format_expected_values(rows: Sequence[dict]) -> list[str]:
    """按 P11/P15 现有缩进格式把七元组渲染为 SQL `VALUES` 行列表。"""
    if not rows:
        raise RebuildMismatch("期望七元组列表为空，无法格式化 VALUES")
    lines: list[str] = []
    last_idx = len(rows) - 1
    for i, row in enumerate(rows):
        code = _validate_safe_sql_literal(row["stock_code"], field="stock_code")
        name = _validate_safe_sql_literal(row["stock_name"], field="stock_name")
        fp = _validate_safe_sql_literal(row["file_path"], field="file_path")
        h = _validate_safe_sql_literal(row["content_hash"], field="content_hash")
        start_dt = int(row["start_datetime"])
        end_dt = int(row["end_datetime"])
        sv = int(row["schema_version"])
        sep = ";" if i == last_idx else ","
        lines.append(
            f"    ('{code}', '{name}', {start_dt}, {end_dt}, {sv},"
        )
        lines.append(f"     '{fp}', '{h}'){sep}")
    return lines


def _locate_values_span(
    lines: list[str], *, table_name: str, expected_rows: int | None = None
) -> tuple[int, int]:
    """定位 `INSERT INTO <table_name> VALUES` 后的行区间 `[start, end)`。"""
    header_pat = re.compile(
        rf"^\s*INSERT\s+INTO\s+{re.escape(table_name)}\s+VALUES\s*$"
    )
    matches = [idx for idx, line in enumerate(lines) if header_pat.match(line)]
    if len(matches) != 1:
        raise RebuildMismatch(
            f"模板中 INSERT INTO {table_name} VALUES 应恰好出现 1 次，实际 {len(matches)} 次"
        )
    header_idx = matches[0]
    start_idx = header_idx + 1
    end_idx: int | None = None
    for idx in range(start_idx, len(lines)):
        if lines[idx].rstrip().endswith(";"):
            end_idx = idx + 1
            break
    if end_idx is None:
        raise RebuildMismatch(
            f"模板中 {table_name} 的 VALUES 语句未以分号结束"
        )
    stmt_sql = "\n".join(lines[header_idx:end_idx])
    try:
        parsed = parse_sql(stmt_sql)
    except Exception as exc:
        raise RebuildMismatch(
            f"模板中 {table_name} 的 INSERT VALUES 语句无法解析：{exc}"
        ) from None
    if (
        len(parsed) != 1
        or parsed[0].stmt.__class__.__name__ != "InsertStmt"
        or parsed[0].stmt.relation.relname != table_name
    ):
        raise RebuildMismatch(
            f"模板中 {table_name} 的 INSERT VALUES 结构异常"
        )
    n_tuples = len(parsed[0].stmt.selectStmt.valuesLists)
    if expected_rows is not None and n_tuples != expected_rows:
        raise RebuildMismatch(
            f"模板中 {table_name} 的 VALUES 应有 {expected_rows} 行，实际 {n_tuples} 行"
        )
    return start_idx, end_idx


def replace_expected_values(
    template_text: str,
    *,
    table_name: str,
    rows: Sequence[dict],
    expected_template_rows: int = len(PINNED_TARGETS),
) -> str:
    """只替换模板中 `INSERT INTO <table_name> VALUES` 的数据行，其余逐字符保留。"""
    lines = template_text.splitlines()
    start_idx, end_idx = _locate_values_span(
        lines, table_name=table_name, expected_rows=expected_template_rows
    )
    new_value_lines = format_expected_values(rows)
    out_lines = lines[:start_idx] + new_value_lines + lines[end_idx:]
    suffix = "\n" if template_text.endswith("\n") else ""
    return "\n".join(out_lines) + suffix


def _normalize_row_counts(
    val: int | Sequence[int], count: int
) -> tuple[int, ...]:
    if isinstance(val, int) and not isinstance(val, bool):
        return (val,) * count
    seq = tuple(val)
    if len(seq) != count:
        raise RebuildMismatch(
            f"期望行数序列长度 ({len(seq)}) 与表名数量 ({count}) 不符"
        )
    return seq


def assert_template_diff_only_in_values(
    template_text: str,
    rendered_text: str,
    *,
    table_names: Sequence[str],
    expected_old_rows: int | Sequence[int] = len(PINNED_TARGETS),
    expected_new_rows: int | Sequence[int] = len(PINNED_TARGETS),
) -> None:
    """结构 diff 断言：模板与生成 SQL 的差异只能落在指定期望表的 `VALUES` 行上。"""
    if not table_names:
        raise RebuildMismatch("结构 diff 检查必须至少指定一张期望表")
    if template_text == rendered_text:
        raise RebuildMismatch(
            f"生成结果与模板完全相同、VALUES 未变化（{', '.join(table_names)}）"
        )
    if template_text.endswith("\n") != rendered_text.endswith("\n"):
        raise RebuildMismatch(
            "结构 diff 失败：VALUES 之外的末尾换行符被修改"
        )

    old_counts = _normalize_row_counts(expected_old_rows, len(table_names))
    new_counts = _normalize_row_counts(expected_new_rows, len(table_names))

    tpl_lines = template_text.splitlines()
    out_lines = rendered_text.splitlines()

    old_spans = [
        _locate_values_span(tpl_lines, table_name=name, expected_rows=cnt)
        for name, cnt in zip(table_names, old_counts)
    ]
    new_spans = [
        _locate_values_span(out_lines, table_name=name, expected_rows=cnt)
        for name, cnt in zip(table_names, new_counts)
    ]

    # 按位置排序（须不重叠）
    paired = sorted(zip(table_names, old_spans, new_spans), key=lambda item: item[1][0])
    prev_old_end = 0
    prev_new_end = 0
    for name, (os_idx, oe_idx), (ns_idx, ne_idx) in paired:
        if os_idx < prev_old_end or ns_idx < prev_new_end:
            raise RebuildMismatch(f"结构 diff 失败：{name} 的 VALUES 区间重叠")
        if tpl_lines[prev_old_end:os_idx] != out_lines[prev_new_end:ns_idx]:
            raise RebuildMismatch(
                f"结构 diff 失败：{name} VALUES 之外的非期望行发生变更"
            )
        if tpl_lines[os_idx:oe_idx] == out_lines[ns_idx:ne_idx]:
            raise RebuildMismatch(
                f"结构 diff 失败：{name} 的 VALUES 未变化"
            )
        prev_old_end = oe_idx
        prev_new_end = ne_idx

    if tpl_lines[prev_old_end:] != out_lines[prev_new_end:]:
        raise RebuildMismatch(
            "结构 diff 失败：VALUES 之外的尾部非期望行发生变更"
        )


def render_p11_sql(template_text: str, new_rows: Sequence[dict]) -> str:
    """逐字沿用 P11 模板，仅替换 `p11_expected` 的 `VALUES` 3 行并做结构 diff 断言。"""
    rendered = replace_expected_values(
        template_text,
        table_name="p11_expected",
        rows=new_rows,
        expected_template_rows=len(PINNED_TARGETS),
    )
    assert_template_diff_only_in_values(
        template_text,
        rendered,
        table_names=("p11_expected",),
        expected_old_rows=len(PINNED_TARGETS),
        expected_new_rows=len(new_rows),
    )
    return rendered


def render_p15_sql(template_text: str, new_rows: Sequence[dict]) -> str:
    """逐字沿用 P15 模板，仅替换 `p15_expected` 的 `VALUES` 3 行并做结构 diff 断言。"""
    rendered = replace_expected_values(
        template_text,
        table_name="p15_expected",
        rows=new_rows,
        expected_template_rows=len(PINNED_TARGETS),
    )
    assert_template_diff_only_in_values(
        template_text,
        rendered,
        table_names=("p15_expected",),
        expected_old_rows=len(PINNED_TARGETS),
        expected_new_rows=len(new_rows),
    )
    return rendered


_EXPECTED_COUNT = len(PINNED_TARGETS)

P11B_TEMPLATE: str = f"""-- docs/runbooks/{P11B_FILENAME}
-- P11b：第 1 代 → 第 2 代训练组元数据单事务就地更新（spec §3.4 R3 / R5）。
--
-- ⛔ 非幂等脚本：身份闸按【旧】七元组校验，成功提交一次后库里已是【新】七元组，
--    不可无条件重跑；若未打印成功，须先按 spec §3.4 三态分诊后再处置。
-- ⚠️ 只 UPDATE schema_version 与 content_hash 两列，绝不动 status / lease_* 三列。

\\set ON_ERROR_STOP on

BEGIN;

LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;

CREATE TEMP TABLE p11b_old_expected (
    stock_code     varchar(10),
    stock_name     varchar(50),
    start_datetime bigint,
    end_datetime   bigint,
    schema_version integer,
    file_path      text,
    content_hash   char(8)
) ON COMMIT DROP;

INSERT INTO p11b_old_expected VALUES
    ('000000.XX', '000000.XX', 0, 0, 1,
     '/data/training-sets/PLACEHOLDER_OLD.zip', '00000000');

CREATE TEMP TABLE p11b_new_expected (
    stock_code     varchar(10),
    stock_name     varchar(50),
    start_datetime bigint,
    end_datetime   bigint,
    schema_version integer,
    file_path      text,
    content_hash   char(8)
) ON COMMIT DROP;

INSERT INTO p11b_new_expected VALUES
    ('000000.XX', '000000.XX', 0, 0, 2,
     '/data/training-sets/PLACEHOLDER_NEW.zip', 'ffffffff');

CREATE TEMP TABLE p11b_targets (
    id                    integer,
    new_schema_version    integer,
    new_content_hash      char(8),
    prev_status           varchar(10),
    prev_lease_id         uuid,
    prev_lease_expires_at timestamptz,
    prev_reserved_at      timestamptz
) ON COMMIT DROP;

DO $$
DECLARE
    n_old int;
    n_new int;
    n_paired int;
    n_total int;
    n_extra int;
    n_missing int;
BEGIN
    SELECT count(*) INTO n_old FROM p11b_old_expected;
    SELECT count(*) INTO n_new FROM p11b_new_expected;
    IF n_old <> {_EXPECTED_COUNT} OR n_new <> {_EXPECTED_COUNT} THEN
        RAISE EXCEPTION 'P11B GATE FAIL: 期望表行数被改坏（old=%, new=%，应各为 {_EXPECTED_COUNT} 行）',
            n_old, n_new;
    END IF;

    SELECT count(*) INTO n_paired
      FROM p11b_old_expected o
      JOIN p11b_new_expected n
        ON  o.stock_code     = n.stock_code
        AND o.stock_name     = n.stock_name
        AND o.start_datetime = n.start_datetime
        AND o.end_datetime   = n.end_datetime
        AND o.file_path      = n.file_path
     WHERE o.schema_version < n.schema_version
       AND o.content_hash <> n.content_hash;
    IF n_paired <> {_EXPECTED_COUNT} THEN
        RAISE EXCEPTION 'P11B GATE FAIL: 新旧期望表五元组配对不完整或指纹/代数未升级（仅 % 对）',
            n_paired;
    END IF;

    SELECT count(*) INTO n_total FROM training_sets;

    SELECT count(*) INTO n_extra FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM training_sets
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11b_old_expected
    ) AS x;

    SELECT count(*) INTO n_missing FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11b_old_expected
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM training_sets
    ) AS x;

    IF n_total <> {_EXPECTED_COUNT} OR n_extra <> 0 OR n_missing <> 0 THEN
        RAISE EXCEPTION
            'P11B GATE FAIL: 表内容不是「恰好待迁移的旧 {_EXPECTED_COUNT} 行」，拒绝更新，一行都没动。'
            ' 表内共 % 行；表里多出 % 行不在旧期望中；旧期望里有 % 行表里没有。',
            n_total, n_extra, n_missing;
    END IF;
END $$;

INSERT INTO p11b_targets
    (id, new_schema_version, new_content_hash,
     prev_status, prev_lease_id, prev_lease_expires_at, prev_reserved_at)
SELECT t.id,
       n.schema_version,
       n.content_hash,
       t.status,
       t.lease_id,
       t.lease_expires_at,
       t.reserved_at
  FROM training_sets t
  JOIN p11b_old_expected o
    ON  o.stock_code     = t.stock_code
    AND o.stock_name     = t.stock_name
    AND o.start_datetime = t.start_datetime
    AND o.end_datetime   = t.end_datetime
    AND o.schema_version = t.schema_version
    AND o.file_path      = t.file_path
    AND o.content_hash   = t.content_hash
  JOIN p11b_new_expected n
    ON  n.stock_code     = o.stock_code
    AND n.stock_name     = o.stock_name
    AND n.start_datetime = o.start_datetime
    AND n.end_datetime   = o.end_datetime
    AND n.file_path      = o.file_path;

DO $$
DECLARE n int; n_distinct int;
BEGIN
    SELECT count(*), count(DISTINCT id) INTO n, n_distinct FROM p11b_targets;
    IF n <> {_EXPECTED_COUNT} OR n_distinct <> {_EXPECTED_COUNT} THEN
        RAISE EXCEPTION 'P11B GATE FAIL: 精确匹配到 % 行 / % 个互异主键，期望 {_EXPECTED_COUNT} 个',
            n, n_distinct;
    END IF;
END $$;

UPDATE training_sets t
   SET schema_version = x.new_schema_version,
       content_hash   = x.new_content_hash
  FROM p11b_targets x
 WHERE t.id = x.id;

DO $$
DECLARE
    n_total int;
    n_extra int;
    n_missing int;
    n_lifecycle_changed int;
BEGIN
    SELECT count(*) INTO n_total FROM training_sets;

    SELECT count(*) INTO n_extra FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM training_sets
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11b_new_expected
    ) AS x;

    SELECT count(*) INTO n_missing FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11b_new_expected
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM training_sets
    ) AS x;

    SELECT count(*) INTO n_lifecycle_changed
      FROM training_sets t
      JOIN p11b_targets x ON t.id = x.id
     WHERE t.status           IS DISTINCT FROM x.prev_status
        OR t.lease_id         IS DISTINCT FROM x.prev_lease_id
        OR t.lease_expires_at IS DISTINCT FROM x.prev_lease_expires_at
        OR t.reserved_at      IS DISTINCT FROM x.prev_reserved_at;

    IF n_total <> {_EXPECTED_COUNT} OR n_extra <> 0 OR n_missing <> 0 THEN
        RAISE EXCEPTION
            'P11B GATE FAIL: 更新后表内容与新期望不符（共 % 行；多 % 行；缺 % 行）',
            n_total, n_extra, n_missing;
    END IF;
    IF n_lifecycle_changed <> 0 THEN
        RAISE EXCEPTION
            'P11B GATE FAIL: % 行的生命周期列（status / lease_*）在更新中意外发生变化',
            n_lifecycle_changed;
    END IF;
    RAISE NOTICE 'P11B GATE PASS: 恰好 {_EXPECTED_COUNT} 行已按主键更新为第 2 代且生命周期列完好';
END $$;

COMMIT;"""


def render_p11b_sql(old_rows: Sequence[dict], new_rows: Sequence[dict]) -> str:
    """照 P15 形状渲染带 `p11b_old_expected` 与 `p11b_new_expected` 双期望表的 P11b SQL。"""
    old_list = [dict(r) for r in old_rows]
    new_list = [dict(r) for r in new_rows]
    assert_seven_tuple_shape(
        old_list, where="P11b 的 old_rows", expect_schema_version=LEGACY_SCHEMA_VERSION
    )
    assert_matches_pinned_targets(old_list, where="P11b 的 old_rows")
    assert_seven_tuple_shape(
        new_list, where="P11b 的 new_rows", expect_schema_version=SCHEMA_VERSION
    )
    assert_matches_pinned_targets(new_list, where="P11b 的 new_rows")

    ordered_old = _order_by_pinned_targets(old_list)
    ordered_new = _order_by_pinned_targets(new_list)
    for old_r, new_r in zip(ordered_old, ordered_new):
        for col in ("stock_code", "stock_name", "start_datetime", "end_datetime", "file_path"):
            if old_r[col] != new_r[col]:
                raise RebuildMismatch(
                    f"P11b 新旧期望表在 {col} 上不一致：{old_r[col]!r} != {new_r[col]!r}"
                )
        if old_r["content_hash"] == new_r["content_hash"]:
            raise RebuildMismatch(
                f"P11b {old_r['stock_code']}@{old_r['start_datetime']} 新旧指纹未变化："
                f"{old_r['content_hash']}"
            )

    rendered = replace_expected_values(
        P11B_TEMPLATE,
        table_name="p11b_old_expected",
        rows=ordered_old,
        expected_template_rows=1,
    )
    rendered = replace_expected_values(
        rendered,
        table_name="p11b_new_expected",
        rows=ordered_new,
        expected_template_rows=1,
    )
    assert_template_diff_only_in_values(
        P11B_TEMPLATE,
        rendered,
        table_names=("p11b_old_expected", "p11b_new_expected"),
        expected_old_rows=1,
        expected_new_rows=len(PINNED_TARGETS),
    )
    return rendered
