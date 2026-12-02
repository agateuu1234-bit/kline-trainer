# 切片一 P4 片 3：真实执行重建 R0–R7、NAS 切换、崩溃恢复演练与仓库同步收官 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (or superpowers:subagent-driven-development) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 完成切片一 P4 的最终执行与仓库同步收官：先建立可复用闭合守卫模块（Task 0），随后在本地克隆库完成 §7 判据 10 全部 5 种崩溃与恢复演练（含真实 R2 CLI、R4 双根全断点/SQL 恢复/打断后 v2 重出货恢复与无条件 re-`fsync`、后置检查锁失活阻断、同会话双流带内投递与「存活后端静默后才判 `old` 可重试」演练、`fsync` 失败阻断、以及在隔离完整第 2 代候选树上跑真实 R6④/⑤ 闭合守卫的独立后切过基准重出货），在只读核验 NAS 后（如有需且在停写后）应用 `0005` 迁移并确保所有分支 P6b PASS，按 R0–R7 安全次序对 NAS 3 个训练组完成第 2 代真实重建与切换，更新仓库 SQL/runbook/spec 并激活全套守卫，在保持所有对外服务与自动写入方停止的前提下完成全套后端 pytest（含 Linux CI 逐字 `--junitxml` 零 skip 复核）与 L3 Pre-PR 独立评审。

**Architecture:** 复用 P4-1 (`backend/rebuild_training_sets.py`) 与 P4-2 (`backend/generate_rebuild_sql.py`) 已合入的只读重建与 R3 SQL 生成器；在 Task 0 将 R6④/⑤ 闭合守卫抽成可对任意候选树与真仓树运行的 `backend/tests/test_rebuild_closure_guards.py`（`os.walk(..., onerror=...)` 失败即报错）。生产切换严格采用「NAS 全宿主机级写入口盘点与停写/操作者启动冻结（仅豁免 CP-4 授权的 Mac `qmt-trial` 只读启停）→ NAS 生产库 `kline_trainer` 单个持久化双向管道 `psql` 会话单次持 `B2_GENERATION_LOCK_KEY` →（如 DDL 缺失则在停写后同会话带内执行 `0005` `forward.sql` 并全分支复跑 P6b PASS）→ Mac `qmt-trial` 只读 R2 产出 + 确定性/新旧对照自证 → 更新 P11 模板来源头注释后 R3 生成双副本 SQL 并持久化保存首轮清单与 R3 产物 → R4 逐一同步并 `os.fsync` `$DIR/sql/` 与两套存储根，每次 rename 边界前后复核全宿主机写入抑制与同一锁会话 → R5 **在同一持锁专用后端会话内经 stdout/stderr 双流分离带内协议**依次执行部署副本 `P11b` 与 `P15`（EOF 判锁状态未知且必须先证实原后端已死/围栏后再查 `old` 决定重试，不跑 P10/P11）→ 运行已建立的 `test_rebuild_closure_guards.py` 完成 R6 五项收口闸全绿 → R7 在同一持锁会话**仍存活状态下**复核启动抑制、确认无他者持锁、显式 `pg_advisory_unlock` 返回 `t`、**趁未关闭前当场复核 `pg_locks` 确认该 `pid` 在活会话下归零**后再 `\q` 关闭，保持全入口关闭」。

**Tech Stack:** Python 3.11 · `pglast==7.24` · `asyncpg` · `sqlite3` / `zlib` · Docker (`postgres:15.12@sha256:8f6fbd24a12304d2adc332a2162ee9ff9d6044045a0b07f94d6e53e73125e11c` & `python:3.11.14-slim@sha256:c8271b1f627d0068857dce5b53e14a9558603b527e46f1f901722f935b786a39`) · `psql` · `pytest==8.4.2`。

**Spec & Handoff:**
- 主 spec：`docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md`（重点 §3.4 R0–R7、崩溃与恢复处方、旧指纹必改清单、静默期规则，§4，§7 判据 4/5/7/8/9/10/12；本片同步更新 `:349-395` 统一恢复处方并移除 `:391` 已废 `P10 → P11` 配方，且更新 `:406-429` 过时两文件白名单与 pre-P4 P7 措辞）
- P4-1 交接：`docs/superpowers/plans/2026-09-28-trainingset-p4-1-rebuild-tool.md`（「交接给片 2 / 片 3 的既定事实」）
- P4-2 交接：`docs/superpowers/plans/2026-12-01-trainingset-p4-2-sql-generator.md`（「交接给片 3」）
- Migration 0005：`backend/sql/migrations/0005_schema_version_fail_closed/README.md`
- 同步目标文档、SQL 与守卫：
  - `backend/tests/test_rebuild_closure_guards.py`（Task 0 先建立可复用纯函数 + `tmp_path` 自测；Task 5 激活真仓闭环测试）
  - `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`（R3 前先订正 `:4-6` 头部来源注记，随后 R3 仅替换 `VALUES`）
  - `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`
  - `docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql`（新建；明确区分于 `deployment.md:713`「P11b · 暴露之前…」章节）
  - `docs/runbooks/2026-08-24-qmt-nas-deployment.md`
  - `docs/superpowers/specs/2026-08-14-qmt-nas-deployment-design.md`
  - `backend/tests/fixtures/p4_3_v2_manifest_tuples.json`（新建：非敏感 R2 捕获七元组清单证据，供 Linux CI 离线跑通闭合闸）
  - `backend/tests/test_deployment_source_texts.py`（随 `:138` 升级为「P4-3 后 active v2 handoff + v1 归档隔离」契约同步迁移）
  - `backend/tests/test_generate_rebuild_sql.py`（迁移 `test_render_p11_and_p15_diff_only_in_expected_values` 适配第 2 代模板 `schema_version=2` 后仅 3 行指纹变更，且清理行 `:15` 旧字面指纹）
  - `backend/tests/test_rebuild_training_sets.py`（同步第 2 代 P11 后的拒读与解析测试，且清理旧字面指纹）

---

## Global Constraints

1. **⛔ 分段检查点确认（绝不静默改动生产环境）**：任何触碰飞牛 NAS 生产库/目录或 Mac `qmt-trial` 容器的命令，必须按检查点（CP-1 含 Shape ④ 等价边界显式确认 → CP-2 只读核验 → CP-3 R0 停机持锁 [+ 停写后条件同步/`0005` DDL + 全分支 P6b PASS] → CP-4 R1/R2/R3 → CP-5 R4/R5/R6/R7）逐段列出并获用户明确确认后方可执行。
2. **⛔ 严禁写入 `~/qmt_trial_out/`**：Mac 本地 `~/qmt_trial_out/` 为 v1 审计归档，逐字节不得改动；仅允许在克隆库演练夹具初始化与 §7 判据 5 新旧对照时**只读**读取。
3. **⛔ 并行隔离禁区**：严禁修改 `ios/**`、`backend/qmt_fetch.py`、`backend/qmt_manifest.py`、`backend/qmt_pool.py`、`backend/qmt_fsroot.py` 及对应测试、`docs/runbooks/2026-08-24-qmt-nas-expose.sh`。
4. **R0 静默期、个人单用户 NAS 停机面核查与持久锁双流协议与 R7 活会话放锁规则**：
   - **单用户个人 NAS 启动面停机与操作者启动冻结（全程持续至 R7 之后）**：飞牛 NAS 为操作者个人单用户设备（`agate1234`），依据 `docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md:629` 并经用户按 Option A 确认边界（不做多用户 lingered user-manager 或发行版单位 drop-in 企业级取证）：在飞牛 NAS 停 `api`（`docker compose stop api`，`restart: unless-stopped` 人工停机后不自启），并在 R0 / R4 / R5 / R7 前核实：
     1. `docker ps -a --format '{{.Names}} {{.Image}} {{.State}} {{.Status}}'`（无运行期 API/调度/生成器容器，遗留 `kline-postgres` 保持 `Exited`）；
     2. `ps -ef`（全系统无 `scheduler_main`、`generate_training_sets`、`uvicorn` 或运行仓内脚本的 `python` 进程）；
     3. `ss -lntp` 确认 `8010` 无监听、`docker exec tailscale tailscale serve status` 为 `No serve config`；
     4. 常规调度核查：`crontab -l`、`/etc/cron.d/*`（`agate1234` 下可见项）与系统 `systemctl list-timers --all --no-pager` 无 `api`/`scheduler`/`generate_training_sets`/`compose up` 触发器；
     5. **核心写排他护栏**：以 NAS 生产库 `kline_trainer` 全程独占持有的 PostgreSQL advisory lock（`B2_GENERATION_LOCK_KEY = 1110727918`）作为数据库层强制排他锁 + 操作者本人启动冻结（R0–R7 期间唯一豁免为 CP-4 用户已授权的 Mac `qmt-trial` 只读启动与立即停止）。
   - **唯一持久双向管道会话 + stdout/stderr 双流带内协议**：在 **NAS 生产库 `kline_trainer`**（⛔ 不是 Mac `kline_trial`）由本地控制器开启**唯一一个持久化双向管道 `psql` 会话**（`ssh -o ServerAliveInterval=30 -o ServerAliveCountMax=3 $NAS "cd $DIR && docker exec -i kline-trainer-db-1 psql -v ON_ERROR_STOP=1 -U kline -d kline_trainer"`，保持 stdin/stdout/stderr 持续打开、禁止自动重连或回退）。经 stdin 执行**一次** `SELECT pg_backend_pid(), (SELECT backend_start FROM pg_stat_activity WHERE pid = pg_backend_pid()), pg_advisory_lock(1110727918);`（`0x42345CEE`）后跟 `\echo LOCK_ACQUIRED_OK`，记录精确的 `(database_oid, pid, backend_start)`。
   - **双流带内脚本投递与 EOF「锁状态未知 + 原后端静默/围栏前禁判可重试」规则**：凡在 R0/R5 于该会话内执行的每份 SQL（条件 `0005/forward.sql`、`P11b`、`P15`），均先经 `diff -q` 核验宿主机 `$DIR/sql/<file>` 与本地经校验副本一致，再将宿主机文件逐字节流式写入该持久化 `psql` stdin（仅 `0005` 前后加 `SET lock_timeout = '5s';` / `RESET lock_timeout;`），末尾紧跟 `\echo SCRIPT_DONE_<NAME>` 与 `SELECT pg_backend_pid();`。控制器独立并发排空 **stdout** 与 **stderr**：
     - ⚠️ PostgreSQL `RAISE NOTICE`（如 `P11B GATE PASS`、`P15 GATE PASS`）由 `psql` 输出到 **stderr**，而 `COMMIT`、`\echo SCRIPT_DONE_<NAME>` 与 `SELECT pg_backend_pid()` 输出到 **stdout**。
     - 成功判定必须同时满足：**① stdout 打印 `COMMIT`、`SCRIPT_DONE_<NAME>` 与精确匹配的初始 `pid`；② stderr 打印预期的 `GATE PASS` notice（适用脚本）且无任何 `ERROR:`/`FATAL:`；③ `psql` 子进程仍在健康运行未提前退出**。
     - ⛔ 若出现提前退出 / EOF / 管道断线：**立即判为「锁状态未知（lock state unknown）」**；**即使旁路立即查到表里还是 `old` 七元组，也绝不允许当场判为「未提交、可重试」**（因为远端存活的旧后端可能正从输入缓冲继续执行或即将提交）。必须先确认原 `(pid, backend_start)` 在 `pg_stat_activity` 已彻底消失/静默（如仍存活则先以 `SELECT pg_terminate_backend(<pid>);` 实施围栏并核实 `pg_stat_activity` 与 `pg_locks` 均已清零），再开启并验证新的授权恢复锁会话，**并在已确认持有的恢复锁保护下重新读取 `training_sets` 完整七元组**后再分诊处置。
   - **R4 边界锁连续性校验**：在 R4 **每次**目录 rename（部署根与 handoff 根）之前**与之后**，均复核写入方抑制仍在、且向同一持久化 `psql` 发心跳并旁路核实 `pg_locks`（`locktype='advisory' AND database=<oid> AND classid=0 AND objid=1110727918 AND objsubid=1 AND granted=t AND pid=<pid>`）及 `pg_stat_activity`（`pid=<pid> AND backend_start=<recorded>`）。若 rename 后发现锁失活，**立即中止在 R5 之前（库仍零改动）**。
   - **R7 活会话放锁序**：R6 五项全绿后，**在保持该同一持久化 `psql` 后端会话仍存活状态下（`\q` 之前）**：① 复核全部写入方抑制仍在，且旁路查询 `pg_stat_activity` 确认 `(pid, backend_start)` 存活、`pg_locks` 上该键除本 `pid` 外无其它持有者；② 在同会话执行 `SELECT pg_advisory_unlock(1110727918);` 断言 stdout 返回 `t`；③ **在同一条旁路查询（趁会话尚未 `\q` 退出、确保不会因连接断开掩盖零行）中同时校验**：`pg_stat_activity` 显示 `(pid, backend_start)` **仍存活**（1 行）**且** `pg_locks` 对 `(database=<oid>, classid=0, objid=1110727918, objsubid=1)` **恰好为 0 行**；④ 发送 `\q` 优雅退出并再全局复核 0 行。
