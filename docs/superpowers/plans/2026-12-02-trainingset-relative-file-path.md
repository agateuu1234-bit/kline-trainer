# 统一 training_sets.file_path 宿主/容器路径语义 实施计划（W3）

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

- **Goal**: 将 `training_sets.file_path` 统一为相对训练组根目录的规范单层 `.zip` 文件名（例如 `000001.SZ_1756656000.zip`），并在容器 `api` 侧通过显式根目录配置 `TRAINING_SETS_DIR` 与无跟随只读解析、在 `docker-compose.yml` 通过长格式只读 bind（`create_host_path: false`）、在 PostgreSQL 通过 migration `0006`（`ck_training_sets_file_path_relative`）及存量 3 行迁移 `p11c` / 回滚 `p11c-rollback`、在 P4 重建工具与活 runbook 同步通过历史/现行双视图投影彻底闭合宿主与容器路径语义割裂，从而在合入并满足门控条件后解封 B2 生成器 CLI 与 B4 自动补货调度器。
- **Architecture**: 新建零第三方依赖（仅 Python stdlib）共享路径边界模块 [`backend/app/training_set_paths.py`](../../../backend/app/training_set_paths.py)（随 `backend/Dockerfile:28` `COPY app ./app` 进入镜像，不修改或耦合轨道 C 禁区 `qmt_fsroot.py`）；在消费侧以 `TrainingSetRootError`（运行期配置/挂载/清理故障，返回服务端日志脱敏后的 `500 {"error":"internal_error"}`）严格隔离 `TrainingSetLeafError` / 叶子打开 `FileNotFoundError`（OpenAPI 终态 `404 {"error":"not_found"}`）；在生成侧保留 `output_dir` 绝对路径检查、新增写盘前双道 ASCII 校验，并 fail-closed 正式退役 `backfill_content_hash` / `--backfill`；将全任务拆为 **Stage 1（Tasks 0–7，现分支隔离实施，零触碰并行禁区，每个提交均保持后端全套测试绿灯）** 与 **Stage 2（Task 8，待轨道 D 切片二合入 `main` 后 rebase 原子收口 `schema.sql` / P6b / 指纹 / CI 门 / A 类 `CONTRACT_VERSION` bump / Pre-PR L3 评审）**。
- **Tech Stack**: Python 3.11、FastAPI、asyncpg、pytest、pglast、PyYAML、PostgreSQL 15.12（Docker）、Bash（`rehearse.sh`）、Swift（`ios/**`，仅 Stage 2）。
- **Spec**: [`docs/superpowers/specs/2026-12-02-trainingset-relative-file-path-design.md`](../specs/2026-12-02-trainingset-relative-file-path-design.md)（L3 Spec Review `PASS`，用户已批准；Plan Review R1–R8 期间同步加固已随第 8 轮 `PASS` 复核）

---

## Global Constraints（全任务铁律，违者即阻断）

1. **Stage 1 并行隔离禁区（Tasks 0–7 严禁触碰）**：
   - `ios/**`
   - `backend/qmt_fsroot.py`、`backend/qmt_fetch.py`、`backend/qmt_fetch_run.py`、`backend/qmt_manifest.py`、`backend/qmt_pool.py` 及对应测试（`test_qmt_fsroot.py`、`test_qmt_fetch.py`、`test_qmt_fetch_run.py`、`test_qmt_manifest.py`、`test_qmt_pool.py`）
   - `backend/qmt_pilot_db.py`、`backend/sql/schema.sql`、`docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`、`backend/tests/fixtures/business_catalog_fingerprint.txt`、`.github/workflows/schema-smoke.yml`
   - `docs/governance/m01-schema-versioning-contract.md`、`kline_trainer_modules_v1.4.md`
   - `docs/runbooks/2026-08-24-qmt-nas-expose.sh`
2. **历史留档逐字节保留**：
   - `docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql` 与 `backend/tests/fixtures/p4_3_v2_manifest_tuples.json` 作为 P4-3 已执行历史记录必须逐字节保持不变（Task 7 按 `git show b9ceb359:...` SHA-256 校验）。
   - `backend/sql/training_set_schema_v1.sql` 冻结 SQLite DDL（由 `test_training_set_ddl_no_drift.py` 守护）保持不变。
3. **禁止实操真实 NAS / Pilot DB**：
   - 本 PR 阶段严禁操作真实飞牛 NAS、严禁重置任何 QMT pilot DB、严禁在真实 NAS 上启回 `api` / `scheduler` / 生成器 CLI。
4. **仓内既有机关与静态守卫兼容约束**：
   - `backend/tests/test_rebuild_closure_guards.py`：除 `HISTORICAL_OLD_HASH_ALLOWLIST`（7 个精确路径）与 `p11b` / `p4_3_v2_manifest_tuples.json` 作用域外，**全仓任意新改文件（包括计划文档、测试、迁移脚本、runbook 注释）严禁出现 3 个第 1 代 v1 8 位 hex 指纹**，且不得修改或扩宽 `HISTORICAL_OLD_HASH_ALLOWLIST`。
   - `backend/tests/test_deployment_source_texts.py`：编辑 `docs/runbooks/2026-08-24-qmt-nas-deployment.md` 时严守 B50 文案规范并保留 P7 既有精确表述。
   - `backend/tests/test_migrations.py`：`test_rehearse_script_braces_vars_before_cjk` 扫描所有 `backend/sql/migrations/*/rehearse.sh`，任何全角/非 ASCII 字符前的 bash 变量**必须写成 `${VAR}`**（脚本内所有变量统一使用 `${VAR}`）。
   - `backend/tests/test_env_example_coverage.py`：`_scan_shell_keys()` 同时扫描 **`backend/**/*.sh` 与 `scripts/**/*.sh`**；`0006/rehearse.sh` 内**禁止写 `source ... .env`、`source "$VAR"` 或 `. "$VAR"`**，避免触发 fail-closed 报错。
   - `backend/tests/test_insert_schema_version_guard.py`：`backend/**`、`docs/runbooks/**`、`.github/workflows/**` 中的**每一条 `INSERT INTO training_sets`** 均须带显式列清单且包含 `schema_version`（包括 `0006/rehearse.sh` 与 `schema-smoke.yml`）。
   - `.github/workflows/backend-tests.yml`：CI 执行 `cd backend && python -m pytest tests/ -q -rs --junitxml=...` 并以 JUnit XML 断言 `skipped == 0`、`failures == 0`、`errors == 0`。本机 worktree 环境中已装配依赖的 Python 3.11 解释器为 `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python"`（下述各 Task 命令中写为 `${VENV_PYTHON}` 或已激活的 `python`）。
   - **macOS `/var` 符号链接陷阱**：macOS 下 `/var` 是指向 `/private/var` 的符号链接，测试把 `tmp_path` 作为真实根目录传给 `open_training_sets_root` / `TRAINING_SETS_DIR` 时应传 `str(tmp_path.resolve())`；若测试刻意构造带符号链接的路径（测试 `ELOOP`），则只对**父目录**调用 `.resolve()` 而保留待测符号链接组件本身未解析。
5. **两个独立门控严格区分**：
   - **Stage 2 进入门**：仅当轨道 D 切片二已合入 `origin/main` 时方可执行 Task 8；
   - **NAS 上线与解封门**（Spec §5.2，仅在本 PR 合入 `main` 后人工执行）：切片二已部署 **且** 共用 fixture E2E 已通过 → 对外入口关闭确认（`No serve config` + 回环绑定 + 已有卷按统一规程完成 `S2`）→ 新版 P6b 63/63 PASS → 回环 3 行只读下载 + `Content-MD5`/CRC32 + 前后 8 列与 `id` 集合逐字段一致（已有卷在 P8 执行；全新空卷在 P11 之后执行）→ 每次打开或重开 `P12` 前**当场**通过 `P11b`（`tailscale status --json` 归属与无共享节点检查）→ **保持 B2 CLI / B4 `scheduler` 停止直至任何 exact-3-row `P14`/`P15` 验收结束** → 全部完成后方可解封 B2 CLI / B4 `scheduler`。

## Review Focus（独立复核重点）

1. `backend/app/training_set_paths.py`：`open("/")` 显式捕获包装 `TrainingSetRootAccessError`、逐分量交接 `next_fd`/`old_fd` 零泄漏零重复关闭、`stat_root_identity` + `expected_root_identity` `(st_dev, st_ino)` 运行期卸载/换目录校验、`TrainingSetRootError` vs `TrainingSetLeafError` / `TrainingSetLeafNotFoundError` 严格分层、`open(fd, "rb", closefd=False)` 单一 FD 所有权与 `pending.add_note(...)` 错误优先级、`stat(..., follow_symlinks=False)` 探测失败不掩盖原 `open_exc`。
2. `backend/app/routes.py` & `backend/app/main.py`：`get_training_sets_dir() -> Optional[str]` 不在 `Depends` 内抛错；`set_default_training_sets_dir(..., root_identity=...)` 在 `lifespan` 启动锁定 `(st_dev, st_ino)`；`download_training_set` 严格区分终端 `404 {"error":"not_found"}` 与运行期 `500 {"error":"internal_error"}`（含根目录被删/掉包/卸载露出底层空目录/`training_sets_dir is None`/打开后或清理 `FileNotFoundError`/`OSError`）且不泄露服务端路径；真实 lifespan 到运行期根目录换空目录/损坏无 override 端到端测试与最内层 `finally` 复位。
3. `backend/generate_training_sets.py`：`generate_one_training_set` + `_validate_zip_target_name` 双重写盘前 ASCII 校验；`_register_training_set` 写 `gts.rel_file_path`；`output_dir_fd` 测试保持 `gts.path.parent == out_dir` 词法契约；`import sys` 补全与 `main()` / `_amain()` 首行前置 `--backfill` fail-closed 退出码 `2`。
4. `backend/docker-compose.yml` & `backend/.env.example`：长格式 bind（`read_only: true` + `create_host_path: false`）+ 固定注入 `TRAINING_SETS_DIR: /data/training-sets` + `test_env_example_coverage.py` 移至 `ENV_FILE_KEYS`。
5. `0006` 迁移五件套、`p11c` / `p11c-rollback` 与可执行 NAS 部署手册：`0006/triage.sql` 单条权威 `BEGIN READ ONLY` `VALUES` CTE 五态分诊产物（`README.md` 内联 SQL 块去除代码围栏后与之原始字节完全一致，禁用 `.strip()`）；`0006/rehearse.sh` 直接执行 `triage.sql` 校验 `S-PRE0005`/`S0`/`S1`/`S2` 与 `S-UNKNOWN` 对照、回滚早于 `p15`、精确 `23514` + 约束名 + 255/256 + 大小写探针；部署手册 `$WT` 明确为仓库根目录（同步 `0005/README.md:93-95`）、先 P4 同步再 `$NAS` 目录身份门/`docker info`/`grep -qx 'name: kline-trainer' "$DIR/docker-compose.yml"` 钉死项目、P5 用 `test ! -e` + `set -C` 防覆写并记录冲突排查、已有卷与半成品新卷（`F1`/`F2`/`F3` + P7 CRC32/P9 B.1–B.4/P8 门控）在 NAS 远端 `python3` 内存解析 `docker compose config --format json` 并经 `PGPASSWORD` 环境变量/`PGPASSFILE` 做双向口令认证（仅输出 `PORTS_OK`/`AUTH_POS_OK`/`AUTH_NEG_OK`，绝不泄露明文口令/`DATABASE_URL`/JSON，`test_deployment_source_texts.py` 静态守护）、P6/P6b 分流、P8 启动前脱敏回环绑定校验、以及 `P12` 与 `:821` 重开全链路强制门控。
6. Live P11/P15 与 P4 重建工具/闭合守卫**同 Task 原子切换（Task 6）**：将 `file_path_mode` 真正贯通至 `_prepare_v2_rows`、`render_p11_sql`、`render_p15_sql`、`render_p11b_sql`、`_verify_expected_temp_table`、`_verify_p11_body`、`_verify_p15_body`、`_verify_p11b_body`、`verify_generated_sql`、`load_rebuild_manifest`、`generate_all_sql`；`read_old_snapshot` 校验同质快照而 CLI 边界单次投影；完整双 `PINNED_TARGETS` 股票三元组真实双 CLI E2E 测试。
7. Task 7 隔离边界全范围审计、JUnit XML 零 skip 门、无端口/.env 冲突的 Compose 负/正向冒烟；Task 8 独立 `kt_mig_rehearsal` 迁移 CI 库、`schema-smoke.yml`（含 `:85` `'/tmp/f.zip'` -> `'f.zip'`）、A 类 `CONTRACT_VERSION` bump 与 QMT Pilot 影响记录。

---

## Stage 1：隔离分支核心实施（Tasks 0–7）

### Task 0：固化 Spec 与 Plan 基线提交

**Files:**
- Commit: `docs/superpowers/specs/2026-12-02-trainingset-relative-file-path-design.md`
- Commit: `docs/superpowers/plans/2026-12-02-trainingset-relative-file-path.md`

- [ ] **Step 1: 核查工作区状态与基线提交**
  Run: `git branch --show-current && git rev-parse origin/main && git status --short`
  Expected: 当前分支 `feat/trainingset-relative-file-path`，`origin/main` 对应 `b9ceb359`，工作区仅有上述 Spec 与 Plan 两个未跟踪文件。

- [ ] **Step 2: 校验文档未泄露第 1 代历史指纹**
  Run:
  ```bash
  (cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_rebuild_closure_guards.py -q -rs)
  ```
  Expected: `13 passed`（`0 failed, 0 skipped`）。

- [ ] **Step 3: 提交设计文档与计划基线**
  ```bash
  git add docs/superpowers/specs/2026-12-02-trainingset-relative-file-path-design.md docs/superpowers/plans/2026-12-02-trainingset-relative-file-path.md
  git commit -m "docs: add trainingset relative file_path design spec and W3 plan"
  ```
  Expected: `git status --short` 输出为空。

---

### Task 1：共享无跟随路径边界模块 `backend/app/training_set_paths.py`

**Files:**
- Create: `backend/app/training_set_paths.py`
- Test: `backend/tests/test_training_set_paths.py`

**Interfaces（精确导出契约）:**
```python
class TrainingSetPathError(ValueError): ...
class TrainingSetRootError(TrainingSetPathError): ...
class InvalidTrainingSetRootError(TrainingSetRootError): ...
class TrainingSetRootAccessError(TrainingSetRootError): ...
class TrainingSetLeafError(TrainingSetPathError): ...
class InvalidTrainingSetPathError(TrainingSetLeafError): ...
class TrainingSetPathEscapeError(TrainingSetLeafError): ...
class NotRegularTrainingSetFileError(TrainingSetLeafError): ...
class TrainingSetLeafNotFoundError(TrainingSetLeafError, FileNotFoundError): ...

def _close_fd_or_note(fd: int, pending: Optional[BaseException]) -> None: ...
def validate_relative_file_path(file_path: str) -> str: ...
def normalize_training_sets_root(root_dir: str) -> str: ...
def open_training_sets_root(root_dir: str) -> int: ...
def stat_root_identity(root_fd: int) -> tuple[int, int]: ...
def verify_training_sets_root(root_dir: str) -> tuple[str, tuple[int, int]]: ...
def read_training_set_bytes(root_fd: int, file_path: str) -> bytes: ...
def read_training_set_bytes_from_root(
    root_dir: str,
    file_path: str,
    *,
    expected_root_identity: Optional[tuple[int, int]] = None,
) -> bytes: ...
```

