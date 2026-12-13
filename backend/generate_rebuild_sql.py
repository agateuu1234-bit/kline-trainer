# backend/generate_rebuild_sql.py
"""切片一 P4 片 2（R3）：由 P4-1 产出的 7 键清单 JSON 生成 P11 / P15 / P11b 三份 SQL。

⛔ 唯一旧值来源：本模块**只读取** P4-1 产出的 7 键清单 JSON（`old` 与 `new` 七元组），
   ⛔ 严禁自行解析既有 `p11` SQL 取旧值。
⛔ 严禁触碰生产环境、NAS 或仓库内现有第 1 代 `p11` / `p15` SQL 文件。
"""
from __future__ import annotations

import argparse
import functools
import json
import os
import re
import secrets
import shutil
import sys
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

from pglast import parse_sql, parser as pg_parser
from pglast.enums import A_Expr_Kind, JoinType, OnCommitAction
from pglast.enums.lockdefs import AccessExclusiveLock
from pglast.enums.parsenodes import SetOperation, TransactionStmtKind
from pglast.enums.primnodes import SubLinkType
from pglast.visitors import Visitor

from generate_training_sets import SCHEMA_VERSION
from rebuild_training_sets import (
    CONTAINER_TRAINING_SETS_DIR,
    LEGACY_SCHEMA_VERSION,
    PINNED_TARGETS,
    FilePathMode,
    RebuildMismatch,
    _P11_EXPECTED_COLUMNS,
    _resolve_v1_archive,
    _validate_file_path_mode,
    assert_matches_pinned_targets,
    assert_seven_tuple_shape,
    assert_write_target_is_safe,
)

P11_FILENAME = "2026-08-24-qmt-nas-p11-insert-training-sets.sql"
HISTORICAL_V2_SCHEMA_VERSION = 2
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

_EXPECTED_SOURCE_COUNT_KEYS: frozenset[str] = frozenset({
    "klines.count",
    "stock_coverage.count",
    "stocks.count",
    "training_sets.count",
    "training_sets.max_id",
})
_CONTENT_HASH_FULL_RE = re.compile(r"[0-9a-f]{8}")
_SAFE_SQL_STR_RE = re.compile(r"[A-Za-z0-9._:/-]+")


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


def _reject_duplicate_json_keys(pairs: list[tuple[str, object]]) -> dict:
    out: dict = {}
    for k, v in pairs:
        if k in out:
            raise RebuildMismatch(f"清单 JSON 中存在重复键：{k!r}")
        out[k] = v
    return out


def _validate_source_counts(counts: object, *, label: str, path: Path) -> dict:
    if not isinstance(counts, dict) or not counts:
        raise RebuildMismatch(f"清单 {path} 的 {label} 必须为非空对象")
    if set(counts.keys()) != _EXPECTED_SOURCE_COUNT_KEYS:
        raise RebuildMismatch(
            f"清单 {path} 的 {label} 键集合不符：实际 {sorted(counts.keys())}，"
            f"应为 {sorted(_EXPECTED_SOURCE_COUNT_KEYS)}"
        )
    for k, v in counts.items():
        if k == "training_sets.max_id":
            if v is not None and (isinstance(v, bool) or not isinstance(v, int) or v < 0):
                raise RebuildMismatch(
                    f"清单 {path} 的 {label}.{k} 必须为非负整数或 null，实际为：{v!r}"
                )
        elif isinstance(v, bool) or not isinstance(v, int) or v < 0:
            raise RebuildMismatch(
                f"清单 {path} 的 {label}.{k} 必须为非负整数，实际为：{v!r}"
            )
    return dict(counts)


def _order_by_pinned_targets(rows: list[dict]) -> tuple[dict, ...]:
    by_key = {(row["stock_code"], int(row["start_datetime"])): dict(row) for row in rows}
    ordered: list[dict] = []
    for target in PINNED_TARGETS:
        key = (target.stock_code, int(target.start_datetime))
        if key not in by_key:
            raise RebuildMismatch(f"清单缺少钉死目标 {key}")
        ordered.append(by_key[key])
    return tuple(ordered)


def _assert_strict_hex_hashes(rows: Sequence[dict], *, where: str) -> None:
    for i, row in enumerate(rows, 1):
        h = row["content_hash"]
        if not isinstance(h, str) or "\n" in h or "\r" in h or not _CONTENT_HASH_FULL_RE.fullmatch(h):
            raise RebuildMismatch(
                f"{where} 第 {i} 行的 content_hash 必须精确为 8 位小写十六进制：{h!r}"
            )


def load_rebuild_manifest(
    manifest_path: Path | str,
    *,
    file_path_mode: FilePathMode = "relative",
    expect_schema_version: int = SCHEMA_VERSION,
) -> RebuildManifest:
    """加载并严格校验 P4-1 产出的 7 键清单 JSON。"""
    mode = _validate_file_path_mode(file_path_mode)
    path = Path(manifest_path)
    try:
        raw_text = path.read_bytes().decode("utf-8")
        data = json.loads(raw_text, object_pairs_hook=_reject_duplicate_json_keys)
    except RebuildMismatch:
        raise
    except (OSError, ValueError) as exc:
        raise RebuildMismatch(f"清单 {path} 读不出来或不是合法 JSON：{exc}") from None

    if not isinstance(data, dict) or set(data.keys()) != MANIFEST_REQUIRED_KEYS:
        got = sorted(data.keys()) if isinstance(data, dict) else type(data).__name__
        raise RebuildMismatch(
            f"清单 {path} 顶层必须精确包含 7 个键 {sorted(MANIFEST_REQUIRED_KEYS)}，实际为：{got}"
        )

    before = _validate_source_counts(
        data["source_counts_before"], label="source_counts_before", path=path
    )
    after = _validate_source_counts(
        data["source_counts_after"], label="source_counts_after", path=path
    )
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
        old_raw,
        where=f"{path} 的 old 段",
        expect_schema_version=LEGACY_SCHEMA_VERSION,
        file_path_mode=mode,
    )
    _assert_strict_hex_hashes(old_raw, where=f"{path} 的 old 段")
    assert_matches_pinned_targets(old_raw, where=f"{path} 的 old 段")

    assert_seven_tuple_shape(
        new_raw,
        where=f"{path} 的 new 段",
        expect_schema_version=expect_schema_version,
        file_path_mode=mode,
    )
    _assert_strict_hex_hashes(new_raw, where=f"{path} 的 new 段")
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
        source_counts_before=before,
        source_counts_after=after,
        determinism_verified_against=det_dir,
        statements_issued=stmts_issued,
        scratch_root=scratch_root,
    )


def _validate_safe_sql_literal(value: str, *, field: str) -> str:
    if (
        not isinstance(value, str)
        or not value
        or "\n" in value
        or "\r" in value
        or not _SAFE_SQL_STR_RE.fullmatch(value)
    ):
        raise RebuildMismatch(
            f"字段 {field} 包含不允许的 SQL 字面量字符：{value!r}"
        )
    if "--" in value or "/*" in value or "*/" in value:
        raise RebuildMismatch(
            f"字段 {field} 包含 SQL 注释界定符：{value!r}"
        )
    return value


def format_expected_values(rows: Sequence[dict]) -> list[str]:
    """按 P11/P15 现有缩进格式把七元组渲染为 SQL `VALUES` 行列表（不含行尾换行符）。"""
    if not rows:
        raise RebuildMismatch("期望七元组列表为空，无法格式化 VALUES")
    lines: list[str] = []
    last_idx = len(rows) - 1
    for i, row in enumerate(rows):
        code = _validate_safe_sql_literal(row["stock_code"], field="stock_code")
        name = _validate_safe_sql_literal(row["stock_name"], field="stock_name")
        fp = _validate_safe_sql_literal(row["file_path"], field="file_path")
        h = _validate_safe_sql_literal(row["content_hash"], field="content_hash")
        if not _CONTENT_HASH_FULL_RE.fullmatch(h):
            raise RebuildMismatch(
                f"字段 content_hash 必须精确为 8 位小写十六进制：{h!r}"
            )
        start_dt = int(row["start_datetime"])
        end_dt = int(row["end_datetime"])
        sv = int(row["schema_version"])
        sep = ";" if i == last_idx else ","
        lines.append(
            f"    ('{code}', '{name}', {start_dt}, {end_dt}, {sv},"
        )
        lines.append(f"     '{fp}', '{h}'){sep}")
    return lines


def _line_eol(line: str) -> str:
    if line.endswith("\r\n"):
        return "\r\n"
    if line.endswith("\n"):
        return "\n"
    if line.endswith("\r"):
        return "\r"
    return ""


def _verify_plain_values_insert(ins, *, table_name: str, where: str) -> None:
    if ins.__class__.__name__ != "InsertStmt":
        raise RebuildMismatch(f"{where} 不是 INSERT 语句")
    _require_unqualified_rel(ins.relation, table_name, where=where)
    if ins.cols or ins.returningList or ins.withClause is not None or ins.onConflictClause is not None:
        raise RebuildMismatch(f"{where} 禁止带列清单/WITH/ON CONFLICT/RETURNING")
    sel = ins.selectStmt
    if (
        sel is None
        or not sel.valuesLists
        or sel.op != SetOperation.SETOP_NONE
        or sel.whereClause is not None
        or sel.fromClause
        or sel.limitCount is not None
        or sel.limitOffset is not None
        or sel.sortClause
        or sel.withClause is not None
    ):
        raise RebuildMismatch(f"{where} 必须为纯 INSERT ... VALUES 语句")


def _locate_values_span(
    lines: list[str], *, table_name: str, expected_rows: int | None = None
) -> tuple[int, int]:
    """定位保留行尾符列表 `lines` 中 `INSERT INTO <table_name> VALUES` 后的 `[start, end)`。"""
    header_pat = re.compile(
        rf"^\s*INSERT\s+INTO\s+{re.escape(table_name)}\s+VALUES\s*$"
    )
    matches = [
        idx for idx, line in enumerate(lines) if header_pat.match(line.rstrip("\r\n"))
    ]
    if len(matches) != 1:
        raise RebuildMismatch(
            f"模板中 INSERT INTO {table_name} VALUES 应恰好出现 1 次，实际 {len(matches)} 次"
        )
    header_idx = matches[0]
    start_idx = header_idx + 1
    end_idx: int | None = None
    for idx in range(start_idx, len(lines)):
        if lines[idx].rstrip(" \t\r\n").endswith(";"):
            end_idx = idx + 1
            break
    if end_idx is None:
        raise RebuildMismatch(
            f"模板中 {table_name} 的 VALUES 语句未以分号结束"
        )
    stmt_sql = "".join(lines[header_idx:end_idx])
    try:
        parsed = parse_sql(stmt_sql)
    except Exception as exc:
        raise RebuildMismatch(
            f"模板中 {table_name} 的 INSERT VALUES 语句无法解析：{exc}"
        ) from None
    if len(parsed) != 1:
        raise RebuildMismatch(f"模板中 {table_name} 的 INSERT VALUES 语句数异常")
    _verify_plain_values_insert(
        parsed[0].stmt, table_name=table_name, where=f"模板中 {table_name}"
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
    """只替换模板中 `INSERT INTO <table_name> VALUES` 的数据行，其余逐字节（含行尾符）保留。"""
    lines = template_text.splitlines(keepends=True)
    start_idx, end_idx = _locate_values_span(
        lines, table_name=table_name, expected_rows=expected_template_rows
    )
    eol = _line_eol(lines[start_idx - 1]) or "\n"
    last_orig_eol = _line_eol(lines[end_idx - 1])
    raw_new = format_expected_values(rows)
    new_value_lines = [
        l + (last_orig_eol if idx == len(raw_new) - 1 else eol)
        for idx, l in enumerate(raw_new)
    ]
    out_lines = lines[:start_idx] + new_value_lines + lines[end_idx:]
    return "".join(out_lines)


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
    mismatch_context: str = "结构 diff 失败",
) -> None:
    """逐字节结构 diff 断言：模板与生成 SQL 的差异（含行尾符）只能落在指定 `VALUES` 上。"""
    if not table_names:
        raise RebuildMismatch("结构 diff 检查必须至少指定一张期望表")
    if template_text == rendered_text:
        raise RebuildMismatch(
            f"{mismatch_context}：生成结果与模板完全相同、VALUES 未变化（{', '.join(table_names)}）"
        )

    old_counts = _normalize_row_counts(expected_old_rows, len(table_names))
    new_counts = _normalize_row_counts(expected_new_rows, len(table_names))

    tpl_lines = template_text.splitlines(keepends=True)
    out_lines = rendered_text.splitlines(keepends=True)

    old_spans = [
        _locate_values_span(tpl_lines, table_name=name, expected_rows=cnt)
        for name, cnt in zip(table_names, old_counts)
    ]
    new_spans = [
        _locate_values_span(out_lines, table_name=name, expected_rows=cnt)
        for name, cnt in zip(table_names, new_counts)
    ]

    paired = sorted(zip(table_names, old_spans, new_spans), key=lambda item: item[1][0])
    prev_old_end = 0
    prev_new_end = 0
    for name, (os_idx, oe_idx), (ns_idx, ne_idx) in paired:
        if os_idx < prev_old_end or ns_idx < prev_new_end:
            raise RebuildMismatch(f"{mismatch_context}：{name} 的 VALUES 区间重叠")
        if tpl_lines[prev_old_end:os_idx] != out_lines[prev_new_end:ns_idx]:
            raise RebuildMismatch(
                f"{mismatch_context}：{name} VALUES 之外的非期望行或换行符发生变更"
            )
        if tpl_lines[os_idx:oe_idx] == out_lines[ns_idx:ne_idx]:
            raise RebuildMismatch(
                f"{mismatch_context}：{name} 的 VALUES 未变化"
            )
        prev_old_end = oe_idx
        prev_new_end = ne_idx

    if tpl_lines[prev_old_end:] != out_lines[prev_new_end:]:
        raise RebuildMismatch(
            f"{mismatch_context}：VALUES 之外的尾部非期望行或换行符发生变更"
        )


