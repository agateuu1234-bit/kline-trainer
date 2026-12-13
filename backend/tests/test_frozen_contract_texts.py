# backend/tests/test_frozen_contract_texts.py
"""冻结契约与 C1.5/P0-2 双端收敛态机械守卫（后端 v3 + iOS v3/9周期/v2兼容 + CONTRACT_VERSION="1.20"）。

守卫内容：
1. 全仓（含 `ios/**/*.swift`、`backend/`、`docs/governance/`、`docs/runbooks/`、
   `scripts/`、`tests/`、`.github/`、`kline_trainer_modules_v1.4.md`、
   `kline_trainer_plan_v1.5.md`）禁止出现未分流的「全周期严格递增」旧表述（中英双语 + Swift/SQL 标识符）。
2. C1.5/P0-2 双端收敛态版本约束：后端生产侧（DDL + `generate_training_sets.py`）收敛为 `3` 且无 v1/v2 残留、
   App 侧（`DownloadAcceptanceRunner` + `TrainingSessionCoordinator`）升级至 `TRAINING_SET_SCHEMA_VERSION = 3`
   并支持 `[2, 3]` 双版本、冻结治理文档（`m01` + `modules`）同步登记 `3` / `"1.20"` / `0007` / `0012` / `M0.3=1.6`；
   顶层 `CONTRACT_VERSION` 三方一致为 `"1.20"`。
"""
from __future__ import annotations

import re
from pathlib import Path
from typing import Iterable

REPO_ROOT = Path(__file__).resolve().parent.parent.parent

MODULES = REPO_ROOT / "kline_trainer_modules_v1.4.md"
PLAN15 = REPO_ROOT / "kline_trainer_plan_v1.5.md"
M01 = REPO_ROOT / "docs" / "governance" / "m01-schema-versioning-contract.md"
TRAINING_SET_DDL = REPO_ROOT / "backend" / "sql" / "training_set_schema_v1.sql"
GENERATE_TRAINING_SETS = REPO_ROOT / "backend" / "generate_training_sets.py"
RUNNER_SWIFT = (
    REPO_ROOT / "ios/Contracts/Sources/KlineTrainerContracts"
    / "DownloadAcceptance/DownloadAcceptanceRunner.swift"
)
COORDINATOR_SWIFT = (
    REPO_ROOT / "ios/Contracts/Sources/KlineTrainerContracts"
    / "TrainingEngine/TrainingSessionCoordinator.swift"
)
MODELS_SWIFT = REPO_ROOT / "ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift"
CACHE_MGMT_SWIFT = (
    REPO_ROOT / "ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementService.swift"
)
QMT_PILOT_DB = REPO_ROOT / "backend/qmt_pilot_db.py"

EXPECTED_CONTRACT_VERSION = "1.20"
_LEGACY_SLICE1_TRANSITION_NOTE = "⚠️ 2026-09 切片一起：产物已第 2 代、**App 侧仍为 1**，直到切片二落地"
_C1_TRANSITION_NOTE = (
    "⚠️ 2026-12 轨道 C C1 起：产物已第 3 代（1m 原子轴 / 9 周期），"
    "按并行隔离协议暂不触发矩阵中「联动顶层 CONTRACT_VERSION」规则 —— "
    "**App 侧仍为 2 且 `CONTRACT_VERSION` 保持 `\"1.18\"`**，"
    "直到轨道 A `A3（v3-iOS）` 落地后统一收敛为 `3` 与 `\"1.19\"`。"
)
_CONVERGED_V3_MATRIX_NOTE = 'APP_SCHEMA=0012_v1.19_trainingset_clock;M0.3=1.6'

_SCOPE_FILES = [MODULES, PLAN15]
_SCOPE_DIRS = [
    REPO_ROOT / "docs" / "governance",
    REPO_ROOT / "backend",
    REPO_ROOT / "docs" / "runbooks",
    REPO_ROOT / "scripts",
    REPO_ROOT / "tests",
    REPO_ROOT / ".github",
    REPO_ROOT / "ios",
]
_SCOPE_SUFFIXES = {".md", ".py", ".sql", ".sh", ".yml", ".yaml", ".swift"}
_SKIP_DIR_PARTS = {"__pycache__", ".build", "DerivedData", ".swiftpm"}