- [ ] **Step 1: 编写失败单测 `backend/tests/test_training_set_paths.py`**
  覆盖 Spec §3.1.2–§3.1.3 与 §5.1.1 全部矩阵，以及根目录 FD 交接与借用/托管契约：
  1. `validate_relative_file_path` 合法样例（`000001.SZ_1756656000.zip`, `600519.SH_1762099200.zip`, `none-a.zip`, `f.zip`, `1.zip`, 恰好 255 字节规范名）与非法样例（非字符串、`""`、`"."`、`".."`、`".zip"`、`".hidden.zip"`、`"/data/training-sets/000001.SZ_1756656000.zip"`、`"sub/a.zip"`、`"../a.zip"`、`"a\\b.zip"`、`"a..b.zip"`、`"a.zip\n"`、`"a.zip\x00"`、`"a.db"`、`"f"`、非 ASCII 数字 `"٠١٢٣٤٥.SZ_1.zip"`、256 字节文件名）→ 非法一律抛 `InvalidTrainingSetPathError`。
  2. `normalize_training_sets_root` 合法（`/data/training-sets`, `/data/training-sets//`, `/a/b/`）与非法（`""`, `"rel/path"`, `"/"`, `"//"`, `"/a/\x00b"`, `"/a/./b"`, `"/a/../b"`）→ 非法一律抛 `InvalidTrainingSetRootError`；绝不调用 `realpath()` / `resolve()`。
  3. `open_training_sets_root`：
     - 根目录不存在（`ENOENT`）→ 抛 `TrainingSetRootAccessError`（且显式 `assert not isinstance(exc, FileNotFoundError)`，绝不透传裸 `FileNotFoundError`）；
     - 初始 `os.open("/", ...)` 失败（monkeypatch `os.open` 在 `"/"` 处抛 `OSError` / `PermissionError`）→ 抛 `TrainingSetRootAccessError`（不漏出裸 `OSError`）；
     - 根目录自身是符号链接 / 祖先分量是符号链接（`ELOOP`：仅 `.resolve()` 父目录，保留符号链接末段不解析）→ 抛 `TrainingSetRootAccessError`；
     - 根目录是普通文件（`ENOTDIR`）→ 抛 `TrainingSetRootAccessError`；
     - **逐级交接与父关闭失败测试（monkeypatch 验证）**：当打开子分量 `next_fd` 成功后、关闭旧父 `old_fd` 抛 `OSError("close parent failed")` 时 → 必须关闭刚刚拿到的 `next_fd` **恰好 1 次**（既不泄漏 `next_fd` 也不重复关闭 `old_fd`），并向外抛出 `TrainingSetRootAccessError`；当打开中间/末段分量 `os.open(part, ...)` 失败时，关闭当前持有的 `cur_fd` 1 次（且关闭失败通过 `add_note` 不覆盖原异常），抛出 `TrainingSetRootAccessError`。
  4. `read_training_set_bytes`（**借用 `root_fd`**：函数绝不关闭调用方传入的 `root_fd`）与 `read_training_set_bytes_from_root`（**托管 `root_fd`**：成功与失败路径均关闭自己打开的 `root_fd` 1 次）：
     - 正常读取 `.zip` 返回精确字节；验证调用 `read_training_set_bytes(root_fd, name)` 成功与失败（如 `FileNotFoundError`）后 `os.fstat(root_fd)` 仍有效，而 `read_training_set_bytes_from_root` 已关闭其内部 `root_fd`；
     - 在 **`os.close` 层注入次级关闭失败（monkeypatch `os.close` 抛 `OSError`，而非假定 `_close_fd_or_note` 自身抛错）**：当 `read_training_set_bytes_from_root` 成功读取后 `os.close(root_fd)` 抛 `OSError`（或读取外出现意外非叶子打开 `FileNotFoundError`）时，`_close_fd_or_note(root_fd, None)` 将该异常作为运行期故障原样上抛（`not isinstance(exc, TrainingSetLeafError)`，绝不转成终端 `404`）；当 `read_training_set_bytes` 已抛错且 `os.close(root_fd)` 也抛 `OSError` 时，`_close_fd_or_note(root_fd, exc)` 捕获次级 `OSError` 并写入 `exc.__notes__`，主异常不被顶替；
     - `stat_root_identity(root_fd)` 返回 `(st_dev, st_ino)`；向 `read_training_set_bytes_from_root(..., expected_root_identity=...)` 传入不匹配的 `(dev, ino)`（例如将已存在的 `ts_dir` 换为另一新目录/模拟卸载露出底层空目录）时，**即使该底层空目录下缺目标文件，也必须立即关闭 `root_fd` 并抛 `TrainingSetRootAccessError`**（绝不降级成 `TrainingSetLeafNotFoundError`）；且当运行期 `read_training_set_bytes_from_root(..., expected_root_identity=(1, 2))` 内调用 `stat_root_identity` / `os.fstat` 失败抛 `OSError("fstat boom")` 时，**必须验证 `os.close(root_fd)` 被调用恰好 1 次且原始 `"fstat boom"` 原样上抛（不泄漏 `root_fd`，并在 `routes.py` 映射为 `500`）**；
     - `verify_training_sets_root(root_dir)` 正常返回 `(normalize_training_sets_root(root_dir), (st_dev, st_ino))` 且关闭内部 `fd`；当 `stat_root_identity(fd)`（或 `os.fstat(fd)`）抛 `OSError` 时，**必须关闭 `fd` 恰好 1 次并保留原始异常（不泄漏 `fd`）**；
     - 仅在 `read_training_set_bytes` 对 `root_fd` 下叶子执行 `os.open` 命中 `ENOENT` 时抛出 `TrainingSetLeafNotFoundError`（继承 `(TrainingSetLeafError, FileNotFoundError)`）；叶子打开成功后任何 `fstat`/`read`/`close` 意外抛出 `FileNotFoundError` 时 **不得**包装为 `TrainingSetLeafError`，保持运行期故障身份；
     - 叶子是符号链接 → 抛 `TrainingSetPathEscapeError`；
     - 叶子是目录 / FIFO（`os.mkfifo`，验证无写端时非阻塞拒绝）/ socket（或 monkeypatch `ENOTSUP` + `os.stat` `S_IFSOCK`）→ 抛 `NotRegularTrainingSetFileError`；
     - `open` 报错非 `ELOOP`/`ENOTDIR` 且后续 `os.stat(..., dir_fd=root_fd, follow_symlinks=False)` 也抛 `OSError` 时 → 原样抛出原始 `open_exc`；
     - **单一 FD 所有权与三重异常优先级测试**：`open(fd, "rb", closefd=False)` 构造失败 → `os.close(fd)` 仅调 1 次且抛出构造异常；`fh.read()` 抛 `OSError("read boom")` + `fh.close()` 抛 `OSError("flush boom")` + `os.close(fd)` 抛 `OSError("close boom")` → 抛出 `"read boom"` 且 `__notes__` 同时含 `fh.close()` 与 `os.close(fd)` 附注，`os.close(fd)` 仅调 1 次。

- [ ] **Step 2: 运行测试确认红灯**
  Run: `cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_training_set_paths.py -q -rs`
  Expected: `ModuleNotFoundError: No module named 'app.training_set_paths'`。

- [ ] **Step 3: 实现 `backend/app/training_set_paths.py`**
  仅用 Python 标准库（`errno`, `fcntl`, `os`, `re`, `stat`, `typing`）：
  - `validate_relative_file_path(file_path: str) -> str`：要求 `isinstance(file_path, str)`、`1 <= len(file_path) <= 255`、`".." not in file_path`、`re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*\.zip", file_path)`，否则抛 `InvalidTrainingSetPathError`。
  - `normalize_training_sets_root(root_dir: str) -> str`：校验类型、非空、`root_dir.startswith("/")`、`"\x00" not in root_dir`；按 `"/"` 拆分忽略空段（从而拒绝裸 `"/"`/`"//"` 且拒绝 `"."` / `".."` 段），返回规范 `"/comp1/comp2"`（绝不碰文件系统或 `realpath`）。
  - `open_training_sets_root(root_dir: str) -> int`：
    1. `normalized = normalize_training_sets_root(root_dir)`，拆 `parts = normalized.split("/")[1:]`；
    2. 初始打开根目录：
       ```python
       try:
           cur_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
       except OSError as exc:
           raise TrainingSetRootAccessError(f"无法打开文件系统根目录: {exc}") from exc
       ```
    3. 逐分量推进（**精确交接所有权，绝不泄漏新 `next_fd` 或双关 `old_fd`**）：
       ```python
       for part in parts:
           try:
               next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur_fd)
           except OSError as exc:
               _close_fd_or_note(cur_fd, exc)
               raise TrainingSetRootAccessError(
                   f"无法无跟随打开训练组根目录 {normalized!r} 分量 {part!r}: {exc}"
               ) from exc
           except BaseException as exc:
               _close_fd_or_note(cur_fd, exc)
               raise
           old_fd = cur_fd
           cur_fd = next_fd
           try:
               _close_fd_or_note(old_fd, None)
           except OSError as close_exc:
               _close_fd_or_note(cur_fd, close_exc)
               raise TrainingSetRootAccessError(
                   f"关闭已交接的根目录上级描述符失败 ({normalized!r}): {close_exc}"
               ) from close_exc
           except BaseException as close_exc:
               _close_fd_or_note(cur_fd, close_exc)
               raise
       return cur_fd
       ```
  - `stat_root_identity(root_fd: int) -> tuple[int, int]`：`st = os.fstat(root_fd); return (st.st_dev, st.st_ino)`。
  - `verify_training_sets_root(root_dir: str) -> tuple[str, tuple[int, int]]`：
    ```python
    normalized = normalize_training_sets_root(root_dir)
    fd = open_training_sets_root(normalized)
    try:
        identity = stat_root_identity(fd)
    except BaseException as exc:
        _close_fd_or_note(fd, exc)
        raise
    _close_fd_or_note(fd, None)
    return normalized, identity
    ```
    （启动检查与取值共用此异常安全封装，确保 `fstat` 抛错必关 `fd` 且保留第一异常。）
  - `read_training_set_bytes(root_fd: int, file_path: str) -> bytes`：借用 `root_fd`（从不关闭 `root_fd`）；在 `os.open(file_path, ...)` 的 `except FileNotFoundError as exc:` 中抛出 `TrainingSetLeafNotFoundError(f"训练组文件不存在: {file_path!r}") from exc`（保留 `FileNotFoundError` 语义的同时打上精确来源标记）；其余按 Spec §3.1.3-4 用单一 FD 所有权 + `fh = open(fd, "rb", closefd=False)` + `fh.close()` + `_close_fd_or_note(fd, pending)` 实现，确保后续步骤与清理不会产生 `TrainingSetLeafError`。
  - `read_training_set_bytes_from_root(root_dir: str, file_path: str, *, expected_root_identity: Optional[tuple[int, int]] = None) -> bytes`：调用 `root_fd = open_training_sets_root(root_dir)` 后**立即进入 `try ... except BaseException as exc: _close_fd_or_note(root_fd, exc); raise` 清理块**：在 `try` 内部先校验（若传入 `expected_root_identity`）`stat_root_identity(root_fd) != expected_root_identity` 并抛 `TrainingSetRootAccessError`，随后执行 `data = read_training_set_bytes(root_fd, file_path)`；异常时由 `except` 块调用 `_close_fd_or_note(root_fd, exc)` 关闭 `root_fd` 并保留原始异常（含 `stat_root_identity` 自身 `OSError`），成功路径 `_close_fd_or_note(root_fd, None)` 后返回 `data`。

- [ ] **Step 4: 运行单测及提交前全套后端测试确认全绿**
  Run: `cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_training_set_paths.py -q -rs && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/ -q`
  Expected: 全通过，`0 failed, 0 skipped`。

- [ ] **Step 5: 提交 Task 1**
  ```bash
  git add backend/app/training_set_paths.py backend/tests/test_training_set_paths.py
  git commit -m "feat(backend): add stdlib-only relative training set path guard module"
  ```

---

### Task 2：消费者适配（`app/routes.py`、`app/main.py`、`app/lease_repo.py`）

**Files:**
- Modify: `backend/app/routes.py`
- Modify: `backend/app/main.py`
- Modify: `backend/app/lease_repo.py`
- Modify: `backend/tests/test_routes.py`
- Modify: `backend/tests/test_scheduler.py`
- Modify: `backend/tests/test_lease_logic.py`

**Interfaces:**
```python
# backend/app/routes.py
_default_training_sets_dir: Optional[str] = None
_default_training_sets_root_identity: Optional[tuple[int, int]] = None
def set_default_training_sets_dir(
    path: Optional[str],
    *,
    root_identity: Optional[tuple[int, int]] = None,
) -> None: ...
def get_training_sets_dir() -> Optional[str]: ...

@router.get("/training-set/{id}/download")
async def download_training_set(
    id: int,
    repo: LeaseRepository = Depends(get_repository),
    training_sets_dir: Optional[str] = Depends(get_training_sets_dir),
): ...
```

- [ ] **Step 1: 先更新并扩充消费侧与 lifespan 测试（Red）**
  - `backend/tests/test_routes.py`：
    - 将 `_make_zip` 改为按目录建 zip 的辅助（在 `tmp_path` 下写 `x.zip`，通过 `app.dependency_overrides[get_training_sets_dir] = lambda: str(ts_dir.resolve())` 注入；`MetaRow.file_path` 改为规范相对文件名 `"x.zip"` / `"600519.SH_1762099200.zip"`）；
    - 修改 `test_download_returns_zip_with_content_md5`（`:154-162`）：不得再使用 `Path(row.file_path).read_bytes()`（会按 pytest cwd 裸读！），改为校验下载字节精确等于已知夹具字节（或 `(ts_dir / row.file_path).read_bytes()`）及对应 `Content-MD5`；
    - 新增 **叶子 terminal `404` 测试**（`status_code == 404`、`resp.json() == {"error": "not_found"}`、响应体与 headers 均不含 `ts_dir` 绝对路径）：
      - 未知 `id`；
      - 已知 `id` 但磁盘叶子缺失；
      - DB `file_path` 为 `../secret.zip`、`sub/x.zip`、`/tmp/evil.zip`、`a..b.zip`、`x.zip\n`；
      - 叶子为符号链接 / 目录 / FIFO；
    - 新增 **运行期故障 `500` 测试**（与 terminal `404` 独立分测，`status_code == 500`、`resp.json() == {"error": "internal_error"}`、不泄露服务端路径）：
      - 传入一个**已知存在于 repo 的 `id`** 而 `get_training_sets_dir` 为 `None` → 必返 `500 {"error":"internal_error"}`（同时独立断言未知 `id` 仍返 `404 {"error":"not_found"}`）；
      - **真实 lifespan 到运行期根目录损坏/卸载测试（不设 `get_training_sets_dir` override！）**：
        1. 通过 `TestClient(main.app)` 以合法 `TRAINING_SETS_DIR` 正常启动（注入含已知 `id` 的 repo override 但不覆盖 `get_training_sets_dir`），先确认 `200`；随后在运行期间删除该根目录 → 再下载返回 `500 {"error":"internal_error"}`（绝非 `404`）；
        2. 同法启动后将根目录替换成指向另一目录的符号链接（或普通文件）→ 再下载返回 `500 {"error":"internal_error"}`；
        3. **模拟容器命名空间内根目录卸载露出底层空目录（同一文件系统下 `rename` 后原地 `mkdir` 新同名空目录，无 `x.zip`）**：启动先确认 `200` → 执行 `ts_dir.rename(moved); ts_dir.mkdir()` → 再下载必须因 API 进程可见 `(st_dev, st_ino)` 身份失配返回 **`500 {"error":"internal_error"}`**（绝不能对有效空目录退化成终态 `404`；注：若在 Docker 宿主机侧直接替换绑定源目录 `TRAINING_SETS_HOST_DIR`，运行中容器的 bind mount 仍会锚定旧宿主 dentry/inode，必须按 Spec §4 与部署手册先停全部写者并执行 `docker compose up -d --force-recreate api` 重建绑定）。
      - 模拟 `read_training_set_bytes_from_root` 抛出运行期 `OSError(errno.EIO, "I/O error")`、以及**模拟打开后/清理阶段抛出裸 `FileNotFoundError`（非 `TrainingSetLeafError` 子类，例如根 fd 关闭/后续 I/O 错）**→ 两者一律返 **`500 {"error":"internal_error"}`**（绝不误映为终态 `404`）。
  - `backend/tests/test_scheduler.py`：
    - 更新 `:333-437` 共 4 个设置 `DATABASE_URL` 的 lifespan 测试，设置 `TRAINING_SETS_DIR = str(tmp_path.resolve())`；
    - 新增 lifespan 测试（全部**显式同时设定或清理 `DATABASE_URL` 与 `TRAINING_SETS_DIR`**，且失败场景均断言 `create_pool` 调用计数为 `0` 且退出后 `_default_training_sets_dir is None`）：
      - `DATABASE_URL` 设了但 `TRAINING_SETS_DIR` 缺失 / 空串 / 相对路径 / 不存在目录 / 符号链接（注意仅 `.resolve()` 父目录，保持待测 symlink 本身不解析）/ 普通文件 → 启动 fail-closed，未调用 `asyncpg.create_pool`；此外模拟启动校验中 `os.fstat` / `stat_root_identity` 抛 `OSError` → 同样未调用 `create_pool`、原始异常未被覆盖且已打开的 `root_fd` 恰好关闭 1 次；
      - `DATABASE_URL` 为空且 `TRAINING_SETS_DIR` 显式清理：lifespan 启动正常、`/health` 为 `{"status":"ok","repository":"inmemory"}`；若注入**一条已知行**后请求 `/training-set/{id}/download` 返 `500 {"error":"internal_error"}`（未知 `id` 返 `404`）；
      - `DATABASE_URL` 为空但显式设了合法 `TRAINING_SETS_DIR` → 设置生效（含 `_default_training_sets_root_identity`）且退出 lifespan 后均归 `None`；若设了非法 `TRAINING_SETS_DIR` → 同样 fail-closed 拒绝启动；
      - DSN lifespan 正常退出、body 异常退出、`pool.close()` 抛错退出均断言 `routes._default_training_sets_dir is None` 且 `routes._default_training_sets_root_identity is None`。
  - `backend/tests/test_lease_logic.py`：样例 `file_path`（`:123, :126`）改为 `"000001.SZ_1756656000.zip"`、`"600519.SH_1762099200.zip"`，并同步迁移 `:162-165` `test_inmemory_file_path_lookup` 断言为 `assert asyncio.run(repo.get_file_path(1)) == "000001.SZ_1756656000.zip"`（从字面量 `"/tmp/a.zip"` 迁出）。