def _prepare_v2_rows(
    new_rows: Sequence[dict],
    *,
    where: str,
    file_path_mode: FilePathMode = "relative",
    expect_schema_version: int = SCHEMA_VERSION,
) -> tuple[dict, ...]:
    mode = _validate_file_path_mode(file_path_mode)
    new_list = [dict(r) for r in new_rows]
    assert_seven_tuple_shape(
        new_list,
        where=where,
        expect_schema_version=expect_schema_version,
        file_path_mode=mode,
    )
    _assert_strict_hex_hashes(new_list, where=where)
    assert_matches_pinned_targets(new_list, where=where)
    return _order_by_pinned_targets(new_list)


def _render_single_expected_sql(
    template_text: str,
    new_rows: Sequence[dict],
    *,
    table_name: str,
    where: str,
    file_path_mode: FilePathMode,
    expect_schema_version: int = SCHEMA_VERSION,
) -> str:
    """逐字沿用 P11/P15 模板，仅替换单个 `*_expected` 表的 `VALUES` 3 行并做结构 diff 断言。"""
    ordered_new = _prepare_v2_rows(
        new_rows,
        where=where,
        file_path_mode=file_path_mode,
        expect_schema_version=expect_schema_version,
    )
    rendered = replace_expected_values(
        template_text,
        table_name=table_name,
        rows=ordered_new,
        expected_template_rows=len(PINNED_TARGETS),
    )
    assert_template_diff_only_in_values(
        template_text,
        rendered,
        table_names=(table_name,),
        expected_old_rows=len(PINNED_TARGETS),
        expected_new_rows=len(ordered_new),
    )
    return rendered


def render_p11_sql(
    template_text: str,
    new_rows: Sequence[dict],
    *,
    file_path_mode: FilePathMode = "relative",
    expect_schema_version: int = SCHEMA_VERSION,
) -> str:
    """逐字沿用 P11 模板，仅替换 `p11_expected` 的 `VALUES` 3 行并做结构 diff 断言。"""
    return _render_single_expected_sql(
        template_text,
        new_rows,
        table_name="p11_expected",
        where="P11 的 new_rows",
        file_path_mode=file_path_mode,
        expect_schema_version=expect_schema_version,
    )


def render_p15_sql(
    template_text: str,
    new_rows: Sequence[dict],
    *,
    file_path_mode: FilePathMode = "relative",
    expect_schema_version: int = SCHEMA_VERSION,
) -> str:
    """逐字沿用 P15 模板，仅替换 `p15_expected` 的 `VALUES` 3 行并做结构 diff 断言。"""
    return _render_single_expected_sql(
        template_text,
        new_rows,
        table_name="p15_expected",
        where="P15 的 new_rows",
        file_path_mode=file_path_mode,
        expect_schema_version=expect_schema_version,
    )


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


def render_p11b_sql(
    old_rows: Sequence[dict],
    new_rows: Sequence[dict],
    *,
    file_path_mode: FilePathMode = "relative",
    expect_schema_version: int = SCHEMA_VERSION,
) -> str:
    """照 P15 形状渲染带 `p11b_old_expected` 与 `p11b_new_expected` 双期望表的 P11b SQL。"""
    mode = _validate_file_path_mode(file_path_mode)
    old_list = [dict(r) for r in old_rows]
    assert_seven_tuple_shape(
        old_list,
        where="P11b 的 old_rows",
        expect_schema_version=LEGACY_SCHEMA_VERSION,
        file_path_mode=mode,
    )
    _assert_strict_hex_hashes(old_list, where="P11b 的 old_rows")
    assert_matches_pinned_targets(old_list, where="P11b 的 old_rows")
    ordered_old = _order_by_pinned_targets(old_list)

    ordered_new = _prepare_v2_rows(
        new_rows,
        where="P11b 的 new_rows",
        file_path_mode=mode,
        expect_schema_version=expect_schema_version,
    )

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
_EXPECTED_DDL_TYPES: dict[str, tuple[list[str], list[int]]] = {
    "stock_code": (["pg_catalog", "varchar"], [10]),
    "stock_name": (["pg_catalog", "varchar"], [50]),
    "start_datetime": (["pg_catalog", "int8"], []),
    "end_datetime": (["pg_catalog", "int8"], []),
    "schema_version": (["pg_catalog", "int4"], []),
    "file_path": (["text"], []),
    "content_hash": (["pg_catalog", "bpchar"], [8]),
}
_INT_COLUMNS = frozenset({"start_datetime", "end_datetime", "schema_version"})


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


def _require_rel(
    rv, expected_name: str, *, expected_schema: str | None = None, where: str
) -> None:
    if rv is None or rv.relname != expected_name or rv.schemaname != expected_schema:
        got = (
            f"{rv.schemaname}.{rv.relname}" if rv and rv.schemaname else getattr(rv, "relname", None)
        )
        want = f"{expected_schema}.{expected_name}" if expected_schema else f"未限定 schema 的 {expected_name}"
        raise RebuildMismatch(f"{where} 必须引用 {want}，实际为：{got!r}")


def _require_unqualified_rel(rv, expected_name: str, *, where: str) -> None:
    _require_rel(rv, expected_name, expected_schema=None, where=where)


def _extract_do_body(node, *, kind: str, require_raise: bool = True) -> str:
    bodies = [
        a.arg.sval
        for a in (node.args or ())
        if a.defname == "as" and hasattr(a.arg, "sval")
    ]
    if not bodies:
        raise RebuildMismatch(f"{kind} 存在空 DO 语句")
    body = "\n".join(bodies)
    if require_raise and "RAISE EXCEPTION" not in body:
        raise RebuildMismatch(f"{kind} 的 DO 检查块缺少 RAISE EXCEPTION")
    return body


def _verify_p11_trailing_select(stmt) -> None:
    if stmt.__class__.__name__ != "SelectStmt":
        raise RebuildMismatch("p11 COMMIT 之后只能有只读 SELECT")
    if stmt.intoClause is not None:
        raise RebuildMismatch("p11 COMMIT 之后的 SELECT 禁止带 INTO（CREATE TABLE AS）")
    if stmt.lockingClause:
        raise RebuildMismatch("p11 COMMIT 之后的 SELECT 禁止带 FOR UPDATE/SHARE")
    if (
        stmt.whereClause is not None
        or stmt.groupClause
        or stmt.havingClause is not None
        or stmt.limitCount is not None
        or stmt.limitOffset is not None
        or stmt.distinctClause
        or stmt.withClause is not None
        or stmt.op != SetOperation.SETOP_NONE
    ):
        raise RebuildMismatch("p11 COMMIT 之后的 SELECT 禁止带过滤/分页/去重/WITH/集合运算")
    if not stmt.fromClause or len(stmt.fromClause) != 1:
        raise RebuildMismatch("p11 COMMIT 之后的 SELECT 必须仅从 training_sets 读取")
    _require_unqualified_rel(stmt.fromClause[0], "training_sets", where="p11 尾随查询")

    for rt in stmt.targetList or ():
        val = getattr(rt, "val", None)
        if val is None or val.__class__.__name__ != "ColumnRef" or len(val.fields or ()) != 1:
            raise RebuildMismatch("p11 COMMIT 之后的 SELECT 只能选择简单列名")
    for sb in stmt.sortClause or ():
        node = getattr(sb, "node", None)
        if (
            node is None
            or node.__class__.__name__ != "ColumnRef"
            or len(node.fields or ()) != 1
            or int(sb.sortby_dir) != 0
            or int(sb.sortby_nulls) != 0
            or sb.useOp
        ):
            raise RebuildMismatch("p11 COMMIT 之后的 SELECT ORDER BY 只能引用默认升序简单列名")

    class _CheckSelectOnly(Visitor):
        def visit(self, ancestors, node):
            cls = node.__class__.__name__
            if cls == "FuncCall":
                raise RebuildMismatch("p11 尾随查询禁止任何函数调用")
            if cls.endswith("Stmt") and cls not in ("SelectStmt", "RawStmt"):
                raise RebuildMismatch(f"p11 尾随查询包含非 SELECT 语句节点：{cls}")

    _CheckSelectOnly()(stmt)


_RAISE_ARGS_RE = r"(?:'(?:[^']|'')*'\s*)+(?:,\s*[A-Za-z_][A-Za-z0-9_]*)*\s*;"
_RAISE_EXCEPTION_RE = rf"RAISE\s+EXCEPTION\s+{_RAISE_ARGS_RE}"
_RAISE_NOTICE_RE = rf"RAISE\s+NOTICE\s+{_RAISE_ARGS_RE}"


def _extract_clean_do_body(stmt, *, kind: str, require_raise: bool = True) -> str:
    """提取 DO 块体、使用 pglast 词法器剥离注释并拦截任何 RETURN 语句。"""
    raw_body = _extract_do_body(stmt, kind=kind, require_raise=False)
    try:
        tokens = pg_parser.scan(raw_body)
    except Exception as exc:
        raise RebuildMismatch(f"{kind} DO 块词法扫描失败：{exc}") from None
    out: list[str] = []
    pos = 0
    for tok in tokens:
        if tok.name == "RETURN":
            raise RebuildMismatch(f"{kind} DO 块禁止包含 RETURN 语句")
        if tok.name in ("SQL_COMMENT", "C_COMMENT"):
            out.append(raw_body[pos : tok.start])
            out.append(" ")
            pos = tok.end + 1
    out.append(raw_body[pos:])
    clean_body = "".join(out).strip()
    if require_raise and not re.search(
        r"\bRAISE\s+EXCEPTION\b", clean_body, flags=re.IGNORECASE
    ):
        raise RebuildMismatch(f"{kind} 的 DO 检查块缺少 RAISE EXCEPTION")
    return clean_body


def _parse_single_sql_fragment(fragment: str, *, where: str, expected_stmt_type: str):
    try:
        parsed = parse_sql(fragment)
    except Exception as exc:
        raise RebuildMismatch(f"{where} 解析失败：{exc}") from None
    if len(parsed) != 1 or parsed[0].stmt.__class__.__name__ != expected_stmt_type:
        raise RebuildMismatch(f"{where} 必须为单一 {expected_stmt_type}")
    return parsed[0].stmt


def _assert_p15_qualified_relations(node, *, where: str) -> None:
    """校验 P15 AST 中所有基准表必须显式限定为 public.*，临时表不得带 schema 前缀。"""
    into_rel = getattr(node, "intoClause", None)
    into_rv = getattr(into_rel, "rel", None) if into_rel is not None else None

    class _Visitor(Visitor):
        def visit_RangeVar(self, _ancestors, rv):
            if into_rv is not None and rv is into_rv:
                return
            if rv.relname in ("training_sets", "user_training_sets"):
                if rv.schemaname != "public":
                    got = f"{rv.schemaname}.{rv.relname}" if rv.schemaname else rv.relname
                    raise RebuildMismatch(
                        f"{where} 必须引用 public.{rv.relname}，实际为：{got!r}"
                    )
            elif rv.relname in ("p15_expected", "p15_targets"):
                if rv.schemaname is not None:
                    raise RebuildMismatch(
                        f"{where} 临时表 {rv.relname} 不得带 schema 前缀，实际为：{rv.schemaname}.{rv.relname}"
                    )
            else:
                got = f"{rv.schemaname}.{rv.relname}" if rv.schemaname else rv.relname
                raise RebuildMismatch(f"{where} 引用了未授权表：{got!r}")

    _Visitor()(node)


def _verify_p15_lock_do(stmt) -> None:
    if stmt.__class__.__name__ != "DoStmt":
        raise RebuildMismatch(
            "p15 缺少紧随 BEGIN 后的条件表锁 DO 块（LOCK TABLE public.training_sets, public.user_training_sets IN ACCESS EXCLUSIVE MODE）"
        )
    clean_body = _extract_clean_do_body(stmt, kind="p15", require_raise=False)
    m = re.fullmatch(
        r"BEGIN\s+"
        r"IF\s+to_regclass\(\s*'public\.user_training_sets'\s*\)\s+IS\s+NOT\s+NULL\s+THEN\s+"
        r"(?P<if_sql>.*?)\s+"
        r"ELSE\s+"
        r"(?P<else_sql>.*?)\s+"
        r"END\s+IF\s*;\s*"
        r"END\s*;?",
        clean_body,
        flags=re.IGNORECASE | re.DOTALL,
    )
    if not m:
        raise RebuildMismatch(
            "p15 首位表锁缺少完整合法的 to_regclass('public.user_training_sets') IS NOT NULL 双分支条件（ACCESS EXCLUSIVE）"
        )
    if_branch_sql, else_branch_sql = m.group("if_sql"), m.group("else_sql")

    def _parse_single_lock(sql_fragment: str, label: str):
        lock_stmt = _parse_single_sql_fragment(
            sql_fragment,
            where=f"p15 {label} 锁语句",
            expected_stmt_type="LockStmt",
        )
        if lock_stmt.mode != AccessExclusiveLock:
            raise RebuildMismatch(f"p15 {label} 必须使用 ACCESS EXCLUSIVE MODE")
        _assert_p15_qualified_relations(lock_stmt, where=f"p15 {label} 锁语句")
        return [(rv.schemaname, rv.relname) for rv in (lock_stmt.relations or ())]

    if_rels = _parse_single_lock(if_branch_sql, "0007+ 双表锁")
    if if_rels != [("public", "training_sets"), ("public", "user_training_sets")]:
        raise RebuildMismatch(
            f"p15 0007+ 锁必须精确为 public.training_sets, public.user_training_sets，实际：{if_rels!r}"
        )
    else_rels = _parse_single_lock(else_branch_sql, "0006 兼容单表锁")
    if else_rels != [("public", "training_sets")]:
        raise RebuildMismatch(
            f"p15 0006 兼容分支锁必须精确为 public.training_sets，实际：{else_rels!r}"
        )