_STRICT_RE = re.compile(r"严格递增|strictly\s+increasing", re.IGNORECASE)
_GLOBAL_TOKEN_RE = re.compile(r"(?:global_index|end_global_index|globalIndex|endGlobalIndex)")
_ATOMIC_V3_RE = re.compile(r"(?<![A-Za-z0-9_])\.?(?:1m|m1)(?![A-Za-z0-9_])")
_ATOMIC_V2_RE = re.compile(r"(?<![A-Za-z0-9_])\.?(?:3m|m3)(?![A-Za-z0-9_])")
_V2_CONTEXT_RE = re.compile(
    r"(?:(?<![A-Za-z0-9_])v2(?![A-Za-z0-9_])|切片二|升至\s*`?2`?|历史\s*v2)",
    re.IGNORECASE,
)
_V3_CONTEXT_RE = re.compile(r"(?<![A-Za-z0-9_])v3(?![A-Za-z0-9_])", re.IGNORECASE)
_NON_ATOMIC_PERIOD_RE = re.compile(
    r"(?<![A-Za-z0-9_])(?:\.?(?:5m|15m|30m|60m|m5|m15|m30|m60|daily|weekly|monthly)|5分钟|15分钟|30分钟|60分钟|日线|周线|月线)(?![A-Za-z0-9_])",
    re.IGNORECASE,
)
_FORBIDDEN_ALL_QUANTIFIER_RE = re.compile(
    r"全周期|所有周期|各周期|每个周期|\ball\s+periods?\b|\bevery\s+period\b|\beach\s+period\b|\bper[- ]period\b",
    re.IGNORECASE,
)
_OTHER_PERIODS_RE = re.compile(r"其它周期|其他周期|\bother\s+periods?\b", re.IGNORECASE)
_ALLOW_REPEAT_RE = re.compile(r"允许重复|允许并列")
_INCLUSIVE_ATOMIC_RE = re.compile(
    r"including\s+\.?(?:1m|m1|3m|m3)|含\s*\.?(?:1m|m1|3m|m3)", re.IGNORECASE
)
_COMMENT_PREFIX_RE = re.compile(r"^\s*(?:///?|#|\*|/\*)")
_COMMENT_STRIP_RE = re.compile(r"^\s*(?:///?|#|\*|/\*|\*/)\s?")
_BULLET_COMMENT_RE = re.compile(r"^\s*(?:///?|#|\*)\s*[-*]\s")
_EMPTY_COMMENT_RE = re.compile(r"^\s*(?:///?|#|\*|/\*|\*/)\s*$")
_SENTENCE_SPLIT_RE = re.compile(
    r"(?<=[。！？])"
    r"|(?<=[!?])(?=\s|$)"
    r"|(?<=\.)(?<![A-Za-z]\.[A-Za-z]\.)(?<!\betc\.)(?<!\bvs\.)(?=\s+[A-Z0-9`\u4e00-\u9fff]|\s*$)"
)

_SELF = Path(__file__).resolve()


def _iter_scope_files() -> list[Path]:
    files = list(_SCOPE_FILES)
    for d in _SCOPE_DIRS:
        if not d.exists():
            continue
        for p in d.rglob("*"):
            if any(part in _SKIP_DIR_PARTS for part in p.parts):
                continue
            if p.is_file() and p.suffix in _SCOPE_SUFFIXES and p.resolve() != _SELF:
                files.append(p)
    return sorted(set(files))


def _has_valid_atomic_scope(stmt: str) -> bool:
    has_v3 = bool(_ATOMIC_V3_RE.search(stmt))
    has_v2 = bool(_ATOMIC_V2_RE.search(stmt))
    if has_v2:
        if has_v3 or _V3_CONTEXT_RE.search(stmt):
            return False
        return bool(_V2_CONTEXT_RE.search(stmt))
    return has_v3


def _is_offending_statement(stmt: str) -> bool:
    """按单条语句判定是否违背分流约束（禁止同一注释块尾部合法语句掩盖前句，禁止裸 3m 或总量词混用）。"""
    if not _STRICT_RE.search(stmt) or not _GLOBAL_TOKEN_RE.search(stmt):
        return False
    if (
        _FORBIDDEN_ALL_QUANTIFIER_RE.search(stmt)
        or _NON_ATOMIC_PERIOD_RE.search(stmt)
        or _INCLUSIVE_ATOMIC_RE.search(stmt)
    ):
        return True
    if _OTHER_PERIODS_RE.search(stmt):
        return not (_ALLOW_REPEAT_RE.search(stmt) and _has_valid_atomic_scope(stmt))
    return not _has_valid_atomic_scope(stmt)


