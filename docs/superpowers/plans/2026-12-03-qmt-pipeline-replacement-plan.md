# QMT 数据管道替代架构增量实施计划（P0–P4）

**依据架构规格**：[2026-12-03-qmt-pipeline-replacement-architecture.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT重构/docs/superpowers/specs/2026-12-03-qmt-pipeline-replacement-architecture.md)（含按用户选项 A 合入的第 8 轮 4 项局部修补；注意该规格 L3 停留在 8/8 `BLOCKED`，P1 需通过真实 SQLite 热/冷日志崩溃恢复测试与独立 Pre-PR 审阅完成最终闭环）  
**基线分支**：`origin/main` @ `94a36e9c`  
**交付原则**：一阶段一独立分支/PR，严格先建替身并跑通行为+集成测试，再退役旧模块与白盒测试；完成本计划文档与 L2 审阅后**暂停等待用户明确指令**再启动 P1/P2 代码实施。

---

## 0. 不变边界清单（P1–P3 严禁改动）

- **业务核心与导入/生成算法**：`backend/qmt_normalize.py`、`backend/qmt_resample.py`、`backend/qmt_ingest.py`、`backend/kline_transform.py`（P0 拆分）、`backend/import_csv.py`、`backend/generate_training_sets.py`
- **数据库与包契约**：`backend/sql/schema.sql`、`backend/sql/training_set_schema_v1.sql`、`backend/sql/migrations/0004_*`、`backend/sql/migrations/0005_*`（含 `rehearse.sh`）、`backend/scripts/verify_qmt_pg_chain.py`、`backend/scripts/verify_repeatable_read_snapshot.py`、`backend/scripts/verify_advisory_lock_reentrancy.py`；**被替代的历史 4a/4b/4c spec/plan 文档保留在树中不修改**（`tools/check_spec_consistency.py` C0 与 C1–C11 在 P2 后仍继续扫描这些文档）
- **在线服务端与移动端**：`backend/app/*.py`、`backend/docker-compose.yml`（在线端 :5433 与 `:ro` 挂载）、`ios/`
- **核心与冻结测试**：`backend/tests/test_frozen_contract_texts.py`、`backend/tests/test_qmt_normalize.py`、`backend/tests/test_qmt_resample.py`、`backend/tests/test_qmt_ingest.py`、`backend/tests/test_qmt_e2e_generation.py`

---

## 1. P0 — 低风险先行清理（已完成）