- [ ] **Step 2: 运行消费侧测试确认红灯**
  Run: `cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_routes.py tests/test_scheduler.py tests/test_lease_logic.py -q -rs`
  Expected: 失败（`routes` 尚未实现 `get_training_sets_dir` 与 404/500 分层）。

- [ ] **Step 3: 实现 `routes.py`、`main.py` 与 `lease_repo.py`**
  - `backend/app/routes.py`：移除 `Path` 裸读，添加 `logging`、`_default_training_sets_dir` / `_default_training_sets_root_identity` / `set_default_training_sets_dir`（`path is None` 时强制将 `_default_training_sets_root_identity` 归 `None`）/ `get_training_sets_dir`；在 `download_training_set` 按 Spec §3.2.1 处理：
    - `file_path is None` → `404 {"error": "not_found"}`
    - `training_sets_dir is None` → `logger.error(...)` + `500 {"error": "internal_error"}`
    - 传递 `expected_id = _default_training_sets_root_identity if training_sets_dir == _default_training_sets_dir else None` 给 `read_training_set_bytes_from_root(..., expected_root_identity=expected_id)`，捕获：
      - `TrainingSetLeafNotFoundError`（或并入 `TrainingSetLeafError` —— 严格仅覆盖叶子 `os.open` `ENOENT`；非 `TrainingSetLeafError` 的裸 `FileNotFoundError` 不进此分支！）→ `404 {"error": "not_found"}`
      - `TrainingSetLeafError` → `logger.warning(...)` + `404 {"error": "not_found"}`
      - `TrainingSetRootError` → `logger.exception(...)` + `500 {"error": "internal_error"}`
      - `OSError`（含一切打开后/关闭 `FileNotFoundError`、`EIO` 等运行期 I/O 故障，绝不进 `404`）→ `logger.exception(...)` + `500 {"error": "internal_error"}`
  - `backend/app/main.py`：在 `lifespan` 启动时（`create_pool` 之前）对 `dsn` 非空强制校验非空 `TRAINING_SETS_DIR` 并调用 `normalized_root, root_identity = verify_training_sets_root(ts_dir)`（异常安全地打开、取 `(st_dev, st_ino)` 并关闭 fd）；`dsn` 为空但 `ts_dir` 非空同样调用 `verify_training_sets_root(ts_dir)` 并设置 `(normalized_root, root_identity=root_identity)`；最内层 `finally` 同步还原 `routes.set_default_repo(InMemoryLeaseRepository())` 与 `routes.set_default_training_sets_dir(None)`。
  - `backend/app/lease_repo.py`：更新 `reserve_meta`（`:138`）与 `get_file_path`（`:159`）注释/docstring，保持 SQL、`filename`（保留防御性 `.rsplit("/", 1)[-1]`）与接口签名不变。

- [ ] **Step 4: 运行消费侧、OpenAPI/Health 及提交前全套后端测试确认全绿**
  Run: `cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_routes.py tests/test_scheduler.py tests/test_lease_logic.py tests/test_openapi.py tests/test_health.py tests/test_trainingset_contract_fixture.py -q -rs && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/ -q`
  Expected: 全通过，`0 failed, 0 skipped`。

- [ ] **Step 5: 提交 Task 2**
  ```bash
  git add backend/app/routes.py backend/app/main.py backend/app/lease_repo.py backend/tests/test_routes.py backend/tests/test_scheduler.py backend/tests/test_lease_logic.py
  git commit -m "feat(api): resolve relative training set paths from verified TRAINING_SETS_DIR"
  ```

---

### Task 3：生产者规范相对路径写入、写前 ASCII 门与 Backfill Fail-Closed 退役

**Files:**
- Modify: `backend/generate_training_sets.py`
- Modify: `backend/app/scheduler_main.py`
- Modify: `backend/tests/test_b2_reconnect_integration.py`
- Modify: `backend/tests/test_generate_training_sets.py`

**Interfaces:**
```python
# backend/generate_training_sets.py
@dataclass
class GeneratedTrainingSet:
    ...
    @property
    def rel_file_path(self) -> str: ...

async def backfill_content_hash(conn, *args, **kwargs) -> int: ...  # fail-closed RuntimeError
async def _amain(args) -> int: ...  # 首行检查 args.backfill（早于 import asyncpg / connect / Path(args.output)），返回 2
def main(argv: Optional[Sequence[str]] = None) -> int: ...  # 首行检查 args.backfill（早于 --output/--dsn 校验），返回 2
```

- [ ] **Step 1: 更新并扩充生产者与退役 Backfill 测试（Red）**
  - `backend/tests/test_b2_reconnect_integration.py`：
    - 更新 `:250-258` `test_real_sweep_registers_at_least_one_training_set`：`assert row["file_path"] == gts.rel_file_path == gts.path.name`（不再等于 `str(gts.path)`），且 `(tmp_path / row["file_path"]).resolve() == gts.path.resolve()`，同时验证经 `read_training_set_bytes_from_root(str(tmp_path.resolve()), row["file_path"])` 读出的字节 CRC32 == `gts.content_hash`；
    - 更新 `:806` `test_cli_refuses_relative_output_path` 过时注释；
    - 新增 `test_non_ascii_stock_code_rejected_before_lock_and_write`：`"٠١٢٣٤٥.SZ"` 传入 `generate_one_training_set` 时不拿锁不写盘即抛 `GenerateSkipException`；
    - 新增 `test_backfill_retired_fail_closed_across_all_entry_points`：
      1. 调用 `await backfill_content_hash(conn)` 立即抛退役 `RuntimeError`；
      2. monkeypatch `asyncpg.connect` 与 `generate_batch` 若被调用直接 `pytest.fail(...)`；裸调 `G.main(["--backfill"])`（不传 `--output`/`--dsn`）及带参数调用 `G.main(["--backfill", "--dsn", "postgres://x", "--output", str(tmp_path)])` 均返回 `2` 并向 `stderr` 打印退役诊断；
      3. **直调 `asyncio.run(G._amain(SimpleNamespace(backfill=True, dsn="postgres://x", output=None, count=10, seed=0)))`** 也立即向 `stderr` 打印退役诊断并返回 `2`（绝不触碰 `import asyncpg`、`asyncpg.connect` 或 `Path(args.output)`）。
  - `backend/tests/test_generate_training_sets.py`：
    - 更新 `:1320-1345` `output_dir_fd` 端到端测试：**严格保留**既有的词法路径契约 `assert gts.path.is_absolute() and gts.path.parent == out_dir` 与诱饵空目录校验 `assert list(out_dir.iterdir()) == []`；断言 `assert conn.registered[0]["file_path"] == gts.rel_file_path == gts.path.name`；通过 `moved_zip = moved_dir / conn.registered[0]["file_path"]` 验证真实落盘 zip 存在且 `crc32_hex(moved_zip.read_bytes()) == gts.content_hash`；
    - 新增 `test_assemble_from_windows_rejects_non_ascii_stock_code_without_orphan_file`：直调 `assemble_from_windows(tmp_path, stock_code="٠١٢٣٤٥.SZ", ...)` 立即抛 `GenerateSkipException`，`list(tmp_path.iterdir()) == []`。

- [ ] **Step 2: 运行测试确认红灯**
  Run:
  ```bash
  cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_generate_training_sets.py tests/test_b2_reconnect_integration.py -k "test_real_sweep_registers_at_least_one_training_set or output_dir_fd or backfill or non_ascii" -q -rs
  ```
  Expected: 更新与新增断言失败。

- [ ] **Step 3: 修改 `backend/generate_training_sets.py` 与 `backend/app/scheduler_main.py`**
  - `backend/generate_training_sets.py`：
    1. **确保模块顶部显式 `import sys`**；从 `app.training_set_paths` 导入 `InvalidTrainingSetPathError`, `validate_relative_file_path`；
    2. `GeneratedTrainingSet` 增加 `@property def rel_file_path(self) -> str: return validate_relative_file_path(self.path.name)`；
    3. 写前门 1（`generate_one_training_set` `:765`）：`if not (is_valid_stock_code(stock_code) and stock_code.isascii()): raise GenerateSkipException(...)`；
    4. 写前门 2（`_validate_zip_target_name` `:467-489`）：增加 `validate_relative_file_path(final_name)`，将 `InvalidTrainingSetPathError` 转为 `GenerateSkipException`；
    5. `_register_training_set`（`:664-677`）写入 `gts.rel_file_path`；保留全部 `output_dir` 绝对路径检查并清除过时的“按 web cwd 解析”文案（保留 `test_cli_refuses_relative_output_path` 所查 `"绝对路径"` 词样）；
    6. **双入口最前序退役 `--backfill`**：
       - `async def backfill_content_hash(conn, *args, **kwargs) -> int:` 立即 `raise RuntimeError(...)`；移除 `Path(r["file_path"]).read_bytes()`；
       - 在 `main(argv)` 中去掉 `--output` 的 `required=True`，把 `--backfill` help 改为 `"已退役（fail-closed 返回退出码 2）：自 v1.4 起 content_hash 为 NOT NULL"`；在 `ap.parse_args(argv)` 后**第一条分支**检查 `if args.backfill:` → 向 `sys.stderr` 打印退役诊断并 `return 2`；非 backfill 模式再校验 `if not args.output: ap.error("需要 --output")` 和 `if not args.dsn: ap.error("需要 --dsn 或环境变量 DATABASE_URL")`；
       - 在 `_amain(args)` **第一行**（在 `import asyncpg`、`await asyncpg.connect(...)` 与 `Path(args.output)` 之前）检查 `if getattr(args, "backfill", False):` → 向 `sys.stderr` 打印退役诊断并 `return 2`；删除原 `await backfill_content_hash(conn)` 分支。
  - `backend/app/scheduler_main.py`：保留 `TRAINING_SETS_DIR` 绝对路径启动守卫，更新 `:63` 注释说明 `file_path` 为相对文件名、web 与 scheduler 各通过本侧 `TRAINING_SETS_DIR` 定位同一目录。

- [ ] **Step 4: 运行生成侧测试、G3 符号检查及提交前全套后端测试（保持冻结 SQLite DDL 不变）**
  Run:
  ```bash
  cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_generate_training_sets.py tests/test_b2_reconnect_integration.py tests/test_insert_schema_version_guard.py tests/test_training_set_ddl_no_drift.py -q -rs && \
  "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -c "import generate_training_sets as m; assert all(s in dir(m) for s in ('main','generate_one_training_set','generate_batch','backfill_content_hash'))" && \
  "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/ -q
  ```
  Note: 第二条命令仅对应 `scripts/acceptance/plan_b2_generate_training_sets.sh:17` 的 **G3 符号存在性检查**（该历史验收脚本内的 G4 旧签名检查与 G8 分支 diff 检查属 Plan B2 历史文本，不作修改亦不触发放宽）。
  Expected: 全通过，`0 failed, 0 skipped`。

- [ ] **Step 5: 提交 Task 3**
  ```bash
  git add backend/generate_training_sets.py backend/app/scheduler_main.py backend/tests/test_b2_reconnect_integration.py backend/tests/test_generate_training_sets.py
  git commit -m "feat(generator): register canonical relative file_path and retire --backfill fail-closed"
  ```

---

### Task 4：容器与环境变量配置（`docker-compose.yml`、`.env.example` 与部署覆盖守卫）

**Files:**
- Modify: `backend/docker-compose.yml`
- Modify: `backend/.env.example`
- Modify: `backend/tests/test_env_example_coverage.py`
- Modify: `backend/tests/test_compose_deployment.py`

- [ ] **Step 1: 更新配置与 Compose 结构守卫测试（Red）**
  - `backend/tests/test_env_example_coverage.py`：将 `"TRAINING_SETS_DIR"` 从 `OUT_OF_SCOPE_KEYS` 移入 `ENV_FILE_KEYS`。
  - `backend/tests/test_compose_deployment.py`：
    - 更新 `test_training_sets_mount_is_readonly_at_fixed_container_path` 适配长格式 bind：`isinstance(v, dict)`、`v.get("type") == "bind"`、`v.get("target") == TRAINING_SETS_CONTAINER_PATH`、`v.get("read_only") is True`、`v.get("bind", {}).get("create_host_path") is False`；
    - 更新 `test_training_sets_host_dir_uses_required_variable_syntax`：校验长格式 bind 项 `str(v.get("source", ""))` 以 `"${TRAINING_SETS_HOST_DIR:?"` 开头、`"}"` 结尾且不含 `"${TRAINING_SETS_HOST_DIR:-"`；
    - 新增 `test_api_sets_fixed_training_sets_dir_env`：断言 `_services()["api"]["environment"].get("TRAINING_SETS_DIR") == TRAINING_SETS_CONTAINER_PATH`。

- [ ] **Step 2: 运行测试确认红灯**
  Run: `cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_compose_deployment.py tests/test_env_example_coverage.py -q -rs`
  Expected: 失败。

- [ ] **Step 3: 修改 `backend/docker-compose.yml` 与 `backend/.env.example`**
  - `backend/docker-compose.yml`：
    - `services.api.environment` 固定注入 `TRAINING_SETS_DIR: /data/training-sets`（更新 `:68-70` 注释）；
    - `services.api.volumes` 改长格式只读 bind + `create_host_path: false`（更新 `:90-104` 注释移除过时 PR-2 遗留警告）；
    - （⚠️ `:41-42` 的 `15 个约束` 注释留待 Stage 2 与 `schema.sql` 同步升至 `16`。）
  - `backend/.env.example`：添加 `TRAINING_SETS_DIR=/data/training-sets` 及注释区分宿主目录 vs 进程根目录。

- [ ] **Step 4: 运行配置、Dockerfile 守卫及提交前全套后端测试确认全绿**
  Run: `cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_compose_deployment.py tests/test_env_example_coverage.py tests/test_dockerfile.py -q -rs && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/ -q`
  Expected: 全通过，`0 failed, 0 skipped`。