def _find_old_wording_offenders_in_lines(rel: str, lines: list[str]) -> list[str]:
    """检测中英双语「全周期严格递增」旧表述（合并连续注释块后再按句判定）。"""
    items: list[tuple[int, str]] = []
    i = 0
    n = len(lines)
    while i < n:
        line = lines[i]
        if _COMMENT_PREFIX_RE.match(line) and not _EMPTY_COMMENT_RE.match(line):
            start = i
            parts = [_COMMENT_STRIP_RE.sub("", line).strip()]
            i += 1
            while (
                i < n
                and _COMMENT_PREFIX_RE.match(lines[i])
                and not _EMPTY_COMMENT_RE.match(lines[i])
                and not _BULLET_COMMENT_RE.match(lines[i])
            ):
                parts.append(_COMMENT_STRIP_RE.sub("", lines[i]).strip())
                i += 1
            items.append((start, re.sub(r"\s+", " ", " ".join(parts)).strip()))
        else:
            items.append((i, line))
            i += 1

    offenders: list[str] = []
    for line_idx, text in items:
        for stmt in _SENTENCE_SPLIT_RE.split(text):
            stmt = stmt.strip()
            if stmt and _is_offending_statement(stmt):
                offenders.append(f"{rel}:{line_idx + 1}: {stmt[:120]}")
                break
    return offenders


def _scan_scope_old_wording(paths: Iterable[Path]) -> list[str]:
    offenders: list[str] = []
    for p in paths:
        try:
            text = p.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        rel = p.relative_to(REPO_ROOT).as_posix()
        offenders.extend(_find_old_wording_offenders_in_lines(rel, text.splitlines()))
    return offenders


def test_old_all_periods_strictly_increasing_wording_is_gone():
    """守卫①：全仓（含 ios/）不得再出现中英双语「全周期严格递增」旧表述。"""
    offenders = _scan_scope_old_wording(_iter_scope_files())
    assert not offenders, (
        "作用域内仍有「全周期严格递增」旧表述（中/英或 Swift 注释）：\n"
        + "\n".join(offenders)
    )