5. **R2 入口、P11 来源头订正与首轮产物持久化规则**：
   - 钉死起点与权威 `end_datetime`：`('000001.SZ', 1756656000, 1777996799)`、`('600519.SH', 1762099200, 1782835199)`、`('000001.SZ', 1762099200, 1782835199)`。
   - 首轮运行 `backend/rebuild_training_sets.py` 用 `--p11-sql`；一旦第 2 代 `P11` 写入仓库后，后续任何重跑 R2 必须改用 `--old-snapshot <首轮清单>`。
   - ⚠️ **`P11` 模板头注释必须在 R3 生成之前先更新**：`docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql:4-6` 原写「权威值在 spec §2.5-e（2026-08-24 从 Mac `kline_trial` 读出）」，而 `generate_rebuild_sql.py:1512-1534` 严格要求除 `VALUES` 外逐字节不变。因此在 CP-4 R2 完成后、**R3 运行之前**，先将仓库批准基线 `p11` 模板的 `:4-6` 注释订正为第 2 代来源说明（起点/右端源自 2026-08-24 基线、第 2 代内容由 P4-3 R2 从同源重建并写入 NAS，对应 `2026-08-14-qmt-nas-deployment-design.md §2.5-e`），随后运行 R3 仍严格遵守「仅替换 `VALUES`」。
   - ⚠️ `--old-snapshot` 只解决 **R2** 重跑，不解决 **R3**（`generate_rebuild_sql.py` 会拒绝未变动的第 2 代 `VALUES`）。因此**首轮清单 JSON 与经校验的 R3 三份 SQL 必须持久化保存在 `~/.local/state/kline-trainer-p4-3/`（不被临时清理删除）**；同时将非敏感的 `old`+`new` 七元组捕捉证据检入 `backend/tests/fixtures/p4_3_v2_manifest_tuples.json` 供 Linux CI 独立校验仓库 3 份 SQL。
6. **R4 落盘、双根与 `$DIR/sql` 耐久性及完整恢复规则（含暂存校验、SQL 恢复、打断后 v2 重出货恢复）**：
   - **首次切过（v1 → v2）前预检**：在 R0 持锁态下核实 NAS 库为 `old` 七元组、部署根与 handoff 根均为 v1 CRC32；若不符，则按下方完整恢复矩阵在用户授权下恢复。
   - **两个存储根正常切换步骤**（部署根 `$DIR/training-sets` 与 handoff 根 `/vol1/1000/agate1234/kline-trainer-handoff-20260814/training-sets`，⛔ 旧 v1 目录均改名归档为 `training-sets.v1-archive-<ts>`，绝不删除）：
     1. 将 3 个新 zip 上传到 `<parent>/training-sets.new-<ts>/` 并校验 3 个包 CRC32 & `user_version=2` 后，对 3 个文件 + 该新目录执行 `os.fsync`；
     2. 第 1 次 rename：`<parent>/training-sets` → `<parent>/training-sets.v1-archive-<ts>`，立即 `os.fsync(<parent>)`；
     3. 第 2 次 rename：`<parent>/training-sets.new-<ts>` → `<parent>/training-sets`，立即 `os.fsync(<parent>)`；
     4. 对 `<parent>/training-sets/*.zip` 重算 CRC32 校验与清单【新值】一致。
   - **SQL 同步**：将 3 份 SQL 同步到 `$DIR/sql/` 后对其 3 个文件与 `$DIR/sql` 目录执行 `os.fsync` 并 `diff -q` 校验；**任一 `fsync` 或 `diff -q` 失败立即阻断进入 R5**。
   - **跨双根 + `$DIR/sql/` 全部 7 文件完整恢复矩阵（遵循主 spec §3.4「统一持锁恢复决策表」1→2→3）**：
     - 先确认写入方（`api`、`scheduler`、生成器 CLI）全部停机与锁持状态（若 EOF 先核退原后端/围栏后重启恢复锁）；
     - **无论表面 R6①–③ 是否看似通过**，一律核查并按需修复双 live 根（`deploy` 与 `handoff`，保留 `v1-archive-*`；清理残缺 `.new`）及 `$DIR/sql/` **全部 7 份批准 SQL 文件**（`schema.sql`、`2026-08-24-qmt-nas-p6b-schema-shape-check.sql`、`2026-08-24-qmt-nas-p10-cleanup-smoke-rows.sql`、`0005_schema_version_fail_closed_forward.sql`、以及保留 R3 部署副本 `P11`/`P15`/`P11b`）：缺损任一件即从仓库来源与保留 R3 部署副本（`~/.local/state/kline-trainer-p4-3/sql_deploy/`）重建并逐一 `diff -q` 对账；
     - ⭐ **无条件全量 re-`fsync` + 持锁门禁**：**必须先完成并确认通过**双 live 根全部 zip 文件 + 两个 `training-sets` 目录 + 两个真实父目录 + `$DIR/sql/` **全部 7 份 SQL 文件** + `$DIR/sql` 目录自身无条件全量 `os.fsync`、7 份 SQL `diff -q` 与 R6①②，**方可进入下方的 DB 分诊与 SQL 执行**（⛔ 不得在 `$DIR/sql/` 全部 7 件与双根 `os.fsync` 未通过前执行 `P11b` 或 `P15`）；
     - **曝光后重出货准入（v2 → v2 重建）**：当 DB 处于第 2 代（含 `status='sent'` 或 `'reserved'`）且双 live 根与保留清单 v2 一致时，走 R0 锁 + R1/R2（`--old-snapshot <retained-manifest>`）+ **复用已验证 R3 SQL 产物**（不对未变模板重跑 `generate_rebuild_sql.py`）+ R4 双根与 `$DIR/sql/` 全部 7 件核修并全量 `os.fsync`（**保留双处 `v1-archive*` 不动**）+ R5 跳过非幂等 `P11b`、在锁内只跑 `P15` 复位 + 完整 R6①–⑤。
7. **R5 写库边界、带内提交证据与唯一维护恢复处方（见主 spec §3.4「统一持锁恢复决策表」）**：
   - 在 NAS 生产库**同一持锁持久化 `psql` 会话内**仅执行 `$DIR/sql/` 下的**部署副本 `P11b` → 再执行部署副本 `P15`**（⛔ 会话持续打开直至 R7 活会话放锁，**不在 P15 后退出**）。⛔ **不跑 P10，不跑 P11**，并在实测与交接记录中明写「P11 本轮生成但不执行」为已知残留。
   - 若 `P11b` 状态存疑：严格按主 spec §3.4「**统一持锁恢复决策表**（1→2→3）」执行——确认锁与原后端围栏，**先通过规则 6 的双根 + 全部 7 份 `$DIR/sql/` 核修、无条件全量 `os.fsync`、`diff -q` 与 R6①② 门禁**，再在恢复锁下读取完整七元组与生命周期列分诊：
     - 全部 == `old`：重跑 `P11b` → `P15` → **完整 R6①–⑤**；
     - 全部 == `new`：**严禁重跑 `P11b`** → 完成/复核 `P15`（全部 `unsent` + lease 全 NULL）→ **完整 R6①–⑤**；
     - 混合/其它：立即停机查明，不动库。
   - ⛔ **本片同步修订主 spec §3.4 (`:349-429`)**，删去与 runbook `:692` 冲突的 `P10 → P11` 人工回滚措辞、更新过时两文件白名单与 pre-P4 P7 表述，统一指向本片唯一维护的恢复规程。
8. **R7 停服交付状态**：R6 五项全绿并按序显式释放锁后，**`api`、`scheduler`、生成器 CLI 三者全部保持停止**，对外 tailscale 入口不开（`No serve config`），直到切片二落地。
9. **交付口径与测试口径**：
   - 仅可声明「切片一收官：日内与周线形成时刻已订正、NAS 3 个产物已重建切换至第 2 代」，严禁声称「手机能用了 / 真实数据链路已打通」。
   - 全套 `backend` pytest 必须在本地与 **Linux 工作流等价容器（`python:3.11.14-slim` + `backend/requirements-test.txt`）** 下均严格执行 `.github/workflows/backend-tests.yml:54-74` 逐字命令（独立保留 pytest `rc` 并校验新鲜 `--junitxml` 报告中 `0 skipped / 0 failed / 0 errored`）；遵循 `Workflow Routing V1.0.0`（W3）与 `Review Routing V1.7.1`（L3）。

## Review Focus

1. **个人单用户 NAS 停机面核查、CP-4 `qmt-trial` 单点豁免与 R7 活会话解锁**：按 Option A 边界执行单用户 NAS（`agate1234`）停 `api`、核查 `docker ps -a`/`ps -ef`/`8010`/`tailscale serve status` 及常规 `crontab -l`、`/etc/cron.d/*`、`systemctl list-timers --all --no-pager` 与操作者启动冻结，并以 Postgres `B2_GENERATION_LOCK_KEY` 作为写排他护栏；验证 EOF 后必须先确认原后端死/围栏再查 `old` 重试；R7 在原 `(pid, backend_start)` 存活下同期验证 `pg_locks` 归零（Task 1 + Task 2 + Task 3 + Task 5）。
2. **完整 R4 恢复矩阵（含 `$DIR/sql` 恢复、暂存校验、打断后 v2 重出货与全双根恢复）**：任何恢复后均补齐缺失/损坏根与 `$DIR/sql` 并无条件对双 live 根与 `$DIR/sql` 重跑 `os.fsync`；Task 1 必测最终前检后注入 `pg_terminate_backend`、EOF 下原后端仍存活围栏、延迟 `fsync` 失败阻断 R5 与打断后 v2 重出货（Task 1 + Task 5）。
3. **Task 0 提前建好真实闭合守卫 + Shape ⑤ 隔离完整树跑 R6④/⑤ + Shape ④ 显式确认门**：Task 0 先建立 `test_rebuild_closure_guards.py`（`os.walk(..., onerror=...)` 失败即报错），Shape ⑤ 组装完整隔离第 2 代候选树运行该真实守卫，Shape ④ 等价边界在 CP-1 汇报中显式提请用户确认（Task 0 + Task 1 + Task 5）。
4. **R3 前 P11 模板来源订正 + 主 spec/runbook/设计文档消歧**：在 CP-4 R3 之前更新 P11 模板 `:4-6` 注释使之与设计文档一致且保持 R3 仅改 `VALUES`；同步清理主 spec `:349-429`、`deployment.md:140,521-524,536-538,704`、`2026-08-14-qmt-nas-deployment-design.md:55,133-146,262,439` 与 `test_deployment_source_texts.py`（Task 4 + Task 5）。
5. **无 `git` 依赖的 `os.walk` fail-closed 闭合闸 + 逐字 CI JUnit 零 skip 校验**：遍历遇到权限/读取错误必红并校验挂载目录全覆盖；Task 6 Step 1 在 `python:3.11.14-slim` 内从 `backend/` 跑 `.github/workflows/backend-tests.yml:54-74` 逐字逻辑并保留 pytest 退出码与 JUnit XML 证据（Task 0 + Task 5 + Task 6）。

---

## File Structure

| 文件 | 职责 | 动作 |
|---|---|---|
| `docs/superpowers/plans/2026-12-02-trainingset-p4-3-execute-rebuild.md` | 本实施计划 + 克隆库演练、NAS 0005 核验/应用、R0–R7 实测、新旧对照、R6 五项输出、Known Residuals 与 L3 Review 记录 | 新建（Task 0–6 持续更新） |
| `backend/tests/test_rebuild_closure_guards.py` | Task 0 新建可复用闭合守卫纯函数（`os.walk(..., onerror=...)` fail-closed + `p11b`/夹具结构化作用域校验 + 7 文件历史白名单 + B21 行移位 + B50 文案 + AST/清单 SQL 校验）与 `tmp_path` 自测；Task 5 Step 4 启用真仓闭环测试并在 R6④ 执行 | 新建（Task 0 & Task 5） |
| `docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md` | 统一 §3.4 `:349-395` 唯一恢复处方、Shape ④ 等价演练边界、移除 `:391` 已废 `P10 → P11` 回滚，并更新 `:406-429` 白名单与 pre-P4 P7 表述 | 修改（Task 5） |
| `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql` | Task 4 R3 前先订正 `:4-6` 权威来源头注释，Task 5 写入 R3 生成的第 2 代 `VALUES` | 修改（Task 4 & Task 5） |
| `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql` | 第 2 代 P15 SQL（由 R3 `generate_rebuild_sql.py` 从真实清单生成，仅 `p15_expected` `VALUES` 变更） | 修改（Task 5） |
| `docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql` | 第 1 代 → 第 2 代单事务更新 SQL（由 R3 生成，与 NAS `$DIR/sql/` 逐字节一致） | 新建（Task 5） |
| `docs/runbooks/2026-08-24-qmt-nas-deployment.md` | 更新 `:140` `rsync`（纳入 `p11b` 并明确区分 `:713` P11b tailnet 检查节）、`:521-524` P7 来源说明（指向 P4-3 更新后的 v2 handoff）、`:536-538` 期望 CRC32、`:704` P11 叙述 | 修改（Task 5） |
| `docs/superpowers/specs/2026-08-14-qmt-nas-deployment-design.md` | 清理 `:55`、`:135`、`:144-146`、`:262`、`:439` 旧指纹；去掉 `:262`/`:439` 的 `scp`；区分 `:136`/`:138` v1 归档与 P4-3 active v2 handoff；标注 `:133-134`/`:140` Mac `kline_trial` 仅为历史基线而 v2 表为 P4-3 R2/NAS 权威值 | 修改（Task 5） |
| `backend/tests/fixtures/p4_3_v2_manifest_tuples.json` | 检入仓库的非敏感 R2 捕获证据（`old` 与 `new` 完整七元组），供 Linux CI 独立校验全部三份 SQL | 新建（Task 5） |
| `backend/tests/test_deployment_source_texts.py` | 将 `_P4_PRECONDITION_MARKERS` 同步为 P4-3 后「handoff 已更新为 v2、不得退回 v1 归档与 Mac scp」契约 | 修改（Task 5） |
| `backend/tests/test_generate_rebuild_sql.py` | 将 `:15` `_OLD_HASHES` 替换为合成 8-hex 字面量，并迁移 `:194-223` `test_render_p11_and_p15_diff_only_in_expected_values` 为「diff 严格仅限 `VALUES` + 解析回环等于 `new_rows`」 | 修改（Task 5） |
| `backend/tests/test_rebuild_training_sets.py` | 替换 `:372,385-387,496` 旧指纹字面量为合成 8-hex，更新直接依赖仓内 P11 为第 1 代的测试（对仓内第 2 代 P11 断言拒读，用独立 v1 样本测 `read_legacy_rows`） | 修改（Task 5） |

