# 后端 B2 `stock_name` 修复与飞牛 NAS 存量 4,219 个 v3 训练包中文名回填及终态验收报告

> **验收日期**：2026-12-07（UTC+8；NAS 回填执行运行 ID `20261207_101500`）  
> **PR 分支基线**：`fix/b2-stock-name-and-nas-backfill`（切自 `origin/main @ 1bd3ade19a1e6b7b3fd3d606131ba30ea4113a0d`）  
> **判据与前置基线**：[`docs/acceptance/2026-12-06-nas-v3-full-market-rollout-acceptance.md`](2026-12-06-nas-v3-full-market-rollout-acceptance.md)、[`docs/superpowers/plans/2026-12-07-b2-stock-name-and-nas-backfill.md`](../superpowers/plans/2026-12-07-b2-stock-name-and-nas-backfill.md)、[`docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`](../runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql)

---

## 一、总体结论与口径边界（诚实表述）

### 1.1 问题根因与两阶段交付

- **已探明根因**：
  - B1（[`backend/qmt_normalize.py`](../../backend/qmt_normalize.py)、[`backend/import_csv.py`](../../backend/import_csv.py)）已从 QMT 文件提取真实中文股票名称并写入 PostgreSQL `public.stocks.name`；iOS 客户端本就读取并展示 `meta.stock_name`。
  - **断点在 B2**：[`backend/generate_training_sets.py`](../../backend/generate_training_sets.py) 原 `_stock_name_of(stock_code)` 恒返回 `stock_code`，导致生成的 v3 SQLite `meta.stock_name` 与 NAS `public.training_sets.stock_name` 全量写入代码（回填前 NAS 在库 `4,219 / 4,219` 均为代码）。
- **交付一（后端 B2 代码修复，防止新包再丢中文名）**：
  - 在 [`backend/generate_training_sets.py`](../../backend/generate_training_sets.py) 新增 `_fetch_stock_name(conn, stock_code)` 并接入 `generate_one_training_set`，按 fail-closed 原则原样透传 B1 写入 `public.stocks.name` 的名称（记录缺失、空白/全空白、Unicode `Cc` 控制字符或超过 50 字符均抛出 `GenerateSkipException` 跳过；经由 B1 保留下来的含 `*ST`、全角字母、空格等名称亦可原样透传写入，如 `*ST美丽`、`深振业Ａ`、`五 粮 液`），并保留既有的遗留 `_stock_name_of` 供 P4 `rebuild_training_sets.py` 兼容，补齐相关集成测试与单测。
- **交付二（飞牛 NAS 存量 4,219 个 v3 训练包离线元数据回填与全量门禁验收）**：
  - 新增纯 Python 3.11+ 标准库单操作员离线维护工具 [`backend/scripts/backfill_stock_names.py`](../../backend/scripts/backfill_stock_names.py) 及失败模式单测 [`backend/tests/test_backfill_stock_names.py`](../../backend/tests/test_backfill_stock_names.py)。
  - 在关闭 `kline-trainer-api-1`（保持 `kline-trainer-db-1` 运行、无 `scheduler`、无 `tailscale serve`）的静默状态下，从本机只读挂载 QMT CSV（`stock_universe_with_name.csv` + `export_log.csv` `status=ok` 交叉核验 `4,219 / 4,219` 全覆盖、0 冲突）离线原子重写全部 `4,219` 个 v3 `.zip` 内 SQLite `meta.stock_name` 与 PG `public.training_sets`（`stock_name` + `content_hash`），通过全部离线与回环门禁，并完成一次 15 分钟看门狗保护的真机 iPhone 拉包验证（用户确认显示中文名后立即关窗复核）。

### 1.2 诚实披露与不宣称边界

