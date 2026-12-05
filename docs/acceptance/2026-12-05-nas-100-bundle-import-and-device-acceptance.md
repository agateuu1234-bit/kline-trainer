# 飞牛 NAS 100 股实源 Bundle 上线、`0006` 后 iPhone 真机验收与 `W1-R2` 正式关闭报告

> **验收日期**：2026-12-05（UTC+8）
> **PR 分支基线**：`docs/nas-100-import-w1-r2-closure`（基于 `origin/main @ f239f1be`；NAS 后端容器镜像与 100 股 `publish_import` 工具代码基线为 `origin/main @ be4f8d5d`，含 PR `#251`、`#255` 及 NAS `0006` S2 迁移基线）
> **判据基准**：[`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../runbooks/2026-08-24-qmt-nas-deployment.md)（P6b、P11b、P12、P14 G1–G4、P16）、[`docs/acceptance/2026-12-04-nas-0006-cutover-acceptance.md`](2026-12-04-nas-0006-cutover-acceptance.md)、[`docs/acceptance/2026-12-05-qmt-real-100-pilot-acceptance.md`](2026-12-05-qmt-real-100-pilot-acceptance.md) 与 [`docs/superpowers/specs/2026-08-14-qmt-nas-deployment-design.md`](../superpowers/specs/2026-08-14-qmt-nas-deployment-design.md) §1 / §13

---

## 一、总体结论与口径边界（诚实表述）

### 1.1 可宣称结论

- **100 股生产路径真实 Bundle 已完成 NAS `publish_import` 上线**：将真实 SMB 只读 QMT 源产出的 `bundle-pilot-real-20261205`（`100` 个 v2 训练组：`SZ=47` / `SH=38` / `BJ=15`）导入飞牛 NAS 生产 PostgreSQL 与 `training-sets/` 目录，正式替换原本地临时转换产出的 `3` 条旧样本（旧样本已完整逻辑备份并归档移出，零破坏性删除）。
- **P6b 与三市场回环只读下载烟测通过**：导入后重跑 P6b 63 项形状硬门输出 `(0 rows)` PASS；`kline-trainer-api-1`（`:ro` 只读挂载）`/health` 返回 `{"status":"ok","repository":"asyncpg"}`；跨三市场代表行（`id=6` `000006.SZ`、`id=53` `600000.SH`、`id=91` `920075.BJ`）回环下载 HTTP `200`、字节数 / `CRC32` / `Content-MD5` 全匹配且前后 100 行快照 `diff -u` 零变化（`SMOKE_8COL_INVARIANT_OK`）。
- **判据适配说明（100 股 Phase 替代旧 3 行契约）**：原 [`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../runbooks/2026-08-24-qmt-nas-deployment.md) 中的 `P12` 前置 #4（`total_rows = 3`）、`G2`（输入 `3`）/ `G3`（3 行全部 `sent`）及 `P15`（strict-3-row 复位）系针对历史 3 样本试点阶段的临时门控。本次 100 股上线阶段已按设计将该组数量参数适配为：库内全量 `total_rows = 100`、`G2`/`G3` 按客户端 `DefaultFileSystemCacheManager.maxCachedSets = 20` 满载实测下载并确认 `20` 组（剩余 `80` 行保持 `unsent`）、历史 3 行 `P15` 脚本不再适用。
- **`0006` 后 iPhone 真机端到端验收（G1–G4）全部通过**：在完成 `P11b` 节点复核与 `P12` 限时暴露窗口开启后，真机 `iPhone 15 Pro Max`（`agate (2350)`）配置并连接 `https://fnos.tail9dc815.ts.net`，成功下载并确认 **20 组**真实训练组（匹配客户端 `DefaultFileSystemCacheManager.maxCachedSets = 20` 本地缓存上限），NAS PG 实测 **20 行转 `sent`（`id=6..25`）、80 行保持 `unsent`（`SZ=27 / SH=38 / BJ=15`）、0 行悬挂 `reserved`**，真机加载渲染与交互正常。
- **`P16 close` 强制收尾通过**：验收结束后立即执行 `expose.sh close` 返回 `CLOSE_OK`，`tailscale serve status` 确认 `No serve config`，`WATCHDOG_ABSENT`，`BOOT_GUARD_INSTALLED`，`scheduler` 与 B2 CLI 全程保持关闭。
- **`W1-R2` 正式关闭**：基于「完整生产路径 100 股实源 Pilot + `publish_export` 校验 + NAS `publish_import` 上线 + `0006` 后 iPhone 真机端到端验收」闭环证据，正式将长期遗留的 **`W1-R2`** 由 `OPEN` / `部分满足` 更新为 **`CLOSED 2026-12-05`**。