⛔ **严禁修改**：`ios/**`、`backend/qmt_fetch.py`、`backend/qmt_manifest.py`、`backend/qmt_pool.py`、`backend/qmt_fsroot.py` 及对应测试、`docs/runbooks/2026-08-24-qmt-nas-expose.sh`。

---

### Task 0 (CP-1 前置): 建立可复用闭合守卫纯函数与隔离单元测试

**Files:**
- Create: `backend/tests/test_rebuild_closure_guards.py`

- [x] **Step 1: 实现可复用闭合守卫纯函数 + `tmp_path` 自测（保持当前 v1 仓库绿灯）**
  - 实现 `scan_old_fingerprints(repo_root, *, expected_old_rows, historical_allowlist, p11b_relpath, fixture_relpath)`：
    - 使用 `os.walk(repo_root, onerror=_raise_walk_error, followlinks=False)`，并在进入树根、每个目录项（`dirnames`）与每个文件项（`filenames`）时**显式执行 `os.path.islink` 校验**：任何顶层/嵌套目录软链接或文件软链接、任何不可读子目录或不可解码/不可读非二进制文件**立即 fail-closed 报错**（避免 `followlinks=False` 将未跟进的目录软链接悄悄跳过）；
    - 断言遍历命中期待顶层目录与关键文件（防止挂载/目录缺失造成空转）；
    - 对 `p11b_relpath` 用 `pglast` 解析断言旧指纹**仅**出现在 `INSERT INTO p11b_old_expected VALUES` 且精确匹配 `expected_old_rows`，注释及 `p11b_new_expected` 0 命中；
    - 对 `fixture_relpath` 用 JSON 解析断言旧指纹**仅**出现在 `old[*].content_hash` 且精确匹配 `expected_old_rows`；
    - 对 `historical_allowlist` 仅按以下 **7 个精确相对路径**（无行号、B13 逐条登记依据）放行；其它一切文件必须 0 命中：
      1. `docs/superpowers/specs/2026-08-30-trainingset-app-contract-design.md`（spec §8 明文保留为历史调查记录）；
      2. `docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md`（主 spec：包含 B1–B70 清单、论证、17 处必改盘点命令与白名单定义）；
      3. `docs/superpowers/plans/2026-09-07-trainingset-p3c-version-bump.md`（已合入 P3c 历史实施计划记录，按仓库历史计划不可变原则留档）；
      4. `docs/superpowers/plans/2026-09-28-trainingset-p4-1-rebuild-tool.md`（已合入 P4-1 历史实施计划与交接记录）；
      5. `docs/acceptance/2026-09-28-trainingset-p4-1-acceptance.md`（已合入 P4-1 验收实测留档，`:127-132` 保留第 1 代预期指纹对照）；
      6. `docs/superpowers/plans/2026-12-02-trainingset-p4-3-execute-rebuild.md`（本 P4-3 计划及实测/白名单记录文档）；
      7. `backend/tests/test_rebuild_closure_guards.py`（守卫测试本身需定义禁止旧指纹常量及 B12/B13/P11b 负向用例字面量）。
  - 实现 `check_b50_wording(repo_root)` 与 `verify_sql_bundle_against_manifest(repo_root, *, old_rows, new_rows, p11_relpath, p15_relpath, p11b_relpath)`。
  - 编写 `tmp_path` 常驻自测：正向完整 v2 候选树（含 B21 历史文件行移位）、B12 未豁免注入、B13 缺失白名单、P11b 注释泄露旧指纹、**嵌套目录软链接与文件软链接必拒**、**目录枚举边界与文件读取边界注入 `PermissionError` 必红**（不依赖在容器 `root` 下无效的 `chmod 000`）、B50 禁用措辞注入必红。
  - 运行 `pytest tests/test_rebuild_closure_guards.py -q -rs` 确认全绿（0 skipped）后提交。

---

### Task 1 (CP-1): 克隆库崩溃恢复演练（§7 判据 10，绝不碰生产/qmt-trial）

**Files:**
- Record in: `docs/superpowers/plans/2026-12-02-trainingset-p4-3-execute-rebuild.md`

**Interfaces:**
- Consumes: `backend/sql/schema.sql`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`, `backend/rebuild_training_sets.py` (`main`, `PINNED_TARGETS`, `assert_byte_identical`), `backend/generate_rebuild_sql.py` (`main`, `verify_generated_sql`, `assert_sql_copies_byte_identical`), Task 0 的 `backend/tests/test_rebuild_closure_guards.py` 真实守卫函数。

- [x] **Step 1: 启动一次性本地克隆库，建目标库与真实口径只读源库**
  - 使用 `postgres:15.12@sha256:8f6fbd24a12304d2adc332a2162ee9ff9d6044045a0b07f94d6e53e73125e11c` 启动容器 `p4-3-clone-rehearsal`（端口 `127.0.0.1:55432:5432`，默认库 `kline_trainer`，用户 `kline`）。
  - 在 `kline_trainer` 灌入 `backend/sql/schema.sql`，运行 `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 确认 `P6b GATE PASS`；首轮演练以仓内 v1 `P11` 插入 3 行（`id=1,2,3`，完整七元组 + `851f9444`/`32892a5f`/`150d8d6c`，`schema_version=1`，`status='unsent'`）；并在 CP-2 查见 NAS 生产实库为 `id=3,4,5` 后，另起隔离容器 `p4-3-clone-ids` 按精确生产主键（`id=3,4,5` + `setval('training_sets_id_seq', 5)`）补跑了单独支 A 回滚重跑与曝光后 `id=3` 重出货保序核验。
  - 在同一容器另建 `kline_source_clone` 库，灌入 `backend/sql/schema.sql` 并写入确定性合成全周期源数据（`stocks`、`stock_coverage`、`klines`），使其精确覆盖 `PINNED_TARGETS` 的 3 个 `(stock_code, start_datetime)` 且 `compute_after_end` 严格算出 `1777996799` / `1782835199` / `1782835199`。

- [x] **Step 2: 准备 `/tmp/p4-3-rehearsal/` 一致 v1 夹具、跑真 R2 CLI 与 R3 SQL**
  - **v1 文件夹具**：只读复制 `~/qmt_trial_out/*.zip` 到 `/tmp/p4-3-rehearsal/v1_zips/`（验证字节与 CRC32 精确等于 `851f9444`/`32892a5f`/`150d8d6c` 且内含 `user_version=1`）；⛔ 全程对 `~/qmt_trial_out/` 只读零写入。
  - **真 R2 + R3 演练产物**：调用 `backend/rebuild_training_sets.py`（`--dsn` 指向 `kline_source_clone`，`--p11-sql` 指向仓内 v1 P11）产出第 2 代合成包到 `/tmp/p4-3-rehearsal/out_v2_a` 与保留清单 `/tmp/p4-3-rehearsal/retained/manifest.json`（确认源库 4 表零写入、确定性自证通过）；再调用 `backend/generate_rebuild_sql.py` 生成两份逐字节一致的保留 R3 演练版 `P11` / `P15` / `P11b` 到 `/tmp/p4-3-rehearsal/retained/sql_repo` 与 `sql_deploy`。

- [x] **Step 3: 逐一实跑 5 种形态 + 全部控制项并记录「怎么造的 / 观察到什么 / 走到哪个出口」**
  1. **形态① — R4 中途失败与完整恢复矩阵（①a、①b、①c、①d 与 SQL 恢复）**：
     - **①a（staging 中断，未 rename）**：在 `deploy/training-sets` 与 `handoff/training-sets` 放真 v1 包，在 `deploy/training-sets.new` 仅拷入第 1 个 v2 包后中止 → 查 `kline_trainer` 3 行仍是旧七元组、两根仍为 v1 → 恢复助手识别残缺 `.new` 并删除，从保留 v2 包重新 staging + `os.fsync` 后完成切换。
     - **①b（两次 rename 之间中断，live 目录暂失）**：完成第 1 次 rename（`deploy/training-sets` → `deploy/training-sets.v1-archive`）+ `fsync(deploy)` 后、第 2 次 rename 前中止 → 观察到 `deploy/training-sets` 缺失、库仍为旧七元组 → 校验 `.new` 完整后完成第 2 次 rename + 双根与 `$DIR/sql` 全量无条件 re-`fsync` → 校验通过。
     - **①c（`deploy=v2, handoff=v1`，无 staging）**、**①d（`deploy=v1, handoff=v2`，无 staging）+ 部分 SQL 失配与整目录 `$DIR/sql/` 丢失恢复**：
       - **部分 SQL 损坏分枝**：删除/篡改 `sql_dir/2026-08-24-qmt-nas-p11b-update-training-sets.sql` 并造 `deploy=v2, handoff=v1`（及反向）→ 恢复助手从保留 R3 `sql_deploy` 恢复 `P11b` 并过 `diff -q`，从保留 v2 包重 staging 并切换未完成根，再对双 live 根与 `sql_dir` 无条件全量 `os.fsync` → 校验通过。
       - **整目录 `sql_dir` 丢失分枝**：在单侧 v1 态下直接 `shutil.rmtree(sql_dir)` 造整目录丢失 → 恢复助手重建 `sql_dir`（`0755`）并完整恢复全部 **7 个批准 SQL 文件**（`schema.sql`、`2026-08-24-qmt-nas-p6b-schema-shape-check.sql`、`2026-08-24-qmt-nas-p10-cleanup-smoke-rows.sql`、`0005_schema_version_fail_closed_forward.sql`、保留 R3 `P11`/`P15`/`P11b`），逐一 `diff -q` 对账并完成双 live 根、`sql_dir` 全部 7 文件/目录/父目录全量无条件 `os.fsync` → 校验通过。
  2. **形态② — P11b 未打印成功（三态分诊 + 双流协议 + EOF 原后端存活围栏 + 后置检查锁失活 + R7 活会话放锁）**：
     - **带内双流协议验证**：用持久 `psql` 管道控制器获取一次 `B2_GENERATION_LOCK_KEY` 并记录 `(oid, pid, backend_start)`，验证 `RAISE NOTICE` 从 stderr 读取、`COMMIT`/`SCRIPT_DONE_*`/`pid` 从 stdout 读取。
     - **EOF 传输丢失且原后端仍存活（新增强制演练）**：模拟远端后端持锁执行带 `pg_sleep(2)` 的缓冲 `P11b` SQL 时仅杀掉本地客户端管道（制造 EOF），此时远端 `pid` 仍存活。旁路立刻读到 DB 仍为 `old`（处于缓冲睡眠中），但因 `pg_stat_activity` 显示 `(pid, backend_start)` 仍存活，**控制器严禁把 `old` 判为可重试** → 先以 `SELECT pg_terminate_backend(<pid>);` 围栏并确认 `pg_stat_activity`/`pg_locks` 归零 → 获取新的恢复锁会话 → **在恢复锁下重新读取完整七元组**后方才分诊重试 `P11b` 成功。
     - **支 A（事务失败回滚 → 三行 == 旧）**：制造身份闸失配使 `P11b` 在带内失败并确认前次后端已死 → 在恢复锁下跑完整七元组分诊 SQL 观察 3 行 == 旧七元组 → 清除故障后重跑 `P11b` 得 stdout `COMMIT` + `SCRIPT_DONE_P11B` + 同 `pid`、stderr `P11B GATE PASS`，旁路核实已提交为新七元组。
     - **支 B（已提交但未看到输出 → 三行 == 新）**：重置回旧 3 行 → 跑 `P11b` 丢弃输出模拟断线 → 确认前次后端静默并在恢复锁下跑完整七元组分诊 SQL 观察 3 行 == 新七元组 → 实证盲目重跑 `P11b` 必被身份闸拒（非零退出、一行未改）→ 按处方**绝不重跑 `P11b`**，完成/复核 `P15` 后直进 R6 检查。
     - **支 C（混合/异常态）**：制造 1 旧 + 2 新混合态 → 跑完整七元组分诊 SQL 检出混合 → `P11b` 拒绝 → 按处方停机查明不动库（记录后复原）。
     - **后置检查锁失活演练**：让控制器通过 R4 前最后一次 `pg_locks` 核查，随后在执行真实 R4 rename 助手期间从外部 `pg_terminate_backend(pid)` 杀掉锁后端（验证 rename 前与 rename 完成后两条位置）→ 验证真实 R4 助手的边界后核查立即捕获锁丢失、阻断 R5 并退出非零（DB 零修改）。
     - **R7 活会话放锁序验证**：在 R6 通过后保持 `psql` 存活 → 旁路确认无其它持有者 → 解锁返回 `t` → **在 `\q` 退出之前**同一旁路查到 `(pid, backend_start)` 仍存活（1 行）且 `pg_locks` 该键为 0 行 → `\q` 退出后再全局复核 0 行。
  3. **形态③ — R2 产物有疑（确定性重跑）**：使用 `rebuild_training_sets.py` CLI 分别以 `--p11-sql`（首轮）和 `--old-snapshot <retained-manifest>`（重跑）连跑真实 R2 入口对同一 `kline_source_clone` 产出两套包，验证 `assert_byte_identical` 与 CRC32 完全一致、源库计数零变动。
  4. **形态④ — R5 提交后掉电等价模拟 + 延迟 `fsync` 失败阻断 R5 验证**：
     - **等价状态恢复演练**（⚠️ 诚实边界说明：本地 macOS/Docker 无法物理断电测试 APFS 内核页缓存丢弃，本步采用 spec §3.4 定义的等价状态模拟 —— R4 故意跳过 `fsync` 切换、持锁会话带内执行 `P11b` `COMMIT` 后手动将 `deploy/training-sets`（及单侧/双侧测试中的 `handoff`）还原为 v1 目录项以模拟断电后重启状态；将在 CP-1 总结明确提请用户确认接受该边界）：按恢复矩阵修复**每一个**非完整 v2 的根（并核查/补齐 `sql_dir`），随后**对双 live 根与 `sql_dir` 无条件全量 re-`fsync`** → 跑完整七元组分诊 SQL 判为【新】→ **绝不重跑 `P11b`** → 完成/复核 `P15` 后 R6 ①②③ 全绿。
     - **延迟 `fsync` 失败阻断 R5**：使用真实 R4 落盘助手注入父目录 `os.fsync`（第 2 次 rename 之后）抛 `OSError`，实测 R4 非零失败并阻断 R5（DB 零修改）。
  5. **非崩溃形态⑤ — 曝光后重出货（基于完整 Task 5 覆写隔离候选树运行真实 R1–R6 + 候选树本地 R3 fail-closed 拒签 + 打断后 v2 重出货恢复）**：
     - 构造**独立的完整后切过（post-cutover）演练基线**：克隆库已处于第 2 代（v2 库 + 双根 v2 `training-sets` + 双处 `v1-archive`），且完整隔离候选树 `/tmp/p4-3-rehearsal/candidate_repo/` 在复制仓库文件后**完整施加 Task 5 全部预期变更**：第 2 代克隆版 `P11`/`P15`/`P11b`、克隆 `backend/tests/fixtures/p4_3_v2_manifest_tuples.json`、同步更新的 `deployment.md` / `2026-08-14-qmt-nas-deployment-design.md` / `2026-09-01-trainingset-timestamp-semantics-design.md` / 本计划文档、**同步迁移至第 2 代的 `backend/tests/test_generate_rebuild_sql.py` / `test_rebuild_training_sets.py` / `test_deployment_source_texts.py`、以及开启全仓 live test 的 `backend/tests/test_rebuild_closure_guards.py`**；设置 `id=1` 为 `status='sent'` + 完整租约列，并记录两处 `v1-archive` 全部文件的 `(inode, size, mtime_ns, crc32)`；
     - 实测：① 走重出货准入（确认 DB v2 + 双根匹配保留清单，不跑 v1-only 预检）；② 用 `rebuild_training_sets.py --old-snapshot <retained-manifest>` 从 `kline_source_clone` 重跑 R2 产新包到 `out_v2_reissue`；③ 比对 `manifest_reissue.json` `new` 七元组与保留清单一致且 `assert_byte_identical(out_v2_a, out_v2_reissue)`；④ **在 `candidate_repo/backend` 工作目录下执行 `python ./generate_rebuild_sql.py --manifest /tmp/p4-3-rehearsal/retained/manifest.json --out-dir /tmp/p4-3-rehearsal/r3_should_fail`**（`generate_rebuild_sql.py` 无 shebang，须由 `python` 解释器启动并传齐 `--out-dir`，默认模板指向 `candidate_repo` 内第 2 代 `P11`/`P15`），实证本地 R3 返回非零且 **stderr** 诊断精确包含 `VALUES 未变化`（对应 `backend/generate_rebuild_sql.py:386-389`），随后校验并复用保留 R3 SQL 产物；⑤ **额外测试打断后 v2 重出货恢复**：在重出货 R4 将 `deploy/training-sets` 归档为 `v2-archive` 后、提升 `.new` 前中断（live 缺失且 `v1-archive` + `v2-archive` 共存）→ 恢复助手**绝不动两处 `v1-archive`**、验证/重 staging `.new` 后提升为 live 并全量 re-`fsync`；⑥ 在持锁会话带内执行保留的 `P15` 将 `sent` 复位回 `unsent`（lease 三列 NULL）；⑦ 恢复完成后在当前最新状态执行与 Task 5 完全同构的 **R6 ①–⑤ 全部 5 项门禁**：① `deploy` 与 `handoff` 双根 3 包 CRC32 == 保留清单【新值】；② 每包内 `PRAGMA user_version == 2` 且唯一成员名为 `<code>_<start>.db`；③ 克隆库 `training_sets` 恰好 3 行且与保留清单【新值】完整七元组双向 `EXCEPT ALL` 为 0，并全部 `unsent`、lease 三列为 `NULL`；④ 在 `candidate_repo/backend` 内按 `set +e` 执行 4 模块 `--junitxml` 门（`rm -f /tmp/rehearsal-junit.xml && PYTHONDONTWRITEBYTECODE=1 python -m pytest tests/test_rebuild_closure_guards.py tests/test_generate_rebuild_sql.py tests/test_rebuild_training_sets.py tests/test_deployment_source_texts.py -q -rs --junitxml=/tmp/rehearsal-junit.xml; pytest_rc=$?`），同时运行 `ElementTree` 解析 `/tmp/rehearsal-junit.xml` 断言 `0 skipped / 0 failed / 0 errored`（`xml_rc=$?`），要求 **BOTH `pytest_rc == 0` AND `xml_rc == 0`**；⑤ `diff -q` 逐字节比对 `sql_dir` 与 `candidate_repo/docs/runbooks/` 三份 SQL（`P11`/`P15`/`P11b`）且 `candidate_repo` `p4_3_v2_manifest_tuples.json` 与保留清单 `old`/`new` 七元组一致；并断言两处 `v1-archive` 所有文件 `(inode, size, mtime_ns, crc32)` 零变化。

