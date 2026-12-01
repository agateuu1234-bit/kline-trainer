# backend/generate_rebuild_sql.py
"""切片一 P4 片 2（R3）：由 P4-1 产出的 7 键清单 JSON 生成 P11 / P15 / P11b 三份 SQL。

⛔ 唯一旧值来源：本模块**只读取** P4-1 产出的 7 键清单 JSON（`old` 与 `new` 七元组），
   ⛔ 严禁自行解析既有 `p11` SQL 取旧值。
⛔ 严禁触碰生产环境、NAS 或仓库内现有第 1 代 `p11` / `p15` SQL 文件。
"""
from __future__ import annotations

import argparse
import filecmp
import json
import os
import re
import sys
import tempfile
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

from pglast import parse_sql
from pglast.enums.lockdefs import AccessExclusiveLock
from pglast.enums.parsenodes import SetOperation, TransactionStmtKind
from pglast.stream import RawStream
from pglast.visitors import Visitor

from generate_training_sets import SCHEMA_VERSION
from rebuild_training_sets import (
    LEGACY_SCHEMA_VERSION,
    PINNED_TARGETS,
    RebuildMismatch,
    _P11_EXPECTED_COLUMNS,
    assert_matches_pinned_targets,
    assert_seven_tuple_shape,
    assert_write_target_is_safe,
)

P11_FILENAME = "2026-08-24-qmt-nas-p11-insert-training-sets.sql"
P15_FILENAME = "2026-08-24-qmt-nas-p15-reset-training-sets.sql"
P11B_FILENAME = "2026-08-24-qmt-nas-p11b-update-training-sets.sql"
GENERATED_SQL_FILENAMES: tuple[str, ...] = (
    P11_FILENAME,
    P15_FILENAME,
    P11B_FILENAME,
)

REPO_RUNBOOKS_DIR: Path = Path(__file__).resolve().parents[1] / "docs" / "runbooks"
DEFAULT_P11_TEMPLATE_PATH: Path = REPO_RUNBOOKS_DIR / P11_FILENAME
DEFAULT_P15_TEMPLATE_PATH: Path = REPO_RUNBOOKS_DIR / P15_FILENAME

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
    new_list = [dict(r) for r in new_rows]
    assert_seven_tuple_shape(
        new_list, where="P11 的 new_rows", expect_schema_version=SCHEMA_VERSION
    )
    assert_matches_pinned_targets(new_list, where="P11 的 new_rows")
    ordered_new = _order_by_pinned_targets(new_list)

    rendered = replace_expected_values(
        template_text,
        table_name="p11_expected",
        rows=ordered_new,
        expected_template_rows=len(PINNED_TARGETS),
    )
    assert_template_diff_only_in_values(
        template_text,
        rendered,
        table_names=("p11_expected",),
        expected_old_rows=len(PINNED_TARGETS),
        expected_new_rows=len(ordered_new),
    )
    return rendered