def _verify_transaction_and_lock(
    stmts: list,
    *,
    kind: Literal["p11", "p15", "p11b", "p11c", "p11c-rollback"],
    lock_schema: str | None = None,
) -> list:
    """校验单事务 BEGIN..COMMIT 边界与首位 ACCESS EXCLUSIVE 表锁，返回事务内主体语句。"""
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
        if len(trailing) > 1:
            raise RebuildMismatch("p11 在 COMMIT 之后至多允许 1 条只读 SELECT 语句")
        if trailing:
            _verify_p11_trailing_select(trailing[0])
    elif trailing:
        raise RebuildMismatch(
            f"{kind} 在 COMMIT 之后不允许存在任何语句，实际有 {len(trailing)} 条"
        )

    inner = stmts[1:commit_idx]
    if kind == "p15":
        if not inner:
            raise RebuildMismatch(
                "p15 缺少紧随 BEGIN 后的 LOCK TABLE ... IN ACCESS EXCLUSIVE MODE"
            )
        _verify_p15_lock_do(inner[0])
        return inner

    lock_target = f"{lock_schema}.training_sets" if lock_schema else "training_sets"
    if not inner or inner[0].__class__.__name__ != "LockStmt":
        raise RebuildMismatch(
            f"{kind} 缺少紧随 BEGIN 后的 LOCK TABLE {lock_target} IN ACCESS EXCLUSIVE MODE"
        )
    lock_stmt = inner[0]
    rels = list(lock_stmt.relations or ())
    if len(rels) != 1 or lock_stmt.mode != AccessExclusiveLock:
        raise RebuildMismatch(
            f"{kind} 缺少 LOCK TABLE {lock_target} IN ACCESS EXCLUSIVE MODE"
        )
    _require_rel(rels[0], "training_sets", expected_schema=lock_schema, where=f"{kind} 表锁")
    return inner


def _verify_temp_table_ddl(
    create_stmt, *, table_name: str, expected_cols: dict[str, tuple[list[str], list[int]]] | None = None
) -> None:
    if create_stmt.__class__.__name__ != "CreateStmt":
        raise RebuildMismatch(f"期望 CREATE TEMP TABLE {table_name}")
    _require_unqualified_rel(create_stmt.relation, table_name, where=f"临时表 {table_name}")
    if create_stmt.relation.relpersistence != "t":
        raise RebuildMismatch(f"期望表 {table_name} 必须是 CREATE TEMP TABLE")
    if int(create_stmt.oncommit) != int(OnCommitAction.ONCOMMIT_DROP):
        raise RebuildMismatch(f"期望表 {table_name} 必须声明 ON COMMIT DROP")
    if expected_cols is not None:
        elts = list(create_stmt.tableElts or ())
        cols = tuple(elt.colname for elt in elts)
        if cols != tuple(expected_cols.keys()):
            raise RebuildMismatch(
                f"期望表 {table_name} 列集合不符：实际 {cols}，应为 {tuple(expected_cols.keys())}"
            )
        for elt in elts:
            tn = elt.typeName
            names = [n.sval for n in (tn.names or ())]
            mods = [m.val.ival for m in (tn.typmods or ()) if hasattr(m, "val") and hasattr(m.val, "ival")]
            want_names, want_mods = expected_cols[elt.colname]
            if names != want_names or mods != want_mods:
                raise RebuildMismatch(
                    f"期望表 {table_name} 列 {elt.colname} 类型不符：实际 {names}{mods}，应为 {want_names}{want_mods}"
                )


def _extract_typed_const(node, *, col: str, table_name: str) -> str | int:
    if node.__class__.__name__ != "A_Const" or getattr(node, "isnull", False):
        raise RebuildMismatch(f"期望表 {table_name} 列 {col} 必须为非空字面量常量")
    val = node.val
    if col in _INT_COLUMNS:
        if val.__class__.__name__ != "Integer":
            raise RebuildMismatch(
                f"期望表 {table_name} 列 {col} 必须为整数常量，实际为 {val.__class__.__name__}"
            )
        return int(val.ival)
    if val.__class__.__name__ != "String":
        raise RebuildMismatch(
            f"期望表 {table_name} 列 {col} 必须为字符串常量，实际为 {val.__class__.__name__}"
        )
    return str(val.sval)


def _verify_expected_temp_table(
    create_stmt,
    insert_stmt,
    *,
    table_name: str,
    expected_rows: Sequence[dict],
    expect_schema_version: int,
    file_path_mode: FilePathMode = "relative",
) -> None:
    """用 pglast 校验临时期望表的 TEMP/ON COMMIT DROP/列类型与类型化常量 VALUES。"""
    mode = _validate_file_path_mode(file_path_mode)
    _verify_temp_table_ddl(create_stmt, table_name=table_name, expected_cols=_EXPECTED_DDL_TYPES)
    _verify_plain_values_insert(
        insert_stmt, table_name=table_name, where=f"期望表 {table_name}"
    )

    parsed_rows: list[dict] = []
    for row in insert_stmt.selectStmt.valuesLists:
        if len(row) != len(_P11_EXPECTED_COLUMNS):
            raise RebuildMismatch(
                f"期望表 {table_name} 的 VALUES 列数不符：实际 {len(row)}，应为 {len(_P11_EXPECTED_COLUMNS)}"
            )
        d = {
            col: _extract_typed_const(item, col=col, table_name=table_name)
            for col, item in zip(_P11_EXPECTED_COLUMNS, row)
        }
        parsed_rows.append(d)

    assert_seven_tuple_shape(
        parsed_rows,
        where=f"SQL 中的 {table_name}",
        expect_schema_version=expect_schema_version,
        file_path_mode=mode,
    )
    _assert_strict_hex_hashes(parsed_rows, where=f"SQL 中的 {table_name}")
    assert_matches_pinned_targets(parsed_rows, where=f"SQL 中的 {table_name}")

    expected_list = [dict(r) for r in expected_rows]
    assert_seven_tuple_shape(
        expected_list,
        where=f"期望清单中的 {table_name}",
        expect_schema_version=expect_schema_version,
        file_path_mode=mode,
    )
    expected_ordered = _order_by_pinned_targets(expected_list)
    actual_ordered = _order_by_pinned_targets(parsed_rows)
    if actual_ordered != expected_ordered:
        raise RebuildMismatch(
            f"SQL 中的 {table_name} 七元组与清单不一致：\n"
            f"  实际：{actual_ordered}\n  清单：{expected_ordered}"
        )


def _rel_label_or_none(rv, *, allowed_base_schema: str | None) -> str | None:
    if (
        rv is None
        or rv.__class__.__name__ != "RangeVar"
        or not getattr(rv, "inh", True)
        or getattr(rv, "alias", None) is not None
    ):
        return None
    schema = getattr(rv, "schemaname", None)
    if allowed_base_schema is not None and rv.relname == "training_sets":
        return f"{allowed_base_schema}.training_sets" if schema == allowed_base_schema else None
    return rv.relname if schema is None else None


def _target_column_names(target_list) -> tuple[str, ...]:
    cols: list[str] = []
    for rt in target_list or ():
        if rt.__class__.__name__ != "ResTarget" or rt.name is not None or rt.indirection:
            return ()
        val = getattr(rt, "val", None)
        if val is None or val.__class__.__name__ != "ColumnRef":
            return ()
        fields = val.fields or ()
        if len(fields) != 1 or fields[0].__class__.__name__ != "String":
            return ()
        cols.append(fields[0].sval)
    return tuple(cols)


def _has_disallowed_select_clauses(sel, *, allow_into: bool = False) -> bool:
    return bool(
        sel.whereClause is not None
        or sel.limitCount is not None
        or sel.limitOffset is not None
        or sel.sortClause
        or sel.groupClause
        or sel.havingClause is not None
        or sel.distinctClause
        or sel.windowClause
        or sel.withClause is not None
        or sel.lockingClause
        or sel.valuesLists
        or (not allow_into and sel.intoClause is not None)
    )


def _is_strict_count_star_target_list(target_list) -> bool:
    targets = list(target_list or ())
    if len(targets) != 1:
        return False
    rt = targets[0]
    if rt.__class__.__name__ != "ResTarget" or rt.name is not None or rt.indirection:
        return False
    fc = getattr(rt, "val", None)
    if fc is None or fc.__class__.__name__ != "FuncCall":
        return False
    funcname = [n.sval for n in (fc.funcname or ()) if hasattr(n, "sval")]
    return (
        funcname == ["count"]
        and bool(fc.agg_star) is True
        and not fc.agg_distinct
        and not fc.agg_order
        and fc.agg_filter is None
        and not fc.agg_within_group
        and not fc.args
        and not fc.func_variadic
        and fc.over is None
    )


def _validate_except_all_select_stmt(
    sel, *, allowed_base_schema: str | None
) -> tuple[str, str] | None:
    if (
        sel is None
        or sel.__class__.__name__ != "SelectStmt"
        or sel.op != SetOperation.SETOP_EXCEPT
        or bool(sel.all) is not True
        or sel.larg is None
        or sel.rarg is None
        or sel.fromClause
        or sel.targetList
        or _has_disallowed_select_clauses(sel, allow_into=False)
    ):
        return None
    for side in (sel.larg, sel.rarg):
        if (
            side.__class__.__name__ != "SelectStmt"
            or side.op != SetOperation.SETOP_NONE
            or bool(side.all)
            or side.larg is not None
            or side.rarg is not None
            or _has_disallowed_select_clauses(side, allow_into=False)
            or len(side.targetList or ()) != len(_P11_EXPECTED_COLUMNS)
            or _target_column_names(side.targetList) != _P11_EXPECTED_COLUMNS
            or len(side.fromClause or ()) != 1
        ):
            return None
    l_label = _rel_label_or_none(sel.larg.fromClause[0], allowed_base_schema=allowed_base_schema)
    r_label = _rel_label_or_none(sel.rarg.fromClause[0], allowed_base_schema=allowed_base_schema)
    if l_label is None or r_label is None:
        return None
    return (l_label, r_label)


def _parse_single_except_all_pair(
    inner_sql: str, *, allowed_base_schema: str | None
) -> tuple[str, str] | None:
    try:
        parsed = parse_sql(inner_sql)
    except Exception:
        return None
    if len(parsed) != 1:
        return None
    return _validate_except_all_select_stmt(
        parsed[0].stmt, allowed_base_schema=allowed_base_schema
    )


def _extract_except_all_pairs(
    do_body: str, *, allowed_base_schema: str | None = None
) -> set[tuple[str, str]]:
    """从单个 DO 块解析 `(SELECT <7列> FROM A EXCEPT ALL SELECT <7列> FROM B)` 并返回 `(A, B)` 集合。"""
    pairs: set[tuple[str, str]] = set()
    pattern = re.compile(
        r"SELECT\s+stock_code\b.*?EXCEPT\s+ALL\s+SELECT\s+stock_code\b.*?\)\s*AS\s+\w+",
        re.IGNORECASE | re.DOTALL,
    )
    for match in pattern.finditer(do_body):
        inner = re.sub(r"\)\s*AS\s+\w+\s*$", "", match.group(0), flags=re.IGNORECASE)
        pair = _parse_single_except_all_pair(inner, allowed_base_schema=allowed_base_schema)
        if pair is not None:
            pairs.add(pair)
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


def _alias_map(from_clause, *, allowed_base_schema: str | None = None) -> dict[str, str]:
    """提取 FROM/JOIN 子句中的 `表名 -> 别名(或表名)` 映射，并校验 schema 限定约束。"""
    mapping: dict[str, str] = {}

    class _Visitor(Visitor):
        def visit_RangeVar(self, ancestors, rv):
            if allowed_base_schema is not None and rv.relname == "training_sets":
                if rv.schemaname != allowed_base_schema:
                    got = f"{rv.schemaname}.{rv.relname}" if rv.schemaname else rv.relname
                    raise RebuildMismatch(
                        f"必须引用 {allowed_base_schema}.training_sets，实际为：{got}"
                    )
            elif rv.schemaname is not None:
                raise RebuildMismatch(
                    f"禁止引用带 schema 前缀的表：{rv.schemaname}.{rv.relname}"
                )
            alias = rv.alias.aliasname if rv.alias else rv.relname
            key = f"{allowed_base_schema}.training_sets" if (
                allowed_base_schema is not None and rv.relname == "training_sets"
            ) else rv.relname
            mapping[key] = alias

    for item in from_clause or ():
        _Visitor()(item)
    return mapping


def _require_do_guard_if(body: str, pattern: str, *, msg: str) -> None:
    if not re.search(pattern, body, flags=re.IGNORECASE | re.DOTALL):
        raise RebuildMismatch(msg)


def _verify_select_insert_modifiers(ins, *, where: str) -> None:
    if ins.returningList or ins.withClause is not None or ins.onConflictClause is not None:
        raise RebuildMismatch(f"{where} 禁止带 RETURNING / WITH / ON CONFLICT")
    sel = ins.selectStmt
    if (
        sel is None
        or sel.op != SetOperation.SETOP_NONE
        or sel.distinctClause
        or sel.groupClause
        or sel.havingClause is not None
        or sel.sortClause
        or sel.limitCount is not None
        or sel.limitOffset is not None
        or sel.withClause is not None
        or sel.lockingClause
    ):
        raise RebuildMismatch(f"{where} 的 SELECT 子句禁止带去重/分组/排序/分页/集合运算/WITH/行锁")


