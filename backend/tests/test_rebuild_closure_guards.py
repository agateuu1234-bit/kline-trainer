# backend/tests/test_rebuild_closure_guards.py
"""切片一 P4 片 3：R6 闭合守卫（全仓旧指纹分类扫描 / B50 文案 / SQL 捆绑与清单对账）。

设计要点：
1. 纯 `os.walk(..., onerror=..., followlinks=False)` 遍历（不依赖 `.git`，可在 Linux CI 容器拷贝树下运行），
   遇到任何未授权目录/文件软链接、目录枚举失败、文件读取失败或非二进制 UTF-8 解码失败立即 fail-closed 报错；
   同时校验期待顶层目录与关键文件确实被扫到，防止挂载丢失造成空转假绿。
2. 严禁对 `p11b` 与 `p4_3_v2_manifest_tuples.json` 做整文件盲目豁免：
   - `p11b` 用 `pglast.parser.scan` + `parse_sql` 校验：SQL 注释 / psql 元命令 / `DO` 块 / `p11b_new_expected`
     均 0 命中，旧指纹仅允许落在 `INSERT INTO p11b_old_expected VALUES` 且严格等于预期 `old` 七元组；
   - `p4_3_v2_manifest_tuples.json` 用 JSON 解析校验：仅允许落在 `old[*].content_hash` 且严格等于预期 `old` 七元组。
3. 历史白名单仅按 **7 个精确相对路径** 放行（B13，按文件不按行号，逐条附依据），绝不使用行号白名单（B21）。
"""
from __future__ import annotations

import json
import os
import re
from pathlib import Path
from typing import Callable, Iterable, Mapping, Sequence

import pytest
from pglast import parser as pg_parser
from pglast.visitors import Visitor

import generate_rebuild_sql as gsql
import rebuild_training_sets as r

REPO_ROOT = Path(__file__).resolve().parents[2]

FORBIDDEN_OLD_HASHES: tuple[str, ...] = ("851f9444", "32892a5f", "150d8d6c")
FORBIDDEN_OLD_HASH_RE = re.compile(r"851f9444|32892a5f|150d8d6c")
FORBIDDEN_OLD_HASH_BYTES_RE = re.compile(rb"851f9444|32892a5f|150d8d6c")

DEFAULT_P11_RELPATH = "docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql"
DEFAULT_P15_RELPATH = "docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql"
DEFAULT_P11B_RELPATH = "docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql"
DEFAULT_P11C_RELPATH = "docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql"
DEFAULT_P11C_ROLLBACK_RELPATH = "docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql"
DEFAULT_FIXTURE_RELPATH = "backend/tests/fixtures/p4_3_v2_manifest_tuples.json"
DEFAULT_MAIN_SPEC_RELPATH = "docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md"

# B13 精确 7 文件历史白名单（按相对路径，不按行号，防 B21 行号漂移）：
HISTORICAL_OLD_HASH_ALLOWLIST: frozenset[str] = frozenset({
    # 1. §8 明文保留第 1 代调查记录
    "docs/superpowers/specs/2026-08-30-trainingset-app-contract-design.md",
    # 2. 主 spec：包含 B1–B70 清单、论证、17 处必改盘点命令与白名单定义
    "docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md",
    # 3. 已合入 P3c 历史实施计划留档
    "docs/superpowers/plans/2026-09-07-trainingset-p3c-version-bump.md",
    # 4. 已合入 P4-1 历史实施计划与交接记录
    "docs/superpowers/plans/2026-09-28-trainingset-p4-1-rebuild-tool.md",
    # 5. 已合入 P4-1 验收实测留档（:127-132 保留第 1 代预期指纹对照）
    "docs/acceptance/2026-09-28-trainingset-p4-1-acceptance.md",
    # 6. P4-3 实施计划及实测/白名单记录文档
    "docs/superpowers/plans/2026-12-02-trainingset-p4-3-execute-rebuild.md",
    # 7. 本守卫测试自身：定义禁止旧指纹常量及 B12/B13/P11b 负向用例字面量
    "backend/tests/test_rebuild_closure_guards.py",
})

_SKIP_DIR_NAMES: frozenset[str] = frozenset({
    ".git",
    ".pytest_cache",
    "__pycache__",
    ".venv",
    "venv",
    "node_modules",
})

_KNOWN_BINARY_SUFFIXES: frozenset[str] = frozenset({
    ".zip",
    ".db",
    ".sqlite",
    ".sqlite3",
    ".png",
    ".jpg",
    ".jpeg",
    ".pdf",
    ".gz",
    ".ico",
})

_REQUIRED_COVERAGE_DIRS: tuple[str, ...] = (
    "docs",
    "docs/runbooks",
    "docs/superpowers",
    "backend",
    "backend/tests",
)

# B50 运维文档禁语：不得把 v1 归档表述为可用于线上服务/恢复消费的库存
_B50_FORBIDDEN_SUBSTRINGS: tuple[str, ...] = (
    "回滚到 v1 后库存可用",
    "回滚到 v1 后可服务",
    "回滚到第 1 代后库存可用",
    "恢复 v1 后即可继续服务",
)
_B50_FORBIDDEN_REGEXES: tuple[re.Pattern[str], ...] = (
    re.compile(
        r"回滚到\s*v?1(?:\s*包)?\s*(?:后\s*)?[^。\n]*?(?:库存|服务|客户端)[^。\n]*?(?:可用|可消费|恢复)"
    ),
    re.compile(r"(?<!不得)把\s*v1\s*(?:包\s*)?放回去\s*(?:恢复|继续)\s*(?:服务|消费)"),
)

INDEPENDENT_V1_HASH_BY_TARGET: dict[tuple[str, int], str] = {
    ("000001.SZ", 1756656000): "851f9444",
    ("600519.SH", 1762099200): "32892a5f",
    ("000001.SZ", 1762099200): "150d8d6c",
}


