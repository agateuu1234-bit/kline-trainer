# 切片一 P4 片 2：R3 三份 SQL 生成器 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (or superpowers:subagent-driven-development) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 基于 P4 片 1 产出的 7 键清单 JSON，生成 P11 / P15 / P11b 三份训练组部署/更新/复位 SQL，并通过模板结构 diff 断言、基于 `pglast` 的 AST 深度校验与双副本逐字节一致性校验保证三份 SQL 语义与事务边界严格正确。

**Architecture:**
新建独立模块 `backend/generate_rebuild_sql.py` 与测试 `backend/tests/test_generate_rebuild_sql.py`，只读复用 `backend/rebuild_training_sets.py` 已合入的七元组校验器（`assert_seven_tuple_shape`、`assert_matches_pinned_targets`、`assert_write_target_is_safe`、`PINNED_TARGETS`、`LEGACY_SCHEMA_VERSION`、`RebuildMismatch`）与 `generate_training_sets.SCHEMA_VERSION`，绝不重复实现双份校验、也不调用 `read_legacy_rows` 解析旧 SQL。P11 与 P15 逐字沿用 `docs/runbooks/` 现有模板仅替换 `VALUES` 3 行并以行级 unified diff 锁定其余字符零变化；P11b 内嵌于生成器模块，照 P15 形状扩展为 `p11b_old_expected` 与 `p11b_new_expected` 双期望表，在同一排他锁事务内按旧七元组身份闸取主键 `id` 后仅 `UPDATE schema_version` 与 `content_hash` 两列并复核生命周期列未变。

**Tech Stack:** Python 3.11 · `pglast`（7.x，`requirements-test.txt` 锁定 `7.24`）· `pytest==8.4.2`（纯离线 AST 与文本 diff 校验，0 外部容器/数据库依赖，0 skip）。

**Spec & Handoff:**
- `docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md`（§3.4 R3 & R5、§4 变异 B41/B44/B45/B48/B58/B61/B62/B67/B68、§7 判据 4/12）
- `docs/superpowers/plans/2026-09-28-trainingset-p4-1-rebuild-tool.md`（「交接给片 2 / 片 3 的既定事实」1–6，含 7 键清单 JSON 结构）

---

## Global Constraints

1. **⛔ 严禁触碰生产环境**：不连飞牛 NAS、不启动 `qmt-trial`、不执行真实重建、不改 NAS 文件或生产库、不启回 `api` / `scheduler` / CLI、不写 `~/qmt_trial_out/`。
2. **⛔ 并行隔离禁区**：不得修改 `ios/**`、`backend/qmt_fetch.py`、`backend/qmt_manifest.py`、`backend/qmt_pool.py`、`backend/qmt_fsroot.py` 及对应测试、`docs/runbooks/2026-08-24-qmt-nas-expose.sh`。
3. **⛔ 不修改已合入 P4-1 代码与现有第 1 代模板**：不修改 `backend/rebuild_training_sets.py`；在真实重建（P4 片 3）之前，严禁覆写仓库内现有的 `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql` 与 `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`（生成器默认以 `--overwrite=False` 且禁止直接覆盖源模板路径）。
4. **⛔ 唯一旧值来源**：`backend/generate_rebuild_sql.py` 必须仅从 P4-1 产出的 7 键清单 JSON 读取 `old` 与 `new` 七元组，严禁导入或调用 `read_legacy_rows` 解析 P11 SQL。
5. **模板纪律与 P11b 形状**：
   - P11 / P15 必须逐字沿用现有模板，差异严格仅限 `VALUES` 那 3 行（6 行物理文本，每元组 2 行），原样保留 `\set ON_ERROR_STOP on`、`BEGIN`、`LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE`、全部 `DO $$ ... RAISE EXCEPTION`、双向 `EXCEPT ALL`、按主键取 `id`、`COMMIT`。
   - P11b 照 P15 形状（身份闸 → 按主键仅 `UPDATE` `content_hash` 与 `schema_version` 两列，不动 `status`/`lease_*` → 复核），包含 `p11b_old_expected` 与 `p11b_new_expected` 两张期望表；输出文件名固定为 `2026-08-24-qmt-nas-p11b-update-training-sets.sql`。
6. **禁止人工填写**：所有指纹与七元组一律从清单 JSON 渲染，并经 `pglast` AST 反解析回环断言与结构 diff 断言。
7. **依赖与 CI 口径**：不得引入 `backend/requirements-test.txt` 之外的依赖；全套 `backend` pytest 必须在 Linux CI 口径下 **0 failed, 0 skipped, 0 errored**。注意避免在 `.py` 中写出触发 `backend/tests/test_insert_schema_version_guard.py` 误报的非完整 `INSERT` 语句。

## Review Focus

1. **清单 7 键与新旧一致性异常**：缺键/多键、`source_counts_before != source_counts_after`、空 `determinism_verified_against`/`scratch_root`、`statements_issued <= 0`、`old` 误为第 2 代或 `new` 误为第 1 代、`old` 与 `new` 同一 `(stock_code, start_datetime)` 的 `content_hash` 未变化、行顺序乱序（必须在 Task 1 测实）。
2. **模板篡改与静默未更新（B48/B58）**：P11/P15 模板缺少或重复 `INSERT INTO p11_expected/p15_expected VALUES`、替换后 diff 落在 `VALUES` 之外的任意单行（包含注释/空白/DDL/事务语句）、或新值意外等于旧 `VALUES` 未变更（必须在 Task 2 测实）。
3. **P11b 事务与列更新越界（B41/B44/B45/B61/B62）**：缺少 `\set ON_ERROR_STOP on` 或置于 `BEGIN` 之后、拆分事务或缺少 `BEGIN`/`COMMIT`、缺少 `LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE`、`UPDATE` 触碰了 `status`/`lease_id`/`lease_expires_at`/`reserved_at` 或未按主键 `id` 更新、缺少双期望表双向 `EXCEPT ALL` 与生命周期四列防漂移校验（必须在 Task 3 & Task 4 测实）。
4. **写保护、防覆写与双副本防自比（B67）**：输出路径落入 `~/qmt_trial_out/` 或指向其的符号链接、默认模式下目标已存在或指向第 1 代模板文件、`--deploy-dir` 与 `--out-dir` 解析为同一目录导致逐字节比对恒真、缺失 P11b 或单字节差异（必须在 Task 5 & Task 6 测实）。
5. **SQL 字面量安全与既有守卫兼容**：清单中的 `stock_code`/`stock_name`/`file_path` 含单引号/换行/控制字符导致 SQL 注入或语法破坏被拒绝；且新增 `.py` 代码不触发 `test_insert_schema_version_guard.py` 报错（必须在 Task 2 & 全套验证中测实）。