def test_old_wording_guard_self_test():
    """守卫① 自检：正反两向样本钉死中英双语、跨注释行及合法白名单。"""
    bad_samples = [
        ("zh.md", ["全周期 end_global_index 严格递增"]),
        ("zh_mixed.md", ["3m 与日线 end_global_index 严格递增"]),
        ("zh_mixed_5m.md", ["5m end_global_index 严格递增"]),
        ("zh_inclusive.md", ["含 3m 的 end_global_index 严格递增"]),
        ("en.swift", ["// per-period strictly increasing endGlobalIndex"]),
        ("mixed_periods.swift", ["// endGlobalIndex is strictly increasing for .m3 and .daily"]),
        ("all_periods_m3.swift", ["// all periods (e.g. .m3) have strictly increasing endGlobalIndex"]),
        ("inclusive_m3.swift", ["// endGlobalIndex is strictly increasing, including .m3"]),
        ("multiline.swift", ["// Verify per-period strictly increasing", "// endGlobalIndex values on load."]),
        ("wrapped_bullet_head.swift", ["/// - All periods (e.g. .m3) have strictly increasing", "///   endGlobalIndex values."]),
        ("wrapped_bullet_tail.swift", ["/// - All periods (e.g. .m3) require", "///   endGlobalIndex to be strictly increasing."]),
        ("wrapped3_bullet_head.swift", ["/// - All periods require strictly increasing", "///   values for the coverage index", "///   (`endGlobalIndex`)."]),
        ("wrapped3_bullet_tail.swift", ["/// - All periods require (`endGlobalIndex`)", "///   values for the coverage index", "///   to be strictly increasing."]),
        ("masking_block.swift", [
            "/// All periods require strictly increasing endGlobalIndex.",
            "/// The reader checks this on load.",
            "/// 3m end_global_index 严格递增；其它周期允许重复。",
        ]),
        ("split_strictly_increasing.swift", [
            "/// - All periods require strictly",
            "///   increasing endGlobalIndex values.",
        ]),
        ("swift_ident.swift", ["// endGlobalIndex 必须严格递增"]),
        ("eg_backtick_m3.swift", ["/// All periods (e.g. `.m3`) require strictly increasing endGlobalIndex."]),
        ("ascii_bang_masking.swift", ["/// All periods require strictly increasing endGlobalIndex! 3m end_global_index 严格递增；其它周期允许重复。"]),
        ("ascii_question_masking.swift", ["/// All periods require strictly increasing endGlobalIndex? 3m end_global_index 严格递增；其它周期允许重复。"]),
        ("backtick_m3_sentence_masking.swift", ["/// endGlobalIndex is strictly increasing. `.m3` endGlobalIndex is strictly increasing."]),
        ("bare_m3_only.swift", ["// 仅 .m3 轴要求 globalIndex/endGlobalIndex 严格递增"]),
        ("bare_m3_other_repeat.md", ["3m end_global_index 严格递增；其它周期允许重复"]),
        ("all_periods_with_other_repeat.md", ["全周期 end_global_index 严格递增；其它周期允许重复"]),
        ("non_atomic_with_other_repeat.md", ["1m 与 5m end_global_index 严格递增；其它周期允许重复"]),
        ("v3_mixed_1m_3m_other_repeat.md", ["v3: 1m 与 3m end_global_index 严格递增；其它周期允许重复"]),
        ("mixed_1m_3m_plain.swift", ["// 1m 与 3m globalIndex 严格递增"]),
        ("v3_scoped_m3.md", ["v3 下 3m end_global_index 严格递增；其它周期允许重复"]),
        ("v2_v3_zh_adjacent_m3.md", ["v2/v3下 3m end_global_index 严格递增；其它周期允许重复"]),
        ("v3_zh_adjacent_m3.md", ["v3下 3m end_global_index 严格递增；其它周期允许重复"]),
    ]
    for rel, lines in bad_samples:
        hits = _find_old_wording_offenders_in_lines(rel, lines)
        assert hits, f"守卫①自检漏报旧表述: {rel} -> {lines}"

    good_samples = [
        ("1m_only.py", ["// 仅 1m 轴要求 global_index 严格递增"]),
        ("v2_m3_only.swift", ["// 仅 v2 .m3 轴要求 globalIndex/endGlobalIndex 严格递增"]),
        ("datetime.swift", ["// 全部周期要求 datetime 严格递增"]),
        ("ticket.md", ["`ticket_index` 列严格递增"]),
        ("linewidth.swift", ["// 粗细 1…5 的墨量严格递增"]),
        ("rewritten.md", ["1m global_index 严格递增；其它周期允许重复"]),
    ]
    for rel, lines in good_samples:
        hits = _find_old_wording_offenders_in_lines(rel, lines)
        assert not hits, f"守卫①自检误报合法文本: {rel} -> {hits}"


def test_rewritten_clauses_are_present_in_both_root_authorities():
    """守卫①正向对照：modules 与 plan 1.5 都保留唯一 1 条改写后的 R03/Index 表述。"""
    for path in (MODULES, PLAN15):
        text = path.read_text(encoding="utf-8")
        hits = [
            l for l in text.splitlines()
            if "global_index" in l and "其它周期" in l and "允许重复" in l
        ]
        assert len(hits) == 1, (
            f"{path.name} 应恰好有 1 行改写后的 Index 预计算表述，实测 {len(hits)} 行"
        )


def _parse_markdown_matrix(text: str) -> dict[str, str]:
    rows: dict[str, str] = {}
    seen_divider = False
    for raw in text.splitlines():
        line = raw.strip()
        if not (line.startswith("|") and line.endswith("|")):
            continue
        cells = [c.strip() for c in line.strip("|").split("|")]
        if len(cells) < 2 or not cells[1]:
            continue
        if all(ch in "-:" for ch in cells[1]):
            seen_divider = True
            continue
        if not seen_divider:
            continue
        dim = cells[0].replace("（v1.4 改版本）", "")
        rows[dim] = cells[1]
    return rows


