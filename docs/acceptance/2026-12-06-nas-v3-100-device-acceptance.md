# 飞牛 NAS 100 股 v3 上线（`CONTRACT_VERSION = "1.19"`）、真机端到端验收与 `P16` 收尾报告

> **验收日期**：2026-12-06（UTC+8）
> **PR 分支基线**：`ops/nas-v3-100-rollout-and-acceptance`（基于 `origin/main @ 8c6741a02e9e7dfd2c3fd4535c1267dba7f09799`，合入 PR `#261` C1 后端 v3 与 PR `#265` C1.5 iOS v3 引擎 / `CONTRACT_VERSION = "1.19"`）
> **判据基准**：[`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../runbooks/2026-08-24-qmt-nas-deployment.md)（P6b、P11b、P12、P14 G1–G4、P16）、[`docs/acceptance/2026-12-05-nas-100-bundle-import-and-device-acceptance.md`](2026-12-05-nas-100-bundle-import-and-device-acceptance.md)、[`docs/acceptance/2026-12-05-trainingset-v3-100-pilot-acceptance.md`](2026-12-05-trainingset-v3-100-pilot-acceptance.md) 与 [`docs/superpowers/specs/2026-12-06-ios-v3-1m-9periods-design.md`](../superpowers/specs/2026-12-06-ios-v3-1m-9periods-design.md)

---

## 一、总体结论与口径边界（诚实表述）

### 1.1 可宣称结论

- **100 股 v3（`schema_version = 3`、`1m` 原子轴 / 9 周期）已完成飞牛 NAS 上线（选项 A 安全替换旧 100 股 v2）**：
  - 将原 NAS 上 `100` 条 v2 记录完整 `pg_dump` 逻辑备份并把旧 `100` 个 v2 `.zip` 归档移出（保持宿主机 `training-sets/` 目录及 `inode=55220` 不变，零物理删除），在 `ACCESS EXCLUSIVE` 事务锁内核验后删除旧 v2 行；
  - 将按 `CONTRACT_VERSION = "1.19"` 重验导出的 `bundle-pilot-v3-20261206`（`100` 个 v3 训练组：`SZ=47` / `SH=38` / `BJ=15`）通过未修改的 `origin/main @ 8c6741a0` `backend/publish_import.py` 原子导入飞牛 NAS PostgreSQL 与 `training-sets/` 目录。
- **P6b 与三市场回环只读下载烟测通过**：
  - 导入后执行 P6b 63 项形状硬门输出 `(0 rows)` PASS；
  - 仅启回 `kline-trainer-api-1`（`/data/training-sets:ro` 只读挂载、`PORTS_OK` 仅绑定 `127.0.0.1:8010->8000`、未启动 `scheduler`），`/health` 返回 `{"status":"ok","repository":"asyncpg"}`；
  - 跨三市场代表行（`id=106` `000006.SZ`、`id=153` `600000.SH`、`id=191` `920075.BJ`）回环下载均返回 `HTTP 200` / `application/zip`，字节数、`CRC32`、`Content-MD5`、包内 SQLite `PRAGMA user_version = 3` 及全 `9` 周期（`1m / 3m / 5m / 15m / 30m / 60m / daily / weekly / monthly`）全部匹配，烟测前后 100 行 8 列快照 `diff -u` 零变化（`SMOKE_8COL_INVARIANT_OK`）。
- **`P11b` 经用户授权、`P12` 限时开窗与 iPhone 真机端到端验收（G1–G4）通过**：
  - 现场 `P11b` 检查发现新增第二归属账号 `1796797468@qq.com`（`iphone-14-pro-max.tail9dc815.ts.net.`，离线）及历史共享节点 `device-of-shared-to-user`（离线），经仓库所有者明确确认该账号受控并授权放行后，开启 `P12` `expose.sh open 7200` 限时窗口；
  - `G1` `https://fnos.tail9dc815.ts.net/health` 返回 `{"status":"ok","repository":"asyncpg"}`；
  - `G2` / `G3` / `G4`：MacBook 推送最新 `origin/main`（`8c6741a0`）Debug 版 App 至 iPhone（已先删除旧 App），真机实测成功下载并确认 **5 组** v3 训练包（`id=126..130`，`002775.SZ`–`300122.SZ`，`POST /confirm` 全部 `200 OK`），进入训练切换周期、逐步推进、画线与结算全链路正常。
- **`P16 close` 强制关窗通过**：验收确认后立即执行 `expose.sh close` 返回 `CLOSE_OK`，`tailscale serve status` 为 `No serve config`，`WATCHDOG_ABSENT`，`BOOT_GUARD_INSTALLED`，`scheduler` 与 B2 CLI 全程保持关闭。

### 1.2 诚实披露与不宣称边界

- **方案 2B 清单复验说明**：本次导入的 `100` 个 v3 `.zip` 文件直接复用 `2026-12-05` 隔离试点已通过 `source_verification = "full"` 校验的产物（详见 [`2026-12-05-trainingset-v3-100-pilot-acceptance.md`](2026-12-05-trainingset-v3-100-pilot-acceptance.md)；`dad26c7e..8c6741a0` 对训练包生成与验证逻辑零改动，仅将 `CONTRACT_VERSION` 从 `"1.18"` 升至 `"1.19"`）。经用户批准后，在全新隔离副本目录 `/Users/maziming/qmt_pilot_v3_20261206_c119/pilot_out`（未改动原 `/Users/maziming/qmt_pilot_v3_20261205/pilot_out`）将 `pilot_report.json` 的 `contract_version` 更新为 `"1.19"` 并重算 `.pilot_commit.json`，再运行未修改的 `8c6741a0` `backend/publish_export.py` 完成 100/100 全量 ZIP/SQLite 语义重验并导出标准 `"1.19"` 发布包。
- **C1.5 决策 2A UI 范围边界**：依 [`2026-12-06-ios-v3-1m-9periods-design.md`](../superpowers/specs/2026-12-06-ios-v3-1m-9periods-design.md) §1 决策 2A，本轮 `#265` App UI 周期切换组合暂保持原有 5 组预设（`3m/15m`、`15m/60m`、`60m/日`、`日/周`、`周/月`），未开放 `1m / 5m / 30m` 显式选配 UI（留待 Track D `D1`）。本次真机 `G4` 实测验证的是 v3 9 周期包下载验收、`1m` 原子时钟驱动与现有 5 组预设周期切换/推进/画线/结算，不宣称 UI 已暴露 `1m / 5m / 30m` 切换入口。
- **G3 实测租约明细**：除已确认的 `5` 行 `sent`（`id=126..130`）与 `75` 行 `unsent`（`SZ=22 / SH=38 / BJ=15`）外，库内另有 `20` 行 `id=106..125` 处于 `status = 'reserved'`（`08:47:45–08:48:11+00` 4 次 `GET /training-sets/meta?count=5` 与 `GET /download` 触发，未收到 `POST /confirm`）；实查其 `lease_expires_at`（`08:57:45–08:58:11+00`）均已过期（`lease_expired = t`），下一次拉取可自动重新分配，无悬挂未过期租约。
- ❌ **`PR11-R1` 严格保持 `OPEN`**：Release 构建 `backendBaseURL` 仍为占位值，**`store-ready` 保持 `NO`**。
- ❌ **Wave 3 `formal-closure` 仍保持 `PENDING-runtime-matrix-device-record`**：本轮聚焦 NAS 100 股 v3 上线与 `G1–G4` 真机端到端验收，`runtime-matrix`、`freeze-tag` 状态未变。
- ❌ **公网入口与定时调度仍保持关闭**：`scheduler` 与 B2 生成器 CLI 未启动，严禁开放公网。

---

## 二、环境、Bundle 与旧 100 股 v2 安全替换实测证据

### 2.1 发布包与 NAS 基线

| 维度 | 实测值 |
|---|---|
| **NAS 主机与目录** | `agate1234@192.168.5.229`，部署目录 `/vol1/1000/agate1234/kline-trainer`（宿主机 `training-sets/` `inode=55220`，`uid=1000, gid=1001`） |
| **NAS 磁盘余量** | `/vol1` 总容量 `3.7T`、可用 **`3.0T`**（使用率 `20%`） |
| **已部署后端代码核验** | NAS 上 `Dockerfile`、`requirements-api.txt`、`docker-compose.yml`、9 个 `app/*.py`、`sql/schema.sql`、`2026-08-24-qmt-nas-p6b-schema-shape-check.sql`、`2026-08-24-qmt-nas-expose.sh`、`2026-08-24-qmt-nas-verify-backup.sh` 共 16 个文件与 `origin/main @ 8c6741a0` SHA-256 逐字节一致 |
| **隔离导出 Bundle** | `/Users/maziming/qmt_pilot_v3_20261206_c119/publish_bundle_pilot100_v3_c119.tar.gz`（`bundle_id=bundle-pilot-v3-20261206`，`501,210,830` bytes，`contract_version="1.19"`，`schema_version=3`，`items=100`） |
| **Bundle SHA-256 一致性** | 本地与 NAS 逐字节一致：`90dd2894cdc33ed9ea3aff78de67abcc8336a94c2867c54409d239e4e8e2ed6c` |
| **导入工具包基线** | 通过 `git archive origin/main backend` 提取 `origin/main @ 8c6741a0` `backend/`（`CONTRACT_VERSION = "1.19"`），压缩包 SHA-256 双端一致：`b82d9cce7fecb88873cbd3ffa9e22909f8458847771846324d2c7c8a58499ff9` |

### 2.2 停写、PG 备份、旧 100 股 v2 归档与事务删旧

1. **停写静默**：确认 `tailscale serve status` 为 `No serve config`，`kline-trainer-api-1` 停止（`Exited (0)`，`/health` 不可达），`kline-trainer-db-1` 保持 `healthy`。
2. **PG 逻辑备份留档**：在 `kline-trainer-db-1` 执行 `pg_dump -U kline -d kline_trainer`，保存至 `/vol1/1000/agate1234/kline-trainer/backups/pg_backup_before_v3_pilot100_20261206_145635.sql`（`24K`，核验 `COPY public.training_sets` 数据段精确包含 `100` 条 `.zip` 行）。
3. **旧 100 个 v2 ZIP 安全归档**：新建 `/vol1/1000/agate1234/kline-trainer/training-sets.v2-100-archive-20261206_145635`，移出全部 100 个旧 v2 `.zip`（`REMAIN_ZIPS=0`、`ARCHIVED_ZIPS=100`），宿主机 `training-sets/` 目录及 `inode=55220`（`uid=1000, gid=1001`）保持不变。
4. **事务守卫删旧**：在 `ACCESS EXCLUSIVE` 锁表事务内校验 `total=100, v2=100, reserved=0` 后执行 `DELETE FROM public.training_sets WHERE schema_version = 2`，输出 `NOTICE: LEGACY_V2_100_DELETE_OK deleted=100 remaining=0` 与 `COMMIT`。

---

## 三、`publish_import` 导入、P6b 与三市场回环烟测

### 3.1 隔离容器 `publish_import` 导入与落库核验

- **执行方式**：在一次性容器（`kline-trainer-api:latest`，`--user 1000:1001`，`--network kline-trainer_default`，`--env-file "$DIR/.env"`，只读挂载 `8c6741a0` `backend/` 与 `.tar.gz` bundle，读写挂载 `$DIR/training-sets:/target`）中通过清华 PyPI 镜像临时向 `/tmp/pydeps` 安装 `pandas==2.2.3`（不修改生产 `api` 镜像），运行未修改的 `publish_import.py`。
- **导入输出**：
  - `imported bundle_id=bundle-pilot-v3-20261206 inserted=100 replayed=0 orphans_adopted=0`（退出码 `0`）。
- **落库与目录核验**：
  - `public.training_sets`：`total=100`、`unsent=100`、`schema_version=3` 占 `100`、`lease_id/reserved_at/lease_expires_at` 全空 `100`、合法单层相对 `.zip` 路径 `100`；
  - 市场分布：`SZ=47`（`id=106..152`）、`SH=38`（`id=153..190`）、`BJ=15`（`id=191..205`）；
  - 宿主机 `$DIR/training-sets`：占用 `483M`、`100` 个 `.zip`、无残留 `.incoming/`、`inode=55220` 未变；
  - **P6b 63 项形状硬门**：输出 `(0 rows)` 与 `NOTICE: P6b GATE PASS: 38 列 + 16 约束（含主键/外键）+ 9 索引，逐条吻合且无多余项`。

### 3.2 仅启回 `api` 与三市场回环只读下载烟测

- **端口门禁与服务恢复**：`docker compose ... config --format json` 端口检查输出 `PORTS_OK`（仅 `127.0.0.1:8010->8000`）；仅执行 `up -d api`（未启 `scheduler`），`http://127.0.0.1:8010/health` 返回 `{"status":"ok","repository":"asyncpg"}`；容器内 `/data/training-sets` 列出 `100` 个 `.zip`，`touch /data/training-sets/x` 报 `Read-only file system`。
- **三市场代表行回环下载与 v3 SQLite 核验**：

| `id` | `stock_code` | `file_path` | HTTP 状态与类型 | 实测字节数 | CRC32（与库内比对） | `Content-MD5` 校验 | SQLite `user_version` / 周期数 / `1m` 行数 |
|---|---|---|---|---|---|---|---|
| `106` | `000006.SZ` | `000006.SZ_1753977600.zip` | `200` / `application/zip` | `5,010,832` | `46a93fb9`（吻合） | `WTEmFrMOZfjD2wIvZ6Z9/A==`（吻合） | `3` / `9` 周期 / `38,310` |
| `153` | `600000.SH` | `600000.SH_1756656000.zip` | `200` / `application/zip` | `4,914,094` | `53b6d9b2`（吻合） | `Zv2ic2FQgQFAIvDeyznOZg==`（吻合） | `3` / `9` 周期 / `38,310` |
| `191` | `920075.BJ` | `920075.BJ_1759939200.zip` | `200` / `application/zip` | `5,114,788` | `3a29c069`（吻合） | `XVpghbW01BRODiDULyNFFQ==`（吻合） | `3` / `9` 周期 / `37,350` |

- 汇总：`LOOPBACK_3MARKET_V3_DOWNLOAD_OK`；烟测前后 100 行 8 列快照 `diff -u` 零变化：**`SMOKE_8COL_INVARIANT_OK`**。

---

## 四、`P11b` / `P12` 开窗、G1–G4 真机验收与 `P16` 收尾

### 4.1 暴露前复核与限时开窗

1. **现场 `P11b` 复核与授权**：Tailnet 共 `11` 个节点，除 `agateuu1234@gmail.com` 外存在第二归属账号 `1796797468@qq.com`（`iphone-14-pro-max.tail9dc815.ts.net.` 与共享节点 `device-of-shared-to-user`，均离线）。经用户明确确认该 QQ 邮箱账号受控并授权放行后继续开窗。
2. **`P12` 开窗**：执行 `2026-08-24-qmt-nas-expose.sh open 7200`，输出 `WATCHDOG_ARMED 到期时刻=2026-12-06 18:42:10`、`WATCHDOG_OWNS_STATE pid=83716`、`EXPOSE_OK`；`tailscale serve status --json` 核验仅 TCP 443 HTTPS 反代至 `http://127.0.0.1:8010`，无 `AllowFunnel`。

### 4.2 G1–G4 逐项真机实测结果

| 验收门 | 判据内容 | 实测结果 | 关键实测证据 |
|---|---|---|---|
| **G1** | Tailscale HTTPS 端点证书可信且 `/health` 精确返回 | **通过** | `curl -sS --max-time 15 https://fnos.tail9dc815.ts.net/health` 返回 `{"status":"ok","repository":"asyncpg"}` |
| **G2** | iPhone 真机从 NAS 下载真实 v3 训练组并确认 | **通过** | 用户删除旧 App 并由 MacBook 推送 `origin/main`（`8c6741a0`）Debug App 后，连接 `https://fnos.tail9dc815.ts.net` 下载并确认 **5 组** v3 训练包；`kline-trainer-api-1` 日志记录 `GET /training-sets/meta?count=5`（`200 OK`）与 `id=126..130` 全部 `GET /download` + `POST /confirm?lease_id=63728488-5409-4b0c-b628-1906017b1d73` 返回 `200 OK` |
| **G3** | NAS PostgreSQL `training_sets` 状态流转与库存余额 | **通过** | 实查 PG（全量 `schema_version = 3`）：`sent = 5`（`id=126..130`，`002775.SZ`–`300122.SZ`，`lease_id=63728488-5409-4b0c-b628-1906017b1d73`）、`reserved = 20`（`id=106..125`，此前 4 次未 confirm 拉取，已全部过期 `lease_expired = t`，可自动重分配）、`unsent = 75`（`SZ=22 / SH=38 / BJ=15`） |
| **G4** | iPhone 打开真实 v3 训练组并验证切换、推进、画线与结算 | **通过** | 用户真机实测确认正常（「真机验证没有问题」；依 C1.5 决策 2A 保持 5 组 UI 预设，由 `1m` 原子时钟引擎驱动） |

### 4.3 `P16` 强制关窗与 NAS 终态

- 执行 `2026-08-24-qmt-nas-expose.sh close` 返回 **`CLOSE_OK`**（日志 `2026-12-06 16:58:18 CLOSE_CONFIRMED: No serve config（第 1 次尝试）`）；
- `tailscale serve status` 输出 **`No serve config`**；`expose.sh status` 输出 **`No serve config`**、**`WATCHDOG_ABSENT`**、**`BOOT_GUARD_INSTALLED (/etc/cron.d/kline-trainer-boot-guard)`**；
- `docker compose ps -a`：仅 `kline-trainer-api-1`（`127.0.0.1:8010->8000/tcp`）与 `kline-trainer-db-1`（`healthy`，`127.0.0.1:5433->5432/tcp`）运行，`scheduler` 与 B2 CLI 保持关闭；
- NAS 临时中转目录 `/tmp/kline-publish-20261206` 与本地 `/tmp/backend-origin-main-8c6741a0.tar.gz` 已清理；PG 备份 `pg_backup_before_v3_pilot100_20261206_145635.sql` 与旧 v2 归档目录 `training-sets.v2-100-archive-20261206_145635` 保留留档。