def _verify_p11_body(
    inner: list,
    expected_new: Sequence[dict],
    *,
    file_path_mode: FilePathMode = "relative",
    expect_schema_version: int = SCHEMA_VERSION,
) -> None:
    # 顺序：[0:Lock, 1:Create(p11_expected), 2:Insert(p11_expected), 3:DO(pre), 4:Insert(training_sets), 5:DO(post)]
    if len(inner) != 6:
        raise RebuildMismatch(f"p11 事务内语句数应为 6 条，实际 {len(inner)} 条")
    _verify_expected_temp_table(
        inner[1], inner[2],
        table_name="p11_expected",
        expected_rows=expected_new,
        expect_schema_version=expect_schema_version,
        file_path_mode=file_path_mode,
    )
    if inner[3].__class__.__name__ != "DoStmt":
        raise RebuildMismatch("p11 缺少空表前置 DO 检查")
    pre_do = _extract_do_body(inner[3], kind="p11")
    _require_do_guard_if(
        pre_do,
        r"SELECT\s+count\(\*\)\s+INTO\s+n\s+FROM\s+training_sets;.*?IF\s+n\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11 缺少空表前置检查（IF n <> 0 THEN RAISE EXCEPTION）",
    )

    ins = inner[4]
    if ins.__class__.__name__ != "InsertStmt":
        raise RebuildMismatch("p11 缺少向 training_sets 插入数据的 INSERT 语句")
    _require_unqualified_rel(ins.relation, "training_sets", where="p11 插入目标")
    _verify_select_insert_modifiers(ins, where="p11 插入")
    ins_cols = tuple(c.name for c in (ins.cols or ()))
    if ins_cols != _P11_EXPECTED_COLUMNS:
        raise RebuildMismatch(f"p11 插入列清单不完整：{ins_cols}")
    if (
        not ins.selectStmt
        or ins.selectStmt.whereClause is not None
        or len(ins.selectStmt.fromClause or ()) != 1
        or ins.selectStmt.fromClause[0].schemaname is not None
        or ins.selectStmt.fromClause[0].relname != "p11_expected"
    ):
        raise RebuildMismatch("p11 插入数据必须来自 p11_expected")

    if inner[5].__class__.__name__ != "DoStmt":
        raise RebuildMismatch("p11 缺少后置复核 DO 检查")
    post_do = _extract_do_body(inner[5], kind="p11")
    pairs = _extract_except_all_pairs(post_do)
    if ("training_sets", "p11_expected") not in pairs or ("p11_expected", "training_sets") not in pairs:
        raise RebuildMismatch("p11 缺少 training_sets 与 p11_expected 完整七元组双向 EXCEPT ALL 校验")
    _require_do_guard_if(
        post_do,
        rf"IF\s+n_total\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_extra\s*<>\s*0\s+OR\s+n_missing\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11 后置复核缺少双向 EXCEPT ALL 中止条件",
    )
    _require_do_guard_if(
        post_do,
        r"IF\s+n_bad_state\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11 缺少 unsent / lease 状态后置中止检查",
    )


def _verify_p15_where_pk_sublink(where, *, col_name: str = "id", where_label: str = "p15 UPDATE") -> None:
    if (
        where is None
        or where.__class__.__name__ != "SubLink"
        or where.subLinkType != SubLinkType.ANY_SUBLINK
        or where.operName is not None
    ):
        raise RebuildMismatch(f"{where_label} WHERE 必须严格为 {col_name} IN (SELECT id FROM p15_targets)")
    te = where.testexpr
    if (
        te is None
        or te.__class__.__name__ != "ColumnRef"
        or [f.sval for f in te.fields] != [col_name]
    ):
        raise RebuildMismatch(f"{where_label} WHERE 左侧必须为主键/键列 {col_name}")
    sub = where.subselect
    if (
        sub is None
        or sub.__class__.__name__ != "SelectStmt"
        or sub.distinctClause
        or sub.whereClause is not None
        or sub.limitCount is not None
        or sub.limitOffset is not None
        or sub.withClause is not None
        or sub.groupClause
        or sub.havingClause is not None
        or sub.lockingClause
        or sub.sortClause
        or sub.op != SetOperation.SETOP_NONE
        or len(sub.targetList or ()) != 1
        or len(sub.fromClause or ()) != 1
    ):
        raise RebuildMismatch(f"{where_label} WHERE 子查询必须为 SELECT id FROM p15_targets")
    _require_unqualified_rel(sub.fromClause[0], "p15_targets", where=f"{where_label} 子查询")
    tv = sub.targetList[0].val
    if tv.__class__.__name__ != "ColumnRef" or [f.sval for f in tv.fields] != ["id"]:
        raise RebuildMismatch(f"{where_label} WHERE 子查询必须仅选择 id")


def _verify_p15_child_cleanup_do(stmt) -> None:
    if stmt.__class__.__name__ != "DoStmt":
        raise RebuildMismatch("p15 在 UPDATE public.training_sets 之前缺少 user_training_sets 子表清理 DO 块")
    clean_body = _extract_clean_do_body(stmt, kind="p15")
    m = re.fullmatch(
        rf"DECLARE\s+left_cnt\s+int\s*;\s*"
        rf"BEGIN\s+"
        rf"IF\s+to_regclass\(\s*'public\.user_training_sets'\s*\)\s+IS\s+NOT\s+NULL\s+THEN\s+"
        rf"(?P<del_sql>DELETE\s+FROM\s+public\.user_training_sets\b.*?;)\s+"
        rf"(?P<chk_sql>SELECT\s+count\(\*\)\s+INTO\s+left_cnt\s+FROM\s+public\.user_training_sets\b.*?;)\s+"
        rf"IF\s+left_cnt\s*<>\s*0\s+THEN\s+{_RAISE_EXCEPTION_RE}\s*END\s+IF\s*;\s+"
        rf"END\s+IF\s*;\s*"
        rf"END\s*;?",
        clean_body,
        flags=re.IGNORECASE | re.DOTALL,
    )
    if not m:
        raise RebuildMismatch("p15 子表清理 DO 块结构偏离规范模板")

    del_stmt = _parse_single_sql_fragment(
        m.group("del_sql"), where="p15 子表 DELETE", expected_stmt_type="DeleteStmt"
    )
    _require_rel(del_stmt.relation, "user_training_sets", expected_schema="public", where="p15 子表清理")
    _assert_p15_qualified_relations(del_stmt, where="p15 子表清理")
    _verify_p15_where_pk_sublink(
        del_stmt.whereClause, col_name="training_set_id", where_label="p15 子表 DELETE"
    )

    chk_stmt = _parse_single_sql_fragment(
        m.group("chk_sql"), where="p15 子表清理复核查询", expected_stmt_type="SelectStmt"
    )
    _assert_p15_qualified_relations(chk_stmt, where="p15 子表清理复核查询")
    _verify_p15_where_pk_sublink(
        chk_stmt.whereClause, col_name="training_set_id", where_label="p15 子表清理复核"
    )


def _verify_p15_gate_do(stmt) -> None:
    if stmt.__class__.__name__ != "DoStmt":
        raise RebuildMismatch("p15 缺少身份闸 DO 检查")
    clean_body = _extract_clean_do_body(stmt, kind="p15")
    m = re.fullmatch(
        rf"DECLARE\s+"
        rf"n_total\s+int\s*;\s*"
        rf"n_expected\s+int\s*;\s*"
        rf"n_extra\s+int\s*;\s*"
        rf"n_missing\s+int\s*;\s*"
        rf"v_legacy_tenant\s+text\s*:=\s*"
        rf"COALESCE\(\s*NULLIF\(\s*current_setting\(\s*'kline\.legacy_tenant'\s*,\s*true\s*\)\s*,\s*''\s*\)\s*,\s*'anonymous_default'\s*\)\s*;\s*"
        rf"BEGIN\s+"
        rf"(?P<q_expected>SELECT\s+count\(\*\)\s+INTO\s+n_expected\s+FROM\s+p15_expected\s*;)\s+"
        rf"IF\s+n_expected\s*<>\s*{_EXPECTED_COUNT}\s+THEN\s+{_RAISE_EXCEPTION_RE}\s*END\s+IF\s*;\s+"
        rf"(?P<q_total>SELECT\s+count\(\*\)\s+INTO\s+n_total\s+FROM\s+public\.training_sets\s*;)\s+"
        rf"(?P<q_extra>SELECT\s+count\(\*\)\s+INTO\s+n_extra\b.*?;)\s+"
        rf"(?P<q_missing>SELECT\s+count\(\*\)\s+INTO\s+n_missing\b.*?;)\s+"
        rf"IF\s+n_total\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_extra\s*<>\s*0\s+OR\s+n_missing\s*<>\s*0\s+THEN\s+{_RAISE_EXCEPTION_RE}\s*END\s+IF\s*;\s+"
        rf"IF\s+v_legacy_tenant\s*!~\s*'\^\[A-Za-z0-9\._:@-\]\{{1,128\}}\$'\s+THEN\s+{_RAISE_EXCEPTION_RE}\s*END\s+IF\s*;\s+"
        rf"IF\s+to_regclass\(\s*'public\.user_training_sets'\s*\)\s+IS\s+NOT\s+NULL\s+THEN\s+"
        rf"IF\s+EXISTS\s*\(\s*(?P<q_non_legacy>SELECT\s+1\s+FROM\s+public\.user_training_sets\s+WHERE\s+user_id\s*<>\s*v_legacy_tenant)\s*\)\s+THEN\s+{_RAISE_EXCEPTION_RE}\s*END\s+IF\s*;\s+"
        rf"IF\s+EXISTS\s*\(\s*(?P<q_completed>SELECT\s+1\s+FROM\s+public\.user_training_sets\s+WHERE\s+status\s*=\s*'completed')\s*\)\s+THEN\s+{_RAISE_EXCEPTION_RE}\s*END\s+IF\s*;\s+"
        rf"END\s+IF\s*;\s*"
        rf"END\s*;?",
        clean_body,
        flags=re.IGNORECASE | re.DOTALL,
    )
    if not m:
        raise RebuildMismatch(
            "p15 身份闸 DO 块结构偏离规范模板（禁止省略守卫、注入 RETURN、附加语句或未限定 public.training_sets）"
        )
    parsed_queries = {}
    for label, key in (
        ("p15 期望行计数查询", "q_expected"),
        ("p15 总行数查询", "q_total"),
        ("p15 多余行 EXCEPT ALL 查询", "q_extra"),
        ("p15 缺失行 EXCEPT ALL 查询", "q_missing"),
        ("p15 非遗留租户检查查询", "q_non_legacy"),
        ("p15 completed 终态检查查询", "q_completed"),
    ):
        sel = _parse_single_sql_fragment(
            m.group(key), where=label, expected_stmt_type="SelectStmt"
        )
        _assert_p15_qualified_relations(sel, where=label)
        if key in ("q_expected", "q_total", "q_extra", "q_missing") and (
            _has_disallowed_select_clauses(sel, allow_into=True)
            or sel.op != SetOperation.SETOP_NONE
            or not _is_strict_count_star_target_list(sel.targetList)
        ):
            raise RebuildMismatch(
                f"{label} 禁止附加 WHERE / GROUP / LIMIT / OFFSET / ORDER / 锁定 / 窗口 / 集合运算或非 count(*) 投影"
            )
        parsed_queries[key] = sel

    for key, want_pair in (
        ("q_extra", ("public.training_sets", "p15_expected")),
        ("q_missing", ("p15_expected", "public.training_sets")),
    ):
        sel = parsed_queries[key]
        from_items = list(sel.fromClause or ())
        if (
            len(from_items) != 1
            or from_items[0].__class__.__name__ != "RangeSubselect"
            or getattr(from_items[0], "lateral", False)
        ):
            raise RebuildMismatch(
                "p15 缺少 public.training_sets 与 p15_expected 完整七元组双向 EXCEPT ALL 身份闸"
            )
        pair = _validate_except_all_select_stmt(
            from_items[0].subquery, allowed_base_schema="public"
        )
        if pair != want_pair:
            raise RebuildMismatch(
                "p15 缺少 public.training_sets 与 p15_expected 完整七元组双向 EXCEPT ALL 身份闸"
            )


def _verify_p15_count_do(stmt) -> None:
    if stmt.__class__.__name__ != "DoStmt":
        raise RebuildMismatch("p15 缺少 p15_targets 主键计数 DO 检查")
    clean_body = _extract_clean_do_body(stmt, kind="p15")
    m = re.fullmatch(
        rf"DECLARE\s+n\s+int\s*;\s*"
        rf"BEGIN\s+"
        rf"(?P<q_cnt>SELECT\s+count\(\*\)\s+INTO\s+n\s+FROM\s+p15_targets\s*;)\s+"
        rf"IF\s+n\s*<>\s*{_EXPECTED_COUNT}\s+THEN\s+{_RAISE_EXCEPTION_RE}\s*END\s+IF\s*;\s*"
        rf"END\s*;?",
        clean_body,
        flags=re.IGNORECASE | re.DOTALL,
    )
    if not m:
        raise RebuildMismatch("p15 主键计数 DO 块结构偏离规范模板")
    sel = _parse_single_sql_fragment(
        m.group("q_cnt"), where="p15 主键计数查询", expected_stmt_type="SelectStmt"
    )
    _assert_p15_qualified_relations(sel, where="p15 主键计数查询")