def _extract_swift_method(text: str, signature_prefix: str) -> str:
    idx = text.find(signature_prefix)
    assert idx != -1, f"缺少 Swift 方法签名: {signature_prefix}"
    brace_start = text.find("{", idx)
    assert brace_start != -1, f"方法缺少左花括号: {signature_prefix}"
    depth = 0
    for pos in range(brace_start, len(text)):
        ch = text[pos]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return text[idx : pos + 1]
    raise AssertionError(f"方法花括号未闭合: {signature_prefix}")


def _check_frozen_docs_v3_converged(modules_text: str, m01_text: str, ddl_version: str) -> None:
    lines = modules_text.splitlines()
    # modules 含 1 处 PRAGMA user_version=`3` 矩阵行 + 2 处 App 收敛 `TRAINING_SET_SCHEMA_VERSION = 3` 引用
    value_shapes = (r"\|\s*`3`\s*\|", r"TRAINING_SET_SCHEMA_VERSION\s*=\s*3\b")
    targets = [
        l for l in lines
        if ("PRAGMA user_version" in l or "TRAINING_SET_SCHEMA_VERSION" in l)
        and any(re.search(s, l) for s in value_shapes)
    ]
    assert len(targets) == 3, f"modules 应恰好 3 处 v3 收敛版本引用，实测 {len(targets)}"
    assert _LEGACY_SLICE1_TRANSITION_NOTE not in modules_text, "modules 仍残留旧切片一过渡态标注"
    assert "App 侧仍为 1" not in modules_text, "modules 仍残留旧「App 侧仍为 1」陈述"
    assert _C1_TRANSITION_NOTE not in modules_text, "modules 仍残留 C1 过渡态标注（应随 C1.5 收敛退役）"
    assert 'CONTRACT_VERSION = "1.20"' in modules_text, "modules 缺少 CONTRACT_VERSION = \"1.20\" 收敛声明"

    expected_matrix = {
        "`CONTRACT_VERSION`（顶层标识）": f'`"{EXPECTED_CONTRACT_VERSION}"`',
        "PostgreSQL schema（`schema.sql` migration id）": "`0007_multi_tenant_user_training_sets`",
        "训练组 SQLite `PRAGMA user_version`": f"`{ddl_version}`",
        "app.sqlite GRDB migration": "`0012_v1.19_trainingset_clock`",
        "Swift 模型版本（`M0.3`）": "`1.6`",
        "`P2 journal states` enum": "`v2`",
    }

    if "v1.4 矩阵如下：" in modules_text and "#### Migration Rollback 规则" in modules_text:
        modules_section = modules_text.split("v1.4 矩阵如下：", 1)[1].split("#### Migration Rollback 规则", 1)[0]
    else:
        modules_section = modules_text
    modules_matrix = _parse_markdown_matrix(modules_section)
    assert modules_matrix == expected_matrix, f"modules 版本矩阵未全量收敛: {modules_matrix}"

    m01_section = m01_text
    if "## CONTRACT_VERSION 矩阵" in m01_text and "**存储表位 速查**" in m01_text:
        m01_section = m01_text.split("## CONTRACT_VERSION 矩阵", 1)[1].split("**存储表位 速查**", 1)[0]
    m01_matrix = _parse_markdown_matrix(m01_section)
    assert m01_matrix == expected_matrix, f"m01 版本矩阵未全量收敛: {m01_matrix}"
    assert _LEGACY_SLICE1_TRANSITION_NOTE not in m01_text, "m01 仍残留旧切片一过渡态标注"
    assert "App 侧仍为 1" not in m01_text, "m01 仍残留「App 侧仍为 1」"
    m01_table_lines = [l for l in m01_section.splitlines() if l.strip().startswith("|")]
    assert all(_C1_TRANSITION_NOTE not in l for l in m01_table_lines), (
        "m01 训练组矩阵行仍残留 C1 过渡态标注"
    )


def _check_backend_generation_three(ddl_text: str, gen_text: str) -> str:
    m = re.search(r"^PRAGMA user_version = (\d+);", ddl_text, re.M)
    assert m and m.group(1) == "3", "DDL 缺少可执行 PRAGMA user_version = 3;"
    assert re.search(r"^SCHEMA_VERSION = 3\b", gen_text, re.M), "generate_training_sets.py 缺少 SCHEMA_VERSION = 3"
    assert re.search(r"^PRAGMA user_version = 3;", gen_text, re.M), "generate_training_sets.py 缺少可执行 PRAGMA user_version = 3;"
    for stale_ver in ("1", "2"):
        assert not re.search(rf"^PRAGMA user_version = {stale_ver};", gen_text, re.M), (
            f"generate_training_sets.py 仍含可执行 PRAGMA user_version = {stale_ver};"
        )
    return m.group(1)