class ClosureGuardError(AssertionError):
    """闭合守卫 fail-closed 异常。"""


def _read_utf8_strict(path: Path, *, rel: str) -> str:
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise ClosureGuardError(f"无法读取受控文件 {rel}：{exc}") from exc
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ClosureGuardError(f"非二进制受控文件 {rel} UTF-8 解码失败：{exc}") from exc


def _loads_json_strict(json_text: str, *, relpath: str) -> object:
    """严格解析 JSON：拒绝重复键，避免后键静默覆盖导致守卫漏检。"""

    def _no_duplicate_keys(pairs: list[tuple[str, object]]) -> dict[str, object]:
        obj: dict[str, object] = {}
        for key, value in pairs:
            if key in obj:
                raise ClosureGuardError(f"{relpath} JSON 存在重复键 {key!r}")
            obj[key] = value
        return obj

    try:
        return json.loads(json_text, object_pairs_hook=_no_duplicate_keys)
    except json.JSONDecodeError as exc:
        raise ClosureGuardError(f"{relpath} 非合法 JSON：{exc}") from None


def _ordered_rows(
    rows: Sequence[Mapping[str, object]],
    *,
    where: str,
    expect_schema_version: int,
    file_path_mode: r.FilePathMode = "container",
) -> list[dict[str, object]]:
    if not isinstance(rows, list):
        raise ClosureGuardError(f"{where} 必须为 list，实际为 {type(rows).__name__}")
    try:
        r.assert_seven_tuple_shape(
            rows,
            where=where,
            expect_schema_version=expect_schema_version,
            file_path_mode=file_path_mode,
        )
        r.assert_matches_pinned_targets(rows, where=where)
    except r.RebuildMismatch as exc:
        raise ClosureGuardError(str(exc)) from exc
    return gsql._order_by_pinned_targets(rows)


def _walk_repo_files(
    repo_root: Path,
    *,
    read_file_fn: Callable[[Path], bytes] | None = None,
) -> tuple[set[str], dict[str, bytes]]:
    """无 `.git` 依赖的 fail-closed 目录遍历，显式拒绝任何目录/文件软链接与读取异常。"""
    if os.path.islink(repo_root):
        raise ClosureGuardError(f"仓库根目录不得为软链接：{repo_root}")
    if not repo_root.is_dir():
        raise ClosureGuardError(f"仓库根目录不存在或非目录：{repo_root}")

    reader = read_file_fn or Path.read_bytes
    visited_dirs: set[str] = set()
    files: dict[str, bytes] = {}

    def _on_walk_error(err: OSError) -> None:
        raise ClosureGuardError(f"目录遍历 fail-closed 中止：{err.filename or repo_root} —— {err}")

    for dirpath, dirnames, filenames in os.walk(
        repo_root,
        topdown=True,
        onerror=_on_walk_error,
        followlinks=False,
    ):
        dir_p = Path(dirpath)
        rel_dir = dir_p.relative_to(repo_root).as_posix()
        if rel_dir != ".":
            visited_dirs.add(rel_dir)

        kept_dirs: list[str] = []
        for dname in sorted(dirnames):
            child_dir = dir_p / dname
            rel_child = child_dir.relative_to(repo_root).as_posix()
            if os.path.islink(child_dir):
                raise ClosureGuardError(f"发现未授权目录软链接，拒绝跳过：{rel_child}")
            if dname in _SKIP_DIR_NAMES:
                continue
            kept_dirs.append(dname)
        # 原地更新 dirnames，确保不进入缓存目录且排序确定
        dirnames[:] = kept_dirs

        for fname in sorted(filenames):
            child_file = dir_p / fname
            rel_file = child_file.relative_to(repo_root).as_posix()
            if os.path.islink(child_file):
                raise ClosureGuardError(f"发现未授权文件软链接，拒绝跳过：{rel_file}")
            try:
                files[rel_file] = reader(child_file)
            except OSError as exc:
                raise ClosureGuardError(f"无法读取文件 {rel_file}：{exc}") from exc

    return visited_dirs, files