## File Structure

| 文件 | 职责 | 动作 |
|---|---|---|
| `backend/generate_rebuild_sql.py` | R3 SQL 生成器：7 键清单校验与规范化、P11/P15 模板严格替换与 diff 断言、P11b 模板与渲染、`pglast` AST 深度校验、原子写盘与双副本逐字节比对、CLI 入口 | 新建（Task 1–6） |
| `backend/tests/test_generate_rebuild_sql.py` | R3 常驻测试套件：覆盖清单校验、模板替换与结构 diff、P11b 渲染、AST 校验（含 B41/B44/B45/B48/B58/B61/B62/B67/B68 定向测试）、写保护与双副本自比防护、CLI 端到端 | 新建（Task 1–6） |
| `docs/superpowers/plans/2026-12-01-trainingset-p4-2-sql-generator.md` | 本实施计划 + 评审与变异实证记录 | 新建 |

---

### Task 1: 7 键清单 JSON 加载与契约校验

**Files:**
- Create: `backend/generate_rebuild_sql.py`
- Test: `backend/tests/test_generate_rebuild_sql.py`

**Interfaces:**
- Consumes (`rebuild_training_sets.py` & `generate_training_sets.py`):
  - `LEGACY_SCHEMA_VERSION`, `PINNED_TARGETS`, `RebuildMismatch`, `assert_matches_pinned_targets`, `assert_seven_tuple_shape`
  - `SCHEMA_VERSION`
- Produces (`backend/generate_rebuild_sql.py`):
  - `P11_FILENAME = "2026-08-24-qmt-nas-p11-insert-training-sets.sql"`
  - `P15_FILENAME = "2026-08-24-qmt-nas-p15-reset-training-sets.sql"`
  - `P11B_FILENAME = "2026-08-24-qmt-nas-p11b-update-training-sets.sql"`
  - `GENERATED_SQL_FILENAMES = (P11_FILENAME, P15_FILENAME, P11B_FILENAME)`
  - `MANIFEST_REQUIRED_KEYS = frozenset({"new", "old", "source_counts_before", "source_counts_after", "determinism_verified_against", "statements_issued", "scratch_root"})`
  - `@dataclass(frozen=True) class RebuildManifest` with fields: `old_rows: tuple[dict, ...]`, `new_rows: tuple[dict, ...]`, `source_counts_before: dict`, `source_counts_after: dict`, `determinism_verified_against: str`, `statements_issued: int`, `scratch_root: str`
  - `def load_rebuild_manifest(manifest_path: Path | str) -> RebuildManifest`

- [ ] **Step 1: 写失败的测试**
  在 `backend/tests/test_generate_rebuild_sql.py` 构造合法 7 键清单构造器 `_make_valid_manifest_dict()`（按 `PINNED_TARGETS` 配对 `old` 为旧指纹、`new` 为确定性新 8 位小写 hex 指纹，`schema_version` 分别为 `LEGACY_SCHEMA_VERSION` 与 `SCHEMA_VERSION`），并写入以下测试：
  - `test_load_rebuild_manifest_accepts_valid_seven_key_json(tmp_path)`: 传入打乱顺序的 `old`/`new` 行，验证返回 `RebuildManifest` 且 `old_rows`/`new_rows` 均已按 `PINNED_TARGETS` 次序规范排序。
  - `test_load_rebuild_manifest_rejects_missing_or_extra_top_keys(tmp_path)`: 分别删掉任一键或增加额外键，断言抛 `RebuildMismatch` 且消息含 `"7 个键"` 或字段提示。
  - `test_load_rebuild_manifest_rejects_changed_source_counts_or_missing_determinism_proof(tmp_path)`: 测试 `source_counts_before != source_counts_after`、`determinism_verified_against == ""`、`statements_issued <= 0`、`scratch_root == ""`，均抛 `RebuildMismatch`。
  - `test_load_rebuild_manifest_rejects_wrong_generation_or_unchanged_hash(tmp_path)`: 测 `old` 的 `schema_version=2`、`new` 的 `schema_version=1`、同一目标 `new["content_hash"] == old["content_hash"]`、以及非法 JSON / 缺失文件，均抛 `RebuildMismatch`。
  - `test_generator_module_never_imports_or_calls_read_legacy_rows()`: 静态 AST 检查 `backend/generate_rebuild_sql.py` 不存在 `read_legacy_rows` 符号导入或调用（覆盖 B68 / 硬性禁区）。