def _check_app_v3_converged(
    runner_text: str, coordinator_text: str, cache_mgmt_text: str
) -> None:
    assert re.search(r"^public let TRAINING_SET_SCHEMA_VERSION = 3\b", runner_text, re.M), (
        "C1.5 收敛后 DownloadAcceptanceRunner 的 TRAINING_SET_SCHEMA_VERSION 必须为 3"
    )
    assert re.search(
        r"^public let SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS: Set<Int> = \[2,\s*3\]",
        runner_text,
        re.M,
    ), "DownloadAcceptanceRunner 必须声明 SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS = [2, 3]"

    run_body = _extract_swift_method(runner_text, "public func run(")
    assert "openAndVerifyForLease(sqliteURL: sqliteURL, meta: meta)" in run_body, (
        "DownloadAcceptanceRunner.run 必须走 openAndVerifyForLease(sqliteURL:meta:) 绑定 lease 版本"
    )
    assert "dbFactory.openAndVerify(" not in run_body, (
        "DownloadAcceptanceRunner.run 不得绕过 openAndVerifyForLease 直调 dbFactory.openAndVerify"
    )

    verify_body = _extract_swift_method(runner_text, "func verifyDatabaseAndData(")
    assert "openAndVerifyForLease(sqliteURL: sqliteURL, meta: meta)" in verify_body, (
        "DownloadAcceptanceRunner.verifyDatabaseAndData 必须走 openAndVerifyForLease(sqliteURL:meta:)"
    )

    lease_verify_body = _extract_swift_method(runner_text, "private func openAndVerifyForLease(")
    assert "SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(meta.schemaVersion)" in lease_verify_body, (
        "openAndVerifyForLease 必须检查 SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(meta.schemaVersion)"
    )
    assert "expectedSchemaVersion: meta.schemaVersion" in lease_verify_body, (
        "openAndVerifyForLease 必须传入 expectedSchemaVersion: meta.schemaVersion"
    )
    assert "reader.schemaVersion == meta.schemaVersion" in lease_verify_body, (
        "openAndVerifyForLease 必须校验 reader.schemaVersion == meta.schemaVersion"
    )

    assert "supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS" in coordinator_text, (
        "TrainingSessionCoordinator 必须引用 SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS"
    )
    assert "expectedSchemaVersion: 1" not in coordinator_text, (
        "TrainingSessionCoordinator 仍残留写死的 expectedSchemaVersion: 1"
    )

    assert "supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS" in cache_mgmt_text, (
        "CacheManagementService 必须引用 SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS 兼容检验 v2/v3 缓存"
    )
    assert not re.search(
        r"expectedSchemaVersion:\s*(?:TRAINING_SET_SCHEMA_VERSION|1|2)\b",
        cache_mgmt_text,
    ), "CacheManagementService 不得硬编码单一 expectedSchemaVersion"


def test_c1_5_converged_schema_version_state():
    """守卫②：后端生产第 3 代、冻结文档收敛至 v3/1.20、App 侧升至 3 并兼容 [2, 3]。"""
    ddl_ver = _check_backend_generation_three(
        TRAINING_SET_DDL.read_text(encoding="utf-8"),
        GENERATE_TRAINING_SETS.read_text(encoding="utf-8"),
    )
    _check_frozen_docs_v3_converged(
        MODULES.read_text(encoding="utf-8"),
        M01.read_text(encoding="utf-8"),
        ddl_ver,
    )
    _check_app_v3_converged(
        RUNNER_SWIFT.read_text(encoding="utf-8"),
        COORDINATOR_SWIFT.read_text(encoding="utf-8"),
        CACHE_MGMT_SWIFT.read_text(encoding="utf-8"),
    )