def _verify_p11b_scoped_hashes(
    sql_text: str,
    *,
    expected_old_rows: Sequence[Mapping[str, object]],
    relpath: str,
) -> None:
    """用 pglast 词法+AST 校验 `p11b` 中旧指纹仅允许出现在 `p11b_old_expected VALUES`。"""
    # 1. SQL 注释零容忍（-- 与 /* ... */）
    for tok in pg_parser.scan(sql_text):
        if tok.name in ("SQL_COMMENT", "C_COMMENT"):
            comment_slice = sql_text[tok.start : tok.end + 1]
            if FORBIDDEN_OLD_HASH_RE.search(comment_slice):
                raise ClosureGuardError(f"{relpath} 的 SQL 注释中泄露了旧指纹：{comment_slice!r}")

    # 2. psql 元命令行零容忍
    for lineno, line in enumerate(sql_text.splitlines(), start=1):
        if line.strip().startswith("\\") and FORBIDDEN_OLD_HASH_RE.search(line):
            raise ClosureGuardError(f"{relpath}:{lineno} psql 元命令泄露旧指纹：{line.strip()!r}")

    # 3. 剥离允许的 psql 元命令后用 pglast 做 AST 全量扫描
    try:
        clean_sql = gsql._strip_and_verify_psql_meta(sql_text)
        parsed = pg_parser.parse_sql(clean_sql)
    except Exception as exc:
        raise ClosureGuardError(f"{relpath} SQL 语法或元命令解析失败：{exc}") from None

    old_expected_stmts = []
    disallowed_hits: list[str] = []

    class _HashScanVisitor(Visitor):
        def __init__(self, in_old_insert: bool) -> None:
            super().__init__()
            self.in_old_insert = in_old_insert

        def visit_DoStmt(self, ancestors, node) -> None:  # noqa: N802
            body = "\n".join(
                a.arg.sval
                for a in (node.args or ())
                if a.defname == "as" and hasattr(a.arg, "sval")
            )
            if FORBIDDEN_OLD_HASH_RE.search(body):
                disallowed_hits.append("DO 语句体")

        def visit_A_Const(self, ancestors, node) -> None:  # noqa: N802
            val = getattr(node, "val", None)
            if val is not None and val.__class__.__name__ == "String":
                sval = str(val.sval)
                if FORBIDDEN_OLD_HASH_RE.search(sval) and not self.in_old_insert:
                    disallowed_hits.append(f"SQL 常量 {sval!r}")

    for raw_stmt in parsed:
        stmt = raw_stmt.stmt
        is_old_insert = False
        if stmt.__class__.__name__ == "InsertStmt" and stmt.relation is not None:
            if stmt.relation.schemaname is None and stmt.relation.relname == "p11b_old_expected":
                is_old_insert = True
                old_expected_stmts.append(stmt)
        _HashScanVisitor(in_old_insert=is_old_insert)(stmt)

    if disallowed_hits:
        raise ClosureGuardError(
            f"{relpath} 在 p11b_old_expected VALUES 之外泄露了旧指纹：{disallowed_hits}"
        )
    if len(old_expected_stmts) != 1:
        raise ClosureGuardError(
            f"{relpath} 必须恰好包含 1 条 INSERT INTO p11b_old_expected，实际 {len(old_expected_stmts)} 条"
        )

    ins = old_expected_stmts[0]
    gsql._verify_plain_values_insert(ins, table_name="p11b_old_expected", where=relpath)
    parsed_old_rows: list[dict[str, object]] = []
    for row in ins.selectStmt.valuesLists:
        if len(row) != len(r._P11_EXPECTED_COLUMNS):
            raise ClosureGuardError(f"{relpath} p11b_old_expected VALUES 列数不符：{len(row)}")
        row_dict: dict[str, object] = {}
        for col, item in zip(r._P11_EXPECTED_COLUMNS, row):
            val = gsql._extract_typed_const(item, col=col, table_name="p11b_old_expected")
            # 即便在 p11b_old_expected 内，也禁止在非 content_hash 列中出现旧指纹
            if col != "content_hash" and isinstance(val, str) and FORBIDDEN_OLD_HASH_RE.search(val):
                raise ClosureGuardError(f"{relpath} p11b_old_expected 非指纹列 {col} 出现旧指纹：{val!r}")
            row_dict[col] = val
        parsed_old_rows.append(row_dict)

    want_old = _ordered_rows(
        expected_old_rows,
        where="expected_old_rows",
        expect_schema_version=r.LEGACY_SCHEMA_VERSION,
    )
    got_old = _ordered_rows(
        parsed_old_rows,
        where=f"{relpath}:p11b_old_expected",
        expect_schema_version=r.LEGACY_SCHEMA_VERSION,
    )
    if got_old != want_old:
        raise ClosureGuardError(
            f"{relpath} p11b_old_expected 七元组与预期 old 不一致：\n"
            f"  实际：{got_old}\n  预期：{want_old}"
        )


def _verify_fixture_scoped_hashes(
    json_text: str,
    *,
    expected_old_rows: Sequence[Mapping[str, object]],
    relpath: str,
) -> dict[str, object]:
    """用 JSON 解析校验夹具中旧指纹仅允许出现在 `old[*].content_hash`。"""
    data = _loads_json_strict(json_text, relpath=relpath)

    if not isinstance(data, dict) or set(data.keys()) != {"old", "new"}:
        got_keys = sorted(data.keys()) if isinstance(data, dict) else type(data).__name__
        raise ClosureGuardError(f"{relpath} 必须为仅含 'old' 与 'new' 两个顶层键的 JSON 对象，实际：{got_keys}")
    if not isinstance(data["old"], list) or not isinstance(data["new"], list):
        raise ClosureGuardError(f"{relpath} 必须为含 'old' 与 'new' 列表的 JSON 对象")

    bad_paths: list[str] = []

    def _format_loc(loc: tuple[str | int, ...]) -> str:
        out = ""
        for part in loc:
            if isinstance(part, int):
                out += f"[{part}]"
            else:
                out = f"{out}.{part}" if out else part
        return out

    def _walk_json(obj: object, *, loc: tuple[str | int, ...]) -> None:
        if isinstance(obj, dict):
            for k, v in obj.items():
                if FORBIDDEN_OLD_HASH_RE.search(str(k)):
                    bad_paths.append(f"{_format_loc(loc)}.<key:{k}>")
                _walk_json(v, loc=(*loc, str(k)))
        elif isinstance(obj, list):
            for i, item in enumerate(obj):
                _walk_json(item, loc=(*loc, i))
        elif isinstance(obj, str):
            is_allowed_old_hash = (
                len(loc) == 3
                and loc[0] == "old"
                and isinstance(loc[1], int)
                and loc[2] == "content_hash"
            )
            if FORBIDDEN_OLD_HASH_RE.search(obj) and not is_allowed_old_hash:
                bad_paths.append(f"{_format_loc(loc)}={obj!r}")

    _walk_json(data, loc=())
    if bad_paths:
        raise ClosureGuardError(f"{relpath} 在 old[*].content_hash 之外泄露旧指纹：{bad_paths}")

    want_old = _ordered_rows(
        expected_old_rows,
        where="expected_old_rows",
        expect_schema_version=r.LEGACY_SCHEMA_VERSION,
    )
    got_old = _ordered_rows(
        data["old"],
        where=f"{relpath}:old",
        expect_schema_version=r.LEGACY_SCHEMA_VERSION,
    )
    if got_old != want_old:
        raise ClosureGuardError(
            f"{relpath} old 七元组与预期不一致：\n  实际：{got_old}\n  预期：{want_old}"
        )
    # p4_3_v2_manifest_tuples.json 为历史 P4-3 第 2 代闭合夹具，显式按 HISTORICAL_V2_SCHEMA_VERSION 校验
    _ordered_rows(
        data["new"],
        where=f"{relpath}:new",
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
    )
    return data