- [ ] **Step 2: 运行确认 RED**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q`
  Expected: FAIL (`ModuleNotFoundError: No module named 'generate_rebuild_sql'`)。

- [ ] **Step 3: 最小实现**
  在 `backend/generate_rebuild_sql.py` 实现常量、`RebuildManifest` 与 `load_rebuild_manifest()`：
  1. 严格读取 UTF-8 JSON，捕 `(OSError, ValueError)` 转 `RebuildMismatch`。
  2. `set(data.keys()) != MANIFEST_REQUIRED_KEYS` 则抛 `RebuildMismatch`。
  3. 校验 `source_counts_before`/`source_counts_after` 均为非空 `dict` 且严格相等；`determinism_verified_against` 与 `scratch_root` 为非空 `str`；`statements_issued` 为非 `bool` 正整数。
  4. 调用 `assert_seven_tuple_shape(..., expect_schema_version=LEGACY_SCHEMA_VERSION)` + `assert_matches_pinned_targets(...)` 校验 `old`；调用 `assert_seven_tuple_shape(..., expect_schema_version=SCHEMA_VERSION)` + `assert_matches_pinned_targets(...)` 校验 `new`。
  5. 按 `(t.stock_code, t.start_datetime)` 在 `PINNED_TARGETS` 中的次序重排并生成不可变副本，同时校验每个目标的 `new["content_hash"] != old["content_hash"]`。

- [ ] **Step 4: 运行确认 GREEN**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q -rs`
  Expected: 全部 PASS, 0 skipped。

- [ ] **Step 5: 提交**
  `git add backend/generate_rebuild_sql.py backend/tests/test_generate_rebuild_sql.py && git commit -m "feat(p4-2): add 7-key manifest loader and contract checks"`

---

### Task 2: P11 / P15 严格模板 `VALUES` 替换与结构 diff 断言

**Files:**
- Modify: `backend/generate_rebuild_sql.py`
- Test: `backend/tests/test_generate_rebuild_sql.py`

**Interfaces:**
- Produces (`backend/generate_rebuild_sql.py`):
  - `def format_expected_values(rows: Sequence[dict]) -> list[str]`
  - `def replace_expected_values(template_text: str, *, table_name: str, rows: Sequence[dict], expected_template_rows: int = len(PINNED_TARGETS)) -> str`
  - `def assert_template_diff_only_in_values(template_text: str, rendered_text: str, *, table_names: Sequence[str], expected_old_rows: int | Sequence[int] = len(PINNED_TARGETS), expected_new_rows: int | Sequence[int] = len(PINNED_TARGETS)) -> None`
  - `def render_p11_sql(template_text: str, new_rows: Sequence[dict]) -> str`
  - `def render_p15_sql(template_text: str, new_rows: Sequence[dict]) -> str`

- [ ] **Step 1: 写失败的测试**
  在 `backend/tests/test_generate_rebuild_sql.py` 添加测试：
  - `test_format_expected_values_matches_p11_indentation_and_rejects_unsafe_literals()`: 验证格式与现有 P11/P15 `VALUES` 行缩进一致（每行 2 物理行，末行以 `;` 结尾），并验证含 `'`, `\n`, `\r`, `--`, `/*` 等非安全字符的 `stock_code`/`stock_name`/`file_path` 被拒绝并抛 `RebuildMismatch`。
  - `test_render_p11_and_p15_diff_only_in_expected_values(tmp_path)`: 读取真实模板 `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql` 与 `p15`，分别渲染后做 `difflib.unified_diff`，断言 diff 仅包含唯一 hunk 且增删行精确落在 `p11_expected` / `p15_expected` 的 6 行 `VALUES` 文本上，其余 101 / 131 行逐字节相同。
  - `test_assert_template_diff_only_in_values_rejects_non_values_edits_and_identical_output()`:
    - 变异1（非 `VALUES` 行修改，如删除 `\set ON_ERROR_STOP on` 或修改 `COMMIT` 或修改空白行）→ 抛 `RebuildMismatch`（理由含 `"VALUES 之外"` / `"结构 diff"`）。
    - 变异2（B58：渲染结果与模板完全相同、未替换新指纹）→ 抛 `RebuildMismatch`（理由含 `"未变化"`）。
    - 变异3（模板中 `INSERT INTO p11_expected VALUES` 缺失或出现两次）→ 抛 `RebuildMismatch`。

- [ ] **Step 2: 运行确认 RED**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q`
  Expected: FAIL (`AttributeError` / 未定义函数)。

- [ ] **Step 3: 最小实现**
  1. `format_expected_values(rows)`：严格校验 `stock_code`/`stock_name`/`file_path` 仅含安全 ASCII 字符（无单引号/反斜杠/控制字符/SQL 注释界定符），按现有 P11/P15 格式生成每元组两行文本：
     - 第 1 行：`    ('{stock_code}', '{stock_name}', {start_datetime}, {end_datetime}, {schema_version},`
     - 第 2 行：`     '{file_path}', '{content_hash}'){sep}`（中间元组 `,`，末元组 `;`）。
  2. `replace_expected_values(...)`：按行定位唯一 `INSERT INTO <table_name> VALUES` 行，再按分号结束定位现有 `VALUES` 块并验证其恰好含 `expected_template_rows` 个元组（通过括号配平/行尾 `;` 校验），仅替换该块内的物理行。
  3. `assert_template_diff_only_in_values(...)`：使用 `difflib.SequenceMatcher` 校验模板与渲染结果之间**恰好只有 `len(table_names)` 个 `replace` opcode**（P11/P15 为 1 个，P11b 为 2 个），且每个被替换区间精确对齐对应 `INSERT INTO <table_name> VALUES` 后的 `VALUES` 块（不包含 `INSERT INTO ... VALUES` 头部本身及任何前后行），且每个替换前后的内容必须不相等（拦住 B58）。
  4. `render_p11_sql` / `render_p15_sql` 组合替换与 diff 断言，任一不一致即抛 `RebuildMismatch`。

- [ ] **Step 4: 运行确认 GREEN**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q -rs`
  Expected: 全部 PASS, 0 skipped。