- [ ] **Step 5: 提交 Task 4**
  ```bash
  git add backend/docker-compose.yml backend/.env.example backend/tests/test_compose_deployment.py backend/tests/test_env_example_coverage.py
  git commit -m "chore(compose): inject TRAINING_SETS_DIR and enforce create_host_path=false bind"
  ```

---

### Task 5：Migration `0006`、存量迁移/回滚 `p11c` 与 NAS 部署手册门控修正

> ⛔ **原子边界说明**：为了确保仓内每个提交下全套 `pytest` 均 100% 绿灯，本 Task **暂不修改** `p11` 与 `p15` SQL 中的 3 行 `file_path`——活 `p11`/`p15` 与消费它们的 P4 重建工具/闭合守卫已在 **Task 6 同一次提交**内同步切换！同时本 Task 严禁触碰 `schema.sql`、`p6b`、`business_catalog_fingerprint.txt`、`p11b`、`p4_3_v2_manifest_tuples.json`、`expose.sh`。

**Files:**
- Create: `docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql`
- Create: `docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql`
- Create: `backend/sql/migrations/0006_training_sets_relative_file_path/forward.sql`
- Create: `backend/sql/migrations/0006_training_sets_relative_file_path/rollback.sql`
- Create: `backend/sql/migrations/0006_training_sets_relative_file_path/triage.sql`
- Create: `backend/sql/migrations/0006_training_sets_relative_file_path/README.md`
- Create: `backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh`
- Modify: `docs/runbooks/2026-08-24-qmt-nas-deployment.md`
- Modify: `backend/sql/migrations/0005_schema_version_fail_closed/README.md`（重定向已有 NAS 卷迁移步骤至 `docs/runbooks/2026-08-24-qmt-nas-deployment.md` 唯一权威入口，消除“跑完 `0005` 立刻拿最终 HEAD 的 63 项 P6b 跑在 62 项库上”冲突指引）
- Modify: `backend/tests/test_migrations.py`
- Modify: `backend/tests/test_deployment_source_texts.py`

- [ ] **Step 1: 在 `backend/tests/test_migrations.py` 新增 `MIG_0006` Stage 1 静态检查（Red）**
  - `test_migration_0006_has_five_piece_set`：`forward.sql`、`rollback.sql`、`triage.sql`、`README.md`、`rehearse.sh`（可执行权限）全部存在；
  - `test_migration_0006_forward_rollback_and_triage_are_valid_postgres`：`pglast.parse_sql` 解析 `forward.sql`、`rollback.sql` 与 `triage.sql` 均通过（`triage.sql` 且要求含 `BEGIN READ ONLY` 与 `ROLLBACK` 事务块）；
  - `test_migration_0006_readme_triage_sql_matches_canonical_file`：从 `0006/README.md` 提取五态分诊 Markdown 代码块（**仅剥离首行围栏 ```` ```sql\n ```` 与末行闭合围栏 ```` ``` ````（及闭合围栏后紧跟换行）而不调用 `.strip()`**），直接断言抽出文本按 UTF-8 编码后的原始字节与 `triage.sql.read_bytes()` 完全逐字节相等（保留全部空白、换行格式与末尾换行，防双份漂移）；
  - `test_migration_0006_forward_adds_check_and_comment`：
    - `_sql_normalized` 检查 `add constraint ck_training_sets_file_path_relative check`、`position('..' in file_path) = 0`、`char_length(file_path) <= 255` 与 `comment on column training_sets.file_path is`；
    - **通过 `pglast` AST 直接抽取 `Constraint.raw_expr` 的 `A_Expr` 节点（绝不走 lowercased `_sql_normalized`）**：校验左操作数为 `ColumnRef("file_path")`、操作符名称精确为 `"~"`（拒绝 `"~*"` 或 `"!~"`）、且右操作数字符串常量精确等于 `'^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$'`（保留大小写双区间 `[A-Za-z0-9]`）；
    - 原文注释包含 `NOT VALID` 与 `VALIDATE CONSTRAINT`；
  - `test_migration_0006_rollback_drops_constraint_and_clears_comment`：包含 `drop constraint if exists ck_training_sets_file_path_relative` 与 `comment on column training_sets.file_path is null`；
  - `test_rehearse_script_braces_vars_before_cjk` 已覆盖 `0006/rehearse.sh`。

- [ ] **Step 2: 运行 `test_migrations.py` 确认新用例红灯**
  Run: `cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_migrations.py -q -rs`
  Expected: `test_migration_0006_*` 失败。

- [ ] **Step 3: 编写 `p11c` 与 `p11c-rollback` 数据迁移脚本**
  - `docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql` 与 `docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql` 均严格满足：
    - 置于 `BEGIN;` 之前的 `\set ON_ERROR_STOP on`；
    - 单事务 `BEGIN; ... COMMIT;` + `LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;`；
    - 双 `TEMP TABLE ... ON COMMIT DROP`（仅含 `p4_3_v2_manifest_tuples.json["new"]` 3 个 v2 指纹，绝不出现任何 v1 指纹）+ 6 列逐一配对与 `o.file_path = '/data/training-sets/' || n.file_path` 校验 + 完整 7 元组双向 `EXCEPT ALL` 前置/后置门 + 主键与生命周期 4 列（`status`/`lease_id`/`lease_expires_at`/`reserved_at`）快照 `IS NOT DISTINCT FROM` 零变更检查；
    - `p11c-rollback` 额外在前置 `DO $$` 显式查询 `pg_constraint` JOIN `pg_class` JOIN `pg_namespace`（限定 `n.nspname = 'public' AND c.relname = 'training_sets'`）确认 `ck_training_sets_file_path_relative` **已不存在**，否则 `RAISE EXCEPTION`。

- [ ] **Step 4: 编写 `0006_training_sets_relative_file_path/` 五件套**
  - `forward.sql` & `rollback.sql`：按 Spec §3.5.2-1/2 实现。
  - `triage.sql`（唯一权威只读五态分诊 SQL，绝不在 `BEGIN READ ONLY` 内写 `CREATE TEMP TABLE` —— PostgreSQL 15 会当场拒绝）：以单条可执行 `BEGIN READ ONLY; ... ROLLBACK;` SQL，用 typed **`WITH p11c_old_expected(...) AS (VALUES ...), p11c_new_expected(...) AS (VALUES ...)` CTE** 对照 `public.training_sets`（完整 7 元组双向 `EXCEPT ALL`）、`pg_constraint`（分开统计 `con_any` 与 `count(*) FILTER (WHERE con.contype = 'c' AND con.convalidated = true) AS con_valid`）、以及 `pg_attrdef`（查询 `public.training_sets.schema_version` 默认值表达式 `sv_default`）：
    - 判定优先级明确为 **`S-UNKNOWN` 严厉兜底优先，只有全部条件正相匹配才进合法态**：
      - `S-PRE0005`（**仅**当 `n_total=3 AND old_extra=0 AND old_missing=0 AND con_any=0 AND sv_default = '1'` 时成立，绝不允许仅凭 `DEFAULT 1` 跳过行内容校验）→ 跑 `0005/forward.sql` 后重跑 `triage.sql` 进 `S0`；
      - `S0`（`n_total=3 AND old_extra=0 AND old_missing=0 AND con_any=0 AND sv_default IS NULL`）→ 跑 `p11c` 后重跑 `triage.sql` 进 `S1` → `0006/forward.sql` → `S2`；
      - `S1`（`n_total=3 AND new_extra=0 AND new_missing=0 AND con_any=0 AND sv_default IS NULL`）→ 跳过 `p11c`，跑 `0006/forward.sql` 后重跑 `triage.sql` 进 `S2`；
      - `S2`（`n_total=3 AND new_extra=0 AND new_missing=0 AND con_any=1 AND con_valid=1 AND sv_default IS NULL`）→ 同步并运行新版 P6b 63/63 PASS；
      - **`S-UNKNOWN`**（除以上四个确定态外的**一切**情况，包含 `sv_default = '1'` 但行漂移/已是相对路径/`con_any > 0`、`con_any=1 & con_valid=0`、行数≠3、7 元组任一列不符）→ **无条件停机**，零写库、零 `P6-RESET`。
  - `README.md`：内联展示并逐字节对齐 `triage.sql`（通过 `test_migration_0006_readme_triage_sql_matches_canonical_file` 锁死）；明确声明 `docs/runbooks/2026-08-24-qmt-nas-deployment.md` 为 NAS 上线总控唯一入口；补充 `0006/rollback.sql → p11c-rollback` 回滚顺序（回到 `S0` 后须跑 `b9ceb359` 的 62 项 P6b 校验后再启回旧版镜像）。
  - `rehearse.sh`（`chmod +x`，全部变量 `${VAR}`、无 `source .env`、所有 `INSERT INTO training_sets` 显式含 `schema_version`）：
    - 固定历史提交 `PRE_MIGRATION_SHA="b9ceb359"`（`0005` 基线）与 `PRE_0005_SHA="6760955"`（含 `DEFAULT 1` 的 `0004` 后状态，同 `0005/rehearse.sh:58`），启动时校验两提交形状（防自证空转）；
    - 支持 `--stage1`、`--generate-snapshot`（Stage 2 直接输出新版 `business_catalog_fingerprint.txt` 文本与完整 `pg_catalog` P6b 列/约束/索引定义集合）、以及无参全量模式（Stage 2 跑全库）；
    - **直接执行 `"${SCRIPT_DIR}/triage.sql"`**（绝不维护任何单独等价副本）：
      - **`db_pre0005`（正向 `S-PRE0005 → S0 → S1 → S2` 迁移演练）**：加载 `PRE_0005_SHA:backend/sql/schema.sql`（含 `DEFAULT 1`），插入 3 行 NAS v2 绝对路径行 → 断言分诊查询返回 **`S-PRE0005`** → 执行 `0005/forward.sql` → 断言分诊查询推进为 **`S0`** → 接跑 `p11c` → **`S1`** → `0006/forward.sql` → **`S2`**；
      - **`db_migrated`**（净库 `0005` 基线迁移 + S1 断点恢复 + 早于 `p15` 的回滚往返 + 重前向 + `p15`）：
        1. 加载 `PRE_MIGRATION_SHA:backend/sql/schema.sql`，插入 3 行混合生命周期旧路径行（`unsent` / `reserved`+lease / `sent`+lease）；
        2. 验证分诊查询返回 **`S0`**；实证直跑 `0006/forward.sql` 必报 SQLSTATE `23514` + `ck_training_sets_file_path_relative`；
        3. 执行 `p11c`，校验生命周期 4 列不变且分诊查询返回 **`S1`**；重跑 `p11c` 必报 `P11C GATE FAIL` 且 0 行改动；
        4. 从 S1 续跑 `0006/forward.sql`，验证分诊查询返回 **`S2`**（全量模式下新版 `p6b` 63/63 PASS）且混合生命周期 4 列完好；
        5. **在任何 `p15` 之前执行回滚往返**：先验不删约束直接跑 `p11c-rollback` 必拒；按序执行 `0006/rollback.sql` → `p11c-rollback` → 断言分诊查询回到 **`S0`**、3 行回到绝对路径、混合生命周期 4 列逐字节完好、且用 `git show "${PRE_MIGRATION_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql"` 验证 `0005` P6b 62/62 PASS；
        6. **重前向与真实 `p15` 复位**：执行 `p11c` → `0006/forward.sql` → 验证分诊查询回到 **`S2`**（全量模式下新版 `p6b` 63/63 PASS）→ 执行仓内 `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`（注：Task 6 已将其与活 `p11` 同步为相对路径，Task 7 运行 `--stage1` 时直接使用仓内真文件；无需构造投影替身），断言 3 行干净回到 `unsent` + `NULL` leases；
      - `db_probes`（约束边界探针，独立干净库迁移至 `0006`）：
        1. 验证合法小写/大写相对名（`000001.SZ_1756656000.zip`、`A.zip`、`1.zip`）与 **恰好 255 字符**文件名 `INSERT` 成功；
        2. 12 类反例（含 256 字符超长、大写扩展名 `.ZIP`、非 ASCII、绝对路径、子目录、`a..b.zip`、`a\b.zip`、`.hidden.zip`、尾部 `\n`、无后缀 `'f'` 等）逐条以单引号 heredoc `<<'SQL'` 执行 `DO $$ ... EXCEPTION WHEN check_violation THEN GET STACKED DIAGNOSTICS ... END $$;`（若插入意外成功则 `RAISE EXCEPTION` 判失败），断言精确 `SQLSTATE = '23514'` 与 `CONSTRAINT_NAME = 'ck_training_sets_file_path_relative'`；
      - `S-UNKNOWN` 分诊对照组（**每个场景均使用各自独立的干净 3 行库，绝不复用已插入探针行或已加约束的 `db_probes`**）：
        - (a) 干净 S1 库（恰好 3 行相对路径 `n_total=3, new_extra=0, new_missing=0`、无约束、`sv_default IS NULL`）加 `ALTER TABLE public.training_sets ADD CONSTRAINT ck_training_sets_file_path_relative CHECK (...) NOT VALID;` → 运行同一只读分诊查询实证返回 `n_total=3, new_extra=0, new_missing=0, con_any=1, con_valid=0, state='S-UNKNOWN'`；
        - (b) 干净 S1 库加同名非 CHECK 约束 `ALTER TABLE public.training_sets ADD CONSTRAINT ck_training_sets_file_path_relative UNIQUE (file_path);` → 实证返回 `n_total=3, new_extra=0, new_missing=0, con_any=1, con_valid=0, state='S-UNKNOWN'`；
        - (c) 干净 S2 库（恰好 3 行、`con_any=1, con_valid=1`）改坏其中 1 行的 `stock_name` 或 `content_hash`（保持 3 行不增删，专测 7 元组漂移）→ 实证返回 `n_total=3, new_extra=1, new_missing=1, state='S-UNKNOWN'`；
        - (d) **`DEFAULT 1` 混合异常对照组**：从含 `DEFAULT 1` 的库把行改成相对路径（或篡改 1 行 `stock_name`）→ 实证同一分诊查询仍返回 **`S-UNKNOWN`** 而非 `S-PRE0005`（证明 `DEFAULT 1` 存在绝不会越过 `S-UNKNOWN` 检查允许写库）；
      - `db_fresh`（Stage 2 全量模式）：加载最新 `schema.sql`，运行新版 `p6b` / `p11` / `p15` 并校验三方活目录指纹相等。