- [x] **Step 4: 清理克隆容器与临时目录并记录结果**
  - `docker rm -f p4-3-clone-rehearsal && rm -rf /tmp/p4-3-rehearsal`
  - 将完整实测记录写入本计划文档末尾并提交。

---

### Task 2 (CP-2): 飞牛 NAS 只读核验（含 `0005` 三文件核查与单用户 NAS 停机面只读检查）

**Files:**
- Record in: `docs/superpowers/plans/2026-12-02-trainingset-p4-3-execute-rebuild.md`

- [x] **Step 1: 目录身份门、容器/进程与常规定时只读盘点**
  - 仅执行只读 `ssh` 查询（`NAS=agate1234@192.168.5.229`，`DIR=/vol1/1000/agate1234/kline-trainer`）：
    - `grep -qx kline-trainer-deploy $DIR/.kline-trainer-deploy` → 必须 `DIR_OK`；
    - 确认 `docker ps -a --format '{{.Names}} {{.Image}} {{.State}} {{.Status}}'`、`ps -ef`、`ss -lntp`（`8010`）、`docker exec tailscale tailscale serve status`；
    - 常规调度核查：`crontab -l`、`/etc/cron.d/*`（`agate1234` 可读项）与 `systemctl list-timers --all --no-pager` 无 `api`/`scheduler`/`generate_training_sets`/`compose up` 自动拉起项（单用户个人 NAS 边界，见 Global Constraints #4）。