def test_tri_party_guard_self_test():
    """守卫② 自检：对照通过基线、再单点独立变异（后端/modules/m01/App 各路径互不依赖）必须准确拦截。"""
    import pytest

    valid_ddl = "PRAGMA user_version = 3;\n"
    valid_gen = "SCHEMA_VERSION = 3\nPRAGMA user_version = 3;\n"
    matrix_rows = (
        "| 维度 | 当前版本 | 条件 |\n"
        "|---|---|---|\n"
        '| `CONTRACT_VERSION`（顶层标识） | `"1.20"` | ok |\n'
        "| PostgreSQL schema（`schema.sql` migration id） | `0007_multi_tenant_user_training_sets` | ok |\n"
        "| 训练组 SQLite `PRAGMA user_version` | `3` | ok |\n"
        "| app.sqlite GRDB migration | `0012_v1.19_trainingset_clock` | ok |\n"
        "| Swift 模型版本（`M0.3`） | `1.6` | ok |\n"
        "| `P2 journal states` enum | `v2` | ok |\n"
    )
    valid_modules = (
        "v1.4 矩阵如下：\n"
        + matrix_rows
        + "#### Migration Rollback 规则\n"
        "expectedSchemaVersion (TRAINING_SET_SCHEMA_VERSION = 3)\n"
        '`TRAINING_SET_SCHEMA_VERSION = 3` / `CONTRACT_VERSION = "1.20"`\n'
    )
    valid_m01 = (
        "## CONTRACT_VERSION 矩阵\n"
        + matrix_rows
        + "**存储表位 速查**\n"
    )
    valid_runner = (
        "public let TRAINING_SET_SCHEMA_VERSION = 3\n"
        "public let SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS: Set<Int> = [2, 3]\n"
        "public func run(meta: TrainingSetMetaItem) async -> AcceptanceResult {\n"
        "    let reader = try openAndVerifyForLease(sqliteURL: sqliteURL, meta: meta)\n"
        "    return .rejected(.internalError(module: \"x\", detail: \"x\"))\n"
        "}\n"
        "func verifyDatabaseAndData(sqliteURL: URL, meta: TrainingSetMetaItem, leaseId: String) throws {\n"
        "    let reader = try openAndVerifyForLease(sqliteURL: sqliteURL, meta: meta)\n"
        "    reader.close()\n"
        "}\n"
        "private func openAndVerifyForLease(sqliteURL: URL, meta: TrainingSetMetaItem) throws -> TrainingSetReader {\n"
        "    guard SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(meta.schemaVersion) else { throw AppError.trainingSet(.versionMismatch(expected: 3, got: meta.schemaVersion)) }\n"
        "    let reader = try dbFactory.openAndVerify(file: sqliteURL, expectedSchemaVersion: meta.schemaVersion)\n"
        "    guard reader.schemaVersion == meta.schemaVersion else { throw AppError.trainingSet(.versionMismatch(expected: meta.schemaVersion, got: reader.schemaVersion)) }\n"
        "    return reader\n"
        "}\n"
    )
    valid_coord = "supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS"
    valid_cache_mgmt = "supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS"

    # 正向对照：基线全部独立通过
    assert _check_backend_generation_three(valid_ddl, valid_gen) == "3"
    _check_frozen_docs_v3_converged(valid_modules, valid_m01, "3")
    _check_app_v3_converged(valid_runner, valid_coord, valid_cache_mgmt)

    # 变异 ①：后端残留 PRAGMA user_version = 2; 或 1;
    for stale in ("1", "2"):
        with pytest.raises(AssertionError, match=rf"PRAGMA user_version = {stale};"):
            _check_backend_generation_three(
                valid_ddl,
                valid_gen + f"PRAGMA user_version = {stale};\n",
            )
    # 变异 ②：modules 矩阵仍停留在旧 PG migration / M0.3
    with pytest.raises(AssertionError, match=r"modules 版本矩阵"):
        _check_frozen_docs_v3_converged(
            valid_modules.replace("0007_multi_tenant_user_training_sets", "0003_v1.3"),
            valid_m01,
            "3",
        )
    # 变异 ③：m01 矩阵行未更新 0012 / 1.6
    with pytest.raises(AssertionError, match=r"m01 版本矩阵"):
        _check_frozen_docs_v3_converged(
            valid_modules,
            valid_m01.replace("0012_v1.19_trainingset_clock", "0011_v1.18_training_epochs"),
            "3",
        )
    # 变异 ④：App Runner 仍停留在 TRAINING_SET_SCHEMA_VERSION = 2
    with pytest.raises(AssertionError, match=r"TRAINING_SET_SCHEMA_VERSION 必须为 3"):
        _check_app_v3_converged(
            valid_runner.replace("TRAINING_SET_SCHEMA_VERSION = 3", "TRAINING_SET_SCHEMA_VERSION = 2"),
            valid_coord,
            valid_cache_mgmt,
        )
    # 变异 ⑤：Runner run() 与 verifyDatabaseAndData() 各自绕开 openAndVerifyForLease
    with pytest.raises(AssertionError, match=r"DownloadAcceptanceRunner\.run"):
        _check_app_v3_converged(
            valid_runner.replace(
                "public func run(meta: TrainingSetMetaItem) async -> AcceptanceResult {\n"
                "    let reader = try openAndVerifyForLease(sqliteURL: sqliteURL, meta: meta)",
                "public func run(meta: TrainingSetMetaItem) async -> AcceptanceResult {\n"
                "    let reader = try dbFactory.openAndVerify(file: sqliteURL, expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION)",
            ),
            valid_coord,
            valid_cache_mgmt,
        )
    with pytest.raises(AssertionError, match=r"DownloadAcceptanceRunner\.verifyDatabaseAndData"):
        _check_app_v3_converged(
            valid_runner.replace(
                "func verifyDatabaseAndData(sqliteURL: URL, meta: TrainingSetMetaItem, leaseId: String) throws {\n"
                "    let reader = try openAndVerifyForLease(sqliteURL: sqliteURL, meta: meta)",
                "func verifyDatabaseAndData(sqliteURL: URL, meta: TrainingSetMetaItem, leaseId: String) throws {\n"
                "    let reader = try dbFactory.openAndVerify(file: sqliteURL, expectedSchemaVersion: 2)",
            ),
            valid_coord,
            valid_cache_mgmt,
        )
    # 变异 ⑥：openAndVerifyForLease 丢失 reader.schemaVersion == meta.schemaVersion 绑定
    with pytest.raises(AssertionError, match=r"reader\.schemaVersion == meta\.schemaVersion"):
        _check_app_v3_converged(
            valid_runner.replace("reader.schemaVersion == meta.schemaVersion", "reader.schemaVersion >= 2"),
            valid_coord,
            valid_cache_mgmt,
        )
    # 变异 ⑦：Coordinator 丢弃 SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS
    with pytest.raises(AssertionError, match=r"TrainingSessionCoordinator"):
        _check_app_v3_converged(valid_runner, "expectedSchemaVersion: 2", valid_cache_mgmt)
    # 变异 ⑧：CacheManagementService 退化为单一代次 expectedSchemaVersion
    with pytest.raises(AssertionError, match=r"CacheManagementService"):
        _check_app_v3_converged(
            valid_runner,
            valid_coord,
            "expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION",
        )