- [ ] **Step 5: 同步可执行 NAS 部署手册、补充口令脱敏文本守卫与重定向 `0005/README.md` 消除双权威冲突**
  1. **修改 `backend/sql/migrations/0005_schema_version_fail_closed/README.md`（`:59-64, :93-186`）**：
     - 保留 `0005` 历史背景、无风险论证与本地 `./rehearse.sh` 说明；
     - 同步更新 `:93-95` 对 `deployment.md:119` 的引用提示（消除旧误述），并撤销其独立的“从当前仓库同步 P6b 并在 `0005` 后直接执行 P6b”旧指引，改为**明确重定向至 `docs/runbooks/2026-08-24-qmt-nas-deployment.md` 作为 NAS 已有生产卷迁移与验证的唯一权威规程**（注释说明自 `0006` 合入后，最终 HEAD 的 63 项 P6b 仅在完成 `0005 → p11c → 0006` 到达 `S2` 后运行，严禁在中间 62 项库上执行）。
  2. **同步在 `backend/tests/test_deployment_source_texts.py` 增加防泄密断言**：
     - 断言 `docs/runbooks/2026-08-24-qmt-nas-deployment.md` 中**严禁出现**裸打印未解析 `docker compose config --format json` 到标准输出的命令（必须管道给远端解析脚本仅输出脱敏状态哨兵），亦**严禁出现**把含口令 `$DATABASE_URL` 直接放进 `psql` 命令行参数的写法（仅允许 `PGPASSWORD` 环境变量或 stdin/`PGPASSFILE`）。
  3. **修改 `docs/runbooks/2026-08-24-qmt-nas-deployment.md`**（严格遵守 `Global Constraints` 中的 B50 与 P7 守卫要求；不碰 `expose.sh`；不改历史 `p11b` SQL；Stage 1 暂保留 `15 约束 / 62 项` 字样待 Task 8 升为 `16 / 63`）：
     1. **修正 P4 `:119` `$WT` 锚点并落实先 P4 后 P5-pre 卷身份三路分流、零口令回显认证与迁移脚本同步**：
        - **明确修正 `deployment.md:119` 的 `$WT` 定义**：改为「`WT` = 本机仓库**根目录**的绝对路径」（删除“里 `backend` 目录”误述，与 `:128-146` 命令的 `"$WT/backend/..."` / `"$WT/docs/..."` 及 `0005/README.md:70-74` 完全对齐）；
        - **先跑 P4 同步（不碰 `.env`），再钉死 NAS 目标并检查 `kline-trainer_pgdata` 卷存在性**：
          - P4 仅同步仓库 HEAD 文件（含 `docker-compose.yml` 与脚本/SQL，绝不写 `$DIR/.env`）；
          - 随后经 `ssh $NAS` 通过 P3 目录身份门（`grep -qx kline-trainer-deploy $DIR/.kline-trainer-deploy`）、NAS 本机 `docker info` 与 **`grep -qx 'name: kline-trainer' "$DIR/docker-compose.yml"`** 钉死目标与项目名（避免无 `.env` 新卷上跑 `docker compose config` 因必填 `:?` 失败，并禁止在未限定目标的本地/错误 Docker context 上判卷）；
          - 再运行 `VOL_LIST="$(docker volume ls --format '{{.Name}}')"` 并明确要求该命令**退出码必须为 `0`**（⛔ 严禁写 `docker volume ls ... | grep -qx ... || echo VOLUME_ABSENT`），随后对 `${VOL_LIST}` 执行精确行匹配（`grep -qx 'kline-trainer_pgdata'`）分流：
          - 若为 **全新空卷（`VOLUME_ABSENT`）**：P5 单行命令（执行者：**你**，口令不入屏幕或模型上下文）内联使用 **`test ! -e "$DIR/.env"` 与 `set -C`（noclobber）** 强制防覆写；若 **`$DIR/.env` 已存在却判 `VOLUME_ABSENT`**，立即停机按只读排查指引先核查是否连错 NAS/Docker context 或误判卷名，仅在确认无历史数据卷且经人工显式确认后将旧 `.env` 归档移走再重跑 P5；否则正常执行 **P5 写入新凭据** → **P6 加载 HEAD `schema.sql` 建库** → **新版 P6b（63/63 PASS，无存量 3 行不跑 `triage.sql`）** → **P7 复制并校验 3 个 v2 ZIP CRC32**；
          - 若为 **已确认无生产数据的半成品新卷（仅当此前全新建库在 P6 建卷后至 P11 插入真 3 行前中断，且操作者明确确认该卷无任何历史生产数据时，绝不削弱生产分诊）**：保留既有 `$DIR/.env`（⛔ **严禁重跑 P5 覆写密码**），确认 `db` 已启动后先执行下方同款 **零暴露 `api` Compose 网络 `db:5432` 正/反双向口令认证校验**，再只读核查库内状态与宿主机 `$DIR/training-sets/` ZIP 产物按以下三分支精确续跑（其余任意状态立即判为 **`S-UNKNOWN` 停机**）：
            - **F1（空库未灌 schema 或 P6b 失败且 `training_sets` 不存在或 0 条业务行）**：加载 HEAD `schema.sql` 并校验新版 `p6b` 63/63 PASS → 执行 **P7** 复制并核对 3 个 v2 ZIP CRC32 → 从 P8 续跑；
            - **F2（新版 `p6b` 63/63 PASS 且 `training_sets` 精确 `0` 行）**：先核实 `$DIR/training-sets/` 已存在全部 3 个 v2 ZIP 且逐一通过 `deployment.md:572-581` CRC32 指纹校验（若任一缺失或未过检，须先完成 **P7**）→ 再从 P8（脱敏回环端口检查与 `/health`）→ P9 → P10 → P11 → P11 后 3 行下载烟测续跑；
            - **F3（新版 `p6b` 63/63 PASS 且 `training_sets` 仅含 P9 烟测行 `'none-a.zip'`/`'none-b.zip'` 且 `0` 条真实业务行）**：先核实 P7 3 个 v2 ZIP 与 CRC32 完好，并**先完成 P8 脱敏回环端口检查与 `/health == {"status":"ok","repository":"asyncpg"}`** 确认 `api` 正常且仅绑回环；随后仅当操作者持有此前已完整通过 **P9 B.1–B.4**（`deployment.md:684-715`）的明确记录时，才在 `P10` 清理归零后直接进 P11 → P11 后 3 行下载烟测；否则 `P10` 归零后必须重跑 **P9 → P10 → P11 → P11 后 3 行下载烟测**；
          - 若为 **已有生产卷（`VOLUME_EXISTS`）**：⛔ **严禁执行 P5 重新生成密码并覆写 `$DIR/.env`**（会致 PG 认证失败）；改为保留并验证既有 `$DIR/.env`（`sed 's/=.*/=<hidden>/' .env`），随后执行**零密码回显的正/反双向口令认证证明**（对齐 `deployment.md:215` 安全边界：由“你”执行或通过单条 `ssh $NAS` 命令在 NAS 远端完成——远端 `python3` 通过管道接收 `docker compose config --format json`，内存中取出 `services.api.environment.DATABASE_URL` 拆出用户/库名/端口/`db:5432` 目标并通过子进程 env 中的 **`PGPASSWORD`**（或 stdin/`PGPASSFILE`）传给同 Compose 网络一次性 `psql` 客户端，**严禁将完整 Compose JSON、口令或 `DATABASE_URL` 打印到 stdout/stderr 或放进命令行参数**；正例断言输出 `1`、错口令哨兵断言报 `password authentication failed`，仅回显脱敏哨兵 **`AUTH_POS_OK` / `AUTH_NEG_OK`**）；
        - **已有生产卷迁移脚本显式 staging 与逐字节核对**（已在 P4 执行，补齐 P4 `:140` 原未涵盖的文件）：同步仓内 `backend/sql/migrations/0005_schema_version_fail_closed/{forward,rollback}.sql`、`docs/runbooks/2026-12-02-qmt-nas-p11c-{relativize,rollback}-file-path.sql`、`backend/sql/migrations/0006_training_sets_relative_file_path/{forward,rollback,triage}.sql` 及其余已更新 runbook SQL（`p6b` / `p11` / `p15`）至 `$DIR/sql/...` 并执行 `diff -q` / SHA-256 逐字节一致性核对后，方可执行下述统一迁移序列。
     2. **P6（`:235-248`）与「已有生产卷唯一有序迁移规程」**：
        - P6 第一步再次确认 `VOLUME_EXISTS` 时严禁直接走 `P6-RESET`（`P6-RESET` 仅限显式独立授权的销毁重建；半成品新卷走前述 F1/F2/F3 规程），已有生产卷立即转入唯一有序执行序列：
          1. 停止所有写者与对外入口（`api`、`scheduler`、B2 CLI，并确认 `tailscale serve status` 为 `No serve config`）；
          2. 直接执行 **`$DIR/sql/migrations/0006_training_sets_relative_file_path/triage.sql`**（唯一权威只读五态分诊 SQL）：
             - **先检 `S-UNKNOWN` 兜底优先**：凡属 `S-UNKNOWN`（含 `DEFAULT 1` 却行漂移/非预期的任何异常）**立即无条件停机**，仅只读导出 `training_sets` 与 `pg_constraint` 现场供人工排查，严禁任何写库或 `P6-RESET`；
             - 若精准确认为 **`S-PRE0005`**（`n_total=3 AND old_extra=0 AND old_missing=0 AND con_any=0 AND sv_default='1'`）→ 仅跑 `0005/forward.sql`（⛔ 此时数据库处于中间 62 项状态，严禁跑最终 HEAD 63 项 P6b）→ 复跑 `0006/triage.sql` 确认进入 **`S0`**；
             - 若为 **`S0`** → 执行 `p11c` → 复跑 `0006/triage.sql` 确认为 `S1` → 执行 `0006/forward.sql` → 复跑 `0006/triage.sql` 确认为 `S2`；
             - 若为 **`S1`** → 跳过 `p11c`，直接续跑 `0006/forward.sql` → 复跑 `0006/triage.sql` 确认为 `S2`；
             - 若为 **`S2`** → 跳过 `p11c` 与 `0006/forward.sql`；
          3. **仅在进入 `S2` 终态后**，同步新版 P6b 并校验 **63/63 PASS**（若因故回退旧版镜像，须先跑 `0006/rollback.sql → p11c-rollback` 回到 `S0`，并用历史 `b9ceb359` 的 62 项 P6b 快照与绝对路径七元组校验通过后方可启回旧镜像）。
     2. **P6b（`:452-485`）**：区分全新空卷 vs 半成品新卷 F1 vs 已有数据卷（已有卷严禁走 `P6-RESET`），修订 `:484` 冲突指引，明确既有生产卷在完成 `0005 → p11c → 0006` 后与新版 P6b 63/63 完全吻合，仅全新空卷意外旧形状才停下来 `P6-RESET`。
     3. **P8（`:587-635`，直接插在 `:618` `docker compose up -d api` 之前并区分已有卷 vs 全新卷）**：
        - **启动前强制脱敏渲染配置与入口硬门控**（必须在执行 `:618` `docker compose up -d api` **之前**全部通过）：
          1. 确认「轨道 D 切片二已部署 **且** 共用 fixture E2E 已通过」、`tailscale serve status` 为 `No serve config`、`TRAINING_SETS_HOST_DIR` 权限受控并与 B2 CLI / B4 一致、已有卷已完成 `S2` 与 P6b 63/63（或新卷已完成 F1/P6b 63/63）；
          2. **以与后续 `:618` `up` 完全一致的 Compose 调用方式与受控环境**，通过 NAS 本机管道执行 `docker compose config --format json | python3 -c ...`（仅在 NAS 远端内存中校验，**严禁将配置 JSON、口令或 `DATABASE_URL` 打印到屏幕/模型上下文**），硬断言渲染出的 `services.api.ports` **有且仅有一项绑定**且精确等于 `host_ip == "127.0.0.1"`、`published == "8010"`（或 `8010`）、`target == 8000` 并只输出 **`PORTS_OK`**（否则当场中止，绝不在启动后再发现暴露到 LAN）；
        - 用上述同一 Compose 调用执行 `:618` 启动 `api`（并明确操作纪律：若更换/重建宿主机 `TRAINING_SETS_HOST_DIR` 目录本身，运行中的容器 bind mount 会继续锚定旧宿主 inode，必须先停全部写者、`docker compose up -d --force-recreate api` 重建绑定并复跑 `/health` 与下载验证），保留 `docker compose ps`（确认 `127.0.0.1:8010->8000/tcp`）作纵深复核并校验 `/health == {"status":"ok","repository":"asyncpg"}` 后分两路：
          - **已有生产卷（表内已有 3 行）**：在 **P8 原地**执行 **3 行回环只读下载烟测**（8 列前快照 → 3 次 `GET /training-set/{id}/download` 验 `200`/`application/zip`/`Content-MD5`/CRC32 → 8 列后快照与 `id` 集合全等）→ **跳过 P9/P10/P11**（写烟测会消耗库存、P11 仅限空表），直接进 **P11b**；
          - **全新空卷 / F2 新卷（此刻 0 行）**：P8 只验 `/health`（禁止空表 0 下载放行！）→ 按序执行 **P9 → P10 → P11（`:746` PASS）** → **紧接在 P11 之后强制执行上述同一套 3 行回环只读下载烟测** → 进 **P11b**（F3 在完成 P8 脱敏端口检查与 `/health` 后从 P10 清理接续）。
     4. **P9/P10/P11 路由与 `:746` 去混淆（`:646-752`）**：标注已有卷绕过 P9–P11，全新卷走 P9→P10→P11→**P11 后 3 行下载烟测**→**P11b**→P12；修订 `:746` 移除过时的“存量生产库就地升级走 P11b”字样。
     5. **P9 烟测 SQL（`:655`, `:687`）与排障表（`:977`）**：更新为 `'none-a.zip'` / `'none-b.zip'` 与相对 `file_path` 核查。
     6. **P12 / P15 / P16 实际开放与重开硬门（`:781-787`, `:924-926`, `:961-966`）**：
        - 在 **`## P12`（`:781-787`）** 执行 `$DIR/2026-08-24-qmt-nas-expose.sh open 7200` **之前**写死完整硬前置条件 checklist：
          1. 轨道 D 切片二已部署且共用 fixture E2E 已通过；
          2. 回环 3 行只读下载烟测（`/health` + `200`/`Content-MD5`/CRC32 + 8 列与 `id` 集合全等）已通过；
          3. **必须在每一次打开或重新打开 `P12` 之前**，**当场重新执行 `## P11b`（`tailscale status --json` peer 检查）并取得当前 `GATE PASS`**（不可沿用历史结果）；
          4. **必须在每一次打开或重新打开 `P12` 之前**，查实表中总行数与当前可租约行数**同时精确等于 `3`**：
             `SELECT count(*) AS total_rows, count(*) FILTER (WHERE status = 'unsent' OR (status = 'reserved' AND lease_expires_at <= NOW())) AS reservable_rows FROM training_sets;`
             - 若 `total_rows <> 3`（即使多出的第 4 行处于 `'sent'`）：**立即停机排查**（否则 P14 G3 与严格 3 行 P15 均会失败）；
             - 若 `total_rows = 3` 且 `reservable_rows < 3`（旧验收遗留 `sent` 或未过期 `reserved` 行）：必须保持对外入口关闭停下，完成经授权的 **`P15` 复位 + 手机删 App 重装**后再复核 `total_rows = 3 AND reservable_rows = 3`；
          5. **在任何 exact-3-row `P14` / `P15` 验收窗口结束之前，严禁解封或启动 B2 生成器 CLI 与 B4 `scheduler`**（因为 P14 G3 期望表中恰好 3 行变为 `sent`，且 P15 会以严格 3 行七元组闸拒绝任何多出的行）。
        - 同步修改 **`deployment.md:821`（看门狗失效/续期失败指引）、`P15`（`:924-926`）与 `P16`（`:966`）的重开路由**：将 `:821` 原“按提示重跑 `open`”与全部重试重开路径统一强制串联为 **`P16 close` → `P15` 复位 + 手机删 App 重装（缺一作废 G2/G4，不可省略）→ 复查 `total_rows = 3 AND reservable_rows = 3` → 当场重跑 `P11b` peer 检查 → 回到 `P12 open`**，绝不允许从 `:821`、P15 或 P16 跳过复位/重装或 P11b 直接重开 `open`。
        - 只有 P14 全项收官并按 P16 关闭对外入口、确认不再跑 exact-3-row P15 验收后，才允许按同一 `TRAINING_SETS_HOST_DIR` 解封启用 B2 CLI / B4 `scheduler`。

- [ ] **Step 6: 运行静态守卫及提交前全套后端测试（确认全套绿灯）**
  Run:
  ```bash
  bash -n backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh && \
  (cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_migrations.py tests/test_insert_schema_version_guard.py tests/test_deployment_source_texts.py tests/test_rebuild_closure_guards.py tests/test_env_example_coverage.py -q -rs && \
   "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/ -q)
  ```
  Expected: 全通过，`0 failed, 0 skipped`（此时 `p11`/`p15` 尚未切换，全仓守卫零破坏）。

- [ ] **Step 7: 提交 Task 5**
  ```bash
  git add docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql \
          docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql \
          docs/runbooks/2026-08-24-qmt-nas-deployment.md \
          backend/sql/migrations/0005_schema_version_fail_closed/README.md \
          backend/sql/migrations/0006_training_sets_relative_file_path \
          backend/tests/test_migrations.py \
          backend/tests/test_deployment_source_texts.py
  git commit -m "feat(migrations): add 0006, p11c cutover/rollback, and NAS P6/P6b/P8/P12 rollout gates"
  ```