- [ ] **Step 5: 提交**
  `git add backend/generate_rebuild_sql.py backend/tests/test_generate_rebuild_sql.py && git commit -m "feat(p4-2): add P11/P15 VALUES replacement and structural diff guard"`

---

### Task 3: P11b 嵌入式模板设计与渲染

**Files:**
- Modify: `backend/generate_rebuild_sql.py`
- Test: `backend/tests/test_generate_rebuild_sql.py`

**Interfaces:**
- Produces (`backend/generate_rebuild_sql.py`):
  - `P11B_TEMPLATE: str`（内嵌标准 P11b SQL 模板，照 P15 形状）
  - `def render_p11b_sql(old_rows: Sequence[dict], new_rows: Sequence[dict]) -> str`

- [ ] **Step 1: 写失败的测试**
  在 `backend/tests/test_generate_rebuild_sql.py` 添加测试：
  - `test_render_p11b_sql_contains_dual_expected_tables_and_lifecycle_preservation()`: 验证 `render_p11b_sql(manifest.old_rows, manifest.new_rows)` 产物包含：
    - `\set ON_ERROR_STOP on`、`BEGIN;`、`LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;`、`COMMIT;`
    - `p11b_old_expected` 与 `p11b_new_expected` 两张 `ON COMMIT DROP` 临时表及各自 3 行期望值（`old_rows` 与 `new_rows`）
    - 两张期望表按不可变五元组 `(stock_code, stock_name, start_datetime, end_datetime, file_path)` 一一配对检查
    - 双向 `EXCEPT ALL` 旧身份闸 + `p11b_targets` 按旧完整七元组 `JOIN` 取主键 `id`（含 `prev_status`, `prev_lease_id`, `prev_lease_expires_at`, `prev_reserved_at`）
    - `UPDATE training_sets` 仅设置 `schema_version` 与 `content_hash` 并以 `WHERE t.id = x.id` 按主键更新
    - 更新后按 `p11b_new_expected` 双向 `EXCEPT ALL` 复核 + 生命周期四列与更新前快照逐行一致校验
  - `test_render_p11b_sql_rejects_mismatched_old_new_identities()`: 当 `old_rows` 与 `new_rows` 的 `(stock_code, start_datetime, end_datetime, file_path)` 无法一一对应或包含相同指纹时，抛 `RebuildMismatch`。
  - `test_render_p11b_sql_diff_only_in_dual_expected_values(monkeypatch)`: 修改 `P11B_TEMPLATE` 中两处 `VALUES` 之外的任意注释行再与真实渲染结果做 `assert_template_diff_only_in_values(..., table_names=("p11b_old_expected", "p11b_new_expected"))` → 抛 `RebuildMismatch`（覆盖 F2）。

- [ ] **Step 2: 运行确认 RED**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q`
  Expected: FAIL (`AttributeError: module 'generate_rebuild_sql' has no attribute 'render_p11b_sql'`)。

- [ ] **Step 3: 最小实现**
  在 `backend/generate_rebuild_sql.py` 定义 `P11B_TEMPLATE` 与 `render_p11b_sql(old_rows, new_rows)`：
  - `P11B_TEMPLATE` 照 P15 形状，结构严格为：
    1. `\set ON_ERROR_STOP on` → `BEGIN;` → `LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;`
    2. `CREATE TEMP TABLE p11b_old_expected (...) ON COMMIT DROP;` + `INSERT INTO p11b_old_expected VALUES`（占位行）
    3. `CREATE TEMP TABLE p11b_new_expected (...) ON COMMIT DROP;` + `INSERT INTO p11b_new_expected VALUES`（占位行）
    4. `CREATE TEMP TABLE p11b_targets (id integer, new_schema_version integer, new_content_hash char(8), prev_status varchar(10), prev_lease_id uuid, prev_lease_expires_at timestamptz, prev_reserved_at timestamptz) ON COMMIT DROP;`
    5. `DO $$` 前置与旧身份闸：校验两表各 `len(PINNED_TARGETS)`（即 3）行、按五元组一对一配对恰好 3 对、且每对 `schema_version` 由旧到新且 `content_hash` 有变化；随后校验 `training_sets` 共 3 行且与 `p11b_old_expected` 双向 `EXCEPT ALL` 为 0。
    6. `INSERT INTO p11b_targets (...) SELECT t.id, n.schema_version, n.content_hash, t.status, t.lease_id, t.lease_expires_at, t.reserved_at FROM training_sets t JOIN p11b_old_expected o ON ... JOIN p11b_new_expected n ON o.stock_code = n.stock_code AND o.stock_name = n.stock_name AND o.start_datetime = n.start_datetime AND o.end_datetime = n.end_datetime AND o.file_path = n.file_path;`
    7. `DO $$` 校验 `p11b_targets` 恰好 3 个互异 `id`。
    8. `UPDATE training_sets t SET schema_version = x.new_schema_version, content_hash = x.new_content_hash FROM p11b_targets x WHERE t.id = x.id;`
    9. `DO $$` 后置复核：校验 `training_sets` 共 3 行、与 `p11b_new_expected` 双向 `EXCEPT ALL` 为 0、且每行 `(status, lease_id, lease_expires_at, reserved_at)` 与 `p11b_targets` 逐行相等 (`IS NOT DISTINCT FROM`)，`RAISE NOTICE 'P11B GATE PASS: ...'`。
    10. `COMMIT;`
  - `render_p11b_sql` 依次调用 `replace_expected_values(..., expected_template_rows=1)` 替换 `p11b_old_expected` 与 `p11b_new_expected` 的占位行，并调用 `assert_template_diff_only_in_values(P11B_TEMPLATE, rendered, table_names=("p11b_old_expected", "p11b_new_expected"), expected_old_rows=1, expected_new_rows=len(PINNED_TARGETS))` 确保仅两处 `VALUES` 占位块被替换。

- [ ] **Step 4: 运行确认 GREEN**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q -rs`
  Expected: 全部 PASS, 0 skipped。