def scan_old_fingerprints(
    repo_root: Path,
    *,
    expected_old_rows: Sequence[Mapping[str, object]],
    historical_allowlist: Iterable[str] = HISTORICAL_OLD_HASH_ALLOWLIST,
    p11b_relpath: str = DEFAULT_P11B_RELPATH,
    fixture_relpath: str = DEFAULT_FIXTURE_RELPATH,
    read_file_fn: Callable[[Path], bytes] | None = None,
) -> dict[str, object]:
    """全仓旧指纹闭合扫描（R6④ / B12 / B13 / B21）。

    返回值含被扫文件数、允许命中的历史白名单文件列表，便于验收日志留存；
    任何越界命中、覆盖缺失、软链接、权限或编码错误立即抛 `ClosureGuardError`。
    """
    allowlist = frozenset(historical_allowlist)
    if not allowlist:
        raise ClosureGuardError("历史白名单为空，违反 B13（必须显式豁免历史留档文件）")

    visited_dirs, files = _walk_repo_files(repo_root, read_file_fn=read_file_fn)

    missing_dirs = [d for d in _REQUIRED_COVERAGE_DIRS if d not in visited_dirs]
    if missing_dirs:
        raise ClosureGuardError(f"目录遍历覆盖率缺失（防空转）：{missing_dirs}")

    for required_rel in (p11b_relpath, fixture_relpath, *sorted(allowlist)):
        if required_rel not in files:
            raise ClosureGuardError(f"关键受控/白名单文件未出现在扫描结果中：{required_rel}")

    p11b_raw = files[p11b_relpath]
    try:
        p11b_text = p11b_raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ClosureGuardError(f"{p11b_relpath} UTF-8 解码失败：{exc}") from exc
    _verify_p11b_scoped_hashes(p11b_text, expected_old_rows=expected_old_rows, relpath=p11b_relpath)

    fixture_raw = files[fixture_relpath]
    try:
        fixture_text = fixture_raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ClosureGuardError(f"{fixture_relpath} UTF-8 解码失败：{exc}") from exc
    fixture_data = _verify_fixture_scoped_hashes(
        fixture_text, expected_old_rows=expected_old_rows, relpath=fixture_relpath
    )

    offenders: list[str] = []
    allowlist_hits: list[str] = []

    for rel, raw in sorted(files.items()):
        if rel in (p11b_relpath, fixture_relpath):
            continue
        suffix = Path(rel).suffix.lower()
        if suffix in _KNOWN_BINARY_SUFFIXES:
            matched = FORBIDDEN_OLD_HASH_BYTES_RE.search(raw) is not None
        else:
            try:
                text = raw.decode("utf-8")
            except UnicodeDecodeError as exc:
                raise ClosureGuardError(f"非二进制文件 {rel} 无法按 UTF-8 解码：{exc}") from exc
            matched = FORBIDDEN_OLD_HASH_RE.search(text) is not None

        if matched:
            if rel in allowlist:
                allowlist_hits.append(rel)
            else:
                offenders.append(rel)

    if offenders:
        raise ClosureGuardError(
            f"发现 {len(offenders)} 个白名单外文件残留第 1 代旧指纹（B12）：{offenders}"
        )

    return {
        "scanned_files": len(files),
        "allowlist_hits": sorted(allowlist_hits),
        "fixture": fixture_data,
    }


def _collect_b50_scope_files(repo_root: Path) -> list[Path]:
    runbooks_dir = repo_root / "docs" / "runbooks"
    specs_dir = repo_root / "docs" / "superpowers" / "specs"
    if not runbooks_dir.is_dir() or os.path.islink(runbooks_dir):
        raise ClosureGuardError(f"B50 runbooks 目录异常：{runbooks_dir}")
    if not specs_dir.is_dir() or os.path.islink(specs_dir):
        raise ClosureGuardError(f"B50 specs 目录异常：{specs_dir}")

    scoped: list[Path] = []
    for p in sorted(specs_dir.iterdir()):
        if p.name.startswith("2026-08-14-"):
            if os.path.islink(p):
                raise ClosureGuardError(f"B50 作用域发现软链接：{p.relative_to(repo_root).as_posix()}")
            if p.is_file():
                scoped.append(p)

    for dirpath, dirnames, filenames in os.walk(
        runbooks_dir,
        onerror=lambda e: (_ for _ in ()).throw(ClosureGuardError(f"B50 遍历失败：{e}")),
        followlinks=False,
    ):
        dp = Path(dirpath)
        for d in sorted(dirnames):
            cd = dp / d
            if os.path.islink(cd):
                raise ClosureGuardError(f"B50 作用域发现目录软链接：{cd.relative_to(repo_root).as_posix()}")
        for f in sorted(filenames):
            cf = dp / f
            if os.path.islink(cf):
                raise ClosureGuardError(f"B50 作用域发现文件软链接：{cf.relative_to(repo_root).as_posix()}")
            if cf.suffix.lower() not in _KNOWN_BINARY_SUFFIXES:
                scoped.append(cf)

    if len(scoped) < 2:
        raise ClosureGuardError(f"B50 作用域收集文件过少（{len(scoped)}），拒绝空转放行")
    return scoped


def check_b50_wording(repo_root: Path) -> int:
    """B50 文案守卫：运维部署作用域内按段落检查，禁止宣称回滚到 v1 后库存/服务可用（含汉字跨软换行）。"""
    files = _collect_b50_scope_files(repo_root)
    violations: list[str] = []
    for p in files:
        rel = p.relative_to(repo_root).as_posix()
        text = _read_utf8_strict(p, rel=rel)
        for p_idx, para in enumerate(re.split(r"\n\s*\n", text), start=1):
            collapsed = re.sub(r"\s+", " ", para).strip()
            if not collapsed:
                continue
            cjk_joined = re.sub(r"(?<=[\u4e00-\u9fff])\s+(?=[\u4e00-\u9fff])", "", collapsed)
            no_ws = re.sub(r"\s+", "", para)
            for phrase in _B50_FORBIDDEN_SUBSTRINGS:
                if phrase in cjk_joined:
                    violations.append(f"{rel}:para#{p_idx}: 命中禁用表述 {phrase!r}")
            for pat in _B50_FORBIDDEN_REGEXES:
                if any(pat.search(cand) for cand in (cjk_joined, no_ws)):
                    violations.append(f"{rel}:para#{p_idx}: 命中禁用模式 {pat.pattern!r}")
    if violations:
        raise ClosureGuardError("B50 文案守卫失败：\n  " + "\n  ".join(violations))
    return len(files)