---

### Task 6：活 `p11`/`p15` 原子切换 + P4 历史/现行双视图重建工具与闭合守卫

**Files:**
- Modify: `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`
- Modify: `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`
- Modify: `backend/rebuild_training_sets.py`
- Modify: `backend/generate_rebuild_sql.py`
- Modify: `backend/tests/test_rebuild_training_sets.py`
- Modify: `backend/tests/test_generate_rebuild_sql.py`
- Modify: `backend/tests/test_rebuild_closure_guards.py`

**Interfaces（模式参数直通实际校验节点）:**
```python
# backend/rebuild_training_sets.py
FilePathMode = Literal["relative", "container"]
def canonical_file_path(stock_code: str, start_datetime: int) -> str: ...
def assert_seven_tuple_shape(rows, *, where: str, expect_schema_version: int,
                             regenerated_hint: bool = False,
                             file_path_mode: FilePathMode = "relative") -> None: ...
def project_rows_to_relative(rows, *, source_mode: Literal["auto", "container", "relative"] = "auto") -> list[dict]: ...
def read_legacy_rows(p11_sql_path, *, file_path_mode: FilePathMode = "container") -> list[dict]: ...
def read_old_snapshot(path, *, file_path_mode: Optional[FilePathMode] = None) -> list[dict]: ...  # 校验同质快照（不自动改变返回值格式），CLI main() 边界统一做单次投影

# backend/generate_rebuild_sql.py
def _prepare_v2_rows(new_rows: Sequence[dict], *, where: str, file_path_mode: FilePathMode = "relative") -> tuple[dict, ...]: ...
def render_p11_sql(template_text: str, new_rows: Sequence[dict], *, file_path_mode: FilePathMode = "relative") -> str: ...
def render_p15_sql(template_text: str, new_rows: Sequence[dict], *, file_path_mode: FilePathMode = "relative") -> str: ...
def render_p11b_sql(old_rows: Sequence[dict], new_rows: Sequence[dict], *, file_path_mode: FilePathMode = "relative") -> str: ...
def _verify_expected_temp_table(create_stmt, insert_stmt, *, table_name: str, expected_rows: Sequence[dict],
                                expect_schema_version: int, file_path_mode: FilePathMode = "relative") -> None: ...
def _verify_p11_body(inner: list, expected_new: Sequence[dict], *, file_path_mode: FilePathMode = "relative") -> None: ...
def _verify_p15_body(inner: list, expected_new: Sequence[dict], *, file_path_mode: FilePathMode = "relative") -> None: ...
def _verify_p11b_body(inner: list, expected_old: Sequence[dict], expected_new: Sequence[dict], *, file_path_mode: FilePathMode = "relative") -> None: ...
def load_rebuild_manifest(path: Path, *, file_path_mode: FilePathMode = "relative") -> RebuildManifest: ...
def verify_generated_sql(sql_text: str, *, kind: Literal["p11", "p15", "p11b"],
                         expected_new: Sequence[Mapping[str, object]],
                         expected_old: Sequence[Mapping[str, object]] | None = None,
                         file_path_mode: FilePathMode = "relative") -> None: ...
def verify_p11c_sql(sql_text: str, *, expected_old: Sequence[Mapping[str, object]], expected_new: Sequence[Mapping[str, object]]) -> None: ...
def verify_p11c_rollback_sql(sql_text: str, *, expected_old: Sequence[Mapping[str, object]], expected_new: Sequence[Mapping[str, object]]) -> None: ...
```

- [ ] **Step 1: 先更新并扩充 P4 与闭合守卫测试（Red）**
  - `backend/tests/test_rebuild_training_sets.py`：
    - 更新 `manifest_row`、`_make_rows` 等现行断言从 `/data/training-sets/...` 改为 `r.canonical_file_path(...)`（同时显式覆盖 `file_path_mode="container"`）；
    - 更新 `:370-420` `_write_synthetic_v1_p11`：当活 P11 切换成相对 `file_path` 后，`_write_synthetic_v1_p11` 负责构造历史 v1 `"container"` 口径 SQL（把其中 `canonical_file_path` 换成 `container_file_path`），保留 `read_legacy_rows` 默认 `"container"` 校验，同时在 `test_read_legacy_rows_refuses_a_regenerated_p11` 与 `test_legacy_rows_are_parsed_from_the_real_sql_by_a_real_parser` 均确保 `read_legacy_rows(_repo_root() / _P11)` 对已切为第 2 代（含相对路径）的活 P11 仍优先以 `"已经被重新生成过"` fail-closed 拒绝（靠 `assert_seven_tuple_shape` 先核 `schema_version` 与身份再核特定前缀）；
    - 新增 `test_canonical_file_path_and_project_rows_to_relative`（验证 `"container"` → `"relative"`、`"relative"` 幂等校验、新旧混合拒绝、坏前缀拒绝、其余 6 列不变）；
    - 新增 **真实双靶点（`000001.SZ` + `600519.SH`）全 3 个 `PINNED_TARGETS` 的双 CLI 端到端测试 `test_dual_cli_e2e_from_historical_container_snapshot`**：
      - 构造完整确定性只读假连接（覆盖 `000001.SZ` 与 `600519.SH` 两只股票的 6 周期 klines、有效月边界、使 `compute_after_end` 严格算出 `1777996799` / `1782835199` 的完整数据、一致的 `snapshot_source_counts` 前后计数、`fetch`/`fetchrow`/`fetchval`/`execute`/`close` 完整实现，且无任何 mock 绕过投影或清单发布）；
      - 在 `try ... finally` 隔离保存并还原 `tempfile.tempdir`（或子进程调用），向 `rebuild_training_sets.main([... --old-snapshot <unchanged_container_snapshot.json> ...])` 喂入未改动的历史 `"container"` 口径快照（用合成指纹构造，**绝不使用第 1 代真实指纹**），由其真正连跑两轮确定性重建与一次 CLI 边界投影产出清单 JSON；
      - 再直接将真实清单传给 `generate_rebuild_sql.main(["--manifest", ..., "--out-dir", ...])`，断言清单内 `old` 与 `new` 全部为 `"relative"` 且产出 `p11` / `p15` / `p11b` 均通过 `verify_generated_sql(..., file_path_mode="relative")`。
  - `backend/tests/test_generate_rebuild_sql.py`：
    - 现行 `_make_rows` 切至 `r.canonical_file_path(...)`，显式覆盖 `file_path_mode="container"` 对历史 `p11b` 与 `p4_3_v2_manifest_tuples.json` 的校验；
    - **显式迁移既有文本/变异测试锚点**：
      - 更新 `:179-185` `test_format_expected_values_matches_p11_indentation_and_rejects_unsafe_literals` 中的预期字面量，改为相对文件名（`"     '000001.SZ_1756656000.zip', '1111aaaa'),"` 与 `"     '000001.SZ_1762099200.zip', '3333cccc');"`），不含 `/data/training-sets/`；
      - 更新 `:471-491` `test_verify_generated_sql_rejects_partial_expected_columns_or_wrong_values` 中的 `.replace(...)` 变异锚点为规范相对字面量（`"'000001.SZ_1756656000.zip', "` 等），并**显式断言 `assert partial != sql`**（确认该变异真的移除了 `file_path` 列与 3 个值而非空替换）；
      - 更新 `:1221-1231` `test_verify_and_diff_reject_insert_returning_with_and_on_conflict` 中的 `target` 字面量与 `replace(...)` 构造（`:1224-1230`）：将 `target` 改为 `f"     '000001.SZ_1762099200.zip', '{_NEW_HASHES[2]}');"`，并用 **`with_ret = sql.replace(target, target.replace(";", "\n     RETURNING stock_code;", 1), 1)`**（注意**不带多余 `)`**，保留闭合括号仅在分号前注入 `RETURNING stock_code`），并先显式断言 **`pglast.parse_sql(gsql._strip_and_verify_psql_meta(with_ret))` 语法解析成功**，再断言 `verify_generated_sql` 拒绝该变异体（确保并非因语法损坏而假绿）；
    - 新增 `test_verify_p11c_and_p11c_rollback_accept_live_scripts` 及 8 类变异体测试（缺 `\set ON_ERROR_STOP on` / 分裂事务 / 未锁表 / `p11c_old_expected` 与 `p11c_new_expected` 非 6 列+prefix 配对 / 更新非 `file_path` 列 / 缺 4 个生命周期列不变校验 / `p11c-rollback` 未检 `ck_training_sets_file_path_relative` 不存在）。
  - `backend/tests/test_rebuild_closure_guards.py`：
    - `_ordered_rows` 增加透传 `file_path_mode: r.FilePathMode = "container"`（保留 `p4_3_v2_manifest_tuples.json` 与 `p11b` 历史核验）；
    - `_build_v2_candidate_tree` 与 `verify_sql_bundle_against_manifest` 分离 `p11b`（`"container"` 历史视图）与 `p11`/`p15`（经 `r.project_rows_to_relative(..., source_mode="container")` 派生的 `"relative"` 现行视图）；
    - `test_live_repo_closure_after_v2_cutover` 用 `"container"` 视图核历史 `p11b`、用投影 `"relative"` `active_new_rows` 核活 `p11`/`p15`、并用两端视图调用 `verify_p11c_sql` 与 `verify_p11c_rollback_sql` 核两份迁移脚本（不修改历史 `p11b` 与夹具，不改动 `HISTORICAL_OLD_HASH_ALLOWLIST`）。

- [ ] **Step 2: 运行 P4 与闭合守卫测试确认红灯**
  Run: `cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_rebuild_training_sets.py tests/test_generate_rebuild_sql.py tests/test_rebuild_closure_guards.py -q -rs`
  Expected: 失败。

- [ ] **Step 3: 同组切活 `p11`/`p15` 并实现 `rebuild_training_sets.py` 与 `generate_rebuild_sql.py`**
  1. 同步更新 `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql` 与 `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql` 中的 3 行 `file_path` 为 `'000001.SZ_1756656000.zip'` / `'600519.SH_1762099200.zip'` / `'000001.SZ_1762099200.zip'` 并同步 `p11` 顶部注释。
  2. `backend/rebuild_training_sets.py`：
     - 定义 `FilePathMode = Literal["relative", "container"]`、实现 `canonical_file_path`（调用 `validate_relative_file_path`）、保留 `container_file_path`；
     - `manifest_row(gts)` 输出 `canonical_file_path(...)`；
     - `assert_seven_tuple_shape(..., file_path_mode: FilePathMode = "relative")`：**先校验 `schema_version`（带 `regenerated_hint`）再按 `file_path_mode` 比对 `canonical_file_path` / `container_file_path`**（保证再生第 2 代 P11 即使切为相对路径仍触发 `"已经被重新生成过"`，并支持未来非法 mode 报错）；
     - 实现 `project_rows_to_relative(rows, *, source_mode="auto") -> list[dict]`：同质检查（严禁新旧混合）+ 形状检查 + 将 `"container"` 投影为 `"relative"`；
     - `read_legacy_rows(p11_sql_path, *, file_path_mode: FilePathMode = "container")` 保持历史默认；
     - **`read_old_snapshot(path, *, file_path_mode: Optional[FilePathMode] = None) -> list[dict]`**：`file_path_mode is None` 时先判定整段同质性（全 `/data/training-sets/` 或全相对名，混合即拒）并校验形状，原样返回经校验的旧行列表（不隐式改变调用方返回值形状）；
     - **`main()`**：从 `read_legacy_rows` 或 `read_old_snapshot` 取回后，在调用 `rebuild_all()` 前**仅在 CLI 边界执行一次 `old_rows = project_rows_to_relative(old_rows, source_mode="auto")`**，从而保证生成清单 JSON 的 `old` 与 `new` 全部处于 `"relative"` 口径。
  3. `backend/generate_rebuild_sql.py`：
     - 将 `file_path_mode: FilePathMode = "relative"` 真正贯通至 `_prepare_v2_rows`、`render_p11_sql`、`render_p15_sql`、`render_p11b_sql`、`_verify_expected_temp_table`、`_verify_p11_body`、`_verify_p15_body`、`_verify_p11b_body`、`verify_generated_sql`、`load_rebuild_manifest`、`generate_all_sql`（均默认为 `"relative"`，历史校验时显式传 `"container"`）；
     - 新增 `verify_p11c_sql` 与 `verify_p11c_rollback_sql`（共享公共单事务/锁/双期待表/`EXCEPT ALL`/仅改 `file_path` `UPDATE`/4 生命周期列不变 AST 验证助手，避免代码重复；`verify_p11c_rollback_sql` 额外要求前置 `DO` 检 `pg_constraint` 无 `ck_training_sets_file_path_relative`）。

- [ ] **Step 4: 运行全组 P4 / 闭合 / SQL 守卫及提交前全套后端测试确认全绿**
  Run:
  ```bash
  cd backend && "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_rebuild_training_sets.py tests/test_generate_rebuild_sql.py tests/test_rebuild_closure_guards.py tests/test_insert_schema_version_guard.py tests/test_migrations.py tests/test_deployment_source_texts.py -q -rs && \
  "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/ -q
  ```
  Expected: 全通过，`0 failed, 0 skipped`。

- [ ] **Step 5: 提交 Task 6**
  ```bash
  git add docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql \
          docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql \
          backend/rebuild_training_sets.py backend/generate_rebuild_sql.py \
          backend/tests/test_rebuild_training_sets.py backend/tests/test_generate_rebuild_sql.py backend/tests/test_rebuild_closure_guards.py
  git commit -m "feat(rebuild): cut over active p11/p15 to relative paths with dual-view guards"
  ```

---

### Task 7：Stage 1 全量验证与隔离 Docker Compose 生产者-容器端到端演练

- [ ] **Step 1: 全方位检查 Stage 1 并行隔离禁区与历史留档不可变性**
  Run:
  ```bash
  set -euo pipefail
  BASE_SHA="b9ceb359"
  # 1) 全范围隔离审计（由 Python subprocess 直接以原始 bytes NUL 读取 git，彻底规避含换行符/非 UTF-8/带引号路径截断或解码崩溃）
  "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" - "${BASE_SHA}" <<'PY'
  import subprocess, sys

  base_sha = sys.argv[1]
  merges = int(subprocess.check_output(["git", "rev-list", "--merges", "--count", f"{base_sha}..HEAD"]).strip())
  assert merges == 0, f"MERGE_COMMITS_FORBIDDEN: {merges}"
  commits = subprocess.check_output(["git", "rev-list", f"{base_sha}..HEAD"]).splitlines()
  assert commits, "NO_STAGE1_COMMITS"

  status_z = subprocess.check_output(["git", "status", "--porcelain=v1", "-z", "--untracked-files=all"])
  assert not status_z, f"DIRTY_WORKTREE: {status_z!r}"

  changed: set[bytes] = set()
  for c in commits:
      out = subprocess.check_output(["git", "diff-tree", "-z", "--no-commit-id", "--name-only", "-r", "--root", c.decode("ascii")])
      changed.update(p for p in out.split(b"\x00") if p)
  assert changed, "no changed paths captured"

  exact_deny = {
      b"backend/qmt_fsroot.py",
      b"backend/qmt_fetch.py",
      b"backend/qmt_fetch_run.py",
      b"backend/qmt_manifest.py",
      b"backend/qmt_pool.py",
      b"backend/tests/test_qmt_fsroot.py",
      b"backend/tests/test_qmt_fetch.py",
      b"backend/tests/test_qmt_fetch_run.py",
      b"backend/tests/test_qmt_manifest.py",
      b"backend/tests/test_qmt_pool.py",
      b"backend/qmt_pilot_db.py",
      b"backend/sql/schema.sql",
      b"backend/sql/training_set_schema_v1.sql",
      b"docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql",
      b"backend/tests/fixtures/business_catalog_fingerprint.txt",
      b".github/workflows/schema-smoke.yml",
      b"docs/governance/m01-schema-versioning-contract.md",
      b"kline_trainer_modules_v1.4.md",
      b"docs/runbooks/2026-08-24-qmt-nas-expose.sh",
      b"docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql",
      b"backend/tests/fixtures/p4_3_v2_manifest_tuples.json",
  }
  bad = []
  for p in sorted(changed):
      sys.stdout.buffer.write(p + b"\n")
      if p.startswith(b"ios/") or p in exact_deny:
          bad.append(p)
  assert not bad, f"FORBIDDEN_STAGE1_TOUCH_DETECTED: {bad!r}"
  print("ISOLATION_OK")
  PY
  # 2) 逐字节比对两份历史留档 + 冻结 SQLite DDL 并记录 SHA-256
  for f in docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql backend/tests/fixtures/p4_3_v2_manifest_tuples.json backend/sql/training_set_schema_v1.sql; do
    cmp -s <(git show "${BASE_SHA}:${f}") "${f}" || { echo "ARCHIVE_DRIFT: ${f}"; exit 1; }
    shasum -a 256 "${f}"
  done
  echo "ARCHIVES_BYTE_IDENTICAL_OK"
  ```
  Note: 其中 Track C 文件与测试、`docs/runbooks/2026-08-24-qmt-nas-expose.sh`、冻结 SQLite DDL `training_set_schema_v1.sql` 及两份历史留档（`p11b` / `p4_3_v2_manifest_tuples.json`）在 Stage 2 rebase 之后仍属**永久禁区**，Task 8 将在提交后按同一 `-z` 脚本复核。
  Expected: 打印 `ISOLATION_OK`、三份文件 SHA-256 与 `ARCHIVES_BYTE_IDENTICAL_OK`。