def _verify_p15_post_do(stmt) -> None:
    if stmt.__class__.__name__ != "DoStmt":
        raise RebuildMismatch("p15 缺少复位后置复核 DO 检查")
    clean_body = _extract_clean_do_body(stmt, kind="p15")
    m = re.fullmatch(
        rf"DECLARE\s+bad\s+int\s*;\s*uts_bad\s+int\s*:=\s*0\s*;\s*"
        rf"BEGIN\s+"
        rf"(?P<q_bad>SELECT\s+count\(\*\)\s+INTO\s+bad\s+FROM\s+public\.training_sets\s+"
        rf"WHERE\s+status\s*<>\s*'unsent'\s+OR\s+lease_id\s+IS\s+NOT\s+NULL\s+"
        rf"OR\s+lease_expires_at\s+IS\s+NOT\s+NULL\s+OR\s+reserved_at\s+IS\s+NOT\s+NULL\s*;)\s+"
        rf"IF\s+bad\s*>\s*0\s+THEN\s+{_RAISE_EXCEPTION_RE}\s*END\s+IF\s*;\s+"
        rf"IF\s+to_regclass\(\s*'public\.user_training_sets'\s*\)\s+IS\s+NOT\s+NULL\s+THEN\s+"
        rf"(?P<q_uts_bad>SELECT\s+count\(\*\)\s+INTO\s+uts_bad\s+FROM\s+public\.user_training_sets\s*;)\s+"
        rf"IF\s+uts_bad\s*>\s*0\s+THEN\s+{_RAISE_EXCEPTION_RE}\s*END\s+IF\s*;\s+"
        rf"END\s+IF\s*;\s+"
        rf"{_RAISE_NOTICE_RE}\s*"
        rf"END\s*;?",
        clean_body,
        flags=re.IGNORECASE | re.DOTALL,
    )
    if not m:
        raise RebuildMismatch("p15 复位后置复核 DO 块结构偏离规范模板")
    for label, key in (
        ("p15 后置主表复核查询", "q_bad"),
        ("p15 后置子表复核查询", "q_uts_bad"),
    ):
        sel = _parse_single_sql_fragment(
            m.group(key), where=label, expected_stmt_type="SelectStmt"
        )
        _assert_p15_qualified_relations(sel, where=label)


def _verify_p15_body(
    inner: list,
    expected_new: Sequence[dict],
    *,
    file_path_mode: FilePathMode = "relative",
    expect_schema_version: int = SCHEMA_VERSION,
) -> None:
    # 顺序：[0:DO(lock), 1:Create(p15_expected), 2:Insert(p15_expected), 3:Create(p15_targets),
    #        4:DO(gate), 5:Insert(p15_targets), 6:DO(count), 7:DO(child_cleanup), 8:Update(public.training_sets), 9:DO(post)]
    if len(inner) != 10:
        raise RebuildMismatch(f"p15 事务内语句数应为 10 条，实际 {len(inner)} 条")
    _verify_expected_temp_table(
        inner[1], inner[2],
        table_name="p15_expected",
        expected_rows=expected_new,
        expect_schema_version=expect_schema_version,
        file_path_mode=file_path_mode,
    )
    _verify_temp_table_ddl(inner[3], table_name="p15_targets")

    _verify_p15_gate_do(inner[4])

    ins_tgt = inner[5]
    if ins_tgt.__class__.__name__ != "InsertStmt":
        raise RebuildMismatch("p15 缺少向 p15_targets 取主键的 INSERT")
    _require_unqualified_rel(ins_tgt.relation, "p15_targets", where="p15_targets 插入")
    _assert_p15_qualified_relations(ins_tgt, where="p15_targets 插入")
    if tuple(c.name for c in (ins_tgt.cols or ())) != ("id",):
        raise RebuildMismatch("p15_targets INSERT 必须显式指定目标列 (id)")
    _verify_select_insert_modifiers(ins_tgt, where="p15_targets 插入")
    sel = ins_tgt.selectStmt
    aliases = _alias_map(sel.fromClause if sel else (), allowed_base_schema="public")
    if "public.training_sets" not in aliases or "p15_expected" not in aliases:
        raise RebuildMismatch("p15_targets 必须连接 public.training_sets 与 p15_expected")
    edges = _collect_join_eq_columns(sel)
    t_al, e_al = aliases["public.training_sets"], aliases["p15_expected"]
    missing_join = [c for c in _P11_EXPECTED_COLUMNS if ((t_al, c), (e_al, c)) not in edges]
    if missing_join:
        raise RebuildMismatch(
            f"p15 身份匹配连接缺少完整七元组列 {missing_join}（禁止仅用 CRC32 认身份）"
        )

    _verify_p15_count_do(inner[6])
    _verify_p15_child_cleanup_do(inner[7])

    upd = inner[8]
    if upd.__class__.__name__ != "UpdateStmt":
        raise RebuildMismatch("p15 缺少对 public.training_sets 的 UPDATE 语句")
    _require_rel(upd.relation, "training_sets", expected_schema="public", where="p15 UPDATE")
    _assert_p15_qualified_relations(upd, where="p15 UPDATE")
    if upd.returningList or upd.withClause is not None or upd.fromClause:
        raise RebuildMismatch("p15 UPDATE 禁止带 FROM / RETURNING / WITH")
    targets_by_col = {rt.name: rt.val for rt in (upd.targetList or ())}
    want_cols = {"status", "lease_id", "lease_expires_at", "reserved_at"}
    if set(targets_by_col.keys()) != want_cols:
        raise RebuildMismatch(
            f"p15 UPDATE 列集合不符：实际 {sorted(targets_by_col.keys())}，应为 {sorted(want_cols)}"
        )
    st_val = targets_by_col["status"]
    if (
        st_val.__class__.__name__ != "A_Const"
        or getattr(st_val, "isnull", False)
        or st_val.val.__class__.__name__ != "String"
        or st_val.val.sval != "unsent"
    ):
        raise RebuildMismatch("p15 UPDATE 必须将 status 置为常量 'unsent'")
    for lease_col in ("lease_id", "lease_expires_at", "reserved_at"):
        lv = targets_by_col[lease_col]
        if lv.__class__.__name__ != "A_Const" or not getattr(lv, "isnull", False):
            raise RebuildMismatch(f"p15 UPDATE 必须将 {lease_col} 置为 NULL")
    _verify_p15_where_pk_sublink(upd.whereClause)

    _verify_p15_post_do(inner[9])


def _verify_p11b_body(
    inner: list,
    expected_old: Sequence[dict],
    expected_new: Sequence[dict],
    *,
    file_path_mode: FilePathMode = "relative",
    expect_schema_version: int = SCHEMA_VERSION,
) -> None:
    # 顺序（11 条）：
    # [0:Lock, 1:Create(old), 2:Insert(old), 3:Create(new), 4:Insert(new), 5:Create(targets),
    #  6:DO#1(old gate), 7:Insert(targets), 8:DO#2(pk count), 9:Update(training_sets), 10:DO#3(post)]
    mode = _validate_file_path_mode(file_path_mode)
    if len(inner) != 11:
        raise RebuildMismatch(f"p11b 事务内语句数应为 11 条，实际 {len(inner)} 条")
    for s in inner:
        if (
            s.__class__.__name__ in ("InsertStmt", "DeleteStmt")
            and s.relation
            and s.relation.relname == "training_sets"
        ):
            raise RebuildMismatch("p11b 严禁对 training_sets 执行 INSERT 或 DELETE")

    _verify_expected_temp_table(
        inner[1], inner[2],
        table_name="p11b_old_expected",
        expected_rows=expected_old,
        expect_schema_version=LEGACY_SCHEMA_VERSION,
        file_path_mode=mode,
    )
    _verify_expected_temp_table(
        inner[3], inner[4],
        table_name="p11b_new_expected",
        expected_rows=expected_new,
        expect_schema_version=expect_schema_version,
        file_path_mode=mode,
    )
    _verify_temp_table_ddl(inner[5], table_name="p11b_targets")

    # DO#1：旧身份闸
    if inner[6].__class__.__name__ != "DoStmt":
        raise RebuildMismatch("p11b 缺少前置旧身份闸 DO#1")
    do1 = _extract_do_body(inner[6], kind="p11b")
    _require_do_guard_if(
        do1,
        rf"IF\s+n_old\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_new\s*<>\s*{_EXPECTED_COUNT}\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11b DO#1 缺少新旧期望表行数校验",
    )
    _require_do_guard_if(
        do1,
        rf"IF\s+n_paired\s*<>\s*{_EXPECTED_COUNT}\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11b DO#1 缺少新旧期望表五元组配对中止校验",
    )
    old_pairs = _extract_except_all_pairs(do1)
    if ("training_sets", "p11b_old_expected") not in old_pairs or (
        "p11b_old_expected", "training_sets"
    ) not in old_pairs:
        raise RebuildMismatch("p11b DO#1 缺少与 p11b_old_expected 的完整七元组双向 EXCEPT ALL 身份闸")
    _require_do_guard_if(
        do1,
        rf"IF\s+n_total\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_extra\s*<>\s*0\s+OR\s+n_missing\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11b DO#1 缺少旧身份闸双向 EXCEPT ALL 中止条件",
    )

    # Insert into p11b_targets
    ins_tgt = inner[7]
    if ins_tgt.__class__.__name__ != "InsertStmt":
        raise RebuildMismatch("p11b 缺少向 p11b_targets 取主键的 INSERT")
    _require_unqualified_rel(ins_tgt.relation, "p11b_targets", where="p11b_targets 插入")
    want_target_cols = (
        "id",
        "new_schema_version",
        "new_content_hash",
        "prev_status",
        "prev_lease_id",
        "prev_lease_expires_at",
        "prev_reserved_at",
    )
    if tuple(c.name for c in (ins_tgt.cols or ())) != want_target_cols:
        raise RebuildMismatch(f"p11b_targets INSERT 目标列清单不符：{tuple(c.name for c in (ins_tgt.cols or ()))}")
    _verify_select_insert_modifiers(ins_tgt, where="p11b_targets 插入")
    sel = ins_tgt.selectStmt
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

    # DO#2：主键计数闸
    if inner[8].__class__.__name__ != "DoStmt":
        raise RebuildMismatch("p11b 缺少主键计数闸 DO#2")
    do2 = _extract_do_body(inner[8], kind="p11b")
    _require_do_guard_if(
        do2,
        rf"SELECT\s+count\(\*\)\s*,\s*count\(DISTINCT\s+id\)\s+INTO\s+n\s*,\s*n_distinct\s+FROM\s+p11b_targets;.*?IF\s+n\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_distinct\s*<>\s*{_EXPECTED_COUNT}\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11b DO#2 缺少互异主键数量中止检查",
    )

    # Update training_sets
    upd = inner[9]
    if upd.__class__.__name__ != "UpdateStmt":
        raise RebuildMismatch("p11b 缺少对 training_sets 的 UPDATE 语句")
    _require_unqualified_rel(upd.relation, "training_sets", where="p11b UPDATE")
    if upd.returningList or upd.withClause is not None:
        raise RebuildMismatch("p11b UPDATE 禁止带 RETURNING / WITH")
    targets_by_col = {rt.name: rt.val for rt in (upd.targetList or ())}
    if set(targets_by_col.keys()) != {"schema_version", "content_hash"}:
        raise RebuildMismatch(
            f"p11b 仅允许更新 schema_version 与 content_hash 两列，实际更新了：{sorted(targets_by_col.keys())}"
        )
    if len(upd.fromClause or ()) != 1:
        raise RebuildMismatch("p11b UPDATE 的 FROM 子句必须仅包含 p11b_targets")
    from_aliases = _alias_map(upd.fromClause)
    if "p11b_targets" not in from_aliases:
        raise RebuildMismatch("p11b UPDATE 的 FROM 子句必须来自 p11b_targets")
    upd_t_al = upd.relation.alias.aliasname if upd.relation.alias else "training_sets"
    upd_x_al = from_aliases["p11b_targets"]

    for col, rhs_name in (
        ("schema_version", "new_schema_version"),
        ("content_hash", "new_content_hash"),
    ):
        rhs = targets_by_col[col]
        if (
            rhs.__class__.__name__ != "ColumnRef"
            or [f.sval for f in rhs.fields] != [upd_x_al, rhs_name]
        ):
            raise RebuildMismatch(
                f"p11b UPDATE 列 {col} 右值必须精确为 {upd_x_al}.{rhs_name}"
            )

    wc = upd.whereClause
    if (
        wc is None
        or wc.__class__.__name__ != "A_Expr"
        or [n.sval for n in (wc.name or ()) if hasattr(n, "sval")] != ["="]
    ):
        raise RebuildMismatch("p11b UPDATE WHERE 必须为单一主键等值条件 t.id = x.id（禁止 OR TRUE 等复合谓词）")
    upd_edges = _collect_join_eq_columns(wc)
    if ((upd_t_al, "id"), (upd_x_al, "id")) not in upd_edges:
        raise RebuildMismatch("p11b UPDATE 必须按主键 t.id = x.id 进行")

    # DO#3：新复核 + 生命周期四列保护
    if inner[10].__class__.__name__ != "DoStmt":
        raise RebuildMismatch("p11b 缺少后置复核 DO#3")
    do3 = _extract_do_body(inner[10], kind="p11b")
    new_pairs = _extract_except_all_pairs(do3)
    if ("training_sets", "p11b_new_expected") not in new_pairs or (
        "p11b_new_expected", "training_sets"
    ) not in new_pairs:
        raise RebuildMismatch("p11b DO#3 缺少与 p11b_new_expected 的完整七元组双向 EXCEPT ALL 后置复核")
    _require_do_guard_if(
        do3,
        rf"IF\s+n_total\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_extra\s*<>\s*0\s+OR\s+n_missing\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11b DO#3 缺少新七元组双向 EXCEPT ALL 中止条件",
    )
    for col in ("prev_status", "prev_lease_id", "prev_lease_expires_at", "prev_reserved_at"):
        if col not in do3:
            raise RebuildMismatch(f"p11b DO#3 后置复核缺少生命周期列 {col} 不变校验")
    _require_do_guard_if(
        do3,
        r"FROM\s+p11b_targets\s+x\s+LEFT\s+JOIN\s+training_sets\s+t\s+ON\s+t\.id\s*=\s*x\.id.*?"
        r"IF\s+n_lifecycle_changed\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11b DO#3 缺少生效的生命周期四列防漂移中止条件",
    )

    tpl_dos = _p11b_template_do_bodies()
    for label, actual_body, want_body in (
        ("DO#1", do1, tpl_dos[0]),
        ("DO#2", do2, tpl_dos[1]),
        ("DO#3", do3, tpl_dos[2]),
    ):
        if " ".join(actual_body.split()) != " ".join(want_body.split()):
            raise RebuildMismatch(
                f"p11b {label} 语句体偏离标准受控守卫（禁止注入额外赋值或改写中止逻辑）"
            )


