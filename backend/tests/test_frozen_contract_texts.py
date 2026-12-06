# backend/tests/test_frozen_contract_texts.py
"""冻结契约与 C1.5 双端收敛态机械守卫（后端 v3 + iOS v3/9周期/v2兼容 + CONTRACT_VERSION="1.19"）。

守卫内容：
1. 全仓（含 `ios/**/*.swift`、`backend/`、`docs/governance/`、`docs/runbooks/`、
   `scripts/`、`tests/`、`.github/`、`kline_trainer_modules_v1.4.md`、
   `kline_trainer_plan_v1.5.md`）禁止出现未分流的「全周期严格递增」旧表述（中英双语 + Swift/SQL 标识符）。
2. C1.5 双端收敛态版本约束：后端生产侧（DDL + `generate_training_sets.py`）收敛为 `3` 且无 v1/v2 残留、
   App 侧（`DownloadAcceptanceRunner` + `TrainingSessionCoordinator`）升级至 `TRAINING_SET_SCHEMA_VERSION = 3`
   并支持 `[2, 3]` 双版本、冻结治理文档（`m01` + `modules`）同步登记 `3` / `"1.19"` / `0012` / `M0.3=1.6`；
   顶层 `CONTRACT_VERSION` 三方一致为 `"1.19"`。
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
QMT_PILOT_DB = REPO_ROOT / "backend/qmt_pilot_db.py"

EXPECTED_CONTRACT_VERSION = "1.19"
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
_ATOMIC_SCOPE_RE = re.compile(r"(?<![A-Za-z0-9_])\.?(?:1m|m1|3m|m3)(?![A-Za-z0-9_])")
_NON_ATOMIC_PERIOD_RE = re.compile(
    r"(?<![A-Za-z0-9_])(?:\.?(?:5m|15m|30m|60m|m5|m15|m30|m60|daily|weekly|monthly)|5分钟|15分钟|30分钟|60分钟|日线|周线|月线)(?![A-Za-z0-9_])",
    re.IGNORECASE,
)
_ALL_PERIOD_RE = re.compile(
    r"全周期|所有周期|各周期|每个周期|其它周期|其他周期|\ball\s+periods?\b|\bevery\s+period\b|\beach\s+period\b|\bper[- ]period\b|\bother\s+periods?\b",
    re.IGNORECASE,
)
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


def _is_offending_statement(stmt: str) -> bool:
    """按单条语句判定是否违背分流约束（禁止同一注释块尾部合法语句掩盖前句）。"""
    if not _STRICT_RE.search(stmt) or not _GLOBAL_TOKEN_RE.search(stmt):
        return False
    # 合法新表述：明确点名「其它周期 + 允许重复/并列」
    if "其它周期" in stmt and ("允许重复" in stmt or "允许并列" in stmt):
        return False
    # 合法最小原子周期 (1m/3m) 专属约束（前提是不含非原子周期名、全周期量词或“含 .3m/1m”并列表述）
    if (
        _ATOMIC_SCOPE_RE.search(stmt)
        and not _NON_ATOMIC_PERIOD_RE.search(stmt)
        and not _ALL_PERIOD_RE.search(stmt)
        and not _INCLUSIVE_ATOMIC_RE.search(stmt)
    ):
        return False
    return True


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
    ]
    for rel, lines in bad_samples:
        hits = _find_old_wording_offenders_in_lines(rel, lines)
        assert hits, f"守卫①自检漏报旧表述: {rel} -> {lines}"

    good_samples = [
        ("1m_only.py", ["// 仅 1m 轴要求 global_index 严格递增"]),
        ("m3_only.swift", ["// 仅 .m3 轴要求 globalIndex/endGlobalIndex 严格递增"]),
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
    assert 'CONTRACT_VERSION = "1.19"' in modules_text, "modules 缺少 CONTRACT_VERSION = \"1.19\" 收敛声明"

    rows = [
        l for l in m01_text.splitlines()
        if l.startswith("|") and "训练组 SQLite `PRAGMA user_version`" in l
    ]
    assert len(rows) == 1, f"m01 训练组行应恰好 1 行，实测 {len(rows)}"
    cells = [c.strip() for c in rows[0].strip("|").split("|")]
    assert cells[1] == f"`{ddl_version}`", f"m01 矩阵写 {cells[1]} != DDL `{ddl_version}`"
    assert _LEGACY_SLICE1_TRANSITION_NOTE not in m01_text, "m01 仍残留旧切片一过渡态标注"
    assert "App 侧仍为 1" not in rows[0], "m01 矩阵行仍残留「App 侧仍为 1」"
    assert _C1_TRANSITION_NOTE not in rows[0], "m01 训练组矩阵行仍残留 C1 过渡态标注"
    assert "app.sqlite GRDB migration" in m01_text and "`0012_v1.19_trainingset_clock`" in m01_text, (
        "m01 缺少 0012_v1.19_trainingset_clock 矩阵行"
    )
    assert "Swift 模型版本（`M0.3`）" in m01_text and "`1.6`" in m01_text, (
        "m01 缺少 Swift M0.3=1.6 矩阵行"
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


def _check_app_v3_converged(runner_text: str, coordinator_text: str) -> None:
    assert re.search(r"^public let TRAINING_SET_SCHEMA_VERSION = 3\b", runner_text, re.M), (
        "C1.5 收敛后 DownloadAcceptanceRunner 的 TRAINING_SET_SCHEMA_VERSION 必须为 3"
    )
    assert re.search(
        r"^public let SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS: Set<Int> = \[2,\s*3\]",
        runner_text,
        re.M,
    ), "DownloadAcceptanceRunner 必须声明 SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS = [2, 3]"
    assert "supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS" in coordinator_text, (
        "TrainingSessionCoordinator 必须引用 SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS"
    )
    assert "expectedSchemaVersion: 1" not in coordinator_text, (
        "TrainingSessionCoordinator 仍残留写死的 expectedSchemaVersion: 1"
    )


def test_c1_5_converged_schema_version_state():
    """守卫②：后端生产第 3 代、冻结文档收敛至 v3/1.19、App 侧升至 3 并兼容 [2, 3]。"""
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
    )


def test_tri_party_guard_self_test():
    """守卫② 自检：对照通过基线、再单点独立变异（后端/modules/m01/App 四方互不依赖）必须准确拦截。"""
    import pytest

    valid_ddl = "PRAGMA user_version = 3;\n"
    valid_gen = "SCHEMA_VERSION = 3\nPRAGMA user_version = 3;\n"
    valid_modules = (
        "| 训练组 SQLite `PRAGMA user_version` | `3` | C1.5 converged |\n"
        "expectedSchemaVersion (TRAINING_SET_SCHEMA_VERSION = 3)\n"
        '`TRAINING_SET_SCHEMA_VERSION = 3` / `CONTRACT_VERSION = "1.19"`\n'
    )
    valid_m01 = (
        "| 训练组 SQLite `PRAGMA user_version` | `3` | ok |\n"
        "| app.sqlite GRDB migration | `0012_v1.19_trainingset_clock` | ok |\n"
        "| Swift 模型版本（`M0.3`） | `1.6` | ok |\n"
    )
    valid_runner = (
        "public let TRAINING_SET_SCHEMA_VERSION = 3\n"
        "public let SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS: Set<Int> = [2, 3]\n"
    )
    valid_coord = "supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS"

    # 正向对照：四方基线全部独立通过
    assert _check_backend_generation_three(valid_ddl, valid_gen) == "3"
    _check_frozen_docs_v3_converged(valid_modules, valid_m01, "3")
    _check_app_v3_converged(valid_runner, valid_coord)

    # 变异 ①：后端残留 PRAGMA user_version = 2; 或 1;
    for stale in ("1", "2"):
        with pytest.raises(AssertionError, match=rf"PRAGMA user_version = {stale};"):
            _check_backend_generation_three(
                valid_ddl,
                valid_gen + f"PRAGMA user_version = {stale};\n",
            )
    # 变异 ②：modules 残留旧值或 C1 过渡注
    with pytest.raises(AssertionError, match=r"modules"):
        _check_frozen_docs_v3_converged(
            valid_modules.replace('CONTRACT_VERSION = "1.19"', "no-ver"),
            valid_m01,
            "3",
        )
    # 变异 ③：m01 矩阵行未更新 0012 / 1.6
    with pytest.raises(AssertionError, match=r"m01"):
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
        )


def test_cross_language_contract_version_converged():
    """守卫③：Swift Models / 后端 qmt_pilot_db / M01 矩阵 顶层 CONTRACT_VERSION 三方同为 1.19。"""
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