- **真机已缓存旧包边界**：在本次回填之前已被手机下载并缓存在本地的历史 `sent = 10` 个旧训练包，不会因为 NAS 服务端回填而自动回溯更新；新拉取训练包（包括本次真机验证新拉取的训练包）均已显示真实中文名称。
- **未变更模块边界**：
  - `ios/**` 零改动；
  - `backend/import_csv.py`（`*ST` → `星ST` / 空格文件名规整等历史细节）按用户决策 `2A` 本次保持零改动，留待后续独立小单处理；
  - `PR11-R1` 仍为 `OPEN`（`store-ready = NO`），Wave 3 `formal-closure` 状态未变。
- **QMT 价格口径说明（`000975.SZ` 山金国际实测样本核查记录）**：真机测试期间抽查核对 `000975.SZ` 于 `2025-08-27` 日线 OHLC（`18.9793 / 18.9793 / 18.5070 / 18.5365`）与 QMT 原始 `日K线_前复权` CSV 逐位完全一致（本项核查范围仅限该样本与 QMT 源 CSV 的比对）。该数据集采用 `front_ratio`（等比前复权）且导出截止日为 `2026-07-03`（`2026-04-24` 存在除权除息跳变），与不复权成交价（按 1m 额/量推算 `09:30=19.29 / 15:00=18.84`）或第三方行情软件常见的算术减法前复权/更新基准日展示存在固有口径差异。
- **备份保留状态**：NAS 上 `backups/pg_backup_before_stock_name_backfill_20261207_101500.dump`（`100,524` bytes / `99K`）与 `backups/training-sets-before-stock-name-backfill-20261207_101500/`（`4,219` 个旧 `.zip` 硬链接备份）按约保留，待所有者确认后再行清理。

---

## 二、飞牛 NAS 存量 4,219 包回填执行流水账（`RUN_ID = 20261207_101500`）

| 阶段 | 关键动作与实测结果 |
|---|---|
| **前置只读巡检** | `2026-08-24-qmt-nas-expose.sh status` 为 `No serve config`、`WATCHDOG_ABSENT`、`BOOT_GUARD_INSTALLED`；仅 `kline-trainer-api-1` 与 `kline-trainer-db-1` 运行（无 `scheduler`）；`training-sets/` `stat` = `55220 1000 1001 755`；宿主 `/usr/bin/psql -> 127.0.0.1:5433` 只读查询通过（`4219|4219|4219`） |
| **停 `api` + 逻辑备份与可恢复演练** | `docker compose stop api` 停止写入；导出 `backups/pg_backup_before_stock_name_backfill_20261207_101500.dump`（`100,524` bytes）并 `fsync` 落盘；在同实例临时库 `_verify_backfill_dump_20261207_101500` 执行 `pg_restore --exit-on-error --no-owner`，核验 `count(*)=4219`、`distinct=4219`、`unsent=4189 / reserved=20 / sent=10` 及全 13 列有序 SHA-256（`eb8c3384598efc17d8f94a7119762e45e6b116427f9bc7d42051f03486debdd9`）100% 一致后清理临时库（`VERIFY_DB_REMAINING=0`） |
| **静默基线与 QMT 权威映射对账** | 从 QMT 挂载目录 `stock_universe_with_name.csv`（5,608 股）与 `export_log.csv`（`status=ok` 5,607 股，交集 0 差异）提取覆盖 NAS 在库 `4,219` 股的权威映射（全通过校验、0 冲突、0 `name == code`） |
| **`prepare` 全量硬链接备份与重打包** | 耗时 `23m33s`：独占创建 `.backfill-tmp/run-20261207_101500/` 与 `backups/training-sets-before-stock-name-backfill-20261207_101500/`（4,219 个硬链接旧包），对 4,219 个 v3 `.zip` 执行前后双检 SQLite `integrity_check`、`user_version=3`、更新 `meta.stock_name`、9 周期行数校验、`fchmod(0o644)`、`fsync` 与 `pg_update.csv`/`backfill_manifest.json` 落盘，返回 `{"run_id": "run-20261207_101500", "expected_count": 4219}` |
| **`.publish_import.lock` 预检保护** | 首次 `apply` 预检以零写入拦截并发现 `training-sets/` 中存在 [`backend/publish_import.py`](../../backend/publish_import.py) 的 0 字节持久锁文件 `.publish_import.lock`（`ino=58458`、`755`）；随即加固 [`backfill_stock_names.py`](../../backend/scripts/backfill_stock_names.py) 原样豁免普通 `.publish_import.lock`（拒绝软链接/目录/其它旁路或 `.tmp` 文件）并提交 `d874964b` |
| **`apply` 原子替换与 PG 更新** | 复用 `run-20261207_101500` 执行预检、临时硬链接 + `os.replace` + `fsync_dir(target_dir)` 原子换盘，以及宿主机 `/usr/bin/psql`（`PGAPPNAME=kline_backfill_apply`）单事务 `\copy` + 8 字段乐观锁 `UPDATE`，耗时 `6m13s`，返回 `{"status": "applied"}` |