def test_cross_language_contract_version_converged():
    """守卫③：Swift Models / 后端 qmt_pilot_db / M01 矩阵 顶层 CONTRACT_VERSION 三方同为 1.20。"""
    models_text = MODELS_SWIFT.read_text(encoding="utf-8")
    m_swift = re.search(r'^public let CONTRACT_VERSION = "([^"]+)"', models_text, re.M)
    assert m_swift, "Models.swift 找不到 CONTRACT_VERSION"
    swift_ver = m_swift.group(1)

    pilot_text = QMT_PILOT_DB.read_text(encoding="utf-8")
    m_py = re.search(r'^CONTRACT_VERSION = "([^"]+)"', pilot_text, re.M)
    assert m_py, "qmt_pilot_db.py 找不到 CONTRACT_VERSION"
    py_ver = m_py.group(1)

    m01_text = M01.read_text(encoding="utf-8")
    rows = [
        l for l in m01_text.splitlines()
        if l.startswith("|") and "`CONTRACT_VERSION`（顶层标识）" in l
    ]
    assert len(rows) == 1
    cells = [c.strip() for c in rows[0].strip("|").split("|")]
    m01_ver = cells[1].strip('`"')

    assert swift_ver == py_ver == m01_ver == EXPECTED_CONTRACT_VERSION, (
        f"CONTRACT_VERSION 三方不一致或未收敛至 {EXPECTED_CONTRACT_VERSION}: "
        f"Swift={swift_ver}, Python={py_ver}, M01={m01_ver}"
    )