- [ ] **Step 5: 提交**
  `git add backend/generate_rebuild_sql.py backend/tests/test_generate_rebuild_sql.py && git commit -m "feat(p4-2): add P11b dual-expected-table template and renderer"`

---

### Task 4: 基于 `pglast` 的 SQL 深度结构校验器（覆盖 B41/B44/B45/B48/B58/B61/B62）

**Files:**
- Modify: `backend/generate_rebuild_sql.py`
- Test: `backend/tests/test_generate_rebuild_sql.py`

**Interfaces:**
- Produces (`backend/generate_rebuild_sql.py`):
  - `def verify_generated_sql(sql_text: str, *, kind: Literal["p11", "p15", "p11b"], expected_new: Sequence[dict], expected_old: Sequence[dict] | None = None) -> None`

- [ ] **Step 1: 写失败的测试**
  在 `backend/tests/test_generate_rebuild_sql.py` 编写正向对照及逐条针对 R3 变异项的负向测试（通用事务/锁/元命令测试全部对 `["p11", "p15", "p11b"]` 参数化，每条断言 `RebuildMismatch` 及精确失败原因关键字，防「红的理由不对」）：
  - `test_verify_generated_sql_accepts_all_three_rendered_scripts()`: 正向对照，rendered P11 / P15 / P11b 全部通过。
  - `test_verify_generated_sql_rejects_missing_or_late_on_error_stop(kind)`（**B61**，参数化 `kind in ("p11", "p15", "p11b")`）：删掉 `\set ON_ERROR_STOP on` **以及**将其移到 `BEGIN;` 之后 → 均拒绝。
  - `test_verify_generated_sql_rejects_missing_begin_or_split_transactions(kind)`（**B44 / B45**，参数化 `kind in ("p11", "p15", "p11b")`）：删掉 `BEGIN;`、删掉 `COMMIT;`、或在中间提前 `COMMIT; BEGIN;` 拆成两个事务 → 均拒绝。
  - `test_verify_generated_sql_rejects_missing_access_exclusive_lock(kind)`（参数化 `kind in ("p11", "p15", "p11b")`）：删掉或降级 `LOCK TABLE training_sets` 锁级别 → 拒绝。
  - `test_verify_generated_sql_rejects_partial_expected_columns_or_wrong_values()`（**B41 / B48 / B58**）：篡改期望表 `VALUES` 中任一指纹或仅剩部分列 → 拒绝。
  - `test_verify_generated_sql_rejects_p15_identity_by_content_hash_only()`（**B62**）：把 P15 的 `JOIN` 条件改成仅按 `content_hash` → 拒绝（必须包含完整 7 列精确等值连接）。
  - `test_verify_generated_sql_rejects_p11b_updating_lifecycle_columns_or_missing_pk_join()`: 把 P11b `UPDATE` 加上 `status = 'unsent'` 或去掉 `WHERE t.id = x.id` 或删掉 `p11b_old_expected` / `p11b_new_expected` 检查 → 拒绝。

- [ ] **Step 2: 运行确认 RED**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q`
  Expected: FAIL (`AttributeError: module 'generate_rebuild_sql' has no attribute 'verify_generated_sql'`)。

- [ ] **Step 3: 最小实现**
  在 `backend/generate_rebuild_sql.py` 实现 `verify_generated_sql`：
  1. 预处理与 psql 元命令校验：按行检查非空非注释的 `\` 元命令，必须且仅在 `BEGIN;` 之前出现 `\set ON_ERROR_STOP on`（独立成行，剥离后交 `pglast.parse_sql` 解析）。
  2. 事务与锁检查（AST 层面）：
     - 第一条语句必须是 `TransactionStmt(TRANS_STMT_BEGIN)`；最后一条 `TransactionStmt` 必须是 `COMMIT`；事务内部不得再出现 `BEGIN`/`COMMIT`/`ROLLBACK`；在 `COMMIT` 之后，仅 `kind == "p11"` 允许最多一条只读 `SelectStmt`（`FROM training_sets`），`p15` 与 `p11b` 在 `COMMIT` 之后不得有任何语句。
     - 事务内必须存在 `LockStmt` 作用于 `training_sets`，且 `mode == AccessExclusiveLock`。
  3. 期望表回环提取（AST 层面）：使用 `pglast` 从 `InsertStmt` 提取 `p11_expected` / `p15_expected` / `p11b_old_expected` / `p11b_new_expected` 的 `valuesLists`，转换回七元组 dict 列表并断言与 `expected_new` / `expected_old` 逐行逐字段严格相等。
  4. 分类型承重逻辑验证（AST + `DoStmt` 内嵌套 SQL 二次 `pglast` 解析）：
     - 对每个 `DoStmt` 提取 PL/pgSQL 体（`DefElem(defname='as')`），校验包含 `RAISE EXCEPTION`；并抽取其中的 `SELECT ... EXCEPT ALL ...` 子句用 `pglast` 解析或严格校验双方向（表 `training_sets` vs 期望表，7 个列名全部出现）。
     - **P11**：含空表前置检查、`InsertStmt` 向 `training_sets` 插入全部 7 列且来自 `p11_expected`、后置双向 `EXCEPT ALL` + `n_bad_state`。
     - **P15**：`InsertStmt` 向 `p15_targets(id)` 插入且 `SelectStmt` 含 `JoinExpr` 连接 `training_sets` 与 `p15_expected`（验证 7 个列全部出现在 `JOIN ON` 条件中）、`UpdateStmt` 更新 `training_sets` 且 `WHERE id IN (SELECT id FROM p15_targets)`、后置 `status`/`lease_*` 检查。
     - **P11b**：双期望表均存在且核对；`InsertStmt` 向 `p11b_targets` 插入且同时连接 `p11b_old_expected`（7 列全等）与 `p11b_new_expected`（5 个不可变列全等）；`UpdateStmt` 仅更新 `training_sets` 的 `{"schema_version", "content_hash"}` 两个 `ResTarget`（严禁触碰其它列），`fromClause` 含 `p11b_targets`，`whereClause` 为按主键 `id` 等值连接；后置双向 `EXCEPT ALL` 与生命周期 4 列一致检查。

- [ ] **Step 4: 运行确认 GREEN**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q -rs`
  Expected: 全部 PASS, 0 skipped。