---

## 三、全量门禁验收明细

### 3.1 Gate 1–3（`api` 停机离线门禁）

- **Gate 1（PG 全 13 列与租约不变性）— PASS**：
  - `total = 4,219`、`name_eq_code = 0`、`non_v3 = 0`；
  - 市场分布：`SH = 1,805`、`SZ = 2,226`、`BJ = 188`；
  - 租约状态（回填落库刚完成时）：`unsent = 4,189`、`reserved = 20`（`reserved_unexpired = 0`）、`sent = 10`；
  - 全 4,219 行 `stock_name` 与 QMT 权威映射逐行相等、`content_hash` 与 manifest 新值一致；与静默基线对比其余 **11 列**（`id, stock_code, start_datetime, end_datetime, schema_version, file_path, created_at, status, lease_id, lease_expires_at, reserved_at`）**`0` 行漂移**。
- **Gate 2（目录 `inode`、锁文件与全量 4,219 盘面校验）— PASS**：
  - `stat -c '%i %u %g %a' training-sets` = **`55220 1000 1001 755`**；`.publish_import.lock` 保持原样（`ino=58458`, `0` bytes, `755`）；
  - `verify-disk` 耗时 `4m3s`，返回 `{"verified_count": 4219}`（逐一对照 `backfill_manifest.json` 确认零 `.tmp`、权限满足 `0o444`、`CRC32 == manifest.new_content_hash`、SQLite `user_version = 3`、`meta.stock_name == manifest.new_stock_name`、9 周期完整；结合 Gate 1 对 PG 4,219 行与 `manifest` / QMT 映射的全量逐行对账，完成 PG ↔ manifest ↔ 磁盘 4,219/4,219 闭环校验）。
- **Gate 3（P6b 63 项形状硬门）— PASS**：
  - 执行 `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 返回 `(0 rows)` 与 `NOTICE: P6b GATE PASS: 38 列 + 16 约束（含主键/外键）+ 9 索引，逐条吻合且无多余项`。

### 3.2 Gate 4（重启 `api` + 三市场与特殊字符股回环下载烟测）

- 启动 `kline-trainer-api-1` 后，`http://127.0.0.1:8010/health` 返回 `{"status":"ok","repository":"asyncpg"}`；容器内 `/data/training-sets` 列出 `4,219` 个 `.zip`，写入探测报错 `Read-only file system`。
- 通过 `http://127.0.0.1:8010/training-set/{id}/download` 只读下载 5 只三市场/特殊字符代表股：

