# QMT P1 合并后工程质量评估与纠偏重构计划（W2）

**基线分支**：`origin/main` @ `9e73650bc1f8a64289434bbf7a46e1b2825e6048`（PR [#232](https://github.com/agateuu1234-bit/kline-trainer/pull/232)，相对 `03d4c8f4`）  
**工作流分级**：**W2（Standard）** — 跨模块结构拆解、职责分离与可维护性纠偏重构（不改业务语义/外部契约，不触及非 P1 模块或全局治理，完成后经 L3 Pre-PR 独立审阅以独立 PR 交付）。  
**上游真源规格**：[2026-12-03-qmt-pipeline-replacement-architecture.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/docs/superpowers/specs/2026-12-03-qmt-pipeline-replacement-architecture.md)（Option A，可信单操作员离线生产面 §2–§6）。

---

## 1. 合并后工程质量基线评估（`origin/main` @ `9e73650b`）

### 1.1 可复现基线度量（Before）

针对 P1 生产文件（[qmt_pool.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/backend/qmt_pool.py) 403 行、[qmt_staging.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/backend/qmt_staging.py) 2,591 行、[qmt_fetch.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/backend/qmt_fetch.py) 712 行，合计 3,706 行）与 P1 测试文件（`test_qmt_pool.py` 750 行、`test_qmt_staging.py` 1,049 行、`test_qmt_fetch.py` 869 行，合计 2,668 行）：

| 检查工具 / 指标 | PR #232 合并后基线（`9e73650b`） | 关键发现明细 |
| --- | --- | --- |
| `ruff check --no-cache --config ruff.toml` | **0 warnings**（`All checks passed!`） | 6 个 P1 文件均通过 `C901<=10`、`PLR0911<=6`、`PLR0912<=12`、`PLR0913<=6`、`PLR0915<=50`、`line-length<=100` |
| `lizard -l python -C 10 -L 100 -a 6 -Ecognitive -ENS -Eduplicate -w`（生产） | **22 warnings**，`0.00%` duplicate rate | `qmt_staging.py` 17 条（最高 `_classify_existing_dir` **CCN=20**, `open_staging_session` **NLOC=73**）、`qmt_pool.py` 3 条（最高 `fresh_slots` CCN=13）、`qmt_fetch.py` 2 条（最高 `_scan_period_dir` CCN=11） |
| `complexipy --max-complexity-allowed 15`（生产） | **4 failed** | `_classify_existing_dir` (**23**), `_clean_dir_contents` (**21**), `_require_universe` (**19**), `open_staging_session` (**16**); `qmt_staging._redact_smb_unc_spans` (15), `qmt_fetch._scan_period_dir` / `parse_args` (14) 压线 |
| `lizard` / `complexipy`（测试） | `lizard` 3 warnings（2.24% dup）；`complexipy` **0 failed** | 测试辅助构造与端到端脚本偏长（100/108/87 NLOC） |
| `vulture --min-confidence 80`（生产） | **2 warnings**（100% confidence） | 均为 `StagingSession.__exit__` 协议参数 `exc_type`, `tb`（应命名为 `_exc_type`, `_tb`） |
| AST 模块图与耦合审计 | `checked_modules=13, cycles=0` | 跨模块私有耦合：`qmt_fetch.py` 调 3 处 `qmt_staging._*`（`_stream_copy_with_budget` ×2, `_open_regular_probe_rel` ×1）；`qmt_staging.py` 调 `qmt_pool._require_universe`（1 处）及既有 `qmt_fsroot._open_regular_probe`/`_write_all`（9 处，P2 前 `qmt_fsroot.py` 保持不变） |

### 1.2 Ruff 通过 vs. Lizard（22 条）/ Complexipy（4 项超标）差异归因

1. **Ruff `C901` 与 Lizard `CCN` 口径差异**：`ruff` `C901` 按 AST 控制流分支统计，不计单个条件中的布尔运算子句；`lizard` 对每个 `and` / `or` 累加 +1。如 `_classify_existing_dir` 有多个多条件 `elif`，`C901` ≤ 10 而 `lizard` CCN=20。
2. **`PLR0911<=6` 引发的“可变错误标志+嵌套”反模式**：为压低 return 次数，多个函数（如 `_collect_existing_ancestor_ids`、`_check_existing_dest_precheck`、`_open_lock_fd`、`open_staging_session`）改用 `err_msg: str | None` + `try/finally` + 嵌套条件，反而把**认知复杂度**（`complexipy` 对嵌套深度按层加权）推高到 16–23。

### 1.3 职责堆积、14 文件约束与过度防御根因审计

1. **`qmt_staging.py`（2,591 行）的 6 重职责混杂（源于 P1 计划 14 文件上限）**：
   - 职责 ①：SMB/UNC 全形态脱敏、异常链清洗与无密码设备校验（L152–432）— **零 staging 状态依赖，纯字符串域**；
   - 职责 ②：平台 `statfs`/`fstatfs` 耐久 FS 白名单、`flock` 互斥锁、安全打开/摘要/流式限额拷贝与目录清理（L435–690, 864–1096, 1418–1615）；
   - 职责 ③：目录拓扑分类（6 分支 `A`/`A-journal`/`B`/`L`/`C`/`D`）、SQLite Schema/PRAGMA 初始化、冷/热回滚日志恢复（L692–858, 1098–1410）；
   - 职责 ④：首次引导与 `runs`+`run_universe` 单事务写入（L1617–1740）；
   - 职责 ⑤：双向故障恢复 `reconcile` 与 `StagingSession` 状态机（L1742–2425）；
   - 职责 ⑥：只读下游门禁 `verify_staging_clean`（L2432–2591）。
2. **偏离可信单操作员威胁模型的过度防御机制（与 Spec §2.2 L57 / §4 L155 / §5.2 L189 冲突）**：
   - `/proc/self/fdinfo/<fd>` `mnt_id` 围栏（`_read_fd_mount_id`、`_resolve_required_mount_id` 及 `expected_mount_id`/`mount_id_reader` 在 5 个函数中层层透传）：Option A 规格 §2.2 与 §4 已明确将“同 UID 恶意挂载竞争/嵌套 bind-mount 伪造”列为 Out-of-Scope，且 §5.2 明确废止 `/proc/self/fdinfo` + `mount_id` 机制。保留 `st_dev` 跨设备检查、`..` 父节点 `(st_dev, st_ino)` 检查、`O_NOFOLLOW` 与子目录 `assert_durable_fs(fd)` 即可在可信单操作员模型下提供充分的防越界保护，同时消除仅在 Linux `/proc` 存在却要跨函数透传 `mount_id_reader` 的复杂度与白盒 mock。
   - **多余重复与样板机制**：
     - **9 处受保护手写 `BEGIN IMMEDIATE ... COMMIT + full_fsync ... except: ROLLBACK`** 重复事务块（`_init_sqlite_schema`、`_bootstrap_initial_run`、`_reconcile_copying_rows`、`_reconcile_existing_run` 及 `StagingSession` 5 个方法；注意 `_cleanup_cold_journal` 里的裸空写事务 `BEGIN IMMEDIATE; COMMIT` 语义不同，保留原地而不并入 `durable_tx`）；
     - **3 套分支恢复函数重复锁/重检/FS 检查流程**（`_recover_branch_a_journal`、`_recover_branch_b_or_l`、`_recover_branch_a_or_c`）；
     - `open_staging_session` 中**对 `_validate_resume_run_identity` 重复执行 2 次**（先直接调用取 `source_log_drifted`，进入 `_reconcile_existing_run` 后又调用一次）；
     - `_verify_snapshot_source_preopen`（`qmt_fetch.py`）在 `precheck_readonly` 之前**额外打开并校验 `export_log.csv` fd**，随后 `precheck_readonly` 立即再次执行 `source_fd_validator` 校验；
     - `verify_staging_clean` 构造伪造的 `StagingOptions(source=norm_dest, staging_root=norm_dest, seed="ro")` 只为传给 `_verify_clean_dirs_and_fs`（后者实际仅需 `allow_ephemeral_fs_for_test` 与 `fs_type_probe`）；
     - `open_staging_session` 与 `verify_staging_clean` 中手动追踪 4–5 个 `-1` 整型 fd 并手写清理循环，可用 `contextlib.ExitStack` 收口（其中 `open_staging_session` 在异常时由栈回收全部 fd，成功时通过 `stack.pop_all()` 将 `(stg_fd, lock_fd, tmp_fd, committed_fd)` 移交给 `StagingSession`；`verify_staging_clean` 则始终全量释放）。
3. **SQLite staging 本身对消除偶然复杂度的真实评估**：
   - **已成功消除的复杂度**：彻底淘汰 4b 的双 JSON WAL、`.inflight.json`、三层字节退款单调守卫与 `.staging_owner.json` 三分支锁礼仪；`qmt_pool` 纯内存逻辑与 SQLite `stocks`/`runs` 状态映射清晰。
   - **仍存留的正当本质复杂度**：P1 数据损坏与部分写入风险集中在“非事务磁盘目录操作（`tmp/`、`committed/<stock>/`）与 SQLite 状态之间的一致性”以及“未确认目录的零删除保护”，因此单文件 `staging_meta` 校验、不可变只读探针（`?mode=ro&immutable=1` 防外来 WAL 侧车产生）、热/冷 `-journal` 清理、以及引导凭据 `.staging_bootstrap.json` 仍属于**必要且可辩护的可靠性机制**，必须完整保留。

---

## 2. 纠偏重构方案（消除根因而非仅拆分函数）

解除 P1 的“14 文件数量限制”，在不改变既有公开 API（`qmt_pool`、`qmt_staging`、`qmt_fetch` 全部公开符号向后兼容）、不修改非 P1 文件（`qmt_fsroot.py`、`qmt_ingest.py`、`qmt_normalize.py` 留归 Plan §0 / P2 边界）的前提下，将职责清晰分离并消除冗余机制：

### 2.1 目标模块依赖图（严格无环单向 DAG）

```text
qmt_fsroot (不变底座)       qmt_smb (0 本地依赖：SMB 脱敏与校验)
        \                       /
         ▼                     ▼
      qmt_staging_fs (异常体系、StagingOptions/PrecheckResult、FS 白名单、flock、安全 IO/限额拷贝、POSIX 设备目录清理)
               │
               ▼
      qmt_staging_recovery (布局/Schema 常量、durable_tx、SQLite 打开/校验、扁平化分支分类、统一分支恢复与冷日志清理)
               │
               ▼ (同时依赖 qmt_pool 公开接口、qmt_ingest.parse_export_log)
      qmt_staging (精简门面：re-export 全部原公开符号/常量/模块属性、precheck_readonly、bootstrap/reconcile、StagingSession、open_staging_session、verify_staging_clean)
               ▲
               │   (仅通过公开 API 依赖 qmt_staging / qmt_pool / qmt_ingest / qmt_normalize / qmt_fsroot；0 私有 qmt_staging._ 耦合)
      qmt_fetch
```

- **关于跨模块私有耦合的明确界定**：本 PR 彻底消除 `qmt_fetch -> qmt_staging._*`（3 处）与 `qmt_staging -> qmt_pool._require_universe`（升级为 `qmt_pool.require_universe`）；P1 范围外尚未重写的 `qmt_fsroot.py`（留待 P2 减重）仍由 `qmt_staging_fs` / `qmt_staging` 通过既有的 `qmt_fsroot._open_regular_probe` / `qmt_fsroot._write_all` 调用，不在本次越界修改 `qmt_fsroot.py`。

### 2.2 分文件改动清单

| 文件 | 变更性质 | 具体措施与根因消解 |
| --- | --- | --- |
| [qmt_smb.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/backend/qmt_smb.py) | **新增**（0 本地导入） | 承接 SMB/UNC 凭据全形态脱敏（`redact_smb_credentials`、`sanitize_exception_text` 及内部单遍扫描器）、无密码 UNC 校验（`check_smb_device`、`redact_device_for_diagnostic`）；精简子分支确保每个函数 `CCN<=10`、`complexipy<=10`。 |
| [qmt_staging_fs.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/backend/qmt_staging_fs.py) | **新增** | 承接 `StagingError` 系列、`StagingOptions`、`PrecheckResult`、`reject_raw_smb_path`、`raise_sanitized`、`_READ_CHUNK_BYTES`（可由测试在 `qmt_staging_fs` 宿主模块覆盖）、FS 白名单（`LINUX_DURABLE_FS_WHITELIST`/`DARWIN_DURABLE_FS_WHITELIST`/`TEST_EPHEMERAL_FS_ALLOWLIST`/`detect_fs_type`/`assert_durable_fs`）、公开 `open_regular_probe_rel` / `read_regular_file_digest` / `stream_copy_with_budget`、锁原语、`ensure_subdir`、`collect_existing_ancestor_ids`、`assert_no_inode_overlap`、POSIX `assert_child_dir_same_dev` 与 `clean_dir_contents`（退役预恢复阶段与多层 `mount_id_reader` DI 透传；极简 Linux `/proc/self/fdinfo/<fd>` `mnt_id` 校验保留在两处独立检查：1. `clean_dir_contents(dir_fd)` 入口先独立调用 `_read_linux_mount_id(dir_fd)`，在无法从待清理目录 fd 的 fdinfo 取得 `mnt_id` 时拒绝清理；2. `assert_child_dir_same_dev` 比较父子 `mnt_id`，覆盖 `open_staging_session` 打开 `tmp/`/`committed/`、只读门禁 `verify_staging_clean` 打开子目录（保持基线只读行为），以及 `clean_dir_contents` 递归进入子目录前，防止同文件系统静态 bind-mount 在 `rmdir` 前被误删）。 |
| [qmt_staging_recovery.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/backend/qmt_staging_recovery.py) | **新增** | 承接布局与 Schema 常量、`durable_tx(conn, stg_fd)` 上下文管理器（消解 9 处受保护写事务；**显式排除 `cleanup_cold_journal` 内的裸空写判定事务 `BEGIN IMMEDIATE; COMMIT`**）、SQLite RW/RO 打开、表结构校验、`inspect_top_level`、辅助子表校验、扁平化的 `classify_existing_dir`（`CCN<=10`、`complexipy<=10`）、`cleanup_cold_journal`、`open_or_create_staging_root`、`copy_or_adopt_export_log` 引导工具与统一收口 `B`/`L`/`A`/`A-journal`/`C`/`D` 锁内校验及恢复的 `open_branch_connection`（通过显式参数接收 `StagingOptions` 来自 `qmt_staging_fs`，无循环依赖）。 |
| [qmt_staging.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/backend/qmt_staging.py) | **大幅瘦身（2,591 -> 1,093 行）** | 1. 保留 `import qmt_fsroot`、`import qmt_pool` 模块属性；从 `qmt_smb`/`qmt_staging_fs`/`qmt_staging_recovery` 完整 re-export 原 PR #232 全部 42 项公开符号及常量（移除未使用的 `sys` 导入及私有 `_READ_CHUNK_BYTES` 导出，后者直接定位到宿主模块 `qmt_staging_fs`）。<br>2. 所有写事务复用 `durable_tx`；`open_staging_session` 用 `ExitStack` 管理失败回滚及瞬态 `src_fd`（先注册 `lock_fd` 后注册 `conn.close`，确保异常先关 SQLite 再放锁，且仅在 `StagingSession(...)` 构造完成后调用 `stack.pop_all()`）并仅执行 1 次 `_validate_resume_run_identity`；`verify_staging_clean` 去掉伪造的 `StagingOptions(seed="ro")` 而以参数传入 `(allow_ephemeral_fs_for_test, fs_type_probe)` 并用 `ExitStack` 自动关闭临时 fd；`StagingSession.__exit__` 参数命名为 `_exc_type, exc, _tb`。 |
| [qmt_pool.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/backend/qmt_pool.py) | **局部纠偏** | 新增公开 `require_universe`（保留 `_require_universe` 别名兼容），提取 `_validate_universe_layer`（`complexipy` 从 19 降至 ≤8）；提取 `_validate_nonneg_int` 供 `fresh_slots`、`resolve_quota` 与 `_validate_failure_record` 复用。 |
| [qmt_fetch.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/backend/qmt_fetch.py) | **解耦简化** | 将 `qmt_staging._stream_copy_with_budget` 替换为公开 API `qmt_staging.stream_copy_with_budget`，去掉 `_open_regular_probe_rel` 私有调用；简化 `_verify_snapshot_source_preopen`（保留根只读门禁，不再在 `precheck_readonly` 前重复探测 `export_log.csv`）；整理 `_scan_period_dir` 降低嵌套（`CCN<=8`）。 |

### 2.3 测试 monkeypatch 重定向清单与触发断言要求（解决 M1）

拆分后，测试中的内部故障注入与探针补丁**必须精准打在调用方实际解析的宿主模块上**，并在测试中显式断言注入钩子确已触发（避免静默跳过故障注入却显示绿灯）：

| 原测试站点 | 原 patch 目标（`qmt_staging.*`） | 新宿主模块与 patch 目标 | 同步强化断言 |
| --- | --- | --- | --- |
| `test_qmt_staging.py:575` | `qmt_staging._collect_existing_ancestor_ids` | `qmt_staging_fs.collect_existing_ancestor_ids` | 断言 `mock` 被调用至少 1 次 |
| `test_qmt_fetch.py:111,553` | `qmt_staging.detect_fs_type` | `qmt_staging_fs.detect_fs_type` | 保留原异常/边界拦截断言 |
| `test_qmt_fetch.py:486` | `qmt_staging._copy_or_adopt_export_log` | `qmt_staging_recovery.copy_or_adopt_export_log` | 断言 `_grow_before_copy` 确已触发（`assert calls == 1`） |
| `test_qmt_fetch.py:501` | `qmt_staging._READ_CHUNK_BYTES` | `qmt_staging_fs._READ_CHUNK_BYTES` | 断言 `_READ_CHUNK_BYTES` 分块截断确触发超额中止 |
| `test_qmt_fetch.py:520` | `qmt_staging._write_bootstrap_marker` | `qmt_staging_recovery.write_bootstrap_marker` | 断言注入崩溃钩子确已触发（`assert wrapped_calls == 1`） |
| `test_qmt_fetch.py:627` | `qmt_staging._stream_copy_with_budget` | `qmt_staging_fs.stream_copy_with_budget`（及门面重导出同步或直接打在定义处 `qmt_staging_fs`） | 断言注入失败确已触发并覆盖目标路径 |
| `test_qmt_staging.py:658,679,693,718` | `qmt_staging._check_staging_meta_ro` | `qmt_staging_recovery.check_staging_meta_ro` | 继续覆盖 4 组不合规 SQLite 夹具 -> `Branch D` |
| `test_qmt_staging.py:591-605, 725-783, 982-1015` | `_clean_dir_contents` / `_read_fd_mount_id` / `_assert_child_dir_same_mount` | `qmt_staging_fs.clean_dir_contents` / `qmt_staging_fs.assert_child_dir_same_dev` | 移除依赖 `/proc/self/fdinfo` 假 `mnt_id` 的 whitebox 用例，保留跨设备 `st_dev`、`..` 父节点失配、symlink 拒绝与 `copying` `universe_idx` 守卫 |
| `test_qmt_fetch.py:838,865` | `precheck_calls == 2`, `boot_calls == 3` | 更新为去掉冗余 preopen `export_log` 检查后的精确计数 **`1` 与 `2`** | 保持 Case A 零建档与 Case B 零 `runs` 行为断言 |

同时在 `test_qmt_staging.py` 与 `test_qmt_fetch.py` 增设：
- 静态 AST 测试断言 `backend/qmt_*.py` **0 个循环依赖**；
- `test_qmt_staging.py` 公开 API 对等性守栏测试；
- `test_qmt_fetch.py` 断言 `qmt_fetch.py` 不存在任何 `qmt_staging._` 私有引用。

---

## 3. 验证策略与前后对比证据计划

完成编码后按 `verification-before-completion` 实测并留存完整对比证据供 L3 独立审阅评估：

1. **静态与工程质量对比**：
   - `ruff check --no-cache --config ruff.toml`（全部 P1 新增/改动文件 → `0 warnings`）
   - `lizard -l python -C 10 -L 100 -a 6 -Ecognitive -ENS -Eduplicate -w`（目标：生产 warnings 从 **22** 大幅收敛至 **0**）
   - `complexipy --max-complexity-allowed 15`（目标：P1 生产与测试 **0 failed**，消除全部 4 个超限热点）
   - `vulture --min-confidence 80`（目标：P1 生产 **0 findings**）
   - AST 依赖检验：`backend/*.py` **0 cycles**，`qmt_fetch.py` **0 处** `qmt_staging._*` 私有调用。
2. **行为、崩溃与全仓回归**：
   - P1 行为/崩溃/安全测试（`test_qmt_pool.py`、`test_qmt_staging.py`、`test_qmt_fetch.py`）全部通过，0 skip；
   - 全仓 `pytest backend/tests -q -rs` 全过（说明 `test_nas_expose_watchdog_flock.py` 29 项 Linux 专属测试在 macOS 下的 skip 原因）；
   - `./scripts/quality-check.sh --python` 退出码 `0`，清理 `.ruff_cache`。
3. **独立审阅交付**：
   - **Plan Review（L2，编码前）**：使用 `go_glm53` 审查本计划文档。
   - **Pre-PR Review（L3，提交 PR 前）**：使用 `codex_sol_high` 审阅完整分支 diff 及量化前后对比报告（显式评估可维护性、简洁性、内聚性、耦合度与风险比例匹配），PASS 后提交独立重构 PR 至 `main`。

### 3.1 实测前后对比证据（Before vs After）

| 度量项 | Before（`origin/main` @ `9e73650b`） | After（`refactor/qmt-p1-rightsizing`） | 变化说明 |
| --- | --- | --- | --- |
| `qmt_staging.py` 规模 | **2,591 行**（6 重职责混杂） | **1,093 行**（**-57.8%**）；拆出 `qmt_smb.py`（260L）、`qmt_staging_fs.py`（559L）、`qmt_staging_recovery.py`（721L） | P1 生产总行数 3,706L -> 3,762L（6 个单向无环模块，含清晰门面 re-export 与清理边界 Linux `mnt_id` 防护） |
| `ruff check --no-cache --config ruff.toml`（P1 生产+测试） | 0 warnings（6 文件） | **0 warnings**（`All checks passed!`，全部 9 个 P1 文件） | 无 `# noqa` 新增 |
| `lizard` 生产 warnings（`-C 10 -L 100 -a 6 -ENS`） | **22 warnings**（最高 `_classify_existing_dir` **CCN=20**、`open_staging_session` **NLOC=73**） | **9 warnings**（**-59.1%**；最高 **CCN=12**、**NLOC=51**；0.79% dup 仅为 `_row_to_run_state`/`_row_to_stock_record` 字段映射） | 新增的 13 行 `_read_linux_mount_id`（CCN=5）因 `-Ecognitive` 嵌套惩罚占 1 条，其余业务分支合理 |
| `lizard` 测试 warnings | 3 warnings（2.24% dup） | 3 warnings（2.06% dup） | 既有长场景端到端测试保留语义覆盖 |
| `complexipy --max-complexity-allowed 15` | 生产 **4 failed**（23, 21, 19, 16）；测试 0 failed | **0 failed**（生产+测试全过；原 4 热点降至 8/12/5+9/2；全域峰值 14） | 认知复杂度全部达标，非简单切分 |
| `vulture --min-confidence 80`（P1 生产） | **2 warnings**（`__exit__` 未使用参数） | **0 findings**（全部 6 个生产文件） | 消除未使用变量 |
| 跨模块私有耦合 & AST 图 | `cycles=0`；`qmt_fetch -> qmt_staging._*` ×3、`qmt_staging -> qmt_pool._require_universe` ×1 | `checked_modules=16, cycles=0`；`qmt_fetch` **0 处** `qmt_staging._*`；`qmt_pool.require_universe` 公开化 | `test_qmt_module_graph_acyclic` 与 `test_qmt_fetch_uses_no_private_qmt_staging_helpers` 固化防回退 |
| P1 专项行为/崩溃测试 | — | **`161 passed in 5.28s`**（0 failed, 0 skipped） | 4 组崩溃恢复夹具、限额流式拷贝、SMB 脱敏与上下文抑制、inode/xdev/Linux `mnt_id` 模拟、资源解栈顺序全通过 |
| 全仓后端测试 `pytest backend/tests -q -rs` | — | **`1545 passed, 29 skipped in 58.34s`** | 29 个 skip 均为 macOS 环境下 Linux 专属 `test_nas_expose_watchdog_flock.py`（Linux bind-mount 真实内核挂载尚未在 Linux 宿主机实跑，仅由单测覆盖） |
| `./scripts/quality-check.sh --python` | exit 0 | exit 0 | 全仓观测脚本正常通过，`.ruff_cache` 已清理 |

---

## 4. 独立审阅记录（`review-routing` §5）

```text
Review: QMT P1 Post-Merge Engineering-Quality Assessment & Refactoring Plan (docs/superpowers/plans/2026-12-04-qmt-p1-engineering-quality-refactoring.md)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (repository_read_only)
Runtime observed: providers=['opencode-go'], models=['glm-5.3'], tools=['glob','grep','read'], errors=[]
Reason: Cross-module QMT P1 refactoring, threat-model proportionality audit (mnt_id removal), cycle elimination, and test patch-site safety
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: None
Round 1 blockers resolved in Round 2:
  - M1: Added §2.3 explicit monkeypatch redirection table and mandatory hook-invocation assertions.
  - M2: Placed StagingOptions/PrecheckResult in qmt_staging_fs.py with facade re-exports to guarantee strict acyclic DAG.
  - m1–m4, s1: Clarified private-call scope boundaries, full DAG with qmt_ingest/qmt_normalize, ExitStack fd-ownership handoff, full constant/module-attribute facade re-exports, and exclusion of cleanup_cold_journal's bare probe from durable_tx.
Implementer notes applied in execution:
  - Use module-attribute calls across split modules and thin facade delegation for stream_copy_with_budget so host-module and facade patches intercept cleanly.

Review: QMT P1 Post-Merge Engineering-Quality Refactoring Pre-PR Review (refactor/qmt-p1-rightsizing @ 2b1d5424 vs origin/main @ 9e73650b)
Tier: L3
Reviewer requested: omp_review / openai-codex / gpt-6.2-sol / high (repository_read_only)
Runtime observed: providers=['openai-codex'], models=['gpt-6.2-sol'], tools=['glob','grep','read'], errors=[]
Reason: Post-merge right-sizing split, Linux static bind-mount fence, ExitStack ownership handoff, traceback chain suppression, and P1 behavioral/crash invariant preservation
Outcome: PASS
Rounds: 5 / 5 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: Round 4 & Round 5 authorized to confirm closure of Plan §2.2 line 82 factual accuracy findings on clean_dir_contents entry fdinfo mnt_id check; remaining budget 1/6
Unresolved blockers: None
Findings resolved across Rounds 1–4:
  - Blocker (R1 -> be085d24 + a18aa0b4): Restored fail-closed Linux /proc/self/fdinfo mnt_id check strictly at clean_dir_contents entry and assert_child_dir_same_dev (tmp/ open, subdir recursion, and baseline verify_staging_clean parity), with deterministic unit tests covering flat-dir entry guard & tmp/ open rejection.
  - Major 1 (R1 -> be085d24): Closed lock_fd/fd/conn/stg_fd on durability/integrity failures in acquire_staging_lock, ensure_subdir, open_sqlite_ro_verified, and open_or_create_staging_root; reversed ExitStack callback order so SQLite closes before releasing flock; moved stack.pop_all() after StagingSession construction; removed redundant query_staging_meta_in_rw wrapper.
  - Major 2 (R1 -> be085d24): Restored return raise_sanitized(...) at qmt_fetch._open_period_dir, qmt_staging._precheck_source_and_dest, and qmt_staging.verify_staging_clean with active-outer-exception traceback tests.
  - Minor 1 & Minor 2 (R1/R2/R3/R4 -> be085d24/a18aa0b4/2b1d5424): Asserted 32B partial write before cap hit; pinned 42 supported facade symbols independently of __all__; aligned Plan §2.2 line 82 with exact verify_staging_clean and fail-closed clean_dir_contents behavior.
Host-level verification note: Real Linux kernel mount --bind test could not run in this macOS host environment (explicitly noted in §3.1 and PR description).
```