def check_spec_rollback_clean(
    repo_root: Path,
    *,
    main_spec_relpath: str = DEFAULT_MAIN_SPEC_RELPATH,
) -> None:
    """R6 后置主 spec §3.4 检查：已移除冲突的 `P10 → P11` 人工回滚旧表述且保留 v1 不可服务禁令。"""
    spec_path = repo_root / main_spec_relpath
    text = _read_utf8_strict(spec_path, rel=main_spec_relpath)
    legacy_line = "把归档目录换回来 → 用**旧的** P11 SQL 重跑 P10 → P11"
    if legacy_line in text:
        raise ClosureGuardError(f"{main_spec_relpath} 仍残留已废 P10 → P11 回滚配方：{legacy_line!r}")
    for marker in ("没有任何一代 App 能消费 v1 包", "不得把 v1 包放回去"):
        if marker not in text:
            raise ClosureGuardError(f"{main_spec_relpath} 缺少 v1 不可消费禁用说明：{marker!r}")


def verify_sql_bundle_against_manifest(
    repo_root: Path,
    *,
    old_rows: Sequence[Mapping[str, object]],
    new_rows: Sequence[Mapping[str, object]],
    p11_relpath: str = DEFAULT_P11_RELPATH,
    p15_relpath: str = DEFAULT_P15_RELPATH,
    p11b_relpath: str = DEFAULT_P11B_RELPATH,
    expect_schema_version: int = gsql.SCHEMA_VERSION,
) -> None:
    """使用 `generate_rebuild_sql.verify_generated_sql` 对仓库三份 SQL 与双视图七元组做 AST 复核。"""
    norm_old = _ordered_rows(
        old_rows,
        where="old_rows",
        expect_schema_version=r.LEGACY_SCHEMA_VERSION,
        file_path_mode="container",
    )
    norm_new = _ordered_rows(
        new_rows,
        where="new_rows",
        expect_schema_version=expect_schema_version,
        file_path_mode="container",
    )
    active_new_rows = _ordered_rows(
        r.project_rows_to_relative(norm_new, source_mode="container"),
        where="active_new_rows",
        expect_schema_version=expect_schema_version,
        file_path_mode="relative",
    )

    p11_text = _read_utf8_strict(repo_root / p11_relpath, rel=p11_relpath)
    p15_text = _read_utf8_strict(repo_root / p15_relpath, rel=p15_relpath)
    p11b_text = _read_utf8_strict(repo_root / p11b_relpath, rel=p11b_relpath)

    gsql.verify_generated_sql(
        p11_text,
        kind="p11",
        expected_new=active_new_rows,
        file_path_mode="relative",
        expect_schema_version=expect_schema_version,
    )
    gsql.verify_generated_sql(
        p15_text,
        kind="p15",
        expected_new=active_new_rows,
        file_path_mode="relative",
        expect_schema_version=expect_schema_version,
    )
    gsql.verify_generated_sql(
        p11b_text,
        kind="p11b",
        expected_new=norm_new,
        expected_old=norm_old,
        file_path_mode="container",
        expect_schema_version=expect_schema_version,
    )


# ---------------------------------------------------------------------------
# Task 0 tmp_path 单元测试 + 当前树 B50 基线检查（当前 v1 仓库下全绿、零 skip）
# ---------------------------------------------------------------------------

_SYN_NEW_HASHES = ("aaaaaaaa", "bbbbbbbb", "cccccccc")


def _make_rows(schema_version: int, hashes: tuple[str, str, str]) -> list[dict[str, object]]:
    return [
        {
            "stock_code": target.stock_code,
            "stock_name": target.stock_code,
            "start_datetime": target.start_datetime,
            "end_datetime": target.expected_end_datetime,
            "schema_version": schema_version,
            "file_path": r.container_file_path(target.stock_code, target.start_datetime),
            "content_hash": h,
        }
        for target, h in zip(r.PINNED_TARGETS, hashes)
    ]


def _render_candidate_sql(
    old_rows: list[dict[str, object]],
    new_rows: list[dict[str, object]],
    *,
    expect_schema_version: int = gsql.HISTORICAL_V2_SCHEMA_VERSION,
) -> tuple[str, str, str]:
    p11_tpl = _read_utf8_strict(REPO_ROOT / DEFAULT_P11_RELPATH, rel=DEFAULT_P11_RELPATH)
    p15_tpl = _read_utf8_strict(REPO_ROOT / DEFAULT_P15_RELPATH, rel=DEFAULT_P15_RELPATH)
    active_new_rows = r.project_rows_to_relative(new_rows, source_mode="container")
    p11_out = gsql.render_p11_sql(
        p11_tpl,
        active_new_rows,
        file_path_mode="relative",
        expect_schema_version=expect_schema_version,
    )
    p15_out = gsql.render_p15_sql(
        p15_tpl,
        active_new_rows,
        file_path_mode="relative",
        expect_schema_version=expect_schema_version,
    )
    p11b_out = gsql.render_p11b_sql(
        old_rows,
        new_rows,
        file_path_mode="container",
        expect_schema_version=expect_schema_version,
    )
    return p11_out, p15_out, p11b_out