def render_p15_sql(template_text: str, new_rows: Sequence[dict]) -> str:
    """逐字沿用 P15 模板，仅替换 `p15_expected` 的 `VALUES` 3 行并做结构 diff 断言。"""
    new_list = [dict(r) for r in new_rows]
    assert_seven_tuple_shape(
        new_list, where="P15 的 new_rows", expect_schema_version=SCHEMA_VERSION
    )
    assert_matches_pinned_targets(new_list, where="P15 的 new_rows")
    ordered_new = _order_by_pinned_targets(new_list)

    rendered = replace_expected_values(
        template_text,
        table_name="p15_expected",
        rows=ordered_new,
        expected_template_rows=len(PINNED_TARGETS),
    )
    assert_template_diff_only_in_values(
        template_text,
        rendered,
        table_names=("p15_expected",),
        expected_old_rows=len(PINNED_TARGETS),
        expected_new_rows=len(ordered_new),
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
      FROM p11b_targets x
      LEFT JOIN training_sets t ON t.id = x.id
     WHERE t.id IS NULL
        OR t.status           IS DISTINCT FROM x.prev_status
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


_IMMUTABLE_FIVE_COLUMNS: tuple[str, ...] = (
    "stock_code",
    "stock_name",
    "start_datetime",
    "end_datetime",
    "file_path",
)


def _strip_and_verify_psql_meta(sql_text: str) -> str:
    """校验 psql 元命令（\\set ON_ERROR_STOP on 必须且仅在 BEGIN 之前出现），返回纯 SQL。"""
    on_error_stop_seen = False
    sql_started = False
    clean_lines: list[str] = []

    for line in sql_text.splitlines():
        stripped = line.strip()
        if stripped.startswith("\\"):
            if stripped != "\\set ON_ERROR_STOP on":
                raise RebuildMismatch(f"出现未预期的 psql 元命令：{stripped!r}")
            if on_error_stop_seen:
                raise RebuildMismatch("\\set ON_ERROR_STOP on 重复出现")
            if sql_started:
                raise RebuildMismatch(
                    "\\set ON_ERROR_STOP on 必须排在 BEGIN 之前（否则遇错将继续 COMMIT）"
                )
            on_error_stop_seen = True
            continue
        if stripped and not stripped.startswith("--"):
            sql_started = True
        clean_lines.append(line)

    if not on_error_stop_seen:
        raise RebuildMismatch("缺少 \\set ON_ERROR_STOP on（psql 默认遇错继续执行）")
    return "\n".join(clean_lines)


def _verify_transaction_and_lock(
    stmts: list, *, kind: Literal["p11", "p15", "p11b"]
) -> tuple[int, list[str]]:
    """校验单事务 BEGIN..COMMIT 边界与 ACCESS EXCLUSIVE 表锁，返回 (commit_idx, do_bodies)。"""
    if not stmts:
        raise RebuildMismatch(f"{kind} SQL 为空")

    first = stmts[0]
    if (
        first.__class__.__name__ != "TransactionStmt"
        or first.kind != TransactionStmtKind.TRANS_STMT_BEGIN
    ):
        raise RebuildMismatch(f"{kind} SQL 第一条语句必须是 BEGIN")

    tx_indices = [
        (i, s.kind) for i, s in enumerate(stmts) if s.__class__.__name__ == "TransactionStmt"
    ]
    if len(tx_indices) != 2 or tx_indices[1][1] != TransactionStmtKind.TRANS_STMT_COMMIT:
        raise RebuildMismatch(
            f"{kind} SQL 必须由单个 BEGIN..COMMIT 事务包裹（禁止省略 COMMIT 或拆分事务）"
        )
    commit_idx = tx_indices[1][0]

    trailing = stmts[commit_idx + 1 :]
    if kind == "p11":
        if len(trailing) > 1 or any(
            s.__class__.__name__ != "SelectStmt" for s in trailing
        ):
            raise RebuildMismatch(
                "p11 在 COMMIT 之后至多允许 1 条只读 SELECT 语句"
            )
    elif trailing:
        raise RebuildMismatch(
            f"{kind} 在 COMMIT 之后不允许存在任何语句，实际有 {len(trailing)} 条"
        )

    lock_idx: int | None = None
    first_mutation_idx: int | None = None
    do_bodies: list[str] = []
    for idx in range(1, commit_idx):
        node = stmts[idx]
        cls = node.__class__.__name__
        if cls == "LockStmt":
            rels = [r.relname for r in (node.relations or ())]
            if "training_sets" in rels and node.mode == AccessExclusiveLock:
                if lock_idx is None:
                    lock_idx = idx
        elif cls in ("InsertStmt", "UpdateStmt", "DeleteStmt", "DoStmt"):
            if first_mutation_idx is None:
                first_mutation_idx = idx
            if cls == "DoStmt":
                bodies = [
                    a.arg.sval
                    for a in (node.args or ())
                    if a.defname == "as" and hasattr(a.arg, "sval")
                ]
                if not bodies:
                    raise RebuildMismatch(f"{kind} 存在空 DO 语句")
                body = "\n".join(bodies)
                if "RAISE EXCEPTION" not in body:
                    raise RebuildMismatch(f"{kind} 的 DO 检查块缺少 RAISE EXCEPTION")
                do_bodies.append(body)

    if lock_idx is None:
        raise RebuildMismatch(
            f"{kind} 缺少 LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE"
        )
    if first_mutation_idx is not None and lock_idx > first_mutation_idx:
        raise RebuildMismatch(
            f"{kind} 的 ACCESS EXCLUSIVE 表锁必须排在校验与写操作之前"
        )
    return commit_idx, do_bodies


def _verify_expected_temp_table(
    stmts: list,
    *,
    table_name: str,
    expected_rows: Sequence[dict],
    expect_schema_version: int,
) -> None:
    """用 pglast 校验临时期望表的 7 列 DDL 与 INSERT VALUES 与清单逐字段一致。"""
    create_nodes = [
        s
        for s in stmts
        if s.__class__.__name__ == "CreateStmt"
        and s.relation
        and s.relation.relname == table_name
    ]
    if len(create_nodes) != 1:
        raise RebuildMismatch(
            f"期望表 {table_name} 的 CREATE TEMP TABLE 应出现 1 次，实际 {len(create_nodes)} 次"
        )
    cols = tuple(elt.colname for elt in (create_nodes[0].tableElts or ()))
    if cols != _P11_EXPECTED_COLUMNS:
        raise RebuildMismatch(
            f"期望表 {table_name} 列集合不符：实际 {cols}，应为 {_P11_EXPECTED_COLUMNS}"
        )

    insert_nodes = [
        s
        for s in stmts
        if s.__class__.__name__ == "InsertStmt"
        and s.relation
        and s.relation.relname == table_name
    ]
    if len(insert_nodes) != 1 or not insert_nodes[0].selectStmt or not insert_nodes[0].selectStmt.valuesLists:
        raise RebuildMismatch(f"期望表 {table_name} 缺少合法的 INSERT VALUES")

    parsed_rows: list[dict] = []
    for row in insert_nodes[0].selectStmt.valuesLists:
        vals = [RawStream()(item).strip().strip("'") for item in row]
        if len(vals) != len(_P11_EXPECTED_COLUMNS):
            raise RebuildMismatch(
                f"期望表 {table_name} 的 VALUES 列数不符：实际 {len(vals)}，应为 {len(_P11_EXPECTED_COLUMNS)}"
            )
        d = dict(zip(_P11_EXPECTED_COLUMNS, vals))
        for k in ("start_datetime", "end_datetime", "schema_version"):
            try:
                d[k] = int(d[k])
            except (ValueError, TypeError) as exc:
                raise RebuildMismatch(
                    f"期望表 {table_name} 的 {k} 不是整数：{d[k]!r} ({exc})"
                ) from None
        parsed_rows.append(d)

    assert_seven_tuple_shape(
        parsed_rows,
        where=f"SQL 中的 {table_name}",
        expect_schema_version=expect_schema_version,
    )
    assert_matches_pinned_targets(parsed_rows, where=f"SQL 中的 {table_name}")

    expected_ordered = _order_by_pinned_targets([dict(r) for r in expected_rows])
    actual_ordered = _order_by_pinned_targets(parsed_rows)
    if actual_ordered != expected_ordered:
        raise RebuildMismatch(
            f"SQL 中的 {table_name} 七元组与清单不一致：\n"
            f"  实际：{actual_ordered}\n  清单：{expected_ordered}"
        )


def _extract_except_all_pairs(do_bodies: list[str]) -> set[tuple[str, str]]:
    """从 DO 块中解析 `(SELECT <7列> FROM A EXCEPT ALL SELECT <7列> FROM B)` 并返回 `(A, B)` 集合。"""
    pairs: set[tuple[str, str]] = set()
    pattern = re.compile(
        r"SELECT\s+stock_code\b.*?EXCEPT\s+ALL\s+SELECT\s+stock_code\b.*?\)\s*AS\s+\w+",
        re.IGNORECASE | re.DOTALL,
    )
    for body in do_bodies:
        for match in pattern.finditer(body):
            snippet = match.group(0)
            # 剥离尾部 `) AS alias` 得到合法 SELECT ... EXCEPT ALL SELECT ...
            inner = re.sub(r"\)\s*AS\s+\w+\s*$", "", snippet, flags=re.IGNORECASE)
            try:
                parsed = parse_sql(inner)
            except Exception:
                continue
            if len(parsed) != 1 or parsed[0].stmt.__class__.__name__ != "SelectStmt":
                continue
            sel = parsed[0].stmt
            if sel.op != SetOperation.SETOP_EXCEPT or not sel.all:
                continue
            larg, rarg = sel.larg, sel.rarg
            if not larg or not rarg:
                continue
            lcols = tuple(
                t.val.fields[-1].sval
                for t in (larg.targetList or ())
                if hasattr(t, "val") and hasattr(t.val, "fields")
            )
            rcols = tuple(
                t.val.fields[-1].sval
                for t in (rarg.targetList or ())
                if hasattr(t, "val") and hasattr(t.val, "fields")
            )
            if lcols != _P11_EXPECTED_COLUMNS or rcols != _P11_EXPECTED_COLUMNS:
                continue
            lfrom = larg.fromClause[0].relname if larg.fromClause else None
            rfrom = rarg.fromClause[0].relname if rarg.fromClause else None
            if lfrom and rfrom:
                pairs.add((lfrom, rfrom))
    return pairs


def _collect_join_eq_columns(node) -> set[tuple[tuple[str, str], tuple[str, str]]]:
    """收集 AST 中所有 `a.col = b.col` 等值连接对（双向标准化）。"""
    edges: set[tuple[tuple[str, str], tuple[str, str]]] = set()

    class _Visitor(Visitor):
        def visit_A_Expr(self, ancestors, expr):
            names = [n.sval for n in (expr.name or ()) if hasattr(n, "sval")]
            if names != ["="]:
                return
            l, r = expr.lexpr, expr.rexpr
            if (
                l.__class__.__name__ == "ColumnRef"
                and r.__class__.__name__ == "ColumnRef"
                and len(l.fields) == 2
                and len(r.fields) == 2
            ):
                lp = (l.fields[0].sval, l.fields[1].sval)
                rp = (r.fields[0].sval, r.fields[1].sval)
                edges.add((lp, rp))
                edges.add((rp, lp))

    _Visitor()(node)
    return edges


def _alias_map(from_clause) -> dict[str, str]:
    """提取 FROM/JOIN 子句中的 `表名 -> 别名(或表名)` 映射。"""
    mapping: dict[str, str] = {}

    class _Visitor(Visitor):
        def visit_RangeVar(self, ancestors, rv):
            alias = rv.alias.aliasname if rv.alias else rv.relname
            mapping[rv.relname] = alias

    for item in from_clause or ():
        _Visitor()(item)
    return mapping


def _verify_p11_body(stmts: list, do_bodies: list[str]) -> None:
    joined_do = "\n".join(do_bodies)
    if "SELECT count(*) INTO n FROM training_sets" not in joined_do or "IF n <> 0" not in joined_do:
        raise RebuildMismatch("p11 缺少空表前置检查（n <> 0）")

    ts_inserts = [
        s
        for s in stmts
        if s.__class__.__name__ == "InsertStmt"
        and s.relation
        and s.relation.relname == "training_sets"
    ]
    if len(ts_inserts) != 1:
        raise RebuildMismatch(f"p11 对 training_sets 的 INSERT 应恰好 1 次，实际 {len(ts_inserts)} 次")
    ins = ts_inserts[0]
    ins_cols = tuple(c.name for c in (ins.cols or ()))
    if ins_cols != _P11_EXPECTED_COLUMNS:
        raise RebuildMismatch(f"p11 插入列清单不完整：{ins_cols}")
    if not ins.selectStmt or not ins.selectStmt.fromClause or ins.selectStmt.fromClause[0].relname != "p11_expected":
        raise RebuildMismatch("p11 插入数据必须来自 p11_expected")

    pairs = _extract_except_all_pairs(do_bodies)
    if ("training_sets", "p11_expected") not in pairs or ("p11_expected", "training_sets") not in pairs:
        raise RebuildMismatch("p11 缺少 training_sets 与 p11_expected 完整七元组双向 EXCEPT ALL 校验")
    if "n_bad_state" not in joined_do:
        raise RebuildMismatch("p11 缺少 unsent / lease 状态后置检查")


def _verify_p15_body(stmts: list, do_bodies: list[str]) -> None:
    pairs = _extract_except_all_pairs(do_bodies)
    if ("training_sets", "p15_expected") not in pairs or ("p15_expected", "training_sets") not in pairs:
        raise RebuildMismatch("p15 缺少 training_sets 与 p15_expected 完整七元组双向 EXCEPT ALL 身份闸")

    target_inserts = [
        s
        for s in stmts
        if s.__class__.__name__ == "InsertStmt"
        and s.relation
        and s.relation.relname == "p15_targets"
    ]
    if len(target_inserts) != 1:
        raise RebuildMismatch("p15 缺少向 p15_targets 取主键的 INSERT")
    sel = target_inserts[0].selectStmt
    aliases = _alias_map(sel.fromClause if sel else ())
    if "training_sets" not in aliases or "p15_expected" not in aliases:
        raise RebuildMismatch("p15_targets 必须连接 training_sets 与 p15_expected")
    edges = _collect_join_eq_columns(sel)
    t_al, e_al = aliases["training_sets"], aliases["p15_expected"]
    missing_join = [c for c in _P11_EXPECTED_COLUMNS if ((t_al, c), (e_al, c)) not in edges]
    if missing_join:
        raise RebuildMismatch(
            f"p15 身份匹配连接缺少完整七元组列 {missing_join}（禁止仅用 CRC32 认身份）"
        )

    updates = [
        s
        for s in stmts
        if s.__class__.__name__ == "UpdateStmt"
        and s.relation
        and s.relation.relname == "training_sets"
    ]
    if len(updates) != 1:
        raise RebuildMismatch(f"p15 对 training_sets 的 UPDATE 应恰好 1 次，实际 {len(updates)} 次")
    upd_where = RawStream()(updates[0].whereClause) if updates[0].whereClause else ""
    if "p15_targets" not in upd_where or "id" not in upd_where:
        raise RebuildMismatch("p15 的 UPDATE 必须按 p15_targets 主键 id 进行")

    joined_do = "\n".join(do_bodies)
    if "status <> 'unsent'" not in joined_do or "lease_id IS NOT NULL" not in joined_do:
        raise RebuildMismatch("p15 缺少复位后 unsent + lease 全空检查")


def _verify_p11b_body(stmts: list, do_bodies: list[str]) -> None:
    forbidden_writes = [
        s
        for s in stmts
        if s.__class__.__name__ in ("InsertStmt", "DeleteStmt")
        and s.relation
        and s.relation.relname == "training_sets"
    ]
    if forbidden_writes:
        raise RebuildMismatch("p11b 严禁对 training_sets 执行 INSERT 或 DELETE")

    pairs = _extract_except_all_pairs(do_bodies)
    if ("training_sets", "p11b_old_expected") not in pairs or ("p11b_old_expected", "training_sets") not in pairs:
        raise RebuildMismatch("p11b 缺少与 p11b_old_expected 的完整七元组双向 EXCEPT ALL 身份闸")
    if ("training_sets", "p11b_new_expected") not in pairs or ("p11b_new_expected", "training_sets") not in pairs:
        raise RebuildMismatch("p11b 缺少与 p11b_new_expected 的完整七元组双向 EXCEPT ALL 后置复核")

    target_inserts = [
        s
        for s in stmts
        if s.__class__.__name__ == "InsertStmt"
        and s.relation
        and s.relation.relname == "p11b_targets"
    ]
    if len(target_inserts) != 1:
        raise RebuildMismatch("p11b 缺少向 p11b_targets 取主键的 INSERT")
    sel = target_inserts[0].selectStmt
    aliases = _alias_map(sel.fromClause if sel else ())
    if not {"training_sets", "p11b_old_expected", "p11b_new_expected"}.issubset(aliases):
        raise RebuildMismatch("p11b_targets 必须同时连接 training_sets、p11b_old_expected、p11b_new_expected")
    edges = _collect_join_eq_columns(sel)
    t_al = aliases["training_sets"]
    o_al = aliases["p11b_old_expected"]
    n_al = aliases["p11b_new_expected"]
    if any(((t_al, c), (o_al, c)) not in edges for c in _P11_EXPECTED_COLUMNS):
        raise RebuildMismatch("p11b_targets 与 p11b_old_expected 必须按完整七元组连接")
    if any(((o_al, c), (n_al, c)) not in edges for c in _IMMUTABLE_FIVE_COLUMNS):
        raise RebuildMismatch("p11b_targets 中新旧期望表必须按不可变五元组连接")

    updates = [
        s
        for s in stmts
        if s.__class__.__name__ == "UpdateStmt"
        and s.relation
        and s.relation.relname == "training_sets"
    ]
    if len(updates) != 1:
        raise RebuildMismatch(f"p11b 对 training_sets 的 UPDATE 应恰好 1 次，实际 {len(updates)} 次")
    upd = updates[0]
    target_cols = {rt.name for rt in (upd.targetList or ())}
    if target_cols != {"schema_version", "content_hash"}:
        raise RebuildMismatch(
            f"p11b 仅允许更新 schema_version 与 content_hash 两列，实际更新了：{sorted(target_cols)}"
        )
    from_aliases = _alias_map(upd.fromClause)
    if "p11b_targets" not in from_aliases:
        raise RebuildMismatch("p11b UPDATE 的 FROM 子句必须来自 p11b_targets")
    upd_t_al = upd.relation.alias.aliasname if upd.relation.alias else "training_sets"
    upd_x_al = from_aliases["p11b_targets"]
    upd_edges = _collect_join_eq_columns(upd.whereClause) if upd.whereClause else set()
    if ((upd_t_al, "id"), (upd_x_al, "id")) not in upd_edges:
        raise RebuildMismatch("p11b UPDATE 必须按主键 t.id = x.id 进行")

    joined_do = "\n".join(do_bodies)
    for col in ("prev_status", "prev_lease_id", "prev_lease_expires_at", "prev_reserved_at"):
        if col not in joined_do:
            raise RebuildMismatch(f"p11b 后置复核缺少生命周期列 {col} 不变校验")


def verify_generated_sql(
    sql_text: str,
    *,
    kind: Literal["p11", "p15", "p11b"],
    expected_new: Sequence[dict],
    expected_old: Sequence[dict] | None = None,
) -> None:
    """用 pglast 对生成的 P11 / P15 / P11b SQL 做深度 AST 与承重判据校验。"""
    clean_sql = _strip_and_verify_psql_meta(sql_text)
    try:
        parsed = parse_sql(clean_sql)
    except Exception as exc:
        raise RebuildMismatch(f"{kind} SQL 语法解析失败：{exc}") from None

    stmts = [s.stmt for s in parsed]
    _, do_bodies = _verify_transaction_and_lock(stmts, kind=kind)

    if kind == "p11":
        _verify_expected_temp_table(
            stmts,
            table_name="p11_expected",
            expected_rows=expected_new,
            expect_schema_version=SCHEMA_VERSION,
        )
        _verify_p11_body(stmts, do_bodies)
    elif kind == "p15":
        _verify_expected_temp_table(
            stmts,
            table_name="p15_expected",
            expected_rows=expected_new,
            expect_schema_version=SCHEMA_VERSION,
        )
        _verify_p15_body(stmts, do_bodies)
    elif kind == "p11b":
        if expected_old is None:
            raise RebuildMismatch("校验 p11b 必须同时提供 expected_old")
        _verify_expected_temp_table(
            stmts,
            table_name="p11b_old_expected",
            expected_rows=expected_old,
            expect_schema_version=LEGACY_SCHEMA_VERSION,
        )
        _verify_expected_temp_table(
            stmts,
            table_name="p11b_new_expected",
            expected_rows=expected_new,
            expect_schema_version=SCHEMA_VERSION,
        )
        _verify_p11b_body(stmts, do_bodies)
    else:
        raise RebuildMismatch(f"未知 SQL 类型：{kind!r}")


def _read_template_file(path: Path, *, label: str) -> str:
    try:
        return Path(path).read_text(encoding="utf-8")
    except (OSError, ValueError) as exc:
        raise RebuildMismatch(f"{label}模板 {path} 读不出来：{exc}") from None


def generate_all_sql(
    manifest: RebuildManifest,
    *,
    p11_template_path: Path,
    p15_template_path: Path,
) -> dict[str, str]:
    """由已校验的 7 键清单生成并深度校验 P11 / P15 / P11b 三份 SQL。"""
    p11_tpl = _read_template_file(p11_template_path, label="P11")
    p15_tpl = _read_template_file(p15_template_path, label="P15")

    p11_sql = render_p11_sql(p11_tpl, manifest.new_rows)
    p15_sql = render_p15_sql(p15_tpl, manifest.new_rows)
    p11b_sql = render_p11b_sql(manifest.old_rows, manifest.new_rows)

    verify_generated_sql(p11_sql, kind="p11", expected_new=manifest.new_rows)
    verify_generated_sql(p15_sql, kind="p15", expected_new=manifest.new_rows)
    verify_generated_sql(
        p11b_sql,
        kind="p11b",
        expected_new=manifest.new_rows,
        expected_old=manifest.old_rows,
    )

    return {
        P11_FILENAME: p11_sql,
        P15_FILENAME: p15_sql,
        P11B_FILENAME: p11b_sql,
    }


def write_sql_bundle(
    rendered: Mapping[str, str],
    target_dir: Path,
    *,
    overwrite: bool = False,
    protected_template_paths: Sequence[Path] = (),
    protected_dirs: Sequence[Path] = (),
) -> list[Path]:
    """原子落盘三份 SQL，并阻止写入 v1 归档、受保护目录及源模板路径。"""
    if set(rendered.keys()) != set(GENERATED_SQL_FILENAMES):
        raise RebuildMismatch(
            f"SQL 产出键集必须精确为 {list(GENERATED_SQL_FILENAMES)}，"
            f"实际为：{sorted(rendered.keys())}"
        )

    out_dir = Path(target_dir)
    _preflight_output_dir(
        out_dir,
        protected_template_paths=protected_template_paths,
        protected_dirs=protected_dirs,
        overwrite=overwrite,
    )
    dest_map = [(out_dir / fname, rendered[fname]) for fname in GENERATED_SQL_FILENAMES]

    if out_dir.exists() and not out_dir.is_dir():
        raise RebuildMismatch(f"SQL 输出路径 {out_dir} 已存在但不是目录")
    if not out_dir.exists():
        try:
            out_dir.mkdir(parents=True, exist_ok=True)
        except OSError as exc:
            raise RebuildMismatch(f"无法创建 SQL 输出目录 {out_dir}：{exc}") from None

    written: list[Path] = []
    for dest, payload in dest_map:
        fd, tmp_name = tempfile.mkstemp(dir=out_dir, prefix=".sql-", suffix=".tmp")
        tmp_path = Path(tmp_name)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(payload)
                fh.flush()
                os.fsync(fh.fileno())
            if overwrite:
                os.replace(tmp_path, dest)
            else:
                try:
                    os.link(tmp_path, dest)
                except FileExistsError:
                    raise RebuildMismatch(
                        f"目标 SQL {dest} 已存在 —— 拒绝覆盖"
                    ) from None
                except OSError as exc:
                    raise RebuildMismatch(
                        f"无法写入目标 SQL {dest}：{exc}"
                    ) from None
            dfd = os.open(out_dir, os.O_RDONLY)
            try:
                os.fsync(dfd)
            finally:
                os.close(dfd)
            written.append(dest)
        finally:
            if tmp_path.exists():
                tmp_path.unlink()
    return written


def assert_sql_copies_byte_identical(dir_a: Path, dir_b: Path) -> None:
    """校验两个独立目录中的 P11 / P15 / P11b 三份 SQL 全部存在且逐字节一致。"""
    pa = Path(dir_a)
    pb = Path(dir_b)
    if pa.resolve() == pb.resolve():
        raise RebuildMismatch(
            f"双副本逐字节校验禁止同一目录自比：{pa}（解析为 {pa.resolve()}）"
        )
    for fname in GENERATED_SQL_FILENAMES:
        fa = pa / fname
        fb = pb / fname
        if not fa.is_file():
            raise RebuildMismatch(f"目录 {pa} 缺少 {fname}")
        if not fb.is_file():
            raise RebuildMismatch(f"目录 {pb} 缺少 {fname}")
        if not filecmp.cmp(fa, fb, shallow=False):
            raise RebuildMismatch(
                f"{fname} 在 {pa} 与 {pb} 两份副本之间存在字节不一致"
            )


def _preflight_output_dir(
    target_dir: Path,
    *,
    protected_template_paths: Sequence[Path],
    protected_dirs: Sequence[Path],
    overwrite: bool,
) -> Path:
    real_dir = assert_write_target_is_safe(target_dir, kind="SQL 输出目录")
    for pdir in protected_dirs:
        real_prot_dir = Path(pdir).resolve()
        if real_dir == real_prot_dir or real_prot_dir in real_dir.parents:
            raise RebuildMismatch(
                f"禁止在真实重建前写入受保护目录 {real_prot_dir}：{target_dir}"
            )
    protected_resolved = {Path(p).resolve() for p in protected_template_paths}
    for fname in GENERATED_SQL_FILENAMES:
        dest = target_dir / fname
        real_dest = assert_write_target_is_safe(
            dest, kind=f"SQL 文件 {fname}", must_not_exist=not overwrite
        )
        if real_dest in protected_resolved:
            raise RebuildMismatch(
                f"禁止覆写源模板文件 {dest}（解析路径 {real_dest}）"
            )
    return real_dir


def main(argv: Sequence[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description="切片一 P4 片 2（R3）：由 P4-1 清单 JSON 生成 P11 / P15 / P11b 三份 SQL"
    )
    ap.add_argument("--manifest", required=True, help="P4-1 产出的 7 键清单 JSON 路径")
    ap.add_argument("--out-dir", required=True, help="第一份 SQL 输出目录")
    ap.add_argument("--deploy-dir", help="可选：第二份（待部署）SQL 输出目录，须与 --out-dir 逐字节一致")
    ap.add_argument(
        "--p11-template",
        default=str(DEFAULT_P11_TEMPLATE_PATH),
        help="P11 模板 SQL 路径",
    )
    ap.add_argument(
        "--p15-template",
        default=str(DEFAULT_P15_TEMPLATE_PATH),
        help="P15 模板 SQL 路径",
    )
    ap.add_argument(
        "--overwrite",
        action="store_true",
        help="允许原子覆盖非受保护目标目录中的同名 SQL",
    )
    args = ap.parse_args(argv)

    p11_tpl_path = Path(args.p11_template)
    p15_tpl_path = Path(args.p15_template)
    protected_tpls = (p11_tpl_path, p15_tpl_path)
    protected_dirs = (REPO_RUNBOOKS_DIR,)
    out_dir = Path(args.out_dir)
    deploy_dir = Path(args.deploy_dir) if args.deploy_dir else None

    try:
        manifest = load_rebuild_manifest(Path(args.manifest))
        real_out = _preflight_output_dir(
            out_dir,
            protected_template_paths=protected_tpls,
            protected_dirs=protected_dirs,
            overwrite=args.overwrite,
        )
        if deploy_dir is not None:
            real_deploy = _preflight_output_dir(
                deploy_dir,
                protected_template_paths=protected_tpls,
                protected_dirs=protected_dirs,
                overwrite=args.overwrite,
            )
            if real_out == real_deploy:
                raise RebuildMismatch(
                    f"--out-dir 与 --deploy-dir 解析到同一目录 {real_out}，拒绝自比"
                )

        rendered = generate_all_sql(
            manifest,
            p11_template_path=p11_tpl_path,
            p15_template_path=p15_tpl_path,
        )
        write_sql_bundle(
            rendered,
            out_dir,
            overwrite=args.overwrite,
            protected_template_paths=protected_tpls,
            protected_dirs=protected_dirs,
        )
        if deploy_dir is not None:
            write_sql_bundle(
                rendered,
                deploy_dir,
                overwrite=args.overwrite,
                protected_template_paths=protected_tpls,
                protected_dirs=protected_dirs,
            )
            assert_sql_copies_byte_identical(out_dir, deploy_dir)
    except RebuildMismatch as exc:
        print(f"SQL 生成中止：{exc}", file=sys.stderr)
        return 2

    names = ", ".join(GENERATED_SQL_FILENAMES)
    if deploy_dir is not None:
        print(
            f"已生成并校验三份 SQL（{names}）至 {out_dir} 与 {deploy_dir}（双副本逐字节一致）。"
        )
    else:
        print(f"已生成并校验三份 SQL（{names}）至 {out_dir}。")
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