- [ ] **Step 5: 提交**
  `git add backend/generate_rebuild_sql.py backend/tests/test_generate_rebuild_sql.py && git commit -m "feat(p4-2): add pglast AST verifier for P11/P15/P11b"`

---

### Task 5: 打包生成、写保护原子落盘与双副本逐字节一致性校验（覆盖 B48/B67）

**Files:**
- Modify: `backend/generate_rebuild_sql.py`
- Test: `backend/tests/test_generate_rebuild_sql.py`

**Interfaces:**
- Produces (`backend/generate_rebuild_sql.py`):
  - `REPO_RUNBOOKS_DIR: Path`（默认禁止 `--out-dir` / `--deploy-dir` 写入仓库 `docs/runbooks/`）
  - `def generate_all_sql(manifest: RebuildManifest, *, p11_template_path: Path, p15_template_path: Path) -> dict[str, str]`
  - `def write_sql_bundle(rendered: Mapping[str, str], target_dir: Path, *, overwrite: bool = False, protected_template_paths: Sequence[Path] = (), protected_dirs: Sequence[Path] = ()) -> list[Path]`
  - `def assert_sql_copies_byte_identical(dir_a: Path, dir_b: Path) -> None`

- [ ] **Step 1: 写失败的测试**
  在 `backend/tests/test_generate_rebuild_sql.py` 添加测试：
  - `test_generate_all_sql_returns_verified_three_files(tmp_path)`: 传入真实模板路径与合法 `RebuildManifest`，返回精确键集 `set(GENERATED_SQL_FILENAMES)`（含 `P11B_FILENAME`），且三份文本均过 `verify_generated_sql`。
  - `test_write_sql_bundle_refuses_v1_archive_existing_files_and_template_paths(tmp_path, monkeypatch)`:
    - 指向 `~/qmt_trial_out`（及指向它的 symlink）→ 抛 `RebuildMismatch`（零写入）。
    - `overwrite=False` 时目标文件已存在 → 抛 `RebuildMismatch` 且原文件一字节未动（使用 `os.link` 防截断）。
    - 目标文件解析路径与 `protected_template_paths` 重合或位于 `protected_dirs`（如 `docs/runbooks/`）之下 → 抛 `RebuildMismatch`（保护仓库现有第 1 代 SQL 及 runbook 目录不被提前写入/覆写）。
  - `test_write_sql_bundle_overwrite_writes_atomically_and_cleanups_tmp(tmp_path)`: `overwrite=True` 时先校验全部内容再原子替换，不留 `.tmp` 残渣。
  - `test_assert_sql_copies_byte_identical_passes_and_rejects_drift_or_same_dir(tmp_path)`:
    - 同目录自比（`dir_a == dir_b` 或 symlink 指向同目录）→ 抛 `RebuildMismatch`（防恒真假绿）。
    - 任一目录缺少 `P11B_FILENAME`（B67）或发生单字节差异（B48）→ 抛 `RebuildMismatch`。
    - 两套独立目录完整三份文件 → 通过。

- [ ] **Step 2: 运行确认 RED**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q`
  Expected: FAIL (`AttributeError`)。

- [ ] **Step 3: 最小实现**
  - `generate_all_sql`: 分别读入 P11/P15 模板（`encoding="utf-8"`，转 `RebuildMismatch`），渲染 P11/P15/P11b，并对三份全部跑 `verify_generated_sql`，返回 `{P11_FILENAME: ..., P15_FILENAME: ..., P11B_FILENAME: ...}`。
  - `write_sql_bundle`:
    - 确认 `set(rendered.keys()) == set(GENERATED_SQL_FILENAMES)`。
    - 对 `target_dir` 及其每个目标文件调 `assert_write_target_is_safe(..., must_not_exist=not overwrite)`，确认父目录存在且为目录；检查 `dest.resolve()` 不在 `protected_template_paths` 解析集合中，且 `target_dir.resolve()` 不落在任何 `protected_dirs`（默认 CLI 传入 `(REPO_RUNBOOKS_DIR,)`）之内（即使 `overwrite=True` 也拒绝）。
    - 写盘：先在目标目录用 `tempfile.mkstemp` 写临时文件并 `flush` + `os.fsync`，`overwrite=False` 用 `os.link` 原子挂载（捕 `FileExistsError`/`OSError` 转 `RebuildMismatch`），`overwrite=True` 用 `os.replace` 原子替换；最后 `fsync` 目录 fd，清理临时文件。
  - `assert_sql_copies_byte_identical`:
    - 检查 `Path(dir_a).resolve() != Path(dir_b).resolve()`。
    - 遍历 `GENERATED_SQL_FILENAMES` 断言双方均存在常规文件且 `filecmp.cmp(pa, pb, shallow=False)` 为 `True`。

- [ ] **Step 4: 运行确认 GREEN**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q -rs`
  Expected: 全部 PASS, 0 skipped。

- [ ] **Step 5: 提交**
  `git add backend/generate_rebuild_sql.py backend/tests/test_generate_rebuild_sql.py && git commit -m "feat(p4-2): add SQL bundle writer, overwrite guard, and byte-identity check"`