### 1.2 明确不宣称范围（非本轮结论）

- ❌ **`PR11-R1` 严格保持 `OPEN`**：Release 构建 `backendBaseURL` 仍为占位值 `http://kline-trainer.local`（PR `#251` 仅在 `#if DEBUG` / App 设置测试通道支持可配置地址且 Release 仍受现有设计约束，不构成 `PR11-R1` 关闭证据），**`store-ready` 保持 `NO`**。
- ❌ **Wave 3 `formal-closure` 仍保持 `PENDING-runtime-matrix-device-record`**：本轮聚焦 NAS 100 股上线与 G1–G4 端到端真机回归，未补齐 Wave 3 三连硬门（8 项运行时矩阵 / Wave 2 两份 runbook / Instruments 帧预算 `<4ms` 实测表）的逐行回填，`runtime-matrix` 保持 `PARTIAL`、`freeze-tag` 保持 `NOT-TAGGED`。
- ❌ **公网入口与定时调度仍保持关闭**：`scheduler` 与 B2 生成器 CLI 未启动，P4 公网鉴权/TLS/流式分发尚未实施，严禁开放公网。

---

## 二、环境、Bundle 与替换旧 3 样本实测证据

### 2.1 发布包与 NAS 基线

| 维度 | 实测值 |
|---|---|
| **NAS 主机与目录** | `agate1234@192.168.5.229`，部署目录 `/vol1/1000/agate1234/kline-trainer`（宿主机 `training-sets/` `inode=55220`，`uid=1000, gid=1001`） |
| **Bundle 文件** | `/Users/maziming/qmt_pilot_real_20261205/publish_bundle_pilot100.tar.gz`（`bundle_id=bundle-pilot-real-20261205`，`137,456,426` bytes） |
| **SHA-256 传输一致性** | 本地 `shasum -a 256` 与 NAS `sha256sum` 逐字节一致：`45942484fc72f0aeb4f4eb2f4129dad1c271b5551e93d30ffca1d6004d8817c3` |
| **发布脚本基线** | 通过 `git archive origin/main backend` 提取 `origin/main @ be4f8d5d` 权威 `backend/`（压缩包 SHA-256 `ce9e093807b2e1b667acf088c6eaeb2d2ba4e6d31aeddc8c0673f220832acd4d`） |
| **真机设备** | `agate (2350)` / `iPhone 15 Pro Max`（`iPhone16,2`），UDID `00008130-000A18D600E1401C`，Tailscale `iphone-15-pro-max.tail9dc815.ts.net.`（`100.69.198.70`），Bundle ID `com.agateuu1234.KlineTrainer` |

### 2.2 停写、PG 备份、旧 3 样本归档与七元组删旧