| `id` | `stock_code` | `stock_name` | `file_path` | 实测字节 | `CRC32`（库内比对） | `Content-MD5` | SQLite 周期 / `1m` / `daily` |
|---:|---|---|---|---:|---|---|---|
| `106` | `000006.SZ` | `深振业Ａ` | `000006.SZ_1753977600.zip` | `5,010,835` | `4078c830`（吻合） | `aryF+F0YhSnaQPLvjEwF1A==`（吻合） | `9` / `38,310` / `309` |
| `2899` | `000858.SZ` | `五 粮 液` | `000858.SZ_1753977600.zip` | `5,458,813` | `96e62f21`（吻合） | `7qANbCtGJ83tUlOsyscQ0g==`（吻合） | `9` / `38,310` / `309` |
| `4086` | `000010.SZ` | `*ST美丽` | `000010.SZ_1759939200.zip` | `4,464,093` | `50599303`（吻合） | `+vBppWpu6uCOc/jkX1409Q==`（吻合） | `9` / `37,110` / `304` |
| `4214` | `600026.SH` | `中远海能` | `600026.SH_1756656000.zip` | `5,178,952` | `6acaef4b`（吻合） | `wj4tU9/GshNLTV565mBZpQ==`（吻合） | `9` / `38,310` / `309` |
| `4316` | `920039.BJ` | `国义招标` | `920039.BJ_1756656000.zip` | `4,990,965` | `600e948f`（吻合） | `/Hds/MNWB3ywLxjUW+cGOw==`（吻合） | `9` / `38,310` / `309` |

- **8 列全库快照不变量（通过宿主机 `/usr/bin/psql -At` 按 `id` 升序逐行 `SELECT row_to_json(t)` 拼接换行哈希，与回填后 `content_hash`/状态变化及前序报告序列化口径各自独立）**：
  - 运行手册原版 8 列投影（`id, stock_code, status, content_hash, lease_id, reserved_at, lease_expires_at, file_path`）烟测前后 SHA-256 完全一致：**`02c78f3ba2f4178f02a9f86102169dcad0313d773dcb0be0140da20c9f46233d`**（`RUNBOOK_SMOKE_8COL_INVARIANT_OK`）；
  - v3 适配投影（含 `schema_version`）烟测前后 SHA-256 亦完全一致：**`323105bb67fc0af8b3d0b8492def48ed268ab2908850d48f4bea2cb3d279e601`**（`SMOKE_8COL_INVARIANT_OK`）。

### 3.3 Gate 5 清理、真机验证闭环与安全终态

- 清理临时中转目录 `.backfill-tmp/`（确认已不存在）；保留 `backups/` 下的逻辑备份与 4,219 硬链接旧包目录，`/vol1` 剩余 `3.0T`（使用率 `19%`）。
- 用户确认真机 iPhone 通过短时暴露窗口（`https://fnos.tail9dc815.ts.net`，900 秒看门狗）拉取新局训练包已正常显示中文名称。
- 真机验证完成后执行 `2026-08-24-qmt-nas-expose.sh close && status` 收口复核：
  - `CLOSE_OK`（`No serve config`、`WATCHDOG_ABSENT`、`BOOT_GUARD_INSTALLED`）；
  - 仅 `kline-trainer-api-1`（`127.0.0.1:8010->8000/tcp`）与 `kline-trainer-db-1`（`healthy`）运行，无 `scheduler`；
  - `training-sets/` `stat` 保持 `55220 1000 1001 755`；
  - PG 真机验证后终态计数：`total = 4,219`、`name_eq_code = 0`、`non_v3 = 0`、`unsent = 4,189`、`reserved = 15`、`sent = 15`（真机验包新确认消费 5 局）。

---

## 四、本地代码与 SQL 门禁验证证据

- **一次性本地 Docker `postgres:15.12` SQL 事务门禁**：加载 [`backend/sql/schema.sql`](../../backend/sql/schema.sql) 实测 `build_apply_sql`：① 正常批次（`*ST美丽`、`深振业Ａ`、`五 粮 液`）提交成功且 `reserved` / `sent` / `unsent` 行的 `status`、`lease_id`、`lease_expires_at`、`reserved_at` 保持不变；② 3 行中 2 匹配 + 1 过期 `old_content_hash` 精确触发 `updated row count mismatch: expected 3, updated 2` 并整事务回滚、3 行 0 变更（临时容器已销毁）。
- **分支 `HEAD` 全量后端测试与质量检查**：提交本验收报告后在最终 `HEAD` 执行全量 `backend/tests/` 与增量质量检查（详见 PR 描述与终端验收实录）。