- **交付物**：[PR #227](https://github.com/agateuu1234-bit/kline-trainer/pull/227)（分支 `refactor/qmt-p0-cleanup` @ `a4381dbf`）
  - 拆分 `backend/kline_transform.py`（零本地导入）并重导出到 `backend/import_csv.py`，彻底打破 `import_csv <-> qmt_ingest` 循环依赖；
  - 将 `CloseFd` / `close_fd_or_note` 从 `backend/qmt_fsroot.py` 复用至 `backend/import_csv.py` 与 `backend/generate_training_sets.py`；
  - 补充 `test_import_csv_reexports_kline_transform_and_breaks_cycle` 与 `test_public_close_fd_and_close_fd_or_note_preserve_semantics`。
- **实测证据**：全量 `pytest backend/tests -q -rs` `1923 passed, 29 skipped`（29 项为 `test_nas_expose_watchdog_flock.py` Linux 专属测试）；`./scripts/quality-check.sh --python` 退出码 `0`；L2 独立审阅（`go_glm53`，3 轮）`PASS`。

---

## 2. P1 — Fetch 与 SQLite Staging 替代 4b S1–S5（PR #1）

- **目标**：以单一持久本地盘 SQLite（`DELETE` 模式）+ `os.rename`/`full_fsync` 原子发布替换 `qmt_manifest`/`qmt_fetch_run`/`qmt_fetch_cli`/`qmt_source_boundary`，并消除 PR #226 引入的 `qmt_fetch <-> qmt_fetch_cli <-> qmt_fetch_run` 循环依赖。

### 2.1 文件变更清单

| 操作 | 目标路径 | 关键实现与契约要点 |
| --- | --- | --- |
| **修改** | `backend/qmt_pool.py`<br>`backend/tests/test_qmt_pool.py` | 将 `MARKETS`、`STOCK_CODE_RE` 内聚到 `qmt_pool.py`；定义 `PoolDataError`（替换从 `qmt_manifest` 导入的 `ManifestInvalidError`）；100% 保留 `MIN_DAILY_MONTHS=39`、`MIN_1M_MONTHS=8`、`RETRY_LIMIT=2`、`fresh_slots`、`plan_batch` 与确定性分层抽样逻辑。 |
| **新增** | `backend/qmt_staging.py` | 1. **持久 FS 白名单**（Linux `{ext2,ext3,ext4,xfs,btrfs,zfs}`，macOS `{apfs,hfs}`，仅显式 `--allow-ephemeral-fs-for-test`/夹具放行测试 `tmpfs`/`overlay`）；逐级检查 `staging_root`、`staging.sqlite3`、`tmp/`、`committed/`。<br>2. **只读先验预检（早于 Branch B/L 任何建档，零写入）**：源/staging 无重叠/非符号链接、拒绝旧 4b 标记（`fetch_manifest.json`/`.inflight.json`/`.staging_owner.json`）、`--max-bytes >= export_log_bytes`（首次引导拦截及续传前置快败子集）。<br>3. **6 分支所有权与恢复（`A`/`A-journal`/`B`/`L`/`C`/`D`）**：永久保留 `.staging_bootstrap.json`；`A-journal` 先凭标记和顶层项无符号链接校验通过后取 `.staging.lock` (`LOCK_EX \| LOCK_NB`)、RW 打开 SQLite 回放热日志、先验 `staging_meta`/分支 C 仅引导布局再延后清理 stale `.staging_bootstrap.json.<pid>.<hex>.tmp`、并执行确定性冷日志清除（空写事务 `BEGIN IMMEDIATE; COMMIT;` + 无热事务残留时显式清理）+ `full_fsync(staging_root)`；校验失败则零载荷/临时文件删除退出。<br>4. **Schema 与事务**：`staging_meta`、`run_universe`（独立只读表，首次复制或接管 `committed/export_log.csv` 后**与 `runs` 在单事务内原子插入**）、`runs`（`cursor_sh/sz/bj`、`source_verified`、`status`）、`stocks`（`prior_status`、`attempts`、`sha256_*`、`status`）；SQLite PRAGMA 为 `page_size=4096; journal_mode=DELETE; synchronous=FULL; fullfsync=ON; temp_store=MEMORY;`。<br>5. **方案一 `--max-bytes`（仅计 CSV 载荷）**：`remaining = max_bytes - committed_payload_bytes` 流式写入边界拦截；续传校验 `requested_max_bytes >= committed_payload_bytes` 失败零修改退出；引导 `export_log` 超额删 `.part` 非零中止；运行期个股超额删 `tmp/<stock>`（不增 `attempts`）转 `stopped_cap` 并批尾封签。<br>6. **全形态 SMB/UNC 脱敏**：在构造异常/日志/`__notes__`/`__cause__` 前剥离所有合法/畸形凭据。 |
| **重写** | `backend/qmt_fetch.py` | 精简为薄 CLI + `O_NOFOLLOW`/`O_NONBLOCK` 流式拷贝引擎（`tmp/<stock>/` `full_fsync` → Txn1 `copying` → `os.rename` + `committed/`/`tmp/` 双父目录 `full_fsync` → Txn2 `committed` + 推进游标 → 批尾无论工作单非空/空均复校源 `export_log.csv` 并写入 `source_verified=1` 封签）。仅单向导入 `qmt_staging`、`qmt_pool`、`qmt_fsroot`。 |
| **新增/重写测试** | `backend/tests/test_qmt_staging.py`<br>`backend/tests/test_qmt_fetch.py` | **必须覆盖的行为与崩溃矩阵**：<br>① **4 组引导/热冷日志崩溃夹具**：(a) 仅 `.staging.lock`；(b) `.staging.lock` + `.staging_bootstrap.json.<pid>.<hex>.tmp`；(c) 已提交 `staging_meta` 但缺 `tmp/`/`committed/`/`export_log.csv`；(d) 已填充 `committed/<stock>` 与 `tmp/<stock>` 目录分别带**真实热回滚日志**及**冷/空头 `staging.sqlite3-journal`** 崩溃恢复（明确断言恢复后 `staging.sqlite3-journal` 已彻底消失、无 `.staging_bootstrap.json` 仍拒绝为 D）。<br>② **正向/负向状态机**：双向恢复（Txn1 后崩恢复 `attempts`/重试，rename 后崩前向 `committed`）；相同 `--quota` 排干可重试 `failed` (`attempts<2`)；空批未封签补封签 vs 漂移 fail-closed；<br>③ **`--max-bytes` 边界**：引导 `export_log` 超额零 `runs` 非零退出；运行期超额停在 `stopped_cap` 不增 `attempts`；续传调低 `< committed_payload_bytes` 拒绝并保留原 `runs` 与文件；续传调高恢复拉取；<br>④ **安全与脱敏**：FS 白名单拒 `smb`/`cifs`/`nfs`/`tmpfs`（测试标识放行）；SMB/UNC 合法与畸形 URL 全异常链零回显。 |
| **退役删除** | `backend/qmt_manifest.py`<br>`backend/qmt_fetch_run.py`<br>`backend/qmt_fetch_cli.py`<br>`backend/qmt_source_boundary.py`<br>`backend/tests/test_qmt_manifest.py`<br>`backend/tests/test_qmt_fetch_run.py`<br>`backend/tests/test_qmt_fetch_cli.py`<br>`backend/tests/test_qmt_source_boundary.py` | 上述行为测试全部变绿后再删除旧模块及仅测旧 JSON WAL / `/proc` fdinfo 内部实现的白盒测试。 |

### 2.2 P1 验证与回滚

- **验证**：
  - `pytest backend/tests/test_qmt_pool.py backend/tests/test_qmt_staging.py backend/tests/test_qmt_fetch.py -q` 全过；
  - 全量 `pytest backend/tests -q -rs`（`test_rebuild_closure_guards.py` 前确保无 `.ruff_cache`）；
  - Python AST 导入图检验 `backend/*.py` **0 个循环依赖**；
  - `ruff check --no-cache backend/qmt_pool.py backend/qmt_staging.py backend/qmt_fetch.py` & `./scripts/quality-check.sh --python`；最后 `rm -rf .ruff_cache`。
- **回滚**：独立 PR 回退即可恢复 4b 原状（无 NAS/PG 持久化数据迁移）。

---

## 3. P2 — 容器隔离 Pilot PG 15.12 与轻量 `qmt_fsroot`（PR #2）

- **目标**：以独立 Docker PG `15.12` 容器 + 最小权限角色 `kline_pilot_app` + 既有 `pilot_schema.sql` 哨兵替代共享集群两阶段建库与 `/proc` 伪造防御，并清退 4a 集群脚本与过期契约守卫。

### 3.1 文件变更清单

| 操作 | 目标路径 | 关键实现与契约要点 |
| --- | --- | --- |
| **新增** | `backend/docker-compose.pilot.yml`<br>`backend/sql/pilot_init.sh`（或 init SQL） | 独立项目名 `kline-trainer-pilot`、独立卷 `pilot_pgdata`、仅绑定 **`127.0.0.1:5434:5432`**、镜像固定 **`postgres:15.12@sha256:8f6fbd24a12304d2adc332a2162ee9ff9d6044045a0b07f94d6e53e73125e11c`**；初始化导入 `schema.sql` + `pilot_schema.sql`，写 `pilot_meta` (`'role'='pilot'`, `'tool'='qmt_pilot_db'`)；创建 **`kline_pilot_app`**（DML + 序列权限，`pilot_meta` **仅 `SELECT`**），显式执行 **`REVOKE CREATE ON SCHEMA public FROM PUBLIC`** 与 **`REVOKE TEMPORARY ON DATABASE <pilot_db> FROM PUBLIC`**。 |
| **保留（零改名）** | `backend/sql/pilot_schema.sql` | 原样沿用 `public.pilot_meta` 与 `public.pilot_stock_source`。 |
| **重写减重** | `backend/qmt_pilot_db.py` | **保留**基线既有常量 `CONTRACT_VERSION = "1.16"`、`_BUSINESS_CATALOG_FINGERPRINT_SQL`、`CANONICAL_BUSINESS_CATALOG_SHA256`；**新增** `PILOT_SESSION_LOCK_KEY` 与 `assert_pilot_db`（替代原 `assert_pilot_db_allowed`）；普通通道读 `--pilot-dsn` / `PILOT_DATABASE_URL`（连 `kline_pilot_app`）；**破坏性 `reset_pilot_db` 强制走显式 `--pilot-admin-dsn` / `PILOT_ADMIN_DATABASE_URL`**（先预检 `assert_pilot_db` → 取 `PILOT_SESSION_LOCK_KEY` → 同事务复验 `assert_pilot_db` + `TRUNCATE ... RESTART IDENTITY` 保留 `pilot_meta`）；**严禁回落读取 `DATABASE_URL`**。 |
| **重写减重** | `backend/qmt_fsroot.py`<br>`backend/tests/test_qmt_fsroot.py` | 保留 `import_csv.py` 与 `generate_training_sets.py` 依赖的全部 11 个符号与 `BoundaryError`/`_close_or_note`、`O_DIRECTORY\|O_NOFOLLOW`、`O_NONBLOCK` FIFO 防挂起、`full_fsync`、`atomic_write_bytes` 与 `acquire_lock`；移除同进程对象伪造令牌与多余多态仪式，更新 `test_qmt_fsroot.py`。 |
| **同步更新** | `tools/check_spec_consistency.py`<br>`backend/tests/test_env_example_coverage.py` | 1. 从 `tools/check_spec_consistency.py:258-334` 移除 C12 `PilotClusterBoundaryError` AST 检查与 C13 `docs/` `created_at`/plan 门禁（保留历史 4a/4b/4c spec 文档在树中不改以兼容 C0/C1–C11）；<br>2. 在 `test_env_example_coverage.py` 中将 **`PILOT_DATABASE_URL` 与 `PILOT_ADMIN_DATABASE_URL` 明确归入 `OUT_OF_SCOPE_KEYS`**（使试点及管理重置凭据绝不混入在线 `backend/.env.example`）；**仅移除已失活的 `QMT_VERIFY_ALLOW_REMOTE` 与 `QMT_VERIFY_FORCE_CLEANUP`**，明确**保留 `QMT_VERIFY_ALLOW_DESTRUCTIVE` 与 `DSN`**（仍由 `verify_qmt_pg_chain.py` / `verify_repeatable_read_snapshot.py` / `verify_advisory_lock_reentrancy.py` 消费）。 |
| **重写测试** | `backend/tests/test_qmt_pilot_db.py` | 移除 `:5985`（原 ~5979–5985）对 `pilot_cluster_schema.sql` 的模块级依赖；新增面向**真实 Docker `postgres:15.12` Pilot 容器**及连接边界的生命周期测试（通过 `-rs` 显式汇报任何非预期的跳过状态）：无 `pilot_meta` 库 fail-closed 拒写、`DATABASE_URL` 不触发默认连接、`kline_pilot_app` 创建持久化/临时表或修改 `pilot_meta` 或 `TRUNCATE` 被 PG 拒绝、仅显式 `--pilot-admin-dsn` 重置成功并完整保留 `pilot_meta`。 |
| **退役删除** | `backend/sql/pilot_cluster_schema.sql`<br>`backend/scripts/verify_pilot_two_phase_create.py`<br>`backend/scripts/verify_pilot_db_lifecycle.py`<br>`backend/scripts/verify_pilot_concurrency.py`<br>`backend/scripts/_pilot_verify_harness.py`<br>`backend/scripts/selfcheck_c1_mutation.sh`<br>`backend/tests/test_pilot_verify_harness.py` | 上述替代验证落地后再一并退役删除。 |

### 3.2 P2 验证与回滚

- **验证**：
  - `docker compose -f backend/docker-compose.pilot.yml up -d` 启动真实 Pilot PG 15.12 后运行 `pytest backend/tests/test_qmt_pilot_db.py backend/tests/test_qmt_fsroot.py backend/tests/test_frozen_contract_texts.py backend/tests/test_env_example_coverage.py -q -rs`，核验 Pilot 容器用例实测执行、无非预期 skip；
  - `python3 tools/check_spec_consistency.py` 通过；
  - 兼容演练：`bash backend/sql/migrations/0005_schema_version_fail_closed/rehearse.sh`（若 Docker 可用）及全量 `pytest backend/tests -q -rs` + `./scripts/quality-check.sh --python`。
- **回滚**：独立 PR 回退；销毁独立 `pilot_pgdata` 卷不影响在线容器与个人 NAS 数据。

---

## 4. P3 — 薄 `qmt_pilot` 编排器与 Publish Bundle 发布边界（PR #3）

- **目标**：实现合规且可独立校验的 Pilot 出货闭环与跨机器发布通道，绝不修改线上 PG Schema、`backend/app/*.py` 与 `ios/`。

### 4.1 文件变更清单

| 操作 | 目标路径 | 关键实现与契约要点 |
| --- | --- | --- |
| **新增** | `backend/training_set_validate.py` | **单源全量 iOS SQLite 兼容性校验器**（供 `qmt_pilot` 与 `publish_import` 共用）：有界 ZIP 展开（单成员 `<stock_code>_<start_datetime>.db`、`ZipInfo.file_size <= MAX_UNCOMPRESSED_DB_BYTES` 默认 64 MiB、防路径穿越/symlink/ZIP 炸弹）、`PRAGMA integrity_check == [("ok",)]`、`PRAGMA user_version == 2`、`meta` 精确 1 行与清单严格一致、17 列类型/NOT NULL 校验、拒绝超出 `{"monthly","weekly","daily","60m","15m","3m"}` 的未知 `period`、完整 `TrainingSetPeriodSemantics.swift:124-205`（非空 `3m` 连续索引、正值有限、`global_index IS NULL`、`end_global_index == bisect_right(m3_dts, periodEnd) - 1` 钳制、以及 `lower <= end_global_index` 覆盖下界）。 |
| **新增** | `backend/qmt_pilot.py` | **严格序列**：只读先验 `assert_pilot_db`（失败立即 `FAIL_DB_BOUNDARY`, `rc=1`, 不取锁不改旧报告）→ 获取 `PILOT_SESSION_LOCK_KEY` 与 `staging/.staging.lock` (`LOCK_SH \| LOCK_NB`) → 复验 `assert_pilot_db` → **先写入并 `full_fsync` `pilot_report.json` 为 `verdict="RUNNING", ship_eligible=false`**（失效旧成功报告）→ `verify_staging_clean`（已封签 `source_verified==1`、`copying==0`、全量重算配对 SHA-256，可选 `--source` 三方比对）→ 读取 `staging.sqlite3` 冻结 `(market, universe_idx)` 两阶段消费：已有单行且 `pilot_stock_source` 匹配且产物校验通过则**直接跳过（不调 `import_qmt_stock` 防误触 `ReimportBlockedError`）**；全新股按 `import_csv.import_qmt_stock(pilot_conn, ...)` → 独立提交 `pilot_stock_source UPSERT` → `generate_training_sets.generate_one_training_set(pilot_conn, ...)` (`random.Random(f"{seed}:{stock_code}")`) → 原子写出 spec §7.3 **12 态闭合裁决**（含 `SUCCESS_NON_SHIPPING` `rc=3` 优先、`ship_eligible: false`、`threshold_override` 且**传入/未传 `--source` 双分支均写出 `source_verification`**）后放双锁。 |
| **新增** | `backend/publish_export.py`<br>`backend/publish_import.py` | 1. **`publish_export`**：从已验证产线（`source_verification == "full"`）导出 `<stock_code>_<start_datetime>.zip`（流式只读拷贝并核验 `sha256`/`crc32`、限制总成员与 `2 GiB` 总字节上限）与最后原子写入的 `publish_manifest.json`（含 `format_version=1`, `contract_version="1.17"`, `schema_version=2`, `bundle_id`, `created_at`, 严格有序非重 `items`），支持不可变目录或单包 `.tar.gz`。<br>2. **`publish_import`**：依据冻结 `schema.sql` `ck_training_sets_file_path_relative`（禁止 `/`）与 `docker-compose.yml` `/data/training-sets:ro` 挂载契约，将宿主机 `--target-dir` 下的单层安全相对文件名写入 PG `file_path`（无 `--api-root` 前缀）；先取 `B2_GENERATION_LOCK_KEY`（Step A）再有界流式解包至 `.incoming/stage-*/` 并执行全量 iOS 语义校验与 `full_fsync`（Step B）；预查 PG（逐路径多行归属校验）生成严格互斥的 `replay_items`（磁盘真实匹配则零写文件、原样保留 `status`/`lease_id`/`reserved_at`/`lease_expires_at`）与 `new_items`，任何冲突整包拒绝；全程持有 `--target-dir/.publish_import.lock` 独占锁与 PG `B2_GENERATION_LOCK_KEY`；在单 PG 事务内先完成目标目录冲突预检与未提交 `INSERT new_items`（确保常规冲突或插入失败零新建磁盘文件），再对 `new_items` 无覆盖落盘（区分 `newly_created_files` 与未引用 `adopted_orphans`）并对最终文件及逐级至 `--target-dir` 的完整祖先目录链执行 `full_fsync`；显式回滚清理 `.incoming/` 并保留已校验落盘 `.zip` 作为可复用孤儿（绝不在 `--target-dir` 按路径 `unlink`）；未知 `COMMIT` 结果核验主库实例/timeline/postmaster/WAL/`pg_xact_status` 后持 `B2_GENERATION_LOCK_KEY` 对 `new_items` 集合对账（已提交全留返回成功；已回滚且零行仅清 `.incoming/`、保留可复用孤儿并重抛异常；异常或分裂 fail-closed 抛 `PublishUnknownCommitError`，不回退未授权 `DATABASE_URL`）。 |
| **新增测试** | `backend/tests/test_qmt_pilot.py`<br>`backend/tests/test_publish_bundle.py` | 1. **`test_qmt_pilot.py`**：12 态全闭合验证、先验 `FAIL_DB_BOUNDARY` 不覆写旧 `SUCCESS` 报告、中途崩溃后磁盘停留在 `RUNNING (ship_eligible: false)`、复用既有股零重导触发、B2 崩在 `pilot_stock_source` 后安全重跑、`rc=3` 双分支均写出 `source_verification`、`threshold_override` 与 `ship_eligible: false`。<br>2. **`test_publish_bundle.py`**：ZIP bomb / 缺失 `3m` / 未知 `period` / 日线 `lower > end_global_index` 拒绝夹具；已租用 `replay_items` 零覆盖保留字段；冲突拒绝；`adopted_orphans` 祖先链 `full_fsync`；未知 `COMMIT`（已提交全留 vs 已回滚仅清 `.incoming/` 并保留可复用孤儿（零按路径 `unlink` `--target-dir`） vs 部分分裂 fail-closed）；**真实 `docker compose` (`db + api`) E2E**：执行 `publish_import` 后通过未修改 `backend/app/routes.py` 请求 `GET /api/training-sets/.../download` 返回 **HTTP 200** 且字节/CRC32/iOS 校全通。 |

### 4.2 P3 验证与回滚

- **验证**：离线单元测试 `pytest backend/tests/test_qmt_pilot.py backend/tests/test_publish_bundle.py -q -rs`、全量离线 `pytest backend/tests -q -rs`、显式真实 Docker Compose E2E `pytest backend/tests/pilot_pg_integration.py backend/tests/publish_compose_e2e.py -q -rs`、`python3 tools/check_spec_consistency.py`、AST 零环路检验、`./scripts/quality-check.sh --python --incremental --base origin/main`（最后清理 `.ruff_cache`）。
- **回滚**：独立 PR 回退；个人 NAS 上由 `publish_import` 仅新增未修改既有 3 行生产数据，安全可逆。

---

## 5. P4 — 未来公网与 App Store 生产就绪清单（独立后续任务）

以下能力为**公网暴露前的强制门控前置条件**，不在 P1–P3 范围内：
1. **AuthN / AuthZ**：Sign in with Apple / JWT 会话、替换现网无鉴权路由并隔离租户配额；
2. **HTTPS 反向代理**：Caddy / Nginx TLS 自动化与强制 HTTPS/安全头；
3. **API 滥用防护与限流**：按用户/IP 限制租约与下载吞吐及并发连接；
4. **公网高并发与流式优化**：PgBouncer 连接池调优、替换 `backend/app/routes.py:81` 全量 `read_bytes()` 为 `FileResponse` / 流式传输；
5. **联合备份与可观测性**：PG 与 `TRAINING_SETS_DIR` ZIP **一致性联合备份与恢复演练**、结构化日志/指标/磁盘告警；
6. **密钥管理**：生产数据库/签名凭据完全外置与定期轮换；
7. **大规模分发演进**：对象存储（S3/OSS/COS/GCS）预签名 URL + CDN 分发（配合 `file_path` 相对路径化）；
8. **CI/CD 与多平台运维手册**：覆盖个人 NAS、GCP GCE、阿里云 ECS、腾讯云 CVM 与普通 Linux VPS。

---

## 6. 独立审阅记录（`review-routing` §5）

```text
Review: Incremental Implementation Plan (docs/superpowers/plans/2026-12-03-qmt-pipeline-replacement-plan.md)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (repository_read_only)
Runtime observed: providers=['opencode-go'], models=['glm-5.3'], tools=['read','grep','glob'], errors=[]
Reason: Cross-module P1–P3 replacement orchestration, consumer closure, retirement ordering, verification parity against L3-archived spec and origin/main @ 94a36e9c
Outcome: PASS
Rounds: 1 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: None
Non-blocking precision concerns resolved in final edit:
  1. Clarified PILOT_SESSION_LOCK_KEY & assert_pilot_db are newly defined in P2 (vs baseline assert_pilot_db_allowed & three retained PG15/contract constants).
  2. Pinned per-key env var cleanup: retire only QMT_VERIFY_ALLOW_REMOTE & QMT_VERIFY_FORCE_CLEANUP while retaining QMT_VERIFY_ALLOW_DESTRUCTIVE & DSN for retained verify_*.py scripts.
  3. Added verify_repeatable_read_snapshot.py & verify_advisory_lock_reentrancy.py to unchanged script inventory and preserved superseded 4a/4b/4c docs in-tree for check_spec_consistency.py C0/C1-C11.
  4. Corrected check_spec_consistency.py C12/C13 line span to :258-334.
  5. Required `-rs` skip inspection on Pilot container tests after docker compose up.
```