@functools.lru_cache(maxsize=1)
def _p11b_template_do_bodies() -> tuple[str, str, str]:
    clean = _strip_and_verify_psql_meta(P11B_TEMPLATE)
    stmts = [s.stmt for s in parse_sql(clean)]
    bodies = [
        _extract_do_body(s, kind="p11b")
        for s in stmts
        if s.__class__.__name__ == "DoStmt"
    ]
    assert len(bodies) == 3
    return (bodies[0], bodies[1], bodies[2])


def verify_generated_sql(
    sql_text: str,
    *,
    kind: Literal["p11", "p15", "p11b"],
    expected_new: Sequence[Mapping[str, object]],
    expected_old: Sequence[Mapping[str, object]] | None = None,
    file_path_mode: FilePathMode = "relative",
    expect_schema_version: int = SCHEMA_VERSION,
) -> None:
    """用 pglast 对生成的 P11 / P15 / P11b SQL 做有序 AST 与承重判据校验。"""
    mode = _validate_file_path_mode(file_path_mode)
    clean_sql = _strip_and_verify_psql_meta(sql_text)
    try:
        parsed = parse_sql(clean_sql)
    except Exception as exc:
        raise RebuildMismatch(f"{kind} SQL 语法解析失败：{exc}") from None

    stmts = [s.stmt for s in parsed]
    inner = _verify_transaction_and_lock(stmts, kind=kind)

    if kind == "p11":
        _verify_p11_body(
            inner,
            expected_new,
            file_path_mode=mode,
            expect_schema_version=expect_schema_version,
        )
    elif kind == "p15":
        _verify_p15_body(
            inner,
            expected_new,
            file_path_mode=mode,
            expect_schema_version=expect_schema_version,
        )
    elif kind == "p11b":
        if expected_old is None:
            raise RebuildMismatch("校验 p11b 必须同时提供 expected_old")
        _verify_p11b_body(
            inner,
            expected_old,
            expected_new,
            file_path_mode=mode,
            expect_schema_version=expect_schema_version,
        )
        assert_template_diff_only_in_values(
            P11B_TEMPLATE,
            sql_text,
            table_names=("p11b_old_expected", "p11b_new_expected"),
            expected_old_rows=1,
            expected_new_rows=len(PINNED_TARGETS),
            mismatch_context="p11b 偏离标准模板",
        )
    else:
        raise RebuildMismatch(f"未知 SQL 类型：{kind!r}")


_P11C_IMMUTABLE_SIX_COLUMNS: tuple[str, ...] = (
    "stock_code",
    "stock_name",
    "start_datetime",
    "end_datetime",
    "schema_version",
    "content_hash",
)
_P11C_LIFECYCLE_COLUMN_PAIRS: tuple[tuple[str, str], ...] = (
    ("status", "prev_status"),
    ("lease_id", "prev_lease_id"),
    ("lease_expires_at", "prev_lease_expires_at"),
    ("reserved_at", "prev_reserved_at"),
)


def _is_col_ref(node, alias: str, col: str) -> bool:
    return (
        node is not None
        and node.__class__.__name__ == "ColumnRef"
        and [f.sval for f in (node.fields or ()) if hasattr(f, "sval")] == [alias, col]
    )


def _has_prefix_file_path_match(
    node,
    o_alias: str,
    n_alias: str,
    *,
    prefix: str = f"{CONTAINER_TRAINING_SETS_DIR}/",
) -> bool:
    """AST 核验 `o.file_path = '/data/training-sets/' || n.file_path`（两边顺序可互换）。"""
    found = False

    def _is_concat_prefix(expr) -> bool:
        if expr is None or expr.__class__.__name__ != "A_Expr":
            return False
        ops = [n.sval for n in (expr.name or ()) if hasattr(n, "sval")]
        if ops != ["||"]:
            return False
        lx, rx = expr.lexpr, expr.rexpr
        return (
            lx is not None
            and lx.__class__.__name__ == "A_Const"
            and not getattr(lx, "isnull", False)
            and lx.val.__class__.__name__ == "String"
            and str(lx.val.sval) == prefix
            and _is_col_ref(rx, n_alias, "file_path")
        )

    class _Visitor(Visitor):
        def visit_A_Expr(self, _ancestors, expr):
            nonlocal found
            if found or expr.kind != A_Expr_Kind.AEXPR_OP:
                return
            ops = [n.sval for n in (expr.name or ()) if hasattr(n, "sval")]
            if ops != ["="]:
                return
            if (_is_col_ref(expr.lexpr, o_alias, "file_path") and _is_concat_prefix(expr.rexpr)) or (
                _is_col_ref(expr.rexpr, o_alias, "file_path") and _is_concat_prefix(expr.lexpr)
            ):
                found = True

    _Visitor()(node)
    return found


def _extract_single_select_from_do(
    do_body: str,
    pattern: str,
    *,
    missing_msg: str,
    parse_err_prefix: str,
    single_stmt_msg: str,
):
    """从 DO 块抽取并解析单一 `SelectStmt`，失败统一抛 `RebuildMismatch`。"""
    match = re.search(pattern, do_body, flags=re.IGNORECASE | re.DOTALL)
    if not match:
        raise RebuildMismatch(missing_msg)
    try:
        parsed = parse_sql(match.group(0))
    except Exception as exc:
        raise RebuildMismatch(f"{parse_err_prefix}：{exc}") from None
    if len(parsed) != 1 or parsed[0].stmt.__class__.__name__ != "SelectStmt":
        raise RebuildMismatch(single_stmt_msg)
    return parsed[0].stmt


def _verify_p11c_pairing_query(do1_body: str, *, kind: str) -> None:
    sel = _extract_single_select_from_do(
        do1_body,
        r"SELECT\s+count\(\*\)\s+INTO\s+n_paired\b.*?;",
        missing_msg=f"{kind} DO#1 缺少 n_paired 六元组+前缀配对查询",
        parse_err_prefix=f"{kind} DO#1 配对查询解析失败",
        single_stmt_msg=f"{kind} DO#1 配对查询不是单一 SelectStmt",
    )
    aliases = _alias_map(sel.fromClause)
    if "p11c_old_expected" not in aliases or "p11c_new_expected" not in aliases:
        raise RebuildMismatch(f"{kind} DO#1 配对查询必须连接 p11c_old_expected 与 p11c_new_expected")
    o_al = aliases["p11c_old_expected"]
    n_al = aliases["p11c_new_expected"]
    edges = _collect_join_eq_columns(sel)
    missing_cols = [
        c for c in _P11C_IMMUTABLE_SIX_COLUMNS if ((o_al, c), (n_al, c)) not in edges
    ]
    if missing_cols:
        raise RebuildMismatch(
            f"{kind} DO#1 配对查询缺少六元组等值连接列：{missing_cols}"
        )
    if not _has_prefix_file_path_match(sel, o_al, n_al):
        raise RebuildMismatch(
            f"{kind} DO#1 配对查询缺少 o.file_path = '{CONTAINER_TRAINING_SETS_DIR}/' || n.file_path 校验"
        )


def _verify_p11c_rollback_constraint_guard(do1_body: str) -> None:
    sel = _extract_single_select_from_do(
        do1_body,
        r"SELECT\s+count\(\*\)\s+INTO\s+n_constraint\b.*?;",
        missing_msg="p11c-rollback DO#1 缺少对 pg_constraint 检查 ck_training_sets_file_path_relative 不存在的查询",
        parse_err_prefix="p11c-rollback DO#1 约束检查查询解析失败",
        single_stmt_msg="p11c-rollback DO#1 约束检查查询不是单一 SelectStmt",
    )
    aliases = _alias_map(sel.fromClause)
    for sys_tbl in ("pg_constraint", "pg_class", "pg_namespace"):
        if sys_tbl not in aliases:
            raise RebuildMismatch(f"p11c-rollback DO#1 约束检查查询缺少系统目录 {sys_tbl}")
    str_literals: set[str] = set()

    class _ConstVisitor(Visitor):
        def visit_A_Const(self, _ancestors, node):
            if not getattr(node, "isnull", False) and node.val.__class__.__name__ == "String":
                str_literals.add(str(node.val.sval))

    _ConstVisitor()(sel)
    for req in ("public", "training_sets", "ck_training_sets_file_path_relative"):
        if req not in str_literals:
            raise RebuildMismatch(
                f"p11c-rollback DO#1 约束检查查询缺少精确过滤常量 {req!r}（ck_training_sets_file_path_relative）"
            )
    _require_do_guard_if(
        do1_body,
        r"IF\s+n_constraint\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg="p11c-rollback DO#1 缺少 ck_training_sets_file_path_relative 仍存在时中止（IF n_constraint <> 0 THEN RAISE EXCEPTION）",
    )


def _verify_p11c_lifecycle_query(do3_body: str, *, kind: str) -> None:
    sel = _extract_single_select_from_do(
        do3_body,
        r"SELECT\s+count\(\*\)\s+INTO\s+n_lifecycle_changed\b.*?;",
        missing_msg=f"{kind} DO#3 缺少生命周期 4 列不变性校验查询",
        parse_err_prefix=f"{kind} DO#3 生命周期校验查询解析失败",
        single_stmt_msg=f"{kind} DO#3 生命周期校验查询不是单一 SelectStmt",
    )
    aliases = _alias_map(sel.fromClause, allowed_base_schema="public")
    if "p11c_targets" not in aliases or "public.training_sets" not in aliases:
        raise RebuildMismatch(f"{kind} DO#3 生命周期校验必须连接 p11c_targets 与 public.training_sets")
    x_al = aliases["p11c_targets"]
    t_al = aliases["public.training_sets"]
    has_left_join = False

    class _JoinVisitor(Visitor):
        def visit_JoinExpr(self, _ancestors, node):
            nonlocal has_left_join
            if node.jointype == JoinType.JOIN_LEFT:
                has_left_join = True

    _JoinVisitor()(sel)
    if not has_left_join:
        raise RebuildMismatch(f"{kind} DO#3 生命周期校验必须使用 LEFT JOIN public.training_sets")

    distinct_pairs: set[tuple[tuple[str, str], tuple[str, str]]] = set()

    class _DistinctVisitor(Visitor):
        def visit_A_Expr(self, _ancestors, expr):
            if expr.kind != A_Expr_Kind.AEXPR_DISTINCT:
                return
            lx, rx = expr.lexpr, expr.rexpr
            if (
                lx.__class__.__name__ == "ColumnRef"
                and rx.__class__.__name__ == "ColumnRef"
                and len(lx.fields or ()) == 2
                and len(rx.fields or ()) == 2
            ):
                distinct_pairs.add(
                    ((lx.fields[0].sval, lx.fields[1].sval), (rx.fields[0].sval, rx.fields[1].sval))
                )

    _DistinctVisitor()(sel.whereClause)
    for t_col, prev_col in _P11C_LIFECYCLE_COLUMN_PAIRS:
        if ((t_al, t_col), (x_al, prev_col)) not in distinct_pairs and (
            (x_al, prev_col),
            (t_al, t_col),
        ) not in distinct_pairs:
            raise RebuildMismatch(
                f"{kind} DO#3 缺少生命周期列 {t_col} / {prev_col} 的 IS DISTINCT FROM 不变性校验"
            )
    _require_do_guard_if(
        do3_body,
        r"IF\s+n_lifecycle_changed\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg=f"{kind} DO#3 缺少生效的生命周期 4 列防漂移中止条件",
    )


def _assert_p11c_expected_pair(
    expected_old: Sequence[Mapping[str, object]],
    expected_new: Sequence[Mapping[str, object]],
    *,
    kind: Literal["p11c", "p11c-rollback"],
    expect_schema_version: int = SCHEMA_VERSION,
) -> tuple[tuple[dict, ...], tuple[dict, ...]]:
    old_list = [dict(r) for r in expected_old]
    new_list = [dict(r) for r in expected_new]
    assert_seven_tuple_shape(
        old_list,
        where=f"{kind} 的 expected_old",
        expect_schema_version=expect_schema_version,
        file_path_mode="container",
    )
    assert_seven_tuple_shape(
        new_list,
        where=f"{kind} 的 expected_new",
        expect_schema_version=expect_schema_version,
        file_path_mode="relative",
    )
    ordered_old = _order_by_pinned_targets(old_list)
    ordered_new = _order_by_pinned_targets(new_list)
    for o_row, n_row in zip(ordered_old, ordered_new, strict=True):
        for col in _P11C_IMMUTABLE_SIX_COLUMNS:
            if o_row[col] != n_row[col]:
                raise RebuildMismatch(
                    f"{kind} expected_old 与 expected_new 在 {col} 上不一致：{o_row[col]!r} != {n_row[col]!r}"
                )
        if o_row["file_path"] != f"{CONTAINER_TRAINING_SETS_DIR}/{n_row['file_path']}":
            raise RebuildMismatch(
                f"{kind} expected_old 与 expected_new 的 file_path 未满足容器前缀配对："
                f"{o_row['file_path']!r} vs {n_row['file_path']!r}"
            )
    return ordered_old, ordered_new