---

### Task 6: CLI 入口与端到端及变异验证闭环

**Files:**
- Modify: `backend/generate_rebuild_sql.py`
- Test: `backend/tests/test_generate_rebuild_sql.py`

**Interfaces:**
- Produces (`backend/generate_rebuild_sql.py`):
  - `DEFAULT_P11_TEMPLATE_PATH: Path` & `DEFAULT_P15_TEMPLATE_PATH: Path`（定位到仓库 `docs/runbooks/` 模板）
  - `def main(argv=None) -> int`

- [ ] **Step 1: 写失败的测试**
  在 `backend/tests/test_generate_rebuild_sql.py` 添加 CLI 端到端测试：
  - `test_cli_generates_two_byte_identical_bundles_from_manifest(tmp_path, monkeypatch, capsys)`:
    - 分别提供 `--manifest`、`--out-dir`、`--deploy-dir`（不修改仓库 `docs/runbooks/` 下任何文件），退出码 `0`；两目录各含 P11 / P15 / P11b 三份文件且逐字节相同；stdout 打印三份文件名及校验摘要。
  - `test_cli_refuses_same_out_dir_and_deploy_dir(tmp_path, monkeypatch)`: 退出码非 `0`，不写盘。
  - `test_cli_refuses_when_template_and_out_dir_overlap_protecting_repo_v1_sql(tmp_path, monkeypatch)`: 拷贝模板到 `tmp_path/tpl` 并把 `--out-dir` 指向 `tmp_path/tpl`（含 `--overwrite`），CLI 拒绝且退出码非 `0`，原模板一字节未改。
  - `test_cli_refuses_writing_into_repo_runbooks_dir(tmp_path, monkeypatch)`: `--out-dir` 或 `--deploy-dir` 指向仓库 `docs/runbooks` 或其子目录（含 `--overwrite`）时退出码非 `0`，`docs/runbooks` 零改动（覆盖 F3）。
  - `test_cli_refuses_writing_into_v1_archive(tmp_path, monkeypatch)`: `--out-dir` 或 `--deploy-dir` 指向 `~/qmt_trial_out`（monkeypatched `HOME`）时退出码非 `0` 且归档目录零新增/改动。

- [ ] **Step 2: 运行确认 RED**
  `PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -q`
  Expected: FAIL (`AttributeError: module 'generate_rebuild_sql' has no attribute 'main'`)。

- [ ] **Step 3: 最小实现**
  在 `backend/generate_rebuild_sql.py` 实现 `main(argv=None) -> int`：
  - 参数：`--manifest`（必填）、`--out-dir`（必填）、`--deploy-dir`（可选）、`--p11-template`（默认 `DEFAULT_P11_TEMPLATE_PATH`）、`--p15-template`（默认 `DEFAULT_P15_TEMPLATE_PATH`）、`--overwrite`（`action="store_true"`）。
  - 执行流程：
    1. 加载并校验清单 `load_rebuild_manifest`。
    2. 校验输出目录与部署目录均不过归档闸且若提供 `--deploy-dir` 则解析后不得与 `--out-dir` 同路径，且都不落在模板所在同文件上。
    3. 调用 `generate_all_sql`（含结构 diff + `pglast` AST 深度校验）。
    4. 写入 `--out-dir`；若提供 `--deploy-dir`，写入 `--deploy-dir` 并调用 `assert_sql_copies_byte_identical(out_dir, deploy_dir)`。
    5. 所有 `RebuildMismatch` 统一打印到 `stderr` 并返回非零退出码（`2`）。

- [ ] **Step 4: 运行本文件测试及全套 `backend` pytest**
  `cd "/Users/maziming/orca/workspaces/Prj_Kline trainer/轨道B/backend" && PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/test_generate_rebuild_sql.py -v`
  `cd "/Users/maziming/orca/workspaces/Prj_Kline trainer/轨道B/backend" && PYTHONDONTWRITEBYTECODE=1 "$PY" -m pytest tests/ -q -rs`
  Expected: 全套 PASS，**0 failed, 0 skipped, 0 errored**。

- [ ] **Step 5: 执行 R3 变异验证与边界检查**
  - 按 spec §4 逐条核对并实测变异（B41、B44、B45、B48、B58、B61、B62、B67、B68），确认每条变异先落盘后精确打红对应测试、复原后全套回绿，并把变异实测结果记录到本计划文件末尾。
  - 提交最终代码：`git add backend/generate_rebuild_sql.py backend/tests/test_generate_rebuild_sql.py && git commit -m "feat(p4-2): add CLI entrypoint and complete R3 SQL generator"`

---

## Self-Review Check
- **Spec coverage**：§3.4 R3 全部条目（只读 7 键清单、P11/P15 仅替换 `VALUES` 3 行、P11b 照 P15 形状且双期望表仅 UPDATE 两列、结构 diff 断言、仓库与部署副本逐字节一致、禁止人工填写）与 §4 R3 变异（B41/B44/B45/B48/B58/B61/B62/B67/B68）均已映射到具体 Task 与测试。
- **Step scan**：每个 Task 接口、类型、文件、测试名与断言均已明确，无模糊占位描述。
- **Type consistency**：`RebuildManifest`、`load_rebuild_manifest`、`format_expected_values`、`replace_expected_values`、`assert_template_diff_only_in_values`、`render_p11_sql`、`render_p15_sql`、`render_p11b_sql`、`verify_generated_sql`、`generate_all_sql`、`write_sql_bundle`、`assert_sql_copies_byte_identical`、`main` 在各 Task 间命名与参数完全一致。
- **Review Focus**：全部 5 条边界/失败模式已分别落入 Tasks 1–6 的测试清单中。