1. **停写静默**：执行 `docker compose ... stop api` 确认 `kline-trainer-api-1` 停止（`Exited (0)`）且 `tailscale serve status` 为 `No serve config`。
2. **PG 逻辑备份留档**：在 `kline-trainer-db-1` 执行 `pg_dump -U kline -d kline_trainer`，保存至 `/vol1/1000/agate1234/kline-trainer/backups/pg_backup_before_pilot100_20261205_132551.sql`（`11K`，核验包含全部 3 条旧样本路径）。
3. **旧 3 个 ZIP 安全归档**：新建 `/vol1/1000/agate1234/kline-trainer/training-sets.legacy-3-archive-20261205_132551`，将 `000001.SZ_1756656000.zip`、`600519.SH_1762099200.zip`、`000001.SZ_1762099200.zip` 移入归档目录（保留 `training-sets/` 目录本身及 `inode=55220`，不触发容器 bind mount inode 漂移）。
4. **七元组双向 `EXCEPT ALL` 守卫删旧**：在 `ACCESS EXCLUSIVE` 锁表事务内精确匹配原 3 条七元组后执行 `DELETE`：`DELETE 3`、`NOTICE: LEGACY_3_DELETE_OK`、`COMMIT`。

---

## 三、`publish_import` 导入、P6b 与三市场回环烟测

### 3.1 隔离容器 `publish_import` 导入与落库核验

- **执行方式**：在临时一次性容器（`kline-trainer-api:latest`，`--user 1000:1001`，`--network kline-trainer_default`，`--env-file "$DIR/.env"`，挂载只读 `/tools/backend` 与 bundle，以及读写 `/target`）中运行未修改的 `publish_import.py`（临时 `/tmp/pydeps` 安装 `pandas`，不改动生产 `api` 镜像）。
- **导入输出**：
  - `imported bundle_id=bundle-pilot-real-20261205 inserted=100 replayed=0 orphans_adopted=0`（退出码 `0`）。
- **落库与目录核验**：
  - `public.training_sets`：`total=100`、`unsent=100`、`schema_version=2` 占 `100`、`lease_id/reserved_at/lease_expires_at` 全空 `100`、合法单层相对 `.zip` 路径 `100`；
  - 市场分布：`SZ=47`（`id=6..52`）、`SH=38`（`id=53..90`）、`BJ=15`（`id=91..105`）；
  - 宿主机 `$DIR/training-sets`：`zip_count=100`（加 `.publish_import.lock` 共 `101` 项），无残留 `.incoming/`，`inode=55220` 未变；
  - **P6b 63 项形状硬门**：输出 `(0 rows)` 与 `NOTICE: P6b GATE PASS: 38 列 + 16 约束（含主键/外键）+ 9 索引，逐条吻合且无多余项`。

### 3.2 仅启回 `api` 与三市场回环只读下载烟测

- **容器与健康检查**：仅执行 `docker compose ... up -d api`（未启 `scheduler`），`http://127.0.0.1:8010/health` 返回 `{"status":"ok","repository":"asyncpg"}`；容器内 `/data/training-sets` 列出 `100` 个 `.zip`，`touch /data/training-sets/x` 报 `Read-only file system`。
- **三市场代表行回环下载验证**：

| `id` | `stock_code` | `file_path` | HTTP 状态与类型 | 实测字节数 | CRC32（与库内 `content_hash` 比对） | `Content-MD5` 校验 |
|---|---|---|---|---|---|---|
| `6` | `000006.SZ` | `000006.SZ_1753977600.zip` | `200` / `application/zip` | `1383035` | `f5c9802d`（吻合） | `LRQwMRHGwOh7ns5rpwLqLQ==`（吻合） |
| `53` | `600000.SH` | `600000.SH_1762099200.zip` | `200` / `application/zip` | `1359804` | `435eca5b`（吻合） | `zee4eL1dU2p/uEno20f93w==`（吻合） |
| `91` | `920075.BJ` | `920075.BJ_1756656000.zip` | `200` / `application/zip` | `1455698` | `b41b5755`（吻合） | `Vw/34xQKxgSnrUzAnW44ZQ==`（吻合） |

- 汇总：`LOOPBACK_3MARKET_DOWNLOAD_OK`；烟测前后 100 行快照 `diff -u` 零变化：**`SMOKE_8COL_INVARIANT_OK`**。