def _verify_p11c_do1_pre_gate(stmt, *, kind: str, is_forward: bool, gate_table: str) -> None:
    if stmt.__class__.__name__ != "DoStmt":
        raise RebuildMismatch(f"{kind} 缺少前置校验 DO#1")
    do1 = _extract_do_body(stmt, kind=kind)
    if not is_forward:
        _verify_p11c_rollback_constraint_guard(do1)
    _require_do_guard_if(
        do1,
        rf"IF\s+n_old\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_new\s*<>\s*{_EXPECTED_COUNT}\s+THEN\s+RAISE\s+EXCEPTION",
        msg=f"{kind} DO#1 缺少新旧期望表行数校验",
    )
    _verify_p11c_pairing_query(do1, kind=kind)
    _require_do_guard_if(
        do1,
        rf"IF\s+n_paired\s*<>\s*{_EXPECTED_COUNT}\s+THEN\s+RAISE\s+EXCEPTION",
        msg=f"{kind} DO#1 缺少配对行数中止校验",
    )
    pre_pairs = _extract_except_all_pairs(do1, allowed_base_schema="public")
    if ("public.training_sets", gate_table) not in pre_pairs or (
        gate_table,
        "public.training_sets",
    ) not in pre_pairs:
        raise RebuildMismatch(
            f"{kind} DO#1 缺少 public.training_sets 与 {gate_table} 完整七元组双向 EXCEPT ALL 身份闸"
        )
    _require_do_guard_if(
        do1,
        rf"IF\s+n_total\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_extra\s*<>\s*0\s+OR\s+n_missing\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg=f"{kind} DO#1 缺少双向 EXCEPT ALL 中止条件",
    )


def _verify_p11c_targets_insert(
    ins_tgt,
    *,
    kind: str,
    is_forward: bool,
    gate_table: str,
    target_fp_col: str,
    fp_source_table: str,
) -> None:
    if ins_tgt.__class__.__name__ != "InsertStmt":
        raise RebuildMismatch(f"{kind} 缺少向 p11c_targets 取主键的 INSERT")
    _require_unqualified_rel(ins_tgt.relation, "p11c_targets", where=f"{kind} p11c_targets 插入")
    want_target_cols = (
        "id",
        target_fp_col,
        "prev_status",
        "prev_lease_id",
        "prev_lease_expires_at",
        "prev_reserved_at",
    )
    if tuple(c.name for c in (ins_tgt.cols or ())) != want_target_cols:
        raise RebuildMismatch(
            f"{kind} p11c_targets INSERT 目标列清单不符：{tuple(c.name for c in (ins_tgt.cols or ()))}"
        )
    _verify_select_insert_modifiers(ins_tgt, where=f"{kind} p11c_targets 插入")
    sel = ins_tgt.selectStmt
    aliases = _alias_map(sel.fromClause if sel else (), allowed_base_schema="public")
    if not {"public.training_sets", "p11c_old_expected", "p11c_new_expected"}.issubset(aliases):
        raise RebuildMismatch(
            f"{kind} p11c_targets 必须同时连接 public.training_sets、p11c_old_expected、p11c_new_expected"
        )
    edges = _collect_join_eq_columns(sel)
    t_al = aliases["public.training_sets"]
    o_al = aliases["p11c_old_expected"]
    n_al = aliases["p11c_new_expected"]
    gate_al = o_al if is_forward else n_al
    if any(((t_al, c), (gate_al, c)) not in edges for c in _P11_EXPECTED_COLUMNS):
        raise RebuildMismatch(
            f"{kind} p11c_targets 与 {gate_table} 必须按完整七元组连接"
        )
    if any(((o_al, c), (n_al, c)) not in edges for c in _P11C_IMMUTABLE_SIX_COLUMNS):
        raise RebuildMismatch(
            f"{kind} p11c_targets 中新旧期望表必须按不可变六元组连接"
        )
    if not _has_prefix_file_path_match(sel, o_al, n_al):
        raise RebuildMismatch(
            f"{kind} p11c_targets 中新旧期望表缺少 o.file_path = '{CONTAINER_TRAINING_SETS_DIR}/' || n.file_path 连接条件"
        )
    fp_src_al = aliases[fp_source_table]
    want_select_refs = [
        (t_al, "id"),
        (fp_src_al, "file_path"),
        (t_al, "status"),
        (t_al, "lease_id"),
        (t_al, "lease_expires_at"),
        (t_al, "reserved_at"),
    ]
    got_select = list(sel.targetList or ())
    if len(got_select) != len(want_select_refs) or not all(
        _is_col_ref(getattr(rt, "val", None), al, col)
        for rt, (al, col) in zip(got_select, want_select_refs, strict=True)
    ):
        raise RebuildMismatch(
            f"{kind} p11c_targets SELECT 投影列必须精确为 {want_select_refs}"
        )


def _verify_p11c_update_stmt(upd, *, kind: str, target_fp_col: str) -> None:
    if upd.__class__.__name__ != "UpdateStmt":
        raise RebuildMismatch(f"{kind} 缺少对 public.training_sets 的 UPDATE 语句")
    _require_rel(upd.relation, "training_sets", expected_schema="public", where=f"{kind} UPDATE")
    if upd.returningList or upd.withClause is not None:
        raise RebuildMismatch(f"{kind} UPDATE 禁止带 RETURNING / WITH")
    targets_by_col = {rt.name: rt.val for rt in (upd.targetList or ())}
    if set(targets_by_col.keys()) != {"file_path"}:
        raise RebuildMismatch(
            f"{kind} 仅允许更新 file_path 一列，实际更新了：{sorted(targets_by_col.keys())}"
        )
    if len(upd.fromClause or ()) != 1:
        raise RebuildMismatch(f"{kind} UPDATE 的 FROM 子句必须仅包含 p11c_targets")
    from_aliases = _alias_map(upd.fromClause)
    if "p11c_targets" not in from_aliases:
        raise RebuildMismatch(f"{kind} UPDATE 的 FROM 子句必须来自 p11c_targets")
    upd_t_al = upd.relation.alias.aliasname if upd.relation.alias else "training_sets"
    upd_x_al = from_aliases["p11c_targets"]
    if not _is_col_ref(targets_by_col["file_path"], upd_x_al, target_fp_col):
        raise RebuildMismatch(
            f"{kind} UPDATE 列 file_path 右值必须精确为 {upd_x_al}.{target_fp_col}"
        )
    wc = upd.whereClause
    if (
        wc is None
        or wc.__class__.__name__ != "A_Expr"
        or [n.sval for n in (wc.name or ()) if hasattr(n, "sval")] != ["="]
    ):
        raise RebuildMismatch(f"{kind} UPDATE WHERE 必须为单一主键等值条件 t.id = x.id")
    upd_edges = _collect_join_eq_columns(wc)
    if ((upd_t_al, "id"), (upd_x_al, "id")) not in upd_edges:
        raise RebuildMismatch(f"{kind} UPDATE 必须按主键 t.id = x.id 进行")


def _verify_p11c_do3_post_gate(stmt, *, kind: str, post_table: str) -> None:
    if stmt.__class__.__name__ != "DoStmt":
        raise RebuildMismatch(f"{kind} 缺少后置复核 DO#3")
    do3 = _extract_do_body(stmt, kind=kind)
    post_pairs = _extract_except_all_pairs(do3, allowed_base_schema="public")
    if ("public.training_sets", post_table) not in post_pairs or (
        post_table,
        "public.training_sets",
    ) not in post_pairs:
        raise RebuildMismatch(
            f"{kind} DO#3 缺少 public.training_sets 与 {post_table} 完整七元组双向 EXCEPT ALL 后置复核"
        )
    _require_do_guard_if(
        do3,
        rf"IF\s+n_total\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_extra\s*<>\s*0\s+OR\s+n_missing\s*<>\s*0\s+THEN\s+RAISE\s+EXCEPTION",
        msg=f"{kind} DO#3 缺少双向 EXCEPT ALL 中止条件",
    )
    _verify_p11c_lifecycle_query(do3, kind=kind)


def _verify_p11c_common(
    sql_text: str,
    *,
    kind: Literal["p11c", "p11c-rollback"],
    expected_old: Sequence[Mapping[str, object]],
    expected_new: Sequence[Mapping[str, object]],
    expect_schema_version: int = SCHEMA_VERSION,
) -> None:
    """共享单事务 / 表锁 / 双期待表 / 6列+prefix配对 / 双向 EXCEPT ALL / 仅改 file_path / 4 生命周期列不变校验。"""
    ordered_old, ordered_new = _assert_p11c_expected_pair(
        expected_old,
        expected_new,
        kind=kind,
        expect_schema_version=expect_schema_version,
    )

    clean_sql = _strip_and_verify_psql_meta(sql_text)
    try:
        parsed = parse_sql(clean_sql)
    except Exception as exc:
        raise RebuildMismatch(f"{kind} SQL 语法解析失败：{exc}") from None

    stmts = [s.stmt for s in parsed]
    inner = _verify_transaction_and_lock(stmts, kind=kind, lock_schema="public")

    if len(inner) != 11:
        raise RebuildMismatch(f"{kind} 事务内语句数应为 11 条，实际 {len(inner)} 条")
    for s in inner:
        if (
            s.__class__.__name__ in ("InsertStmt", "DeleteStmt")
            and s.relation
            and s.relation.relname == "training_sets"
        ):
            raise RebuildMismatch(f"{kind} 严禁对 training_sets 执行 INSERT 或 DELETE")

    _verify_expected_temp_table(
        inner[1],
        inner[2],
        table_name="p11c_old_expected",
        expected_rows=ordered_old,
        expect_schema_version=expect_schema_version,
        file_path_mode="container",
    )
    _verify_expected_temp_table(
        inner[3],
        inner[4],
        table_name="p11c_new_expected",
        expected_rows=ordered_new,
        expect_schema_version=expect_schema_version,
        file_path_mode="relative",
    )
    _verify_temp_table_ddl(inner[5], table_name="p11c_targets")

    is_forward = kind == "p11c"
    gate_table = "p11c_old_expected" if is_forward else "p11c_new_expected"
    post_table = "p11c_new_expected" if is_forward else "p11c_old_expected"
    target_fp_col = "new_file_path" if is_forward else "old_file_path"
    fp_source_table = "p11c_new_expected" if is_forward else "p11c_old_expected"

    _verify_p11c_do1_pre_gate(inner[6], kind=kind, is_forward=is_forward, gate_table=gate_table)
    _verify_p11c_targets_insert(
        inner[7],
        kind=kind,
        is_forward=is_forward,
        gate_table=gate_table,
        target_fp_col=target_fp_col,
        fp_source_table=fp_source_table,
    )
    if inner[8].__class__.__name__ != "DoStmt":
        raise RebuildMismatch(f"{kind} 缺少主键计数闸 DO#2")
    _require_do_guard_if(
        _extract_do_body(inner[8], kind=kind),
        rf"SELECT\s+count\(\*\)\s*,\s*count\(DISTINCT\s+id\)\s+INTO\s+n\s*,\s*n_distinct\s+FROM\s+p11c_targets;.*?IF\s+n\s*<>\s*{_EXPECTED_COUNT}\s+OR\s+n_distinct\s*<>\s*{_EXPECTED_COUNT}\s+THEN\s+RAISE\s+EXCEPTION",
        msg=f"{kind} DO#2 缺少互异主键数量中止检查",
    )
    _verify_p11c_update_stmt(inner[9], kind=kind, target_fp_col=target_fp_col)
    _verify_p11c_do3_post_gate(inner[10], kind=kind, post_table=post_table)


def verify_p11c_sql(
    sql_text: str,
    *,
    expected_old: Sequence[Mapping[str, object]],
    expected_new: Sequence[Mapping[str, object]],
    expect_schema_version: int = SCHEMA_VERSION,
) -> None:
    """用 pglast 对 P11c 正向迁移 SQL（container → relative）做完整 AST 与门控校验。"""
    _verify_p11c_common(
        sql_text,
        kind="p11c",
        expected_old=expected_old,
        expected_new=expected_new,
        expect_schema_version=expect_schema_version,
    )


def verify_p11c_rollback_sql(
    sql_text: str,
    *,
    expected_old: Sequence[Mapping[str, object]],
    expected_new: Sequence[Mapping[str, object]],
    expect_schema_version: int = SCHEMA_VERSION,
) -> None:
    """用 pglast 对 P11c 对称回滚 SQL（relative → container，含 pg_constraint 缺席闸）做完整 AST 校验。"""
    _verify_p11c_common(
        sql_text,
        kind="p11c-rollback",
        expected_old=expected_old,
        expected_new=expected_new,
        expect_schema_version=expect_schema_version,
    )


def _read_template_file(path: Path, *, label: str) -> str:
    try:
        return Path(path).read_bytes().decode("utf-8")
    except (OSError, ValueError) as exc:
        raise RebuildMismatch(f"{label}模板 {path} 读不出来：{exc}") from None