- [ ] **Step 2: 运行后端完整 pytest 测试套件（CI 等价 JUnit 0-skip/0-fail/0-error 门）**
  Run:
  ```bash
  cd backend && {
    rc=0
    "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/ -q -rs --junitxml="/tmp/trackb-pytest-stage1.xml" || rc=$?
    "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" - <<'PY' || rc=1
  import sys, xml.etree.ElementTree as ET
  root = ET.parse("/tmp/trackb-pytest-stage1.xml").getroot()
  def total(attr): return sum(int(s.get(attr, 0)) for s in root.iter("testsuite"))
  bad = [f"{n} {l}" for n, l in ((total("skipped"), "skipped"), (total("failures"), "failed"), (total("errors"), "errored")) if n]
  if bad:
      print("FAIL: " + " / ".join(bad)); sys.exit(1)
  print("OK: 0 skipped / 0 failed / 0 errored")
  PY
    rm -f /tmp/trackb-pytest-stage1.xml
    exit $rc
  }
  ```
  Expected: `OK: 0 skipped / 0 failed / 0 errored`，退出码 `0`。

- [ ] **Step 3: 运行 `0006/rehearse.sh --stage1`（本地 Docker `postgres:15.12` 实测）**
  Run: `./backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh --stage1`
  Expected:
  - `db_pre0005`（正向 `S-PRE0005` → `0005/forward.sql` → `S0` → `p11c` → `S1` → `0006/forward.sql` → `S2`）PASS；
  - `db_migrated`（实证 `S0` → 直跑 `0006` 报 `23514` → `p11c` → `S1` + 重跑 `p11c` 拒 → `0006/forward.sql` → `S2` → 早于 `p15` 回滚往返到 `S0` + `0005` P6b 62/62 + 混合生命周期 4 列完好 → 重前向到 `S2` → 实际仓内已切活相对路径的 `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql` 干净复位为 `unsent` + 全 `NULL` leases）PASS；
  - `db_probes`（小写/大写/255 字符通过 + 256 字符及 `.ZIP` 等 12 类反例精确 `23514` & `ck_training_sets_file_path_relative`）PASS；
  - **各自独立的干净 3 行 `S-UNKNOWN` 对照库**（`(a) NOT VALID`、`(b) 同名 UNIQUE`、`(c) 3 行 7 元组漂移`、`(d) DEFAULT 1 却行漂移/相对路径` 四组均经同一 `BEGIN READ ONLY` 分诊查询返回 `S-UNKNOWN`）全部 PASS。

- [ ] **Step 4: 执行完全隔离的本地 Docker Compose 生产者-容器端到端演练**
  ⚠️ 不触碰工作区 `backend/.env` 或宿主机默认 5433/8010 端口，不依赖真实 NAS/QMT Pilot DB：
  1. **统一净化本地 Docker 包装、daemon 校验与无预存对象核验（阻止 `DOCKER_CONTEXT`/`DOCKER_HOST`/外泄 `.env` 误伤或 merge-append override！）**：
     - 定义**唯一统一**的净化 Docker / Compose 包装函数（`env -i` 彻底剥离宿主环境中可能导出的 `DOCKER_CONTEXT`、`DOCKER_CONFIG`、`DOCKER_HOST`、`DATABASE_URL`、`TRAINING_SETS_HOST_DIR`、`API_BIND_HOST`、`DB_BIND_HOST` 等全部变量，全部后续命令严格共用同一封装）：
       ```bash
       LOCAL_DOCKER_HOST="unix:///var/run/docker.sock"
       run_docker() {
         env -i PATH="${PATH}" HOME="${HOME}" DOCKER_HOST="${LOCAL_DOCKER_HOST}" docker "$@"
       }
       run_compose() {
         run_docker compose \
           --project-name "${PROJECT}" \
           --project-directory "${TMP_COMPOSE_DIR}" \
           -f "${TMP_COMPOSE_DIR}/docker-compose.yml" \
           --env-file "${TMP_COMPOSE_DIR}/.env" \
           "$@"
       }
       ```
     - 在整个脚本首行显式开启 `set -euo pipefail` 并生成全新一次性项目名 `PROJECT="trackb-e2e-$$-${RANDOM}"`，在挂载任何清理 `trap` **之前**：
       1. 通过同一 `run_docker info >/dev/null` 显式检验退出码 `0` 验证本地 Docker daemon 可达且非远程上下文；
       2. 通过同一 `run_docker` 执行预存容器与数据卷列表探测，依赖 `set -euo pipefail` 确保两条命令各自退出码为 `0` 后再校验输出为空，且**额外按卷名精确核查 `docker volume ls --format '{{.Name}}'` 不含无标签的 `${PROJECT}_pgdata`**（覆盖 `backend/docker-compose.yml:32-33,106-107` 卷名），任一命令失败或存在对象即 fail-closed 立即退出：
          ```bash
          set -euo pipefail
          run_docker info >/dev/null
          EXISTING_C="$(run_docker ps -a --filter "label=com.docker.compose.project=${PROJECT}" -q)"
          [ -z "${EXISTING_C}" ] || { echo "UNEXPECTED_EXISTING_CONTAINERS: ${EXISTING_C}"; exit 1; }
          EXISTING_V="$(run_docker volume ls --filter "label=com.docker.compose.project=${PROJECT}" -q)"
          [ -z "${EXISTING_V}" ] || { echo "UNEXPECTED_EXISTING_VOLUMES: ${EXISTING_V}"; exit 1; }
          ALL_VOL_NAMES="$(run_docker volume ls --format '{{.Name}}')"
          ! grep -qx "${PROJECT}_pgdata" <<<"${ALL_VOL_NAMES}" || { echo "UNEXPECTED_NAMED_VOLUME: ${PROJECT}_pgdata"; exit 1; }
          ```
     - 将 `backend/` 复制到临时工作目录 `${TMP_COMPOSE_DIR}`（保证 `env_file: .env` 与相对构建上下文隔离解析）；
     - **直接在 `${TMP_COMPOSE_DIR}/docker-compose.yml` 副本内整条替换两个 `ports` 字符串**（把 `"${DB_BIND_HOST:-127.0.0.1}:5433:5432"` 整串替换为 `"127.0.0.1:15433:5432"`，把 `"${API_BIND_HOST:-127.0.0.1}:8010:8000"` 整串替换为 `"127.0.0.1:18010:8000"`）；
     - 生成同目录 `${TMP_COMPOSE_DIR}/.env`（使用一次性本地测试口令，并将 `DATABASE_URL` 指向 `postgresql://${POSTGRES_USER}:${POSTGRES_PASSWORD}@db:5432/${POSTGRES_DB}`）；
     - **确认 `run_docker info` 与两项列表探测均已成功且为空项目后**，再挂 `trap 'run_compose down -v || true; rm -rf "${TMP_COMPOSE_DIR}" ...' EXIT`（`up`、`exec` 与 `down -v` 全部经由同一 `run_compose` 调用）；
     - 在任何 `up` / 请求之前，先运行 `run_compose config` 并以 Python/YAML 解析断言：① 渲染 `ports` 仅含 `15433` 与 `18010`；② 渲染 `services.api.environment.DATABASE_URL` **精确指向内部隔离服务 `@db:5432/${POSTGRES_DB}`**（绝非宿主或其他外部库）；③ `services.api.volumes` `source` 精确等于当前设定的 `${TMP_MISSING_DIR}` / `${TMP_HOST_DIR}`；④ `services.api.environment.TRAINING_SETS_DIR == "/data/training-sets"`。
  2. **负向验证（精确命中缺失 bind source）**：仅把 `TRAINING_SETS_HOST_DIR` 设为不存在路径 `${TMP_MISSING_DIR}` → 执行 `run_compose up -d` 捕获 stderr，断言命令非零退出、报错明确含 bind source 不存在关键词（如 `bind source path does not exist` / `does not exist`）而非端口、DSN 或 `.env` 错误，且 `test ! -e "${TMP_MISSING_DIR}"` 验证未自动建空目录；
  3. **正向验证（使用仓内真 B1→B2 夹具流水线，走全 6 个 `PERIODS`）**：建 `TMP_HOST_DIR`（取 `realpath`）写回 `${TMP_COMPOSE_DIR}/.env` → 再验 `run_compose config` 四项全过（尤其确定 `api.environment.DATABASE_URL` 指向 `@db:5432/`）→ `run_compose up -d db` → 等待健康检查后灌入 `git show b9ceb359:backend/sql/schema.sql` + `0006/forward.sql` → 用仓库现成 **`tests._qmt_fixtures.gen_valid_sources("000001.SZ")` → `qmt_ingest.build_stock_import(...)` → `import_csv.write_qmt_stock(dsn, "000001.SZ", "平安", bundle)`**（准确填充 `generate_training_sets.PERIODS = ("monthly", "weekly", "daily", "60m", "15m", "3m")` 全部 6 个真实周期及 `stock_coverage`，参考 `tests/test_qmt_e2e_generation.py:29-50`）→ 宿主机在同样受控环境下运行 `generate_training_sets.py --dsn postgresql://...127.0.0.1:15433/... --output "${TMP_HOST_DIR}" --count 1 --seed 0`（确认产出 1 个 zip 且 DB 登记规范相对文件名）→ `run_compose up -d --build api` → 在调用任何 `/meta` 或 `/confirm` 前再次确认 `api` 已健康且 `GET http://127.0.0.1:18010/health == {"status":"ok","repository":"asyncpg"}` → `GET /training-sets/meta?count=1` 记下 `id` 与 `lease_id` → `GET /training-set/{id}/download` 验 `200`、`application/zip`、`Content-MD5` 与下载字节 CRC32 == DB `content_hash` → `POST /training-set/{id}/confirm?lease_id=...` 验 `{"ok":true}` → 直查隔离 PG 容器 (`run_compose exec -T db psql ...`) 确认该精确 `id` 的 `status = 'sent'` 已持久化。

- [ ] **Step 5: Stage 1 诚实边界核查（进入 Stage 2 等待门）**
  如实向用户汇报 Stage 1 全部绿灯证据，并明确标记：**Stage 2（Task 8）受「Stage 2 进入门：等待轨道 D 切片二合入 `origin/main`」阻断**，严禁在切片二合入前抢先改动 `schema.sql` / `p6b` / `qmt_pilot_db.py` / `CONTRACT_VERSION` / `ios/**`。

---

## Stage 2：原子收口与 Pre-PR 独立评审（Task 8 —— ⛔ 轨道 D 切片二合入 `main` 前严禁开工）

### Task 8：Rebase `origin/main` 并原子落盘 Schema / P6b / 指纹 / CI / `CONTRACT_VERSION` Bump

**Stage 2 进入门（Entry Gate）：** 核实轨道 D 切片二已合入 `origin/main`（注：本门仅解锁 Task 8 仓内收口，NAS 上线解封仍单独遵循 Spec §5.2 门控）。

**Files（全部在本 Task 内一次性原子修改并收口）:**
- Modify: `backend/sql/schema.sql`
- Modify: `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`
- Modify: `docs/runbooks/2026-08-24-qmt-nas-deployment.md`（P6b `16 约束 / 63 项`）
- Modify: `backend/docker-compose.yml`（`:41-42` 注释 `15 个约束` → `16 个约束`）
- Modify: `backend/tests/fixtures/business_catalog_fingerprint.txt`
- Modify: `backend/qmt_pilot_db.py`（`CONTRACT_VERSION`、`CANONICAL_SCHEMA_SHA256`、`CANONICAL_BUSINESS_CATALOG_SHA256`）
- Modify: `backend/tests/test_schema.py` & `backend/tests/test_migrations.py`
- Modify: `.github/workflows/schema-smoke.yml`
- Modify: `docs/governance/m01-schema-versioning-contract.md`（版本表、sub-version、`CONTRACT_VERSION` 记录与 QMT Pilot 兼容性影响说明）
- Modify: `kline_trainer_modules_v1.4.md`（按 rebase 后 `m01` 矩阵需要同步现行版本引脚）
- Modify: `ios/**`（`Models.swift`、`ModelsTests.swift`、`RenderStateBuilderTests.swift`、`M01MatrixSyncGuardTests.swift` 及 `git grep` 检出的现行版本引用；不动历史版本日志）

- [ ] **Step 1: Rebase 最新 `origin/main` 并按实值重算 Stage 2 基线参数**
  ```bash
  git fetch origin
  git rebase origin/main
  ```
  确认当前现行 `CONTRACT_VERSION` 实值（预期 `"1.16"`）并核对轨道 D 切片二带入的新文件清单；若轨道 D 切片二同时新增 migration 或变更了 `backend/sql/schema.sql` / `p6b` / 目录指纹，按 rebase 后的实值顺延 migration 编号、更新 `PRE_MIGRATION_SHA` 基线提交及 P6b 约束/总计数，再继续执行 Steps 2–5。

- [ ] **Step 2: 更新 `backend/sql/schema.sql` 并补充 `test_schema.py` / `test_migrations.py` AST 与等式守卫**
  - 在 `backend/sql/schema.sql` 的 `training_sets` 中加入 `CONSTRAINT ck_training_sets_file_path_relative CHECK (...)`（与 `0006/forward.sql` 逐字一致）及 `COMMENT ON COLUMN training_sets.file_path IS ...`；
  - `backend/tests/test_schema.py` 增加 AST 测试校验该 CHECK 存在：验证 `A_Expr` 对 `ColumnRef("file_path")` 使用操作符 `"~"`（非 `"~*"`/`"!~"`），且右值字符串常量大小写敏感逐字匹配 `'^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$'`；
  - `backend/tests/test_migrations.py` 增加 `test_migration_0006_comment_text_is_byte_identical_to_schema_sql` 与 `0006/forward.sql` CHECK AST 与 `schema.sql` 一致断言。