---

## 四、`P11b` / `P12` 开窗、G1–G4 真机验收与 `P16` 收尾

### 4.1 暴露前复核与限时开窗

1. **现场 `P11b` 复核**：Tailnet 共 `10` 个节点；`iphone-15-pro-max.tail9dc815.ts.net.`（`100.69.198.70`）在线（`Online=True`）；异常节点仍仅为既知历史离线共享节点 `device-of-shared-to-user`（`Online=False`，`LastSeen=2026-05-04T02:17:44.1Z`），无任何新增异常节点，按仓库所有者既定授权在限时看门狗窗口下放行。
2. **`P12` 开窗**：执行 `2026-08-24-qmt-nas-expose.sh open 7200`，输出 `WATCHDOG_ARMED 到期时刻=2026-12-05 15:33:59`、`WATCHDOG_OWNS_STATE pid=1797059`、`EXPOSE_OK`；`tailscale serve status --json` 核验仅 TCP 443 HTTPS 反代至 `http://127.0.0.1:8010`，无 `AllowFunnel`。

### 4.2 G1–G4 逐项真机实测结果

| 验收门 | 判据内容 | 实测结果 | 关键实测证据 |
|---|---|---|---|
| **G1** | Tailscale HTTPS 端点证书可信且 `/health` 精确返回 | **通过** | `curl -sS --max-time 15 https://fnos.tail9dc815.ts.net/health` 精确返回 `{"status":"ok","repository":"asyncpg"}` |
| **G2** | iPhone 真机从 NAS 下载真实 v2 训练组并确认 | **通过** | 用户在删掉旧 App 并由 MacBook 推送新版 Debug App 后，于「设置 → 服务器地址」配置 `https://fnos.tail9dc815.ts.net` 并下载 **20 组**（对应客户端 `DefaultFileSystemCacheManager.maxCachedSets = 20` 满载上限）；`kline-trainer-api-1` 日志完整记录 `GET /training-sets/meta?count=20`（`200 OK`）与 `id=6..25` 共 20 组 `GET /download` + `POST /confirm?lease_id=668d13b7-3db8-44d2-8d57-073697f735cf` 全部 `200 OK` |
| **G3** | NAS PostgreSQL `training_sets` 状态流转与库存余额 | **通过** | 实查 PG：`sent=20`（`id=6..25`，`000006.SZ`–`002748.SZ`，均带 `lease_id=668d13b7-3db8-44d2-8d57-073697f735cf`、`reserved_at=2026-12-05 05:48:44.634213+00`、`lease_expires_at=2026-12-05 05:58:44.634213+00`），`unsent=80`（`SZ=27 / SH=38 / BJ=15`），`reserved=0` |
| **G4** | iPhone 打开真实 v2 训练组并验证渲染与交互 | **通过** | 用户实机验收确认正常（「真机验证没有问题」） |

### 4.3 `P16` 强制关窗与 NAS 终态

- 执行 `2026-08-24-qmt-nas-expose.sh close` 返回 **`CLOSE_OK`**（日志 `2026-12-05 14:01:48 CLOSE_CONFIRMED: No serve config（第 1 次尝试）`）；
- `tailscale serve status` 输出 **`No serve config`**；`expose.sh status` 输出 **`No serve config`**、**`WATCHDOG_ABSENT`**、**`BOOT_GUARD_INSTALLED (/etc/cron.d/kline-trainer-boot-guard)`**；
- `docker compose ps -a`：仅 `kline-trainer-api-1`（`127.0.0.1:8010->8000/tcp`）与 `kline-trainer-db-1`（`healthy`，`127.0.0.1:5433->5432/tcp`）运行，`scheduler` 与 B2 CLI 保持关闭；
- NAS 临时中转目录 `/tmp/kline-publish-20261205` 与本机 `/tmp/backend-origin-main.tar.gz` 已清理；PG 备份与旧 3 样本归档目录保留留档。