---

## 交接给片 3（继承 P4-1 既定事实与本片残留）
1. **P11 本轮生成但不执行**：真实重建（片 3 R5）在生产库上仅执行 `P11b`（旧七元组身份闸 → 仅 UPDATE 两列 → 新七元组复核）与 `P15`（幂等复位），不执行 `P11`；`P11` 的保证是本片 R3 结构 diff + AST 校验 + 双副本逐字节一致，该已知残留需继续写入片 3 验收清单。
2. **重跑 R2 必须用 `--old-snapshot`**：一旦片 3 将新生成的第 2 代 `P11` 同步写入 `docs/runbooks/` 后，任何重跑 R2 都必须带 `--old-snapshot <首轮清单>`，严禁再用 `--p11-sql`。
3. **本片未改动的文案与脚本**：`docs/runbooks/2026-08-24-qmt-nas-deployment.md`、第 1 代 `docs/runbooks/*-p11-*.sql`/`*-p15-*.sql`、`2026-08-14-qmt-nas-deployment-design.md` 的旧指纹替换、以及真实 NAS 部署/`$DIR/sql/` 同步归片 3 执行真实重建时完成。

---

## Plan Review 记录（Review Routing V1.7.1）

```text
Review: Plan Review / docs/superpowers/plans/2026-12-01-trainingset-p4-2-sql-generator.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (go_glm53)
Runtime observed: opencode-go / glm-5.3 (stopReason=stop, tools=glob,grep,read, 0 errors; effort not separately printed in JSONL)
Reason: W2 standard plan review for R3 SQL generator + P11b migration SQL design
Outcome: PASS (Round 1 CHANGES_REQUIRED -> Round 2 PASS)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```



---

## R3 变异实证记录（B41 / B44 / B45 / B48 / B58 / B61 / B62 / B67 / B68）

以下全部在清除 `__pycache__` 与 `PYTHONDONTWRITEBYTECODE=1` 下对 `backend/generate_rebuild_sql.py` 实测落盘后跑通，再复原并复跑全绿：

| 变异 | 变异手法（`backend/generate_rebuild_sql.py`） | 精确打红的测试 |
|---|---|---|
| **B41** | 跳过 `_verify_expected_temp_table` 的 `cols != _P11_EXPECTED_COLUMNS` 七列校验 | `test_verify_generated_sql_rejects_partial_expected_columns_or_wrong_values` |
| **B44** | 跳过 `_verify_transaction_and_lock` 的单事务 `len(tx_indices) != 2` 校验 | `test_verify_generated_sql_rejects_missing_begin_or_split_transactions[p11,p15,p11b]` |
| **B45** | 跳过 `_verify_transaction_and_lock` 的首句 `TRANS_STMT_BEGIN` 校验 | `test_verify_generated_sql_rejects_missing_begin_or_split_transactions[p11,p15,p11b]` |
| **B48a** | 跳过 `_verify_expected_temp_table` 的 `actual_ordered != expected_ordered` 回环校验 | `test_verify_generated_sql_rejects_partial_expected_columns_or_wrong_values` |
| **B48b** | 跳过 `assert_sql_copies_byte_identical` 的新鲜 `read_bytes()` 逐字节比对（`ba != bb`） | `test_assert_sql_copies_byte_identical_passes_and_rejects_drift_or_same_dir` |
| **B58** | 跳过 `assert_template_diff_only_in_values` 的全文/VALUES 未变化检查 | `test_assert_template_diff_only_in_values_rejects_non_values_edits_and_identical_output` |
| **B61** | 跳过 `_strip_and_verify_psql_meta` 的 `not on_error_stop_seen` 检查 | `test_verify_generated_sql_rejects_missing_or_late_on_error_stop[p11,p15,p11b]` |
| **B62** | 跳过 `_verify_p15_body` 的 `missing_join` 完整七元组连接校验 | `test_verify_generated_sql_rejects_p15_identity_by_content_hash_only` |
| **B67** | 从 `GENERATED_SQL_FILENAMES` 移除 `P11B_FILENAME` | `test_generate_all_sql_returns_verified_three_files`、`test_write_sql_bundle_overwrite_writes_atomically_and_cleanups_tmp`、`test_assert_sql_copies_byte_identical_passes_and_rejects_drift_or_same_dir`、`test_cli_generates_two_byte_identical_bundles_from_manifest` |
| **B68** | 跳过 `load_rebuild_manifest` 对 `old_raw` 的 `LEGACY_SCHEMA_VERSION` 校验 | `test_load_rebuild_manifest_rejects_wrong_generation_and_unchanged_hash` |

---

## Pre-PR Review 记录（Review Routing V1.7.1）

```text
Review: Pre-PR Review / feat/trainingset-p4-2-sql-generator (reviewed code commit f6f4f6b333d45ecbc5597585592355f161a17a28; base a56ed16c)
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high (codex_sol_high)
Runtime observed: openai-codex / gpt-6.2-sol (stopReason=stop; Rounds 1-5 tools=read,grep[,glob]; Round 6 text-only evidence verification; 0 errors; effort not separately printed in JSONL)
Reason: Migration & data-consistency critical gate (R3 P11/P15/P11b SQL generation, transactional & AST guards)
Outcome: PASS
Rounds: 6 / 6 / 6
Failed invocations: 0
Fallback / escalation: none (retained codex_sol_high across all 6 rounds due to continuous monotonic progress and zero dispute/stagnation)
Budget extensions: R4 (3->4: close 3 localized Round 3 AST/ancestor-samefile findings); R5 (4->5: close 3 localized Round 4 INSERT/SELECT/case-alias-test findings); R6 (5->6: supply focused APFS case-alias pass/fail run log for Round 5 INSUFFICIENT)
Unresolved blockers: none
```