- [ ] **Step 3: 生成真实 PG 形状与指纹，并同步三方快照、P6b、`docker-compose.yml` 注释与手册**
  - 先运行 `./backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh --generate-snapshot`，从全新 `postgres:15.12` 中导出定稿后的**活目录指纹文本与完整 P6b 定义（列 + 约束 + 索引）**；
  - 使用生成结果更新：
    - `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`（新 `schema.sql md5` + 新增 `ck_training_sets_file_path_relative` 定义行 + 总计 `38 列 + 16 约束 + 9 索引 = 63 项`；**同时更新 `:182` 失败报错文案**，去掉对所有情况无条件建议“销毁卷重来”的危险引导，改为区分全新空卷授权重建 vs 已有生产卷转向 `0005`/`0006` 只读分诊与迁移恢复）；
    - `docs/runbooks/2026-08-24-qmt-nas-deployment.md`（P6b 段落 `16` 约束 / `63` 项）与 `backend/docker-compose.yml:41-42`（注释 `15 个约束` → `16 个约束`）；
    - `backend/tests/fixtures/business_catalog_fingerprint.txt`；
    - `backend/qmt_pilot_db.py` 的 `CANONICAL_SCHEMA_SHA256` 与 `CANONICAL_BUSINESS_CATALOG_SHA256`。

- [ ] **Step 4: 强化 `.github/workflows/schema-smoke.yml`（精确约束 + 独立 `kt_mig_rehearsal` 迁移演练）**
  - `on.pull_request.paths` 补齐 `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`、`docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql`、`docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql`、`docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`、`docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`；
  - 将已有 `:73, :76, :79, :82` 中的 `'f'` 改为 `'f.zip'`，将 `:85` 正向用例中的 **`'/tmp/f.zip'` 改为 `'f.zip'`**；
  - 将粗糙的 `! psql` 改为单引号 heredoc（`psql -v ON_ERROR_STOP=1 <<'SQL'`，防 Bash 展开 `$$`）执行 `DO $$ BEGIN ... RAISE EXCEPTION 'UNEXPECTED_PASS'; EXCEPTION WHEN check_violation THEN GET STACKED DIAGNOSTICS ... IF v_state <> '23514' OR v_con <> '...' THEN RAISE EXCEPTION ...; END IF; END $$;`，精确断言：`ck_content_hash_crc32_lowercase`、`ck_lease_state_invariant`、`ck_training_sets_file_path_relative` 正/负多用例；并因 PostgreSQL 按字母序优先校验 `ck_lease_state_invariant`（早于 `ck_status_enum`），对真实 `training_sets` 保留 `status='bogus'` 集成拒绝断言（`23514` + `ck_lease_state_invariant`），同时在一个回滚事务内的临时副本表（`BEGIN; CREATE TEMP TABLE ts_status_enum_probe (LIKE public.training_sets INCLUDING CONSTRAINTS INCLUDING DEFAULTS); ALTER TABLE ts_status_enum_probe DROP CONSTRAINT ck_lease_state_invariant; ... ROLLBACK;`）单独隔离断言 `status='bogus'` 精确触发 `SQLSTATE = '23514'` 与 `CONSTRAINT_NAME = 'ck_status_enum'`；
  - 新增 **独立库迁移演练 step**（`actions/checkout` 配 `fetch-depth: 0`）：在既有 `postgres:15` 服务上新建独立空库 `kt_mig_rehearsal`（`createdb kt_mig_rehearsal`，后续全部迁移命令显式 `-d kt_mig_rehearsal`，绝不复用已跑过当前 `schema.sql` 与正向用例的 `kt_schema_smoke`）：
    1. 加载 `git show b9ceb359:backend/sql/schema.sql` → 插入 3 行混合生命周期旧路径数据（显式含 `schema_version`）→ 实证直跑 `0006/forward.sql` 必报 `23514` + `ck_training_sets_file_path_relative`；
    2. 执行 `p11c` → `0006/forward.sql` → 用新版 `p6b` 校验 `63/63 PASS` 且混合生命周期 4 列完好；
    3. 执行 `0006/rollback.sql` → `p11c-rollback` → 验证恢复至 `0005` 基线 3 行绝对路径、混合生命周期 4 列完好、且用 `git show b9ceb359:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 校验 `62/62 PASS`；
  - 在本地 Docker `postgres:15.12` 中实际复跑一遍该 workflow 同等配方并记录执行证据（不把静态 pytest 当 CI 迁移证明）。

- [ ] **Step 5: 执行 A 类 `CONTRACT_VERSION` Bump（只改现行版本引脚，不改历史档案；记录 QMT Pilot 影响）**
  - 按 `origin/main` Rebase 后的实值顺延 +1（预期 `"1.16"` → `"1.17"`）与 PG sub-version `0005_schema_version_fail_closed` → `0006_training_sets_relative_file_path`，同步：
    - `backend/qmt_pilot_db.py`
    - `docs/governance/m01-schema-versioning-contract.md`（同步现行版本号、新增变迁表记录、明文记录 **QMT Pilot 数据库兼容性影响**：因更新了 `CANONICAL_SCHEMA_SHA256` 与 `CONTRACT_VERSION`，此前版本建立的既有 QMT pilot DB 会在 `qmt_pilot_db.py:2271-2277` 闸 1 因 `schema_fingerprint_mismatch` fail-closed 拒用，恢复须另行经授权执行 `--reset`，本 PR 严禁擅自重置任何 pilot DB）
    - `kline_trainer_modules_v1.4.md`（如现行契约引脚适用）
    - `ios/**`：`Models.swift`、`ModelsTests.swift`、`RenderStateBuilderTests.swift`、`M01MatrixSyncGuardTests.swift` 等，以 `git grep` 确认仅更新现行契约版本而历史 bump 记录未被改写。

- [ ] **Step 6: 提交 Stage 2 候选改动（必须先于全提交审计）**
  将 Steps 2–5 全部 Stage 2 改动提交至当前 rebased 分支，确保工作区干净后再验证候选终态：
  ```bash
  git add backend/sql/schema.sql backend/tests/test_schema.py backend/tests/test_migrations.py \
          backend/tests/fixtures/business_catalog_fingerprint.txt backend/qmt_pilot_db.py \
          backend/docker-compose.yml .github/workflows/schema-smoke.yml \
          docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql docs/runbooks/2026-08-24-qmt-nas-deployment.md \
          docs/governance/m01-schema-versioning-contract.md kline_trainer_modules_v1.4.md ios
  git commit -m "feat(schema): add ck_training_sets_file_path_relative and Stage 2 CONTRACT_VERSION bump"
  ```

- [ ] **Step 7: 运行完整 Stage 2 候选提交审计与全套验证**
  1. **永久禁区 + 洁净工作区逐提交 `-z` 审计**（此时 Stage 2 已提交，校验对象即是最终候选 PR 内容）：
     - 验证 `git rev-list --merges --count origin/main..HEAD` 为 `0`、`git status --porcelain=v1 -z --untracked-files=all` 为空；
     - 用 Task 7 Step 1 同款由 Python `subprocess` 直接读取 raw bytes NUL 的 `git diff-tree -z --no-commit-id --name-only -r --root` 脚本检查 `origin/main..HEAD` 全历史，确认永久禁区（`backend/qmt_{fsroot,fetch,fetch_run,manifest,pool}.py`、对应 `test_qmt_*.py`、`docs/runbooks/2026-08-24-qmt-nas-expose.sh`、`docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql`、`backend/tests/fixtures/p4_3_v2_manifest_tuples.json`、`backend/sql/training_set_schema_v1.sql`）**0 次触碰**，且历史留档与冻结 SQLite DDL SHA-256 逐字节不变。
  2. `./backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh`（无参数全量模式：`db_pre0005` + `db_migrated` + `db_probes` + 独立 4 组 `S-UNKNOWN` 对照 + `db_fresh` + 三方活目录指纹对齐）。
  3. 后端全量测试 + JUnit XML 0-skip/0-fail/0-error 检查（同 Task 7 Step 2）。
  4. Swift 契约与 App 测试：`cd ios/Contracts && swift test`（以及受影响的 iOS 测试目标）。
  5. 本地隔离 Docker Compose E2E 与工作流同款 `kt_mig_rehearsal` 配方本地复跑。

- [ ] **Step 8: 完成 L3 独立 Pre-PR Review（`Review Routing V1.8.1`）再建 PR**
  - 按 [`review-routing`](../../../.gemini/config/skills/review-routing/SKILL.md) 对已提交且经 Step 7 全部实测通过的最终分支执行 L3 Pre-PR Review（覆盖全部 diff、安全边界、Stage 1/2 实测输出与永久禁区检查），收敛至 `PASS` 并附完整记录后再发起 PR；
  - PR 合入后严格按 Spec §5.2 人工分诊执行 NAS 迁移与回环只读 8 列全等烟测，全部通过后方可正式解封 B2 CLI 与 B4 `scheduler`。

---

## Self-Review Check（计划自检结果）

- **Spec 覆盖完整性**：Spec §1–§5 全部设计决策（D1–D4、`training_set_paths.py`、`routes.py`/`main.py`/`lease_repo.py`、`generate_training_sets.py`、`docker-compose.yml`/`.env.example`、`0006` 五件套 + `p11c`/`p11c-rollback` + `triage.sql` 五态单查询只读分诊、NAS P5 前/P6/P6b/P8/P12 门控与 P9–P11 绕过、P4 双视图与双 CLI E2E、Stage 2 `schema.sql`/P6b/指纹/独立 `kt_mig_rehearsal` CI/`CONTRACT_VERSION` bump/QMT Pilot 影响）均一对一落入可执行任务。
- **零 Commit 断档**：活 `p11`/`p15` 与 P4 重建工具/闭合守卫收口在同一个 Task 6 中提交，Task 5 提交保持 100% 后端套件绿灯。
- **仓内机关防雷**：禁写第 1 代历史指纹、所有 `INSERT INTO training_sets` 显式带 `schema_version`、`0006/rehearse.sh` 变量全 `${VAR}` 且零 `source .env`、macOS 符号链接测试仅解析父目录、G3 仅按既有用法标注不碰冻结 DDL、`backend/**/*.sh` + `scripts/**/*.sh` 扫描范围准确。

---

## 独立 Plan Review 记录（Review Routing V1.8.1）

```text
Review: docs/superpowers/plans/2026-12-02-trainingset-relative-file-path.md & aligned Spec revisions (W3 Plan Review, feat/trainingset-relative-file-path off b9ceb359)
Tier: L3
Reviewer requested (Round 8): agy / antigravity / claude-opus-5-5-high / high (--agent ro-reviewer, --mode plan, --sandbox)
Runtime observed (Round 8): agy/1.5.22, model=claude-opus-5-5-high, agent=ro-reviewer, permission_mode=request-review, expanded_commands=[{"name":"plan","type":"system"}], status=SUCCESS, num_turns=1, duration_seconds=186.57, denied_actions=null, read_file-only=14/14 (BAD_TOOLS=[], BAD_PATHS=[]), input_tokens=228237, output_tokens=17533, cache_read_tokens=750417, total_tokens=245770
Reason: Multi-layer path traversal/symlink defense, NAS 3-row data cutover (p11c/p11c-rollback) & deployment runbook gating, DDL migration 0006, Stage 2 CONTRACT_VERSION bump
Outcome: PASS (0 Critical, 0 Major; 3 non-blocking Minors + 4 optional Suggestions logged for implementation hygiene)
Rounds: 8 / 8 / 8
Failed invocations: 4 unusable invocations across prior Round 7 attempts (0 substantive round consumed):
  - Pre-V1.8.1 Round 7 attempt 1 (codex_astra_max): usage_limit_reached (errorId=528384)
  - Pre-V1.8.1 Round 7 attempt 2 (agy_opus_55_high default agent): attempted grep via run_command -> denied_actions=[Bash], incomplete no-verdict stop
  - Pre-V1.8.1 Round 7 attempt 3 (kimi_k31_pro_max): HTTP 429 exceeded_current_quota_error (weekly limit)
  - Post-recovery Round 7 attempt 4 (codex_astra_max): Deadline exceeded (15m abort after 114 tool calls; partial Blocker + 5 Majors still harvested and fixed prior to Round 7 completion)
Fallback / escalation: R1-R6 codex_sol_high -> R7 user-authorized extension + upgrade to codex_astra_max (aborted on 15m deadline; partial 1 Blocker + 5 Majors fixed) -> R7 fallback to V1.8.1 agy_opus_55_high (--agent ro-reviewer, returned CHANGES_REQUIRED) -> R8 final user-authorized cap reusing agy_opus_55_high (--agent ro-reviewer, PASS)
Budget extensions: Round 4 & Round 5 & Round 6 coordinator extensions (for evidenced blockers); Round 7 user-authorized +1 extension; Round 8 user-authorized final cap extension (+1, 8/8 max)
Unresolved blockers: none
```

### 评审收敛摘要（R1 → R8）

- **Round 1–5（`codex_sol_high`，`CHANGES_REQUIRED`）**：收敛并闭合 `open(..., closefd=False)` 单一 FD 所有权、`TrainingSetRootError` (`500`) vs `TrainingSetLeafNotFoundError` (`404`) 分层、`stat_root_identity` 运行期 `(st_dev, st_ino)` 卸载防退化 `404` 校验与 `os.close` 失败注入、`0006/triage.sql` 五件套唯一权威只读分诊产物（`README.md` 去围栏原始字节等式）、`deployment.md:119` `$WT` 仓库根目录澄清、P4 历史/现行双视图与真双 CLI E2E、`test_generate_rebuild_sql.py:1224` `RETURNING` 有效语法解析前置断言、Task 7 raw-bytes Git 审计、以及 P12 严格闭环门槛。
- **Round 6（`codex_sol_high`，`CHANGES_REQUIRED`，1 Blocker + 4 Major + 3 Minor）**：补齐 P8 启动前同环境 `docker compose config --format json` 回环绑定门控、已有卷双向口令认证校验、Task 7 Step 4 统一净化 `run_docker`/`run_compose` 包装与先验无预存对象再挂 `trap`、半成品新卷 `F1`/`F2`/`F3` 中断恢复、`P12` 双计数（`total_rows = 3 AND reservable_rows = 3`）+ 重试强制 `P15` + 手机删 App 重装、`README.md` vs `triage.sql` 去围栏原始字节比对、`os.close` 错误注入与 `$WT` 修正。
- **Round 7（`codex_astra_max` 15m 超时部分输出修复后 → `agy_opus_55_high` `--agent ro-reviewer`，`CHANGES_REQUIRED`，1 Major + 5 Minor）**：先吸纳 Astra 1 Blocker + 5 Major（P5-pre 钉死目标与禁覆写 `.env`、Task 7 `set -euo pipefail` + 无标签 `${PROJECT}_pgdata`、F2/F3 P7/P9 完成证据门、`:821` 看门狗重试路由、`ck_status_enum` 字母序隔离探针、宿主目录替换需 `--force-recreate api`）；随后 Round 7 `agy_opus_55_high` 完成完整只读审查，唯一阻塞为 NAS P5-pre / P8 新增步骤的明文口令/JSON/`DATABASE_URL` 回显暴露风险。
- **Round 8（`agy_opus_55_high` `--agent ro-reviewer`，`PASS`，0 Critical / 0 Major）**：确认口令零暴露纪律（NAS 单条远端命令内存 `python3` 解析 + `PGPASSWORD`/stdin 传参 + 仅打印 `PORTS_OK`/`AUTH_POS_OK`/`AUTH_NEG_OK` 哨兵 + `test_deployment_source_texts.py` 守卫）及全部 Minor/Suggestion 均准确闭合。
- **实施期顺带注意的非阻塞记录（Round 8 3 Minors + 4 Suggestions）**：
  - `Minor A`：Task 8 Step 6 若因 Track D 切片二发生 migration 编号调整，`git add` 与文本路径同步须包含对应重命名目录及引用文件；
  - `Minor B`：半成品新卷 `F1` 仅在「表不存在」时重灌 `CREATE TABLE IF NOT EXISTS` 的 `schema.sql`，若已建旧表结构错配应转授权 `P6-RESET` 或停机；
  - `Minor C`：Spec §6 与 Plan 文档版本说明已于本记录同步；
  - `Suggestions`：`test_deployment_source_texts.py` 补负向变异对照测试、检查 `deployment.md:281` 旧 `config | head -1` 行、P5-pre 与 `F3` 说明明确 `python3 -c` / `P9 A.1–B.4` / `umask 077`。