def _build_v2_candidate_tree(
    root: Path,
    *,
    shift_spec_lines: int = 0,
) -> tuple[list[dict[str, object]], list[dict[str, object]]]:
    old_rows = _make_rows(1, FORBIDDEN_OLD_HASHES)
    new_rows = _make_rows(2, _SYN_NEW_HASHES)
    p11_sql, p15_sql, p11b_sql = _render_candidate_sql(old_rows, new_rows)

    for rel in _REQUIRED_COVERAGE_DIRS:
        (root / rel).mkdir(parents=True, exist_ok=True)

    (root / DEFAULT_P11_RELPATH).write_text(p11_sql, encoding="utf-8")
    (root / DEFAULT_P15_RELPATH).write_text(p15_sql, encoding="utf-8")
    (root / DEFAULT_P11B_RELPATH).write_text(p11b_sql, encoding="utf-8")

    (root / "docs" / "runbooks" / "2026-08-24-qmt-nas-deployment.md").write_text(
        "# deployment\nv2 hashes: " + ", ".join(_SYN_NEW_HASHES) + "\n",
        encoding="utf-8",
    )
    nas_design = root / "docs" / "superpowers" / "specs" / "2026-08-14-qmt-nas-deployment-design.md"
    nas_design.parent.mkdir(parents=True, exist_ok=True)
    nas_design.write_text(
        "# nas design\nv2 authoritative: " + ", ".join(_SYN_NEW_HASHES) + "\n",
        encoding="utf-8",
    )

    fixture_path = root / DEFAULT_FIXTURE_RELPATH
    fixture_path.parent.mkdir(parents=True, exist_ok=True)
    fixture_path.write_text(
        json.dumps({"old": old_rows, "new": new_rows}, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    # 创建全部 7 个历史白名单文件并写入真实带旧指纹的占位文本
    prefix_pad = "\n" * shift_spec_lines
    for idx, allow_rel in enumerate(sorted(HISTORICAL_OLD_HASH_ALLOWLIST)):
        target = root / allow_rel
        target.parent.mkdir(parents=True, exist_ok=True)
        body = f"# historical record {allow_rel}\nref: {FORBIDDEN_OLD_HASHES[idx % 3]}\n"
        if allow_rel == DEFAULT_MAIN_SPEC_RELPATH:
            body = prefix_pad + body + "\n没有任何一代 App 能消费 v1 包；不得把 v1 包放回去。\n"
        target.write_text(body, encoding="utf-8")

    return old_rows, new_rows


def test_tmp_v2_candidate_tree_passes_and_survives_b21_line_shift(tmp_path: Path) -> None:
    """正向测试：完整 v2 候选树（含 B21 历史文件行号偏移）通过全部闭合守卫。"""
    old_rows, new_rows = _build_v2_candidate_tree(tmp_path, shift_spec_lines=37)
    res = scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)
    assert len(res["allowlist_hits"]) == len(HISTORICAL_OLD_HASH_ALLOWLIST)
    assert check_b50_wording(tmp_path) >= 4
    check_spec_rollback_clean(tmp_path)
    verify_sql_bundle_against_manifest(
        tmp_path,
        old_rows=old_rows,
        new_rows=new_rows,
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
    )


def test_tmp_b12_unexempted_old_hash_fails_closed(tmp_path: Path) -> None:
    """B12：白名单之外任何文件出现旧指纹立即报错。"""
    old_rows, _ = _build_v2_candidate_tree(tmp_path)
    dep = tmp_path / "docs" / "runbooks" / "2026-08-24-qmt-nas-deployment.md"
    dep.write_text(dep.read_text(encoding="utf-8") + f"\nstale={FORBIDDEN_OLD_HASHES[1]}\n", encoding="utf-8")

    with pytest.raises(ClosureGuardError, match="白名单外文件残留第 1 代旧指纹"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)


def test_tmp_b13_empty_or_incomplete_allowlist_fails_closed(tmp_path: Path) -> None:
    """B13：若白名单遗漏历史留档文件（如 acceptance 记录）或为空，必须报错。"""
    old_rows, _ = _build_v2_candidate_tree(tmp_path)
    with pytest.raises(ClosureGuardError, match="历史白名单为空"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows, historical_allowlist=())

    partial = HISTORICAL_OLD_HASH_ALLOWLIST - {"docs/acceptance/2026-09-28-trainingset-p4-1-acceptance.md"}
    with pytest.raises(ClosureGuardError, match="docs/acceptance/2026-09-28-trainingset-p4-1-acceptance.md"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows, historical_allowlist=partial)


def test_tmp_p11b_scoped_old_hash_rejects_comments_and_new_expected(tmp_path: Path) -> None:
    """作用域守卫：`p11b` 注释与 `p11b_new_expected` 中泄露旧指纹必须被 pglast 抓出。"""
    old_rows, _ = _build_v2_candidate_tree(tmp_path)
    p11b_path = tmp_path / DEFAULT_P11B_RELPATH
    orig_text = p11b_path.read_text(encoding="utf-8")

    # 1. SQL 注释泄露
    p11b_path.write_text(f"-- 注释泄露 {FORBIDDEN_OLD_HASHES[0]}\n" + orig_text, encoding="utf-8")
    with pytest.raises(ClosureGuardError, match="SQL 注释中泄露了旧指纹"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)

    # 2. p11b_new_expected 泄露
    p11b_path.write_text(orig_text.replace(_SYN_NEW_HASHES[0], FORBIDDEN_OLD_HASHES[0]), encoding="utf-8")
    with pytest.raises(ClosureGuardError, match="p11b_old_expected VALUES 之外泄露了旧指纹"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)


def test_tmp_fixture_scoped_old_hash_rejects_new_tuple_leak(tmp_path: Path) -> None:
    """作用域守卫：manifest 夹具 `new[*]` 泄露旧指纹必红。"""
    old_rows, new_rows = _build_v2_candidate_tree(tmp_path)
    leaked_new = [dict(row) for row in new_rows]
    leaked_new[2]["content_hash"] = FORBIDDEN_OLD_HASHES[2]
    (tmp_path / DEFAULT_FIXTURE_RELPATH).write_text(
        json.dumps({"old": old_rows, "new": leaked_new}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    with pytest.raises(ClosureGuardError, match=r"old\[\*\]\.content_hash 之外泄露旧指纹"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)


def test_tmp_os_walk_rejects_nested_directory_and_file_symlinks(tmp_path: Path) -> None:
    """fail-closed 守卫：`followlinks=False` 不得静默放过嵌套目录软链接或文件软链接。"""
    old_rows, _ = _build_v2_candidate_tree(tmp_path)
    outside = tmp_path.parent / "outside_target"
    outside.mkdir(exist_ok=True)
    secret = outside / "leaked.md"
    secret.write_text(FORBIDDEN_OLD_HASHES[0], encoding="utf-8")

    # 1. 嵌套目录软链接
    nested_dir_link = tmp_path / "docs" / "runbooks" / "linked_subdir"
    nested_dir_link.symlink_to(outside, target_is_directory=True)
    with pytest.raises(ClosureGuardError, match="未授权目录软链接"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)
    nested_dir_link.unlink()

    # 2. 文件软链接
    file_link = tmp_path / "docs" / "runbooks" / "linked_file.md"
    file_link.symlink_to(secret, target_is_directory=False)
    with pytest.raises(ClosureGuardError, match="未授权文件软链接"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)


def test_tmp_os_walk_fails_closed_on_permission_boundaries(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """fail-closed 守卫：目录枚举边界与文件读取边界发生 PermissionError 必红（不依赖 root 下无效的 chmod 000）。"""
    old_rows, _ = _build_v2_candidate_tree(tmp_path)

    # 1. 目录枚举边界（模拟 os.walk 内部调用 onerror(PermissionError)）
    real_walk = os.walk

    def _walk_with_enum_error(top, topdown=True, onerror=None, followlinks=False):
        for entry in real_walk(top, topdown=topdown, onerror=onerror, followlinks=followlinks):
            yield entry
            break
        if onerror is not None:
            onerror(PermissionError(13, "Permission denied", str(tmp_path / "docs")))

    monkeypatch.setattr(os, "walk", _walk_with_enum_error)
    with pytest.raises(ClosureGuardError, match="目录遍历 fail-closed 中止"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)
    monkeypatch.undo()

    # 2. 文件读取边界（目标文件读字节抛 PermissionError）
    blocked_file = tmp_path / "docs" / "runbooks" / "2026-08-24-qmt-nas-deployment.md"

    def _failing_reader(path: Path) -> bytes:
        if path == blocked_file:
            raise PermissionError(13, "Permission denied", str(path))
        return path.read_bytes()

    with pytest.raises(ClosureGuardError, match="无法读取文件"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows, read_file_fn=_failing_reader)


def test_tmp_b50_and_sql_bundle_verification(tmp_path: Path) -> None:
    """B50 文案注入必红，且 SQL AST 与 manifest 失配必红。"""
    old_rows, new_rows = _build_v2_candidate_tree(tmp_path)

    # B50 负向测试
    dep = tmp_path / "docs" / "runbooks" / "2026-08-24-qmt-nas-deployment.md"
    dep.write_text(dep.read_text(encoding="utf-8") + "\n若出事可回滚到 v1 后库存可用。\n", encoding="utf-8")
    with pytest.raises(ClosureGuardError, match="B50 文案守卫失败"):
        check_b50_wording(tmp_path)

    # SQL 捆绑与 manifest 失配测试
    bad_new = [dict(row) for row in new_rows]
    bad_new[0]["content_hash"] = "dddddddd"
    with pytest.raises(r.RebuildMismatch):
        verify_sql_bundle_against_manifest(
            tmp_path,
            old_rows=old_rows,
            new_rows=bad_new,
            expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
        )


def test_tmp_fixture_rejects_duplicate_json_key_and_invalid_row_shape(tmp_path: Path) -> None:
    """严格契约守卫：fixture JSON 重复键、字符串类型退化或重复 4 行必须 fail-closed。"""
    old_rows, new_rows = _build_v2_candidate_tree(tmp_path)
    fixture_path = tmp_path / DEFAULT_FIXTURE_RELPATH

    # 1. new[*] 中出现重复 content_hash 键：后键为新指纹，前键泄露旧指纹
    dup_key_json = (
        json.dumps({"old": old_rows, "new": new_rows}, ensure_ascii=False, indent=2)
        .replace(
            f'"content_hash": "{_SYN_NEW_HASHES[0]}"',
            f'"content_hash": "{FORBIDDEN_OLD_HASHES[0]}", "content_hash": "{_SYN_NEW_HASHES[0]}"',
            1,
        )
    )
    fixture_path.write_text(dup_key_json, encoding="utf-8")
    with pytest.raises(ClosureGuardError, match="重复键"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)

    # 2. schema_version 字符串退化（"1" != int 1）必红
    coerced_old = [dict(row) for row in old_rows]
    coerced_old[0]["schema_version"] = "1"
    fixture_path.write_text(
        json.dumps({"old": coerced_old, "new": new_rows}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    with pytest.raises(ClosureGuardError, match="schema_version 不是整数"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)

    # 3. 重复第 4 行 & 改换新指纹的第 4 行（4 行 != 3 行）均必红
    dup_new = [dict(row) for row in new_rows] + [dict(new_rows[0])]
    fixture_path.write_text(
        json.dumps({"old": old_rows, "new": dup_new}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    with pytest.raises(ClosureGuardError, match="4 行却只有 3 个不同的 content_hash"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)

    extra_new = [dict(row) for row in new_rows] + [{**dict(new_rows[0]), "content_hash": "dddddddd"}]
    fixture_path.write_text(
        json.dumps({"old": old_rows, "new": extra_new}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    with pytest.raises(ClosureGuardError, match="应有 3 行，实际 4 行"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)


def test_tmp_fixture_rejects_spoofed_root_key_and_extra_keys(tmp_path: Path) -> None:
    """结构化位置授权与顶层白名单守卫：伪造顶层键 `old[0]` 与额外顶层键必须 fail-closed。"""
    old_rows, new_rows = _build_v2_candidate_tree(tmp_path)
    fixture_path = tmp_path / DEFAULT_FIXTURE_RELPATH

    # 1. 伪造顶层字面键 "old[0]" 包裹 content_hash 泄露旧指纹
    fixture_path.write_text(
        json.dumps(
            {
                "old": old_rows,
                "new": new_rows,
                "old[0]": {"content_hash": FORBIDDEN_OLD_HASHES[0]},
            },
            ensure_ascii=False,
            indent=2,
        ),
        encoding="utf-8",
    )
    with pytest.raises(ClosureGuardError, match="仅含 'old' 与 'new'"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)

    # 2. 额外顶层键必须 fail-closed 拒绝
    fixture_path.write_text(
        json.dumps({"old": old_rows, "new": new_rows, "extra": "note"}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    with pytest.raises(ClosureGuardError, match="仅含 'old' 与 'new'"):
        scan_old_fingerprints(tmp_path, expected_old_rows=old_rows)


def test_tmp_b50_rejects_soft_line_break_split_wording(tmp_path: Path) -> None:
    """B50 文案守卫：词内/词间跨软换行禁止表述必红，跨行否定禁令（含 `不得\\n把...`）不得误报。"""
    _build_v2_candidate_tree(tmp_path)
    dep = tmp_path / "docs" / "runbooks" / "2026-08-24-qmt-nas-deployment.md"
    base_text = dep.read_text(encoding="utf-8")

    # 0. 跨行否定禁令（无论在“不得”后还是“放回去”后折行）均放行
    dep.write_text(
        base_text
        + "\n不得\n把 v1 包放回去恢复服务。\n"
        + "\n不得\n把 v1 放回去恢复服务。\n"
        + "\n不得把 v1 包放回去\n恢复服务。\n",
        encoding="utf-8",
    )
    assert check_b50_wording(tmp_path) >= 4

    # 1. 词间跨软换行
    dep.write_text(base_text + "\n遇到故障可回滚到 v1 后\n库存可用。\n", encoding="utf-8")
    with pytest.raises(ClosureGuardError, match="B50 文案守卫失败"):
        check_b50_wording(tmp_path)

    # 2. CJK 词内跨软换行
    dep.write_text(base_text + "\n遇到故障可回滚到 v1 后库存可\n用。\n", encoding="utf-8")
    with pytest.raises(ClosureGuardError, match="B50 文案守卫失败"):
        check_b50_wording(tmp_path)

    # 3. “把 v1 放回去”跨行恢复服务必红
    dep.write_text(base_text + "\n出事就把 v1 放回去\n恢复服务。\n", encoding="utf-8")
    with pytest.raises(ClosureGuardError, match="B50 文案守卫失败"):
        check_b50_wording(tmp_path)


def test_repo_b50_operational_docs_are_currently_clean() -> None:
    """当前仓内运维文档（docs/runbooks/** + 2026-08-14 设计文档）B50 文案基线全绿。"""
    assert check_b50_wording(REPO_ROOT) >= 10


def test_live_repo_closure_after_v2_cutover() -> None:
    """R6④ 真仓闭合闸：第 2 代切换收官后，真实仓库通过全仓旧指纹扫描、B50、主 spec 回滚清理与 3 份 SQL 校验。"""
    fixture_data = _loads_json_strict(
        _read_utf8_strict(REPO_ROOT / DEFAULT_FIXTURE_RELPATH, rel=DEFAULT_FIXTURE_RELPATH),
        relpath=DEFAULT_FIXTURE_RELPATH,
    )
    assert isinstance(fixture_data, dict)
    expected_old_rows = [
        {
            "stock_code": t.stock_code,
            "stock_name": t.stock_code,
            "start_datetime": t.start_datetime,
            "end_datetime": t.expected_end_datetime,
            "schema_version": r.LEGACY_SCHEMA_VERSION,
            "file_path": r.container_file_path(t.stock_code, t.start_datetime),
            "content_hash": INDEPENDENT_V1_HASH_BY_TARGET[(t.stock_code, t.start_datetime)],
        }
        for t in r.PINNED_TARGETS
    ]
    res = scan_old_fingerprints(REPO_ROOT, expected_old_rows=expected_old_rows)
    assert len(res["allowlist_hits"]) == len(HISTORICAL_OLD_HASH_ALLOWLIST)
    assert check_b50_wording(REPO_ROOT) >= 10
    check_spec_rollback_clean(REPO_ROOT)
    verify_sql_bundle_against_manifest(
        REPO_ROOT,
        old_rows=expected_old_rows,
        new_rows=fixture_data["new"],
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
    )
    norm_v2_container = _ordered_rows(
        fixture_data["new"],
        where="fixture.new",
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
        file_path_mode="container",
    )
    active_new_rows = _ordered_rows(
        r.project_rows_to_relative(norm_v2_container, source_mode="container"),
        where="active_new_rows",
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
        file_path_mode="relative",
    )
    p11c_text = _read_utf8_strict(REPO_ROOT / DEFAULT_P11C_RELPATH, rel=DEFAULT_P11C_RELPATH)
    p11c_rb_text = _read_utf8_strict(
        REPO_ROOT / DEFAULT_P11C_ROLLBACK_RELPATH, rel=DEFAULT_P11C_ROLLBACK_RELPATH
    )
    gsql.verify_p11c_sql(
        p11c_text,
        expected_old=norm_v2_container,
        expected_new=active_new_rows,
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
    )
    gsql.verify_p11c_rollback_sql(
        p11c_rb_text,
        expected_old=norm_v2_container,
        expected_new=active_new_rows,
        expect_schema_version=gsql.HISTORICAL_V2_SCHEMA_VERSION,
    )