- [x] **Step 2: 生产库只读检查与 `0005` 三文件/单缺陷准入核查**
  - 查询 `training_sets` 现有 3 行（`id, stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash, status, lease_id`）。
  - 查询 `information_schema.columns` 确认 `training_sets.schema_version` 默认值（`NO_DEFAULT` 还是 `1`）。
  - 查询 `pg_locks WHERE locktype='advisory'`。
  - **强制 `cat | diff -q` 比对全部 3 份 `0005` 文件**（按 `backend/sql/migrations/0005_schema_version_fail_closed/README.md:99-138` 独立核查，不依赖 DB 是否已做过迁移）：
    1. NAS `$DIR/sql/0005_schema_version_fail_closed_forward.sql` vs 仓内 `backend/sql/migrations/0005_schema_version_fail_closed/forward.sql`；
    2. NAS `$DIR/sql/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` vs 仓内 `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`；
    3. NAS `$DIR/sql/schema.sql` vs 仓内 `backend/sql/schema.sql`。
  - ⚠️ **不执行可能过期的 NAS 副本 `p6b`**：将**仓库批准版** `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 通过 `stdin` 只读执行于 NAS `kline_trainer` 库，严格判定：
    - 仅允许「`P6b GATE PASS`（62/62）」或「唯一不合格项为 `col | training_sets.schema_version | FAIL-default-drift`（其余 61 项全 pass）」；
    - 出现任何其它 P6b 不合格项（`FAIL-missing`/`FAIL-type-mismatch`/`FAIL-nullability-drift`/`FAIL-definition-drift`/`FAIL-unexpected`）**立即中止并上报**。
  - 只读计算 NAS `$DIR/training-sets/*.zip` 与 `handoff` 目录 zip 的 CRC32。

- [x] **Step 3: 汇报 CP-1 + CP-2 结果并等待用户确认**
  - 明确列出（CP-2 仅作只读观测；冻结与加锁在 CP-3 实施）：① Shape ④ macOS/Docker 等价演练边界提请用户显式确认；② NAS 容器/进程/端口/常规定时只读核查结果、`pg_locks WHERE locktype='advisory'` 观测结果，以及进入 CP-3 实施操作者启动冻结与加锁的交接说明；③ 上述 3 份 `0005` 部署文件同步需求（任一缺失或失配均于 CP-3 独立补齐）与是否需执行 `0005` DDL（**排在 CP-3 停写入方与持锁之后**以 `lock_timeout='5s'` 执行）的判定。在用户授权前绝不执行任何写命令。

---

### Task 3 (CP-3): R0 静默期、NAS 持久双向 `psql` 锁会话及（条件）`0005` 文件/DDL 对齐（需用户确认后执行）

**Files:**
- Reference: `backend/sql/migrations/0005_schema_version_fail_closed/README.md`
- Record in: `docs/superpowers/plans/2026-12-02-trainingset-p4-3-execute-rebuild.md`

- [x] **Step 1: 停止 `api`、固化启动抑制并核查全部写入方与自动调度停机**
  - `ssh $NAS "cd $DIR && docker compose stop api"`
  - 验证：① `docker ps -a` 无 `api` 或其它写后端运行；② `8010` 无监听；③ NAS 本机 `curl http://127.0.0.1:8010/health` 连接拒绝；④ `ps -ef` 无 `scheduler_main`、`generate_training_sets`、`uvicorn` 或运行仓内脚本的 `python` 进程；⑤ `tailscale serve status` 为 `No serve config`；⑥ `crontab -l`、`/etc/cron.d/*`（可见项）与 `systemctl list-timers --all --no-pager` 无拉起路径且操作者启动冻结生效。

- [x] **Step 2: 启动 NAS `kline_trainer` 唯一持久双向管道 `psql` 会话并持 `B2_GENERATION_LOCK_KEY`**
  - 启动单个持久化双向管道会话（`ssh -o ServerAliveInterval=30 -o ServerAliveCountMax=3 $NAS "cd $DIR && docker exec -i kline-trainer-db-1 psql -v ON_ERROR_STOP=1 -U kline -d kline_trainer"`），经 stdin 发送**一次** `SELECT pg_backend_pid(), (SELECT backend_start FROM pg_stat_activity WHERE pid = pg_backend_pid()), pg_advisory_lock(1110727918);` + `\echo LOCK_ACQUIRED_OK`，记录 `(database_oid, pid, backend_start)` 并保持会话存活直到 R7。
  - 旁路只读查询 `pg_locks`（精确匹配 `database=<oid> AND classid=0 AND objid=1110727918 AND objsubid=1 AND granted=t AND pid=<pid>`）与 `pg_stat_activity` 确认匹配。

- [x] **Step 3: （条件执行）CP-3 停机持锁后三文件即时复核、按需同步与无条件 `os.fsync`、`0005` DDL 双流带内应用及全分支 P6b 必绿门**
  - **仅 `rsync` 按需，其余全部无条件执行**：在 CP-3 停 `api` 并持有持久锁之后（不信任较早的 CP-2 历史结果），① **重新对全部 3 份 `0005` 文件执行 `cat | diff -q`**：`$DIR/sql/0005_schema_version_fail_closed_forward.sql` vs 仓内 `backend/sql/migrations/0005_schema_version_fail_closed/forward.sql`、`$DIR/sql/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` vs 仓内 `p6b`、`$DIR/sql/schema.sql` vs 仓内 `backend/sql/schema.sql`；② **仅当**任一份缺失或不一致时（即使 DB 已过 P6b），用 `rsync` 将缺失/失配文件同步到 `$DIR/sql/`；③ **无条件**（无论本轮是否触发 `rsync`，防止上次 `rsync` 后、`fsync` 前中断造成伪字节一致）对全部 3 份部署 SQL 文件与 `$DIR/sql` 目录（及其父目录 `$DIR`）执行 `os.fsync`；④ **无条件**执行最终三文件 `cat | diff -q` 逐字节校验，断言三项全过（`FORWARD_SYNCED`、`P6B_SNAPSHOT_SYNCED`、`SCHEMA_SYNCED`）后方可进入下一步。
  - 若 CP-2 判定 `training_sets.schema_version` 仍带 `DEFAULT 1`（且无其它 P6b 漂移）：**先**确保 `forward.sql`、`p6b`、`schema.sql` 已同步并过 `diff -q`；随后在 Step 2 **同一个已持锁持久 `psql` 会话内**经双流带内协议投递 `SET lock_timeout = '5s';` + `$DIR/sql/0005_schema_version_fail_closed_forward.sql` 逐字节内容 + `RESET lock_timeout;` + `\echo SCRIPT_DONE_0005` + `SELECT pg_backend_pid();`，要求 stdout 含 `COMMIT`、`SCRIPT_DONE_0005` 与同一 `pid`、stderr 无 `ERROR:`/`FATAL:` 且进程存活；随后旁路查询确认 `NO_DEFAULT` 与锁仍在。
  - **全分支必须**：无论 `0005` DDL 是否刚刚运行，在进入 CP-4 之前，均须在 NAS 执行经同步 `diff -q` 校验的 `$DIR/sql/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 并验证打印 `P6b GATE PASS`（62/62）。

---

### Task 4 (CP-4): R1 + R2（Mac `qmt-trial` 只读重建，唯一豁免启停）+ §7.5 新旧对照 + P11 来源头订正 + R3 生成 SQL（需用户确认后执行）

**Files:**
- Modify (header comment `:4-6` before R3): `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`
- Reference: `backend/rebuild_training_sets.py`, `backend/generate_rebuild_sql.py`
- Persistent artifacts (outside repo & outside `~/qmt_trial_out/`): `~/.local/state/kline-trainer-p4-3/`

- [x] **Step 1: R1 只读检查并启动 Mac `qmt-trial`（唯一操作者冻结豁免）**
  - 启动 `qmt-trial`，核实 `kline_trial` 端口与连接可用，不执行任何写入/DDL。

- [x] **Step 2: R2 执行真实重建与确定性自证**
  - 准备全新输出目录与持久化目录 `~/.local/state/kline-trainer-p4-3/out-v2`、`~/.local/state/kline-trainer-p4-3/scratch` 与 `~/.local/state/kline-trainer-p4-3/manifest-v2.json`。
  - 执行 `backend/rebuild_training_sets.py`（首轮 `--p11-sql docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`），确认：返回码 `0`、确定性自证通过、`source_counts_before == source_counts_after` 且全为只读 `SELECT`、3 个 `end_datetime` 精确匹配 `1777996799` / `1782835199` / `1782835199`。

- [x] **Step 3: 完成 §7 判据 5 新旧对照并立即停止 `qmt-trial`**
  - 只读打开 `~/qmt_trial_out/` 旧包与 `out-v2` 新包内 `.db`：
    - 验证新包 `PRAGMA user_version == 2` 且成员名为 `<code>_<start>.db`；
    - 逐根比对 `end_global_index` 确认：`daily`/`monthly`/`3m` 逐根不变；`weekly` 变动根数严格为 `0 / 1 / 1`；`15m` 分布为 `差 4: 2573 根, 差 3: 1 根, 差 0: 120 根`；`60m` 分布为 `差 19: 643 根, 差 8: 1 根, 差 0: 142 根`（三个包一致）；
    - 验证新包每根 K 线 `end_global_index` 均严格等于按 spec §2.2 公式反算值。
  - 立即 `docker stop qmt-trial`。

- [x] **Step 4: 更新 `p11` 模板来源头注释 → R3 生成双副本 SQL 并持久化保存，确认 R0 锁会话仍存活**
  - **先于 R3**：修改 `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql:4-6` 注释，将过时的「从 Mac `kline_trial` 读出第 1 代」说明订正为「起点与右端源自 2026-08-24 基线，第 2 代七元组与指纹由切片一 P4-3 R2 从同源重建并写入 NAS（对应 `2026-08-14-qmt-nas-deployment-design.md §2.5-e`）」，保留其余内容与第 1 代 `VALUES` 不动。
  - 运行 `backend/generate_rebuild_sql.py --manifest ~/.local/state/kline-trainer-p4-3/manifest-v2.json --out-dir ~/.local/state/kline-trainer-p4-3/sql_repo --deploy-dir ~/.local/state/kline-trainer-p4-3/sql_deploy`，验证三份 SQL 两副本逐字节一致且 `p11` 仅替换了 `VALUES`；核实 R0 持久锁会话仍健康存活并向用户汇报结果，等待 CP-5 确认。

---

### Task 5 (CP-5): R4 NAS 切换 + R5 同会话写库 + 仓库/守卫/测试同步 + R6 收口闸 + R7 放锁（需用户确认后执行）

**Files:**
- Modify: `docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md`
- Modify: `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`
- Modify: `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`
- Create: `docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql`
- Modify: `docs/runbooks/2026-08-24-qmt-nas-deployment.md`
- Modify: `docs/superpowers/specs/2026-08-14-qmt-nas-deployment-design.md`
- Create: `backend/tests/fixtures/p4_3_v2_manifest_tuples.json`
- Modify: `backend/tests/test_deployment_source_texts.py`
- Modify: `backend/tests/test_generate_rebuild_sql.py`
- Modify: `backend/tests/test_rebuild_training_sets.py`
- Modify: `backend/tests/test_rebuild_closure_guards.py`（激活真仓闭环测试）

- [x] **Step 1: R4 前 NAS 生产预检与持久锁复核**
  - 复核全宿主机写入方启动抑制仍在；向 R0 持久 `psql` 会话发心跳并旁路核实 `pg_locks` / `pg_stat_activity` 仍属同一 `(pid, backend_start)`（失活/EOF 按锁状态未知处置）；
  - 核实 NAS 生产库 `training_sets` 当前 3 行与 `manifest-v2.json` 的 `old` 完整七元组双向 `EXCEPT ALL` 为 0，且部署根 `$DIR/training-sets/` 与 `handoff/training-sets/` 当前 3 包 CRC32 均仍为 `851f9444`/`32892a5f`/`150d8d6c`（若偏离正常基线则按完整 R4 恢复矩阵核准处置）。

- [x] **Step 2: R4 双根文件切换、`$DIR/sql/` 同步与逐层 `fsync`**
  - 过 `$DIR/.kline-trainer-deploy` 身份门；
  - 对部署根 `$DIR/training-sets` 与 handoff 根 `/vol1/1000/agate1234/kline-trainer-handoff-20260814/training-sets` 分别执行：上传至 `training-sets.new-<ts>` → 校验 3 包 CRC32 & `user_version=2` → `os.fsync` 3 个文件与该新目录 → rename 旧 `training-sets` 为 `training-sets.v1-archive-<ts>` + `os.fsync(<parent>)` → rename 新目录为 `training-sets` + `os.fsync(<parent>)`（每次 rename 前后均立即复核写入抑制仍在且 R0 锁会话仍属同一 `(pid, backend_start)`；若在 rename 后发现锁失活则**立即中止于 R5 之前**）；
  - 将 `~/.local/state/kline-trainer-p4-3/sql_deploy/` 三份部署副本 SQL（`P11`/`P15`/`P11b`）同步到 `$DIR/sql/`，对 3 份文件与 `$DIR/sql` 目录本身执行 `os.fsync`；
  - 复查部署根 CRC32、handoff 根 CRC32 与 `$DIR/sql/` 三份 SQL `diff -q` 逐字节一致。任一 `fsync` 或校验失败直接阻断 R5。

- [x] **Step 3: R5 在同一持锁专用会话内经双流带内协议执行部署副本 `P11b` → `P15`**
  - 复核写入方抑制仍在、双根与 `$DIR/sql` 均就位落盘、且 R0 持久锁仍属同一 `(pid, backend_start)`；确认绝不执行 P10、绝不执行 P11。
  - **在 R0 同一持久 `psql` 会话内**流式投递经 `diff -q` 核验后的宿主机 `$DIR/sql/2026-08-24-qmt-nas-p11b-update-training-sets.sql` + `\echo SCRIPT_DONE_P11B` + `SELECT pg_backend_pid();`：
    - 要求 **stdout** 含 `COMMIT`、`SCRIPT_DONE_P11B` 与同一 `pid`，**stderr** 含 `P11B GATE PASS` 且无 `ERROR:`/`FATAL:`，且 `psql` 进程仍存活；
    - 紧接旁路只读查询确认 `training_sets` 完整七元组已提交为清单 `new`（若 EOF 先判锁状态未知并先确认原后端死/围栏后再查七元组分诊，绝不盲目重跑 `P11b`）。
  - 随后在**同一持久 `psql` 会话内**流式投递 `$DIR/sql/2026-08-24-qmt-nas-p15-reset-training-sets.sql` + `\echo SCRIPT_DONE_P15` + `SELECT pg_backend_pid();`：
    - 要求 **stdout** 含 `COMMIT`、`SCRIPT_DONE_P15` 与同一 `pid`，**stderr** 含 `P15 GATE PASS` 且无 `ERROR:`/`FATAL:`，且**会话继续保持存活打开直到 R7 活会话放锁**；
    - 紧接旁路只读查询确认 3 行全部 `unsent` 且 lease 三列全 `NULL`。

- [x] **Step 4: 同步仓库 SQL、文档、CI R2 夹具并激活 `test_rebuild_closure_guards.py` 真仓校验（R7 放锁前完成并跑通）**
  - 将 `~/.local/state/kline-trainer-p4-3/sql_repo/` 三份副本写入 `docs/runbooks/`，并写入 `backend/tests/fixtures/p4_3_v2_manifest_tuples.json`（只含非敏感 `old` 与 `new` 完整七元组，核对与 `manifest-v2.json` 一致）。
  - 修改 `docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md` §3.4 (`:349-429`)：
    - `:349-395` 收敛到唯一维护的恢复规程（覆盖锁失活与 EOF 原后端围栏、双根+`$DIR/sql` 完整修复与无条件 re-`fsync`、完整七元组 DB 分诊、`P15` 复核、Shape ④ 等价边界说明），并删除 `:391` 已废 `P10 → P11` 人工回滚配方；
    - `:406-429` 更新过时的「两文件白名单」及 pre-P4 P7 表述，与 P4-3 收官后文件分类守卫（明确 7 个历史白名单精确相对路径及 B13 理由 + 2 个结构化作用域文件）与 active v2 handoff 事实一致。
  - 修改 `docs/runbooks/2026-08-24-qmt-nas-deployment.md`：更新 `:140` `rsync`（纳入 `p11b` 并明确区分 `:713` P11b tailnet 暴露面检查节）、更新 `:521-524` P7 来源说明（不再指认 2026-08-24 v1 备份，改为指向 P4-3 R4 更新后的 active v2 handoff 目录）、更新 `:536-538` P7 期望 CRC32 与 `:704` P11 期望指纹叙述。
  - 修改 `docs/superpowers/specs/2026-08-14-qmt-nas-deployment-design.md`：
    - `:55`、`:135` 移除旧字面指纹，改写为无旧十六进制值的 Mac v1 归档说明并保留 `:135` 的 `~/qmt_trial_out/` 与 `历史记述，非判据`；
    - `:136`、`:138` 区分已归档 v1 副本与 P4-3 R4 更新后的 active v2 handoff 目录（同步更新 `backend/tests/test_deployment_source_texts.py`）；
    - `:133-134`、`:140-146`、`:262`、`:439` 标明 Mac `kline_trial` 仅为 2026-08-24 历史基线来源、表为 P4-3 R2/NAS 生产重建第 2 代权威值并更新至新指纹与 `schema_version = 2`，去掉 `:262`/`:439` 的 `scp` 指示改为从 NAS active v2 handoff 目录复制并重算第 2 代 CRC32。
  - 迁移 `backend/tests/test_generate_rebuild_sql.py`（`:15` `_OLD_HASHES` 替换为合成 8-hex 字面量；`:194-223` `test_render_p11_and_p15_diff_only_in_expected_values` 改为断言 diff 严格仅限 `VALUES` 块且 `pglast` 解析回环等于 `new_rows`）与 `backend/tests/test_rebuild_training_sets.py`（替换 `:372,385-387,496` 旧指纹字面量为合成 8-hex，更新直接读取仓内 P11 为第 1 代的测试）。
  - 在 Task 0 建立的 `backend/tests/test_rebuild_closure_guards.py` 中启用针对真实 `REPO_ROOT` 与 `backend/tests/fixtures/p4_3_v2_manifest_tuples.json` 的全仓闭环测试（明确具名 Task 0 STEP 1 列出的 7 个历史白名单相对路径及各自 B13 依据 + `p11b`/夹具结构化作用域校验 + B50 + 3 份 SQL 独立校验）。

- [x] **Step 5: 执行 R6 五项收口闸全绿 → R7 活会话放锁序并核查停服状态**
  - **R6 五项收口闸**：
    1. NAS `$DIR/training-sets/*.zip` 与 `handoff/training-sets/*.zip` 3 包 CRC32 == 清单【新值】；
    2. NAS `$DIR/training-sets/*.zip` 每包内 `PRAGMA user_version == 2` 且唯一成员名为 `<code>_<start>.db`；
    3. NAS 生产库 `training_sets` 恰好 3 行，与清单【新值】完整七元组双向 `EXCEPT ALL` 为 0（且全部 `unsent`、lease 三列为 `NULL`）；
    4. 与 Shape ⑤ 使用完全同构的 4 模块零 skip `--junitxml` pytest 门：在 `backend/` 下按 `set +e` 执行 `rm -f /tmp/r6-junit.xml && PYTHONDONTWRITEBYTECODE=1 python -m pytest tests/test_rebuild_closure_guards.py tests/test_generate_rebuild_sql.py tests/test_rebuild_training_sets.py tests/test_deployment_source_texts.py -q -rs --junitxml=/tmp/r6-junit.xml; pytest_rc=$?`，随后运行 `ElementTree` 解析 `/tmp/r6-junit.xml` 断言 `0 skipped / 0 failed / 0 errored`（`xml_rc=$?`），**必须同时满足 `pytest_rc == 0` 且 `xml_rc == 0`**（在 R7 放锁前全绿通过）；
    5. NAS `$DIR/sql/` 部署副本与仓库 `docs/runbooks/` 副本的 `P11`/`P15`/`P11b` 三份逐字节一致（`diff -q` 全过）且 `p4_3_v2_manifest_tuples.json` 与 `~/.local/state/kline-trainer-p4-3/manifest-v2.json` 的 `old`/`new` 七元组完全一致。
  - **R7 活会话放锁与停服终验**：
    - 在 R6 五项全绿后，保持 R0 持久化 `psql` 会话仍存活：① 复核宿主机全域写入抑制仍在；② 旁路确认 `(pid, backend_start)` 存活且 `pg_locks` 中该键无任何其它 `pid` 持有；③ 在同会话执行 `SELECT pg_advisory_unlock(1110727918);` 断言 stdout 返回 `t`；④ **趁该会话尚未 `\q` 退出之前**在同一旁路查询确认 `(pid, backend_start)` **仍存活（1 行）**且 `pg_locks` 该精确 `(database=<oid>, classid=0, objid=1110727918, objsubid=1)` 为 **0 行**；⑤ 发送 `\q` 优雅退出并再全局复核 0 行；
    - 复核 `api` 保持停止、`8010` 无监听、`scheduler` 与生成器 CLI 无进程、`tailscale serve status` 为 `No serve config`。

---

### Task 6 (CP-6): 强制 Linux 工作流逐字 `--junitxml` 零 skip 验证、实测记录落盘与 L3 Pre-PR Review

**Files:**
- Modify: `docs/superpowers/plans/2026-12-02-trainingset-p4-3-execute-rebuild.md`

- [x] **Step 1: 本机与强制 Linux 工作流逐字 `--junitxml` 零 skip 验证 + 并行隔离检查**
  - 确认 `git diff --name-only origin/main...HEAD` 绝不触碰 `ios/**`、`backend/qmt_{fetch,manifest,pool,fsroot}.py` 及对应测试、`docs/runbooks/2026-08-24-qmt-nas-expose.sh`。
  - 清除 `__pycache__` 后以 `PYTHONDONTWRITEBYTECODE=1` 跑本机全套 `backend/tests/`（**0 failed, 0 skipped, 0 errored**）。
  - **强制执行工作流逐字等价 Linux 容器全套测试**：启动基于 `python:3.11.14-slim@sha256:c8271b1f627d0068857dce5b53e14a9558603b527e46f1f901722f935b786a39` 的 Linux 容器（安装 `backend/requirements-test.txt`，复制包含全部新增与修改文件的完整工作树至容器内，不依赖 `.git`），固定设置 `export RUNNER_TEMP=/tmp` 并先 `rm -f "$RUNNER_TEMP/pytest-report.xml"`，在容器 `backend/` 目录运行与 `.github/workflows/backend-tests.yml:54-74` **逐字等价**的命令（`set +e` 下运行 `pytest` 并保存 `pytest_rc=$?`，随后运行 `ElementTree` 解析新鲜 `"$RUNNER_TEMP/pytest-report.xml"` 断言 `0 skipped / 0 failed / 0 errored` 并单独保存 `xml_rc=$?`，打印两项退出码并在 `pytest_rc != 0 || xml_rc != 0` 时返回非零以防止 XML 校验掩盖原始 pytest 失败），要求两者均为 `0` 并保留完整输出。
  - 回填全部实测记录（NAS `0005`、R0–R7、新旧对照表、R6 五项实测输出、Linux JUnit 结果、已知残留「P11 本轮生成但不执行」与 Shape ④ 等价边界说明）到本计划文档末尾。

- [x] **Step 2: 独立 L3 Pre-PR Review（`Review Routing V1.7.1`）**
  - 按 `review-routing` + `review-models.yaml` 在 `repository_read_only` 模式下对整支分支相对于 `origin/main` 的 diff 与实测记录执行 L3 独立评审，直到 `PASS`，将 Review 记录写入本计划文档及 PR 说明，并清理临时捕捉文件。

---

## Self-Review Check
- **Spec coverage**：§3.4 R0–R7、崩溃与恢复处方 5 种形态（含 ①a/①b/①c/①d、EOF 原后端存活围栏、后置检查锁失活、双根+`$DIR/sql` 恢复与无条件 re-`fsync`、双流带内流式 `psql` 协议、Task 0 真实守卫 + 后切过独立基准 Shape ⑤、Shape ④ 等价边界与 CP-1 确认门）、全仓旧指纹逐文件精确分类（`os.walk(..., onerror=...)` 无 `git` 依赖 + `p11b`/夹具结构化作用域校验 + 7 文件精确白名单）、主 spec `:349-429` 统一与 P11 模板 `:4-6` R3 前订正、R0 宿主机全启动面盘点/CP-4 单点豁免与 R7 活会话放锁序、§7 判据 4/5/7/8/9/10/12、`0005` 单缺陷准入与全分支 P6b PASS、强制 Linux 逐字 `--junitxml` 零 skip 验证、并行隔离禁区全部覆盖。
- **Step scan**：每项 CP 与 Task 的前置条件、故障边界与恢复路径均明确可执行。
- **Type consistency**：复用 `PINNED_TARGETS`、`LEGACY_SCHEMA_VERSION`、`SCHEMA_VERSION`、`read_legacy_rows`、`verify_generated_sql`、`assert_byte_identical` 等既有精确签名。
- **Review Focus**：Round 10 L3 Plan Review 已正式 `PASS`（所有阻塞项全闭环、零回归），进入 Task 0 与 Task 1（CP-1 克隆库 5 形态演练）执行阶段。

---

## Plan Review 记录（Review Routing V1.7.1）

```text
Review: Plan Review / docs/superpowers/plans/2026-12-02-trainingset-p4-3-execute-rebuild.md
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high (codex_sol_high)
Runtime observed: openai-codex / gpt-6.2-sol (stopReason=stop; Rounds 1-10 tools=read,grep,glob; Round 10 toolCalls=8, 0 errors; effort not separately printed in JSONL)
Reason: W3/L3 critical migration, production DB/filesystem cutover, lock continuity, and crash-recovery plan
Outcome: PASS (Round 10 focused follow-up PASS; zero unresolved Critical/Major/Minor findings)
Rounds: 10 / 10 / 10 (6-round default hard limit + user-authorized R7/R8/R9/R10 extensions)
Failed invocations: 0
Fallback / escalation: none (retained codex_sol_high across Rounds 1-10; monotonic progress, zero dispute)
Budget extensions: R4 (3->4); R5 (4->5); R6 (5->6); R7 (6->7 user-authorized Option 1); R8 (7->8 user-authorized Option A); R9 (8->9 user-authorized Option 1); R10 (9->10 user-authorized Option 1)
Unresolved blockers: none
```

---

## 克隆库崩溃恢复演练实测记录（§7 判据 10）

- **环境与基线（2026-12-02，本地全隔离未碰生产与 `qmt-trial`）**：
  - 容器：`p4-3-clone-rehearsal`（`postgres:15.12@sha256:8f6fbd24a12304d2adc332a2162ee9ff9d6044045a0b07f94d6e53e73125e11c`，`127.0.0.1:55432:5432`）；`kline_trainer` 灌入 `backend/sql/schema.sql` 过 `P6b GATE PASS`（62/62）与仓库 v1 `P11`（`P11 GATE PASS`，3 行 `851f9444`/`32892a5f`/`150d8d6c`）；`kline_source_clone` 灌入确定性 6 周期源数据（`klines=80376`, `stocks=2`, `dense_days=871`）；只读复制 `~/qmt_trial_out/*.zip` 验证 CRC32 与 `user_version=1`。
  - 真 R2 CLI（`rebuild_training_sets.py --p11-sql`）发出 62 条纯读 SQL，确定性自证通过，算出第 2 代合成包（`000001.SZ@1756656000 -> 1777996799, 3668245d`；`600519.SH@1762099200 -> 1782835199, e32c1610`；`000001.SZ@1762099200 -> 1782835199, b6045033`）；真 R3 CLI（`generate_rebuild_sql.py`）产出逐字节一致 `sql_repo` / `sql_deploy`。
- **形态①a（staging 仅拷入 1 包中断，未 rename）**：
  - **怎么造的**：双根为 v1，在 `deploy/training-sets.new-20261202` 仅写入 `000001.SZ_1756656000.zip` 后中止。
  - **观察到什么**：`kline_trainer` 3 行保持 `OLD`（7 元组未动），两根仍为 v1。
  - **按处方走到哪个出口**：恢复助手删除残缺 `training-sets.new-20261202`，从保留 v2 包重 staging + `os.fsync` 并切换 `deploy` 与 `handoff` 双根至 v2（动作：`removed incomplete staging dir`, `promoted staged v2 -> live`），双根过 R6 ①②。
- **形态①b（两次 rename 之间中断，live 目录暂失）**：
  - **怎么造的**：完整 staging `training-sets.new-b` 后完成 rename 1（`training-sets -> training-sets.v1-archive-b`）+ `fsync(parent)` 后、rename 2 前中止。
  - **观察到什么**：`deploy/training-sets` 缺失，`training-sets.new-b` 完整，DB 保持 `OLD`。
  - **按处方走到哪个出口**：校验 `.new-b` 完整后执行 rename 2 提升为 `live` 并对双根与 `sql_dir` 无条件全量 `os.fsync`，`v1-archive` 完整保留。
- **形态①c（单侧 `deploy=v2, handoff=v1` + 部分 SQL `P11b` 篡改）**：
  - **怎么造的**：`deploy` 切至 v2 而 `handoff` 维持 v1，并篡改 `sql/2026-08-24-qmt-nas-p11b-update-training-sets.sql`。
  - **观察到什么**：检出 `sql/P11b` 失配、`handoff` 为 v1，DB 为 `OLD`。
  - **按处方走到哪个出口**：从保留 `sql_deploy` 恢复 `P11b` 并过 `diff -q`，切换 `handoff` 至 v2，并对双 live 根（含原已 v2 根）与 `sql_dir` 无条件全量 `os.fsync`。
- **形态①d（单侧 `deploy=v1, handoff=v2` + 整目录 `sql_dir` 丢失）**：
  - **怎么造的**：`handoff` 切至 v2 而 `deploy` 仍为 v1，并 `shutil.rmtree(sql_dir)` 删除整目录。
  - **观察到什么**：`sql_dir` 不存在、`deploy` 为 v1。
  - **按处方走到哪个出口**：重建 `sql_dir`（`0755`）并完整恢复全部 **7 个批准 SQL 文件**（`schema.sql`、`2026-08-24-qmt-nas-p6b-schema-shape-check.sql`、`2026-08-24-qmt-nas-p10-cleanup-smoke-rows.sql`、`0005_schema_version_fail_closed_forward.sql`、`P11`、`P15`、`P11b`）过 `diff -q`，补切 `deploy` 至 v2 并全量无条件 `os.fsync`。
- **形态②（`P11b` 未打印成功三态分诊 + 双流协议 + EOF 原后端围栏 + 单独支 A + R4 边界失锁 + R7 活会话放锁）**：
  - **怎么造的**：① 在持锁双向管道 `psql` 会话注入 `pg_sleep(4)` 后强杀本地客户端制造 EOF（远端 `pid=152` 仍存活持锁）；② 单独支 A（见下方 `p4-3-clone-ids` 补证与本轮 `pid` 回滚测试）：篡改待执行 `P11b` 旧期望指纹触发带内事务失败；③ 丢弃成功执行的 `P11b` 输出模拟支 B；④ 改写行 `schema_version=1`/`851f9444` 造 1 旧 + 2 新混合态模拟支 C；⑤ 在真实 R4 `stage_and_switch_root` rename 间隙外部执行 `pg_terminate_backend(254)`。
  - **观察到什么**：① EOF 后旁路见 `OLD` 但 `pid=152` 仍存活持锁，控制器拒绝当场重试，调用 `pg_terminate_backend(152)` 返回 `True` 并确认 `pg_stat_activity`/`pg_locks` 归零后重开恢复锁重试 `P11b` 成功（stdout 含 `COMMIT`/`SCRIPT_DONE_P11B`/匹配 `pid`，stderr 含 `P11B GATE PASS`）；② 单独支 A 返回 `rc=3` 与 `ERROR: P11B GATE FAIL` 且 DB 零改动，重取恢复锁分诊确认 3 行仍为 `OLD` 后投递真实 `P11b` 与 `P15` 成功；③ 支 B 恢复锁下分诊为 `NEW`，盲目重跑 `P11b` 返回 `rc=3` 且 0 行改动，按处方跳过 `P11b` 执行 `P15` 后过 R6 ①②③；④ 支 C 检出 `MIXED(old=(3, 2, 2), new=(3, 1, 1))`，`P11b` 返回 `rc=3` 中止；⑤ R4 边界失锁立即捕获 `LOCK_LOST_OR_MISMATCH: expected=(254,...), got=[]` 阻断 R5（DB 零修改）；⑥ R7 执行 `pg_advisory_unlock` 返回 `t`，且在 `\q` 退出之前同一旁路查询同时确认原会话仍存活 `1` 行与该锁 `0` 行，`\q` 后全局仍为 `0` 行。
  - **按处方走到哪个出口**：6 条控制路径严格按 §3.4 双流协议、EOF 围栏、三态分诊与 R7 活会话放锁序收口。
- **真实生产主键补证（`p4-3-clone-ids`，`id=3,4,5` 精确保序 + 单独支 A + 曝光重出货）**：
  - **怎么造的**：CP-2 查见 NAS 生产实库主键为 `id=3,4,5`（非早期预估 `1,2,3`）后，另起隔离容器 `p4-3-clone-ids`（`postgres:15.12` 固定 digest，`127.0.0.1:55433:5432`），灌 `schema.sql` + `P6b GATE PASS`（38 列 + 15 约束 + 9 索引），以 `id=3,4,5` + `setval('training_sets_id_seq', 5, true)` 灌入 3 条 v1 旧七元组（`851f9444`/`32892a5f`/`150d8d6c`）；使用真实生产切出的部署副本 `sql_deploy/{P11b,P15}` 先后执行：① 持锁注入篡改 `851f9444 -> 00000000` 的 `P11b`（单独支 A 失败）；② 重新持恢复锁（`pid=128`）查 3 行并执行真 `P11b` → `P15`；③ 将 `id=3` 设为 `status='sent'` + UUID 完整租约三列模拟曝光，再持锁（`pid=141`）执行 `P15` 复位。
  - **观察到什么**：① 篡改 `P11b` 返回 `rc=3`（`ERROR: P11B GATE FAIL`），`SHOULD_NOT_PRINT_FAIL` 未输出，锁归 `0`；② 恢复锁 `pid=128` 下查见 `id=3,4,5` 仍完整为 v1 `OLD`，执行真 `P11b` 得 stdout `COMMIT`/`SCRIPT_DONE_P11B`/`128` 与 stderr `P11B GATE PASS`，执行 `P15` 得 stdout `COMMIT`/`SCRIPT_DONE_P15`/`128` 与 stderr `P15 GATE PASS`；③ 曝光重出货 `P15` 得 `SCRIPT_DONE_REISSUE_P15`/`141` 与 `P15 GATE PASS`，3 行保持原主键 `id=3,4,5` 更新为第 2 代（`d05c7a27`/`3ed63584`/`3b487658`、`unsent`、lease 三列全 `NULL`），放锁后 `LOCKS_END: 0` 并销毁容器。
  - **按处方走到哪个出口**：验证 NAS 真实主键 `id=3,4,5` 下 `P11b` 就地更新、`P15` 幂等复位与独立支 A 失败回滚后重跑全路径与 R5 实库行为 100% 等价。
- **形态③（R2 产物有疑 → 真实 CLI `--old-snapshot` 确定性重跑）**：
  - **怎么造的**：以 `--old-snapshot /tmp/p4-3-rehearsal/retained/manifest.json` 再次调用真实 `backend/rebuild_training_sets.py` 重跑至 `out_v2_det`。
  - **观察到什么**：`assert_byte_identical(out_v2_a, out_v2_det)` 与 3 包 CRC32 完全相同，源库 4 表计数前后一致（`{'stocks': 2, 'klines': 80376, 'stock_coverage': 2, 'training_sets': 0}`），0 写入。
  - **按处方走到哪个出口**：验证任意时刻重跑可复得逐字节一致的第 2 代产物。
- **形态④（R5 提交后掉电等价模拟 + 延迟父目录 `fsync` 失败阻断 R5 + R6①–③ 看似绿但缺 `schema.sql` 补证）**：
  - **⚠️ 诚实边界**：本地 macOS/Docker 无法物理断电测试内核页缓存丢弃，本步采用 spec §3.4 定义的等价状态模拟（已在 CP-1 获用户显式确认）。
  - **怎么造的**：① R4 故意 `skip_fsync=True` 切换后在锁会话提交 `P11b`，随即把双 live 根退回 v1 夹具并删除 `sql/schema.sql` 模拟掉电丢失目录项；② 另在真实 R4 第 2 次 rename 后注入父目录 `os.fsync` 抛 `OSError(5, 'Injected EIO...')`；③ 另起隔离容器 `p4-3-clone-powerloss`（`127.0.0.1:55434:5432`）预置 `id=3,4,5` 第 2 代 `NEW` 库行（`d05c7a27`/`3ed63584`/`3b487658`、`unsent`）、双处真实 v2 zip 根与全部 7 份批准 SQL 后**仅删除 `deploy/sql/schema.sql`**，制造「**初始 R6①–③ 全绿但 `$DIR/sql/schema.sql` 缺失**」的场景。
  - **观察到什么**：① 前两项中，R6①② 失败而库 7 元组分诊为 `NEW`，按统一恢复矩阵修复双根 + `sql_dir` 并全量无条件 `os.fsync` 后跳过 `P11b` 跑 `P15`，R6①–③ 全绿；延迟 `fsync` 抛 `OSError` 直接阻断 R5（DB 维持 `OLD`）；② 在 `p4-3-clone-powerloss` 全持锁按序重跑中，初始检得 `INIT_R6_12_DEPLOY`/`INIT_R6_12_HANDOFF` 与 `INIT_R6_3: 3|0|0|0`（表面全绿），随即按固定时序执行：**Step 1（修前取锁）**在持久 `psql` 会话持有 `B2_GENERATION_LOCK_KEY`（`pid=108, backend_start=2026-12-02 06:25:23.343551+00`），旁路核实 `LOCK_CHECK_BEFORE_REPAIR: alive=1, lock=1` → **Step 2（持锁修复 + 无条件 `os.fsync` + 分诊前门禁）**检出 `DETECTED_SQL_DEFECTS: ['schema.sql']`，补齐全部 7 份批准 SQL 并对双 live 根与 7 份 SQL 无条件全量 `os.fsync`，持锁完成分诊前 `POST_FSYNC_PRE_TRIAGE_R6_12_DEPLOY`/`HANDOFF` 与 `POST_FSYNC_PRE_TRIAGE_ALL_7_SQL_DIFF_Q_PASS: 7/7`，旁路 `LOCK_CHECK_AFTER_REPAIR_PRE_TRIAGE: alive=1, lock=1` → **Step 3（持锁分诊 + `P15`）**同会话 `pid=108` 查完整七元组判为 `NEW`，跳过 `P11b` 仅跑 `P15`（stdout `COMMIT + SCRIPT_DONE_P15|108`，stderr `NOTICE: P15 GATE PASS: 3 行全部 unsent 且 lease 三列全 NULL`）→ **Step 4（放锁前跑齐完整 R6①–⑤）**旁路 `LOCK_CHECK_BEFORE_FULL_R6: alive=1, lock=1`，同期通过 `POST_R6_12_DEPLOY`/`HANDOFF`、`POST_R6_3: 3|0|0|0`、`POST_R6_4_UNDER_LOCK: 151 passed in 6.88s (tests=151, skipped=0, failures=0, errors=0)` 与 `POST_R6_5_UNDER_LOCK: 7/7_APPROVED_AND_3_REPO_SQL_DIFF_Q_PASS`，放锁前再确认 `LOCK_CHECK_AFTER_FULL_R6_BEFORE_UNLOCK: alive=1, lock=1` → **Step 5（R7 活会话放锁）**执行 `pg_advisory_unlock` 返回 `t`，`\q` 之前旁路确认 `LOCK_CHECK_AFTER_UNLOCK_BEFORE_QUIT: alive=1, lock=0`，退出 `QUIT_RC: 0, LOCKS_AFTER_QUIT: 0`。
  - **按处方走到哪个出口**：无论初始 R6①–③ 是否看似通过，严格按主 spec §3.4「统一持锁恢复决策表（1→2→3）」与 R7 放锁时序：**修前持锁 → 修全双根与全部 7 份 SQL + 全量 `os.fsync` + 分诊前 R6①② & 7/7 `diff -q` → 持锁分诊（`NEW` 绝不重跑 `P11b`，仅跑 `P15`）→ 持锁通过完整 R6①–⑤ → R7 活会话放锁**，随后清理 `p4-3-clone-powerloss`。
- **非崩溃形态⑤（曝光后重出货：完整 Task 5 覆写隔离候选树 R1–R6 + 本地 R3 拒签 + 打断后 v2 重出货）**：
  - **怎么造的**：基于第 2 代克隆库（设 `id=1` 为 `status='sent'` + 完整租约三列）+ 双处 v2 目录 + 双处 `v1-archive`（快照 6 个文件 `(inode, size, mtime_ns, crc32)`）；在 `/tmp/p4-3-rehearsal/candidate_repo/` 完整施加 Task 5 全部预期变更（v2 SQL、`p4_3_v2_manifest_tuples.json`、同步文档、迁移后 3 个测试模块与激活真仓测试的 `test_rebuild_closure_guards.py`）；再造一次重出货 R4 将 `deploy/training-sets` 归档为 `v2-archive` 后、`.new` 提升前中断。
  - **观察到什么**：① 走重出货准入（DB v2 + 双根匹配保留清单），R2 `--old-snapshot` 产出与 `out_v2_a` 逐字节一致；② 从 `candidate_repo/backend` 执行 `python ./generate_rebuild_sql.py --manifest ... --out-dir /tmp/p4-3-rehearsal/r3_should_fail` 返回非零且 **stderr** 精确打印 `SQL 生成中止：结构 diff 失败：生成结果与模板完全相同、VALUES 未变化（p11_expected）`；③ 打断后恢复助手绝不动两处 `v1-archive`，补齐 `.new -> live` 并全量 re-`fsync`；④ 带内 `P15` 将 `sent` 复位回 `unsent`（lease 三列 `NULL`）；⑤ 跑齐 R6 ①–⑤ 全部 5 项：双根 CRC32 与 `user_version=2`/单成员 `.db` 对齐、`training_sets` 3 行双向 `EXCEPT ALL == 0` 且全 `unsent`/NULL 租约、4 模块 `--junitxml` pytest 门实测 `147 passed in 6.57s`（`tests=147, skipped=0, failures=0, errors=0`，`pytest_rc=0, xml_rc=0`）、SQL/manifest 对账一致，且两处 `v1-archive` 共 6 个文件 `(inode, size, mtime_ns, crc32)` 零变化。
  - **按处方走到哪个出口**：曝光后重出货严格走 R1–R6 再重建一次并保持 `v1-archive` 完整不变，随后清理 `docker rm -f p4-3-clone-rehearsal && rm -rf /tmp/p4-3-rehearsal`，`~/qmt_trial_out/` 三包验证零改动。

---

## NAS 0005 只读核验与应用记录
- **CP-2 宿主机与文件侧只读核验（2026-12-02，SSH 已通，`agate1234@192.168.5.229`）**：
  - **目录身份门**：`$DIR/.kline-trainer-deploy` → `DIR_OK`；
  - **容器与进程状态**：`kline-trainer-api-1`、`kline-trainer-db-1`（`Exited (255) 2 weeks ago`）、`kline-postgres`（`Exited (255) 7 months ago`）均处于停止态；`8010` 端口无监听；`tailscale serve status` 为 `No serve config`；`ps -ef` 无 `scheduler_main`/`generate_training_sets`/`uvicorn`/仓内 Python 进程；
  - **常规定时面**：`crontab -l` 为空；`/etc/cron.d/kline-trainer-boot-guard` 仅含 `@reboot agate1234 .../2026-08-24-qmt-nas-expose.sh boot-close`；`systemctl list-timers --all --no-pager` 仅见 10 项发行版维护定时器；
  - **`0005` 三文件逐字节核对**：
    - `$DIR/sql/0005_schema_version_fail_closed_forward.sql`（Oct 15 23:48）→ `FORWARD_DIFF_OK`；
    - `$DIR/sql/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`（Oct 15 23:48）→ `P6B_DIFF_OK`；
    - `$DIR/sql/schema.sql`（Oct 15 23:48）→ `SCHEMA_DIFF_OK`；
  - **双根 v1 zip 实算 CRC32**：
    - `$DIR/training-sets/` 与 `/vol1/1000/agate1234/kline-trainer-handoff-20260814/training-sets/` 均完整存放第 1 代 3 包：`000001.SZ_1756656000.zip` (`851f9444`)、`000001.SZ_1762099200.zip` (`150d8d6c`)、`600519.SH_1762099200.zip` (`32892a5f`)；
  - **CP-2 库侧只读核查（已授权仅启 `kline-trainer-db-1`，`api` 保持 `exited`）**：
    - `training_sets` 恰好 3 行（均 `schema_version=1`, `status='unsent'`, lease 三列全 NULL）：
      - `id=3`: `000001.SZ`, `start=1756656000`, `end=1777996799`, `file_path=/data/training-sets/000001.SZ_1756656000.zip`, `content_hash=851f9444`；
      - `id=4`: `600519.SH`, `start=1762099200`, `end=1782835199`, `file_path=/data/training-sets/600519.SH_1762099200.zip`, `content_hash=32892a5f`；
      - `id=5`: `000001.SZ`, `start=1762099200`, `end=1782835199`, `file_path=/data/training-sets/000001.SZ_1762099200.zip`, `content_hash=150d8d6c`；
    - `information_schema.columns`: `training_sets.schema_version` → `is_nullable=NO`, `col_default=NO_DEFAULT`（`0005` DDL 已于先前应用，无需重跑 DDL）；
    - `pg_locks WHERE locktype='advisory'`（加锁前）：`0 rows`；
    - 仓库版 `p6b` stdin 执行输出：`NOTICE: P6b GATE PASS: 38 列 + 15 约束（含主键/外键）+ 9 索引，逐条吻合且无多余项`（62/62 PASS）。
  - **CP-3 三文件无条件落盘复核与 P6b 终门**：
    - 在停 `api`（`docker compose stop api`、`8010` 拒绝连接、`curl http://127.0.0.1:8010/health` fail）且持有持久 `B2_GENERATION_LOCK_KEY` 后，对 `$DIR/sql/{0005_schema_version_fail_closed_forward.sql, 2026-08-24-qmt-nas-p6b-schema-shape-check.sql, schema.sql}`、`$DIR/sql` 与 `$DIR` 全部执行无条件 `os.fsync`（全部 `FSYNC_OK`），最终三文件 `cat | diff -q` 全过（`FORWARD_SYNCED` / `P6B_SNAPSHOT_SYNCED` / `SCHEMA_SYNCED`），随后执行 NAS 副本 `$DIR/sql/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 验证 `P6b GATE PASS`（62/62）。

---

## R0–R7 真实执行与新旧对照记录（§7 判据 5/7/8/9/12）
- **R0 静默期与唯一持久排他锁（2026-12-02）**：
  - 本地守护控制器 `~/.local/state/kline-trainer-p4-3/lock_controller.py`（`lock_ctl.sock`）持 NAS `kline_trainer` 唯一持久双向管道 `psql` 会话，获取 `pg_advisory_lock(1110727918)` 成功并持续保持存活：
    - `database_oid=16384`, `pid=620`, `backend_start='2026-12-02 03:13:09.571836 UTC'`, `lock_key=1110727918`；
    - 旁路查 `pg_locks` + `pg_stat_activity` 精确匹配 1 行（`ExclusiveLock`, `granted=t`, `state=idle`）；控制器 `heartbeat`（`0005` `fsync`/`P6b` 前后两次）均返回 `ok=True, pid=620`。
- **R1 + R2（Mac `qmt-trial` 只读重建与确定性自证，2026-12-02）**：
  - 唯一豁免 `docker start qmt-trial`（端口 `55446` → `kline_trial`），运行 `backend/rebuild_training_sets.py --p11-sql ../docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`，输出至 `~/.local/state/kline-trainer-p4-3/out-v2` 与 `manifest-v2.json`（退出码 `0`）；
  - **源库只读计数**：`statements_issued = 62`（全纯读 `SELECT`）；`source_counts_before == source_counts_after`（`klines.count = 66356`, `stock_coverage.count = 2`, `stocks.count = 2`, `training_sets.count = 3`, `training_sets.max_id = 3`）；
  - **确定性自证**：自动二次运行验证目录 `~/.local/state/kline-trainer-p4-3/scratch/rebuild-verify-q36lz8xu` 逐字节完全一致；
  - **权威第 2 代七元组与 CRC32**：
    - `000001.SZ`, `start=1756656000`, `end=1777996799`, `schema_version=2`, `/data/training-sets/000001.SZ_1756656000.zip`, `content_hash = d05c7a27`（旧 `851f9444`）；
    - `600519.SH`, `start=1762099200`, `end=1782835199`, `schema_version=2`, `/data/training-sets/600519.SH_1762099200.zip`, `content_hash = 3ed63584`（旧 `32892a5f`）；
    - `000001.SZ`, `start=1762099200`, `end=1782835199`, `schema_version=2`, `/data/training-sets/000001.SZ_1762099200.zip`, `content_hash = 3b487658`（旧 `150d8d6c`）。
- **§7 判据 5 新旧对照 + 立即停容器**：
  - 只读对照 `~/qmt_trial_out/*.zip`（`user_version=1`）与 `~/.local/state/kline-trainer-p4-3/out-v2/*.zip`（`user_version=2`，成员名均唯一为 `<code>_<start>.db`）：
    - `daily` / `monthly` / `3m`：三包全部 **0 根变化**；
    - `weekly`：`000001.SZ_1756656000` 变 **0 根**、`600519.SH_1762099200` 变 **1 根**、`000001.SZ_1762099200` 变 **1 根**（严格 `0 / 1 / 1`）；
    - `15m`：三包分布均严格为 `{4: 2573, 3: 1, 0: 120}`；
    - `60m`：三包分布均严格为 `{19: 643, 8: 1, 0: 142}`；
    - 全包每根 K 线用 `generate_training_sets.period_end` 公式反算 `end_global_index` 100% 匹配。
  - 随即执行 `docker stop qmt-trial`（`qmt-trial exited`），校验 `~/qmt_trial_out/*.zip` CRC32 原样未动（`851f9444`/`150d8d6c`/`32892a5f`）。
- **P11 来源头注释订正 + R3 SQL 生成**：
  - 先修订 `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql:4-5` 来源头注释（第 1 代 `VALUES` 不动），再执行 `backend/generate_rebuild_sql.py` 生成第 2 代 `P11` / `P15` / `P11b` 至 `~/.local/state/kline-trainer-p4-3/{sql_repo,sql_deploy}`；三份 SQL 双副本 `diff -q` 逐字节一致，`p11` 仅替换了 `p11_expected VALUES`；
  - 复核 NAS R0 持久锁（`pid=620`）心跳 `ok=True` 且旁路 `pg_locks` 仍在持有（`granted=t`）。
- **R4 双根切换与 `$DIR/sql/` 同步（2026-12-02，时间戳 `20261202T124100`）**：
  - 预检：`DIR_OK`、`api=exited`、`No serve config`、`NO_PROCS`、`EXCEPT ALL` 对 `old` 为 `3|0|0`，R0 锁 `pid=620` 存活；
  - 对部署根 `/vol1/1000/agate1234/kline-trainer` 与 handoff 根 `/vol1/1000/agate1234/kline-trainer-handoff-20260814` 依次 staging `training-sets.new-20261202T124100` → 校验 3 包 CRC32/`user_version=2`/单 `.db` 成员并文件与目录 `os.fsync` → rename 旧目录为 `training-sets.v1-archive-20261202T124100`（不删除，原 3 个 v1 zip `851f9444`/`150d8d6c`/`32892a5f` 完整保留）+ `os.fsync(<parent>)` → rename `.new` 为 `training-sets` + `os.fsync(<parent>)`；rename 前/中/后连续 7 次心跳与旁路 `pg_locks` 确认均属同一 `pid=620`；
  - 同步部署副本 `P11`/`P15`/`P11b` 至 `$DIR/sql/` 并对 3 文件、`sql` 目录与 `$DIR` 全量 `os.fsync`，`diff -q` 逐字节一致。
- **R5 同会话写库（`pid=620` 内经双流协议投递 `P11b` → `P15`，不跑 P10/P11）**：
  - `P11b`：stdout 打印 `COMMIT`、`SCRIPT_DONE_P11B`、`620`，stderr 打印 `NOTICE: P11B GATE PASS: 恰好 3 行已按主键更新为第 2 代且生命周期列完好`（无 ERROR/FATAL，`lock_state_unknown=false`）；
  - `P15`：stdout 打印 `COMMIT`、`SCRIPT_DONE_P15`、`620`，stderr 打印 `NOTICE: P15 GATE PASS: 3 行全部 unsent 且 lease 三列全 NULL`（无 ERROR/FATAL）；旁路查 `EXCEPT ALL` 对 `new` 为 `3|0|0|0`。
- **R7 活会话放锁与停服交付状态**：
  - R6 五项全绿后，保持 `pid=620` 会话存活执行 `pg_advisory_unlock(1110727918)` 返回 `t`；**在 `\q` 退出之前**同一旁路查询确认 `(pid=620, backend_start='2026-12-02 03:13:09.571836 UTC')` 仍存活 `1` 行且 `pg_locks` 该键为 `0` 行；`\q` 优雅退出（`rc=0`）后全局 `pg_locks` 为 `0` 行；
  - 终态核查：`kline-trainer-api-1` 保持 `exited`、`8010` 无监听、`scheduler`/`uvicorn`/生成器 CLI 零进程、`tailscale serve status` 为 `No serve config`。

---

## R6 五项收口闸实测输出
- **R6① & R6②（NAS 双根 zip 指纹、代际与单成员）**：
  - `/vol1/1000/agate1234/kline-trainer/training-sets`：`('000001.SZ_1756656000.zip', 'd05c7a27', '000001.SZ_1756656000.db', 2)`、`('000001.SZ_1762099200.zip', '3b487658', '000001.SZ_1762099200.db', 2)`、`('600519.SH_1762099200.zip', '3ed63584', '600519.SH_1762099200.db', 2)`；
  - `/vol1/1000/agate1234/kline-trainer-handoff-20260814/training-sets`：三项完全相同。
- **R6③（NAS 生产库 `training_sets` 完整七元组双向 `EXCEPT ALL` 与状态）**：
  - 查询输出：`3|0|0|0`（恰好 3 行：`id=3,4,5`；双向 `EXCEPT ALL` 均为 0；全部 `status='unsent'`、`lease_id/lease_expires_at/reserved_at` 全为 `NULL`）。
- **R6④（4 模块零 skip `--junitxml` 闭合守卫）**：
  - 实跑：`tests/test_rebuild_closure_guards.py tests/test_generate_rebuild_sql.py tests/test_rebuild_training_sets.py tests/test_deployment_source_texts.py -q -rs --junitxml=/tmp/r6-junit-r4.xml` → **`151 passed in 6.93s`**（`tests=151, skipped=0, failures=0, errors=0`，`pytest_rc=0, xml_rc=0`）。
- **R6⑤（部署 SQL 与清单夹具等价性）**：
  - NAS `$DIR/sql/{P11,P15,P11b}` 与 `docs/runbooks/{P11,P15,P11b}` 三份 `cat | diff -q` 全过；`backend/tests/fixtures/p4_3_v2_manifest_tuples.json` 与 `manifest-v2.json` `old`/`new` 逐项相等。
- **Task 6 全量测试实测（本机 + 强制 Linux 工作流逐字容器）**：
  - 本机（clean `__pycache__`, `PYTHONDONTWRITEBYTECODE=1`）：`pytest tests/ -q -rs` → **`1806 passed in 221.39s (0:03:41)`**（0 failed, 0 skipped, 0 errored）；
  - Linux 容器（`python:3.11.14-slim@sha256:c8271b1f627d0068857dce5b53e14a9558603b527e46f1f901722f935b786a39`，无 `.git`，`COPYFILE_DISABLE=1 tar --no-mac-metadata --no-xattrs` 剥离 macOS 扩展元数据后安装 `backend/requirements-test.txt` 并逐字执行 `.github/workflows/backend-tests.yml:54-74`）：**`1806 passed, 1 warning in 224.03s (0:03:44)`**，`LINUX_JUNIT_SUMMARY: tests=1806, skipped=0, failures=0, errors=0`（`pytest_rc=0, xml_rc=0`）；
  - 并行隔离验证：`git diff --name-only origin/main...HEAD` 零触碰 `ios/**`、`backend/qmt_{fetch,manifest,pool,fsroot}.py` 及对应测试、`docs/runbooks/2026-08-24-qmt-nas-expose.sh`。

---

## 已知残留
1. **`P11` 本轮生成但不执行**：第 2 代 `docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`（及 NAS `$DIR/sql/` 副本）已从 R2 真实清单重新生成并过 AST/模板 diff 校验；因 NAS 生产库已有存量 3 行（`id=3,4,5`），R5 严格执行 `P11b` 就地更新、`P15` 复位，**未执行 `P10` 与 `P11`**（`P11` 仅留作全新空表重建脚本，已如实记录）。
2. **形态④掉电等价边界**：本地 macOS/Docker 无法模拟物理掉电内核页缓存丢弃，CP-1 采用 spec §3.4 定义的「`skip_fsync` 切换 + `P11b COMMIT` + 目录项回退恢复」等价状态模拟，已于 CP-1 获用户显式确认。
3. **v1 审计归档保留与服务停机交付口径**：Mac `~/qmt_trial_out/` 三包（`851f9444`/`150d8d6c`/`32892a5f`）只读零修改；NAS 双根旧目录已改名保留在 `training-sets.v1-archive-20261202T124100`（不删除，待切片二真机验收通过后再行处置）；`kline-trainer-api-1`、`scheduler`、生成器 CLI 与 Tailscale 对外入口均保持停止（仅可声明「切片一收官：日内与周线形成时刻已订正、NAS 3 个产物已重建切换至第 2 代」，绝不声称手机可用或真实链路已打通）。

---

## Pre-PR Review 记录（Review Routing V1.7.1）

```text
Review: Pre-PR Review / feat/trainingset-p4-3-execute-rebuild vs origin/main (merge-base 2a298ca21fc417d98ccf842a388aecc8f7d80737)
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high (codex_sol_high)
Runtime observed: openai-codex / gpt-6.2-sol (OMP_RC=0, ERRORS=[], Round 1..5 tools=[glob, grep, read, report_issue]; Round 5: 112 events, tools=[read]; reasoning effort not separately emitted in OMP JSONL)
Reason: W3/L3 real production NAS cutover (R0-R7), 0005 schema fail-closed check, v2 SQL generation/in-place update, crash recovery, and Slice 1 closure guards
Outcome: PASS (Round 5 on commit 2bcba165b0782734a12646ad0efa605db192608b)
Rounds: 5 / 5 / 6
Failed invocations: 0
Fallback / escalation: none (retained codex_sol_high across Rounds 1-5; monotonic convergence, zero dispute or stagnation)
Budget extensions: R4 (3->4, justified for evidenced Round 3 blockers + clone-DB proof); R5 (4->5, justified for single remaining Round 4 Major 1 locked trace ordering)
Unresolved blockers: none
```

- **Round 1（`248b23b48c69c65a90f448d6966105f26952b8b6`）→ `CHANGES_REQUIRED`**：5 Major + 2 Minor（spec §3.4 旧 R4/3 列/缺 P15 措辞、closure guards 严格度与自指校验、P7 来源防删守卫、`id=3,4,5` 与单独支 A 克隆复核、未提交变更/分支隔离、P11/P15 diff AST 检查、deployment P8/P12 切片二留白）。已全部修复。
- **Round 2（`0d98fb173c1a3037108260e40af5e25dd91d8e3a`）→ `CHANGES_REQUIRED`**：4 Major + 1 Minor + scope 原始命令输出要求（统一持锁恢复决策表与 v2 重出货流程、fixture 顶层双键与结构位置授权、B50 汉字跨软换行归一、deployment design 与 runbook P7 复制前预检/P8/P12/`id=3,4,5` 对齐）。已全部修复并注入原生 `subprocess` git 输出。
- **Round 3（`6f2b0f5ce753060234cafe4e6a8457308051d98c`）→ `CHANGES_REQUIRED`**：Major 2 已闭环、P8/P12 切片一口径已对齐；余 3 Major + 1 Minor（计划与 spec §3.4 `:62-75` 全 7 SQL 门禁对齐 + 缺 `schema.sql` 时初始 R6①–③ 看似绿恢复补证、B50 `不得\n把...` 跨行否定误报、P7 预检 `-O` 免疫与 D3 指针、`1,2,3` 序列说明）。已全部修复并完成 `p4-3-clone-powerloss` 与 `python3 -O` 负向实测。
- **Round 4（`59b3ffdf076abfb7436189d810bf991f77846352`）→ `CHANGES_REQUIRED`**：Major 3 / Major 4 / Minor 1 均已闭环；仅余 Major 1 一项：`p4-3-clone-powerloss` 需在「修前取锁 → 持锁修全双根与 7 SQL 并 `os.fsync` → 分诊前 R6①② & 7/7 `diff -q` → 持锁 `P15` → 持锁过完整 R6①–⑤ → R7 活会话放锁」严格时序下留痕。已严格按序重跑实测并更新至 `形态④`。
- **Round 5（`2bcba165b0782734a12646ad0efa605db192608b`）→ `PASS`**：复核 `#L62-L75`、`#L305` 与 `#L393-L401` 有序持锁演练全轨迹后通过（zero unresolved blockers）。