def generate_all_sql(
    manifest: RebuildManifest,
    *,
    p11_template_path: Path,
    p15_template_path: Path,
    file_path_mode: FilePathMode = "relative",
) -> dict[str, str]:
    """由已校验的 7 键清单生成并深度校验 P11 / P15 / P11b 三份 SQL（锚定仓库批准的 runbook 基准）。"""
    mode = _validate_file_path_mode(file_path_mode)
    p11_tpl = _read_template_file(p11_template_path, label="P11")
    p15_tpl = _read_template_file(p15_template_path, label="P15")
    baseline_p11 = _read_template_file(DEFAULT_P11_TEMPLATE_PATH, label="P11 基准")
    baseline_p15 = _read_template_file(DEFAULT_P15_TEMPLATE_PATH, label="P15 基准")

    p11_sql = render_p11_sql(p11_tpl, manifest.new_rows, file_path_mode=mode)
    p15_sql = render_p15_sql(p15_tpl, manifest.new_rows, file_path_mode=mode)
    p11b_sql = render_p11b_sql(
        manifest.old_rows, manifest.new_rows, file_path_mode=mode
    )

    assert_template_diff_only_in_values(
        baseline_p11,
        p11_sql,
        table_names=("p11_expected",),
        expected_old_rows=len(PINNED_TARGETS),
        expected_new_rows=len(manifest.new_rows),
        mismatch_context="P11 偏离仓库批准基准模板",
    )
    assert_template_diff_only_in_values(
        baseline_p15,
        p15_sql,
        table_names=("p15_expected",),
        expected_old_rows=len(PINNED_TARGETS),
        expected_new_rows=len(manifest.new_rows),
        mismatch_context="P15 偏离仓库批准基准模板",
    )

    verify_generated_sql(
        p11_sql, kind="p11", expected_new=manifest.new_rows, file_path_mode=mode
    )
    verify_generated_sql(
        p15_sql, kind="p15", expected_new=manifest.new_rows, file_path_mode=mode
    )
    verify_generated_sql(
        p11b_sql,
        kind="p11b",
        expected_new=manifest.new_rows,
        expected_old=manifest.old_rows,
        file_path_mode=mode,
    )

    return {
        P11_FILENAME: p11_sql,
        P15_FILENAME: p15_sql,
        P11B_FILENAME: p11b_sql,
    }


def _assert_not_under_protected_dir(path: Path, protected_dir: Path, *, label: str) -> None:
    real_path = path.resolve()
    real_prot = protected_dir.resolve()
    if real_path == real_prot or real_prot in real_path.parents:
        raise RebuildMismatch(f"禁止写入{label} {real_prot}：{path}")
    if real_prot.exists():
        for candidate in (path, real_path):
            cur = candidate
            while True:
                if cur.exists() and os.path.samefile(cur, real_prot):
                    raise RebuildMismatch(
                        f"禁止写入{label} {real_prot}（命中别名 {cur}）：{path}"
                    )
                if cur.parent == cur:
                    break
                cur = cur.parent


def _preflight_output_dir(
    target_dir: Path,
    *,
    protected_template_paths: Sequence[Path],
    protected_dirs: Sequence[Path],
    overwrite: bool,
) -> Path:
    real_dir = assert_write_target_is_safe(target_dir, kind="SQL 输出目录")
    archive = _resolve_v1_archive()
    _assert_not_under_protected_dir(target_dir, archive, label="v1 审计归档")
    for pdir in (REPO_RUNBOOKS_DIR, *protected_dirs):
        _assert_not_under_protected_dir(target_dir, Path(pdir), label="受保护目录")

    protected_resolved = {Path(p).resolve() for p in protected_template_paths}
    protected_existing = [Path(p) for p in protected_template_paths if Path(p).exists()]
    for fname in GENERATED_SQL_FILENAMES:
        dest = target_dir / fname
        real_dest = assert_write_target_is_safe(
            dest, kind=f"SQL 文件 {fname}", must_not_exist=not overwrite
        )
        if real_dest in protected_resolved or (
            dest.exists() and any(os.path.samefile(dest, p) for p in protected_existing)
        ):
            raise RebuildMismatch(
                f"禁止覆写受保护输入文件 {dest}（解析路径 {real_dest}）"
            )
    return real_dir


def _open_verified_dir_fd(dir_path: Path) -> int:
    """从 `/` 起逐层以 `O_NOFOLLOW` 打开并核验目录身份，防止祖先路径符号链接替换 TOCTOU。"""
    if not dir_path.is_absolute():
        raise RebuildMismatch(f"目录路径必须为绝对路径：{dir_path}")
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    try:
        expected_stat = os.stat(dir_path)
    except OSError as exc:
        raise RebuildMismatch(f"无法读取目录状态 {dir_path}：{exc}") from None

    try:
        cur_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    except OSError as exc:
        raise RebuildMismatch(f"无法打开根目录句柄：{exc}") from None

    try:
        for part in dir_path.parts[1:]:
            next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | nofollow, dir_fd=cur_fd)
            os.close(cur_fd)
            cur_fd = next_fd
        fd_stat = os.fstat(cur_fd)
        if (fd_stat.st_dev, fd_stat.st_ino) != (expected_stat.st_dev, expected_stat.st_ino):
            raise RebuildMismatch(f"目录句柄身份在打开期间发生变化：{dir_path}")
        return cur_fd
    except RebuildMismatch:
        os.close(cur_fd)
        raise
    except OSError as exc:
        os.close(cur_fd)
        raise RebuildMismatch(f"无法安全打开目录句柄 {dir_path}：{exc}") from None


def _write_staged_files_in_dir_fd(
    dir_fd: int, rendered: Mapping[str, str], tmp_names: dict[str, str]
) -> None:
    for fname in GENERATED_SQL_FILENAMES:
        tmp_name = f".sql-{fname}-{secrets.token_hex(6)}.tmp"
        fd = os.open(
            tmp_name,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL,
            0o644,
            dir_fd=dir_fd,
        )
        tmp_names[fname] = tmp_name
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
            fh.write(rendered[fname])
            fh.flush()
            os.fsync(fh.fileno())


def write_sql_bundle(
    rendered: Mapping[str, str],
    target_dir: Path,
    *,
    overwrite: bool = False,
    protected_template_paths: Sequence[Path] = (),
    protected_dirs: Sequence[Path] = (),
) -> list[Path]:
    """原子落盘三份 SQL。

    - 若目标目录尚不存在：在父目录中暂存全部 3 份并 fsync 后 `os.rename` 整包原子发布，并 fsync 父目录；
    - 若目标目录已存在：通过已校验目录的 `dir_fd`（防符号链接 TOCTOU）先写齐全部 3 份再发布；
      `overwrite=False` 任一失败时回滚已挂载文件；`overwrite=True` 为逐文件 `os.replace` 原子覆盖。
    """
    if set(rendered.keys()) != set(GENERATED_SQL_FILENAMES):
        raise RebuildMismatch(
            f"SQL 产出键集必须精确为 {list(GENERATED_SQL_FILENAMES)}，"
            f"实际为：{sorted(rendered.keys())}"
        )

    out_dir = Path(target_dir)
    real_dir = _preflight_output_dir(
        out_dir,
        protected_template_paths=protected_template_paths,
        protected_dirs=protected_dirs,
        overwrite=overwrite,
    )

    if out_dir.is_symlink():
        raise RebuildMismatch(f"禁止向符号链接目录写入 SQL：{out_dir}")
    if out_dir.exists() and not out_dir.is_dir():
        raise RebuildMismatch(f"SQL 输出路径 {out_dir} 已存在但不是目录")

    # 场景 A：新目录 → 父目录暂存整包，rename 原子发布
    if not out_dir.exists():
        parent = out_dir.parent
        if not parent.is_dir():
            raise RebuildMismatch(f"SQL 输出目录的上级 {parent} 不存在")
        real_parent = assert_write_target_is_safe(parent, kind="SQL 输出上级目录")
        parent_fd = _open_verified_dir_fd(real_parent)
        staging_name = f".{out_dir.name}.staging-{secrets.token_hex(6)}"
        staging_path = real_parent / staging_name
        try:
            os.mkdir(staging_name, 0o755, dir_fd=parent_fd)
            staging_fd = _open_verified_dir_fd(staging_path)
            try:
                tmp_names: dict[str, str] = {}
                _write_staged_files_in_dir_fd(staging_fd, rendered, tmp_names)
                for fname in GENERATED_SQL_FILENAMES:
                    os.rename(
                        tmp_names[fname],
                        fname,
                        src_dir_fd=staging_fd,
                        dst_dir_fd=staging_fd,
                    )
                os.fsync(staging_fd)
            finally:
                os.close(staging_fd)
            os.rename(
                staging_name,
                out_dir.name,
                src_dir_fd=parent_fd,
                dst_dir_fd=parent_fd,
            )
            os.fsync(parent_fd)
        except RebuildMismatch:
            shutil.rmtree(staging_path, ignore_errors=True)
            raise
        except OSError as exc:
            shutil.rmtree(staging_path, ignore_errors=True)
            raise RebuildMismatch(f"原子发布 SQL 目录 {out_dir} 失败：{exc}") from None
        finally:
            os.close(parent_fd)
        return [out_dir / fname for fname in GENERATED_SQL_FILENAMES]

    # 场景 B：既有目录 → 使用 dir_fd 写齐所有 tmp 再统一发布
    dir_fd = _open_verified_dir_fd(real_dir)
    tmp_names: dict[str, str] = {}
    linked: list[str] = []
    try:
        try:
            _write_staged_files_in_dir_fd(dir_fd, rendered, tmp_names)
            if overwrite:
                for fname in GENERATED_SQL_FILENAMES:
                    os.replace(
                        tmp_names[fname],
                        fname,
                        src_dir_fd=dir_fd,
                        dst_dir_fd=dir_fd,
                    )
                    tmp_names.pop(fname, None)
            else:
                for fname in GENERATED_SQL_FILENAMES:
                    os.link(
                        tmp_names[fname],
                        fname,
                        src_dir_fd=dir_fd,
                        dst_dir_fd=dir_fd,
                    )
                    linked.append(fname)
            os.fsync(dir_fd)
        except OSError as exc:
            if not overwrite:
                for fname in linked:
                    try:
                        os.unlink(fname, dir_fd=dir_fd)
                    except OSError:
                        pass
            raise RebuildMismatch(f"写入目标 SQL 目录 {out_dir} 失败：{exc}") from None
    finally:
        for tname in tmp_names.values():
            try:
                os.unlink(tname, dir_fd=dir_fd)
            except OSError:
                pass
        os.close(dir_fd)
    return [out_dir / fname for fname in GENERATED_SQL_FILENAMES]


def assert_sql_copies_byte_identical(
    dir_a: Path,
    dir_b: Path,
    *,
    expected_contents: Mapping[str, str] | None = None,
) -> None:
    """校验两个独立目录中的三份 SQL 均为独立正则文件且逐字节一致（防自比/硬软链/缓存）。"""
    pa = Path(dir_a)
    pb = Path(dir_b)
    if pa.resolve() == pb.resolve():
        raise RebuildMismatch(
            f"双副本逐字节校验禁止同一目录自比：{pa}（解析为 {pa.resolve()}）"
        )
    if pa.exists() and pb.exists() and os.path.samefile(pa, pb):
        raise RebuildMismatch(f"双副本逐字节校验禁止同一目录别名：{pa} 与 {pb}")

    for fname in GENERATED_SQL_FILENAMES:
        fa = pa / fname
        fb = pb / fname
        if fa.is_symlink() or fb.is_symlink():
            raise RebuildMismatch(
                f"{fname} 不允许为符号链接（必须为独立副本文件）：{fa} / {fb}"
            )
        if not fa.is_file():
            raise RebuildMismatch(f"目录 {pa} 缺少 {fname}")
        if not fb.is_file():
            raise RebuildMismatch(f"目录 {pb} 缺少 {fname}")

        sa, sb = os.stat(fa), os.stat(fb)
        if (sa.st_dev, sa.st_ino) == (sb.st_dev, sb.st_ino):
            raise RebuildMismatch(
                f"{fname} 在 {pa} 与 {pb} 指向同一文件（硬链接别名），不是独立副本"
            )

        ba = fa.read_bytes()
        bb = fb.read_bytes()
        if ba != bb:
            raise RebuildMismatch(
                f"{fname} 在 {pa} 与 {pb} 两份副本之间存在字节不一致"
            )
        if expected_contents is not None:
            want_bytes = expected_contents[fname].encode("utf-8")
            if ba != want_bytes or bb != want_bytes:
                raise RebuildMismatch(
                    f"{fname} 落盘副本与已校验渲染结果字节不一致"
                )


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

    manifest_path = Path(args.manifest)
    p11_tpl_path = Path(args.p11_template)
    p15_tpl_path = Path(args.p15_template)
    protected_inputs = (p11_tpl_path, p15_tpl_path, manifest_path)
    out_dir = Path(args.out_dir)
    deploy_dir = Path(args.deploy_dir) if args.deploy_dir else None

    try:
        manifest = load_rebuild_manifest(manifest_path)
        real_out = _preflight_output_dir(
            out_dir,
            protected_template_paths=protected_inputs,
            protected_dirs=(),
            overwrite=args.overwrite,
        )
        if deploy_dir is not None:
            real_deploy = _preflight_output_dir(
                deploy_dir,
                protected_template_paths=protected_inputs,
                protected_dirs=(),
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
            protected_template_paths=protected_inputs,
        )
        if deploy_dir is not None:
            write_sql_bundle(
                rendered,
                deploy_dir,
                overwrite=args.overwrite,
                protected_template_paths=protected_inputs,
            )
            assert_sql_copies_byte_identical(
                out_dir, deploy_dir, expected_contents=rendered
            )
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
