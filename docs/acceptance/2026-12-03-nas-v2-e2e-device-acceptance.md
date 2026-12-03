# 飞牛 NAS ↔ iPhone 真机 v2 训练组端到端验收报告（G1–G4 收官）

> **验收日期**：2026-12-03（UTC+8）
> **所属轨道**：轨道 D（真机端到端验收；严格隔离，未改动 `ios/**`、`backend/**`、`docs/runbooks/**` 与 `docker-compose.yml`）
> **判据基准**：[`docs/superpowers/specs/2026-08-14-qmt-nas-deployment-design.md`](../superpowers/specs/2026-08-14-qmt-nas-deployment-design.md) §1（G1–G4 与禁述口径）及 [`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../runbooks/2026-08-24-qmt-nas-deployment.md)（P11b → P12 → P12b → P13 → P14 → P15 → P16）

---

## 一、总体结论与口径边界（诚实表述）

### 1.1 可宣称结论

- **端到端链路 G1–G4 实测通过**：飞牛 NAS ↔ iPhone 真机消费 3 个真实 v2 QMT 训练组（`000001.SZ` × 2、`600519.SH` × 1）的端到端下载、租约确认与本地加载渲染链路完成真机实测并全部通过（其中 **G4** 在冷重启 App 绕过下方「真机 Bug #1」后通过；**P11b** 检出的 1 个历史离线外部共享节点由仓库所有者现场评估确认并限时放行，随后已通过 **P16** 强制关闭暴露窗口并验证 `No serve config`）。
- **PR `#218` 实网窗口关闭验证通过**：在 7200 秒暴露窗口仍处于活跃态时执行 `expose.sh close`，耗时 `0m0.282s` 立即退出 `0` 并输出 `CLOSE_OK`，零 `LOCK_TIMEOUT`，现场证实看门狗不再继承 `flock` 文件描述符。

### 1.2 明确不宣称范围（非本轮结论）

遵循部署设计文档 §1 与 Slice 2 契约口径，本验收报告**明确不宣称**以下任何事项：

- ❌ 不宣称「100 股已出货」；
- ❌ 不宣称「pilot 已完成」；
- ❌ 不宣称「真实数据接入完成」；
- ❌ 不宣称「生产 Release 地址已配置」；
- ❌ 不宣称「PR11-R1 已关闭」；
- ❌ 不宣称「`backendBaseURL` 已可配置（不带 debug-only 限定）」（本次仅通过 P13 Debug 启动参数 `KLINE_BACKEND_BASE_URL` 注入，Release 构建不读取该环境变量）。

---

## 二、环境与代码基线

| 维度 | 实测值 |
|---|---|
| **NAS 主机与目录** | `agate1234@192.168.5.229`，部署目录 `/vol1/1000/agate1234/kline-trainer`（目录身份校验 `DIR_OK`），Tailscale HTTPS 域名 `https://fnos.tail9dc815.ts.net` |
| **iPhone 真机** | `agate (2350)` / `iPhone 15 Pro Max`（`iPhone16,2`），UDID `00008130-000A18D600E1401C`，Tailscale `iphone-15-pro-max.tail9dc815.ts.net.`（`100.69.198.70`），Bundle ID `com.agateuu1234.KlineTrainer` |
| **真机 App 代码基线** | MacBook 独立 clean worktree `/tmp/kt-main-g1`（`origin/main @ 94a36e9cf45c32cad78bb0efc0b755fdec601621`，包含 PR `#215`、`#218`、`#220`、`#224`、`#225`、`#226`），`BUILD SUCCEEDED` 后安装 Debug 版 |
| **旧 App 清理核验** | 安装前通过 `xcrun devicectl device info apps` 实查设备已无旧版 `KlineTrainer`，确认非旧缓存残留假绿 |
| **NAS 脚本同步校验** | `docs/runbooks/2026-08-24-qmt-nas-expose.sh`（PR `#218`）通过 `.new` + `flock` 原子切入同步至 NAS `$DIR/`，SHA-256 逐字节一致：`eeb9664d4b00db6a4028b2ddc38bfefcb00a0e4e1d266eab4b48ac2b4e7edf11` |
| **NAS 部署代码核对** | 已部署的 `Dockerfile`、`requirements-api.txt`、`docker-compose.yml` 及 `p11`/`p15`/`p11b` SQL 与 `origin/main` SHA-256 一致；`app/routes.py` 仅差 1 行历史注释 |

---

## 三、阶段 1–4 实测证据

### 3.1 阶段 1 · 只读前置核验与暴露脚本自检

1. **容器、端口与进程现状**：
   - `kline-trainer-db-1`（`postgres:15.12`，`127.0.0.1:5433`）处于 `running (healthy)`；
   - `kline-trainer-api-1` 初始处于停止状态，端口 `8010` 未监听；
   - `scheduler` 与生成器 CLI 均未运行（全程严格遵守禁令，未曾启回）；
   - 历史遗留容器 `kline-postgres` 保持 `Exited (255) 7 months ago` 未动。
2. **数据库 `training_sets` 初始状态与资产一致性**：
   - 共 3 行（`id = 3, 4, 5`），全部为 `schema_version = 2`、`status = unsent`、`lease_id` / `reserved_at` / `lease_expires_at` 均为 `NULL`；
   - 七元组与仓库 `p11` SQL 及 NAS 部署目录 zip 文件实际 CRC32 精确一致：
     - `id=3`：`000001.SZ`，`1756656000..1777996799`，`content_hash=d05c7a27`
     - `id=4`：`600519.SH`，`1762099200..1782835199`，`content_hash=3ed63584`
     - `id=5`：`000001.SZ`，`1762099200..1782835199`，`content_hash=3b487658`
   - 3 个 v2 SQLite 包同时经由还原 `TrainingSetPeriodSemantics` 与 `DefaultTrainingSetReader` 校验逻辑完成全表检查（`badCount = 0`，0 错误）。
3. **两道关闭保证与设备在线核验**：
   - `expose.sh selftest`：含 Linux 真 `flock` 与 `/proc` 看门狗隔离及开窗期间关闭校验全部通过 → `SELFTEST_PASS`；
   - `expose.sh boot-guard-status`：`/etc/cron.d/kline-trainer-boot-guard` 在位 → `BOOT_GUARD_OK`；
   - P2 iPhone Tailscale 在线核验：`100.69.198.70 iphone-15-pro-max agateuu1234@ iOS -` → `IPHONE_ONLINE`。

### 3.2 阶段 2 · P11b / P12b 暴露面门禁如实记录与 `api` 启回

1. **P11b Tailnet 节点归属门禁（如实记录，不粉饰）**：
   - Tailnet 共 10 个节点，归属账号 `['1796797468@qq.com', 'agateuu1234@gmail.com']`，其中包含 1 个离线外部共享节点：`('device-of-shared-to-user', 3046990711714064, True)`（`Online=False`，`LastSeen=2026-05-04T02:17:44.1Z`）。
   - 门禁脚本严格按零共享节点规则如实输出 **`GATE FAIL`**。
   - 经仓库所有者现场核实该离线外部共享节点已知且无风险，明确授权在 `7200s` 定时看门狗窗口 + 结束强制 P16 关闭的前提下继续本次真机验收；P12b 复核节点总数仍为 10 且无新增外部节点，iPhone 保持 `Online=True`。
2. **启回 `api` 与 `:ro` 挂载校验**：
   - 仅执行 `docker compose up -d api`（未启动 `scheduler`），确认 `kline-trainer-api-1` 仅绑定 `127.0.0.1:8010->8000/tcp`；
   - NAS 本机 `curl http://127.0.0.1:8010/health` 返回 `{"status":"ok","repository":"asyncpg"}`；
   - 容器内实测 `/data/training-sets` 列出 3 个 zip 文件，且 `touch /data/training-sets/x` 报 `Read-only file system`（`:ro` 只读挂载有效）。
3. **P12 开启限时暴露窗口**：
   - 执行 `expose.sh open 7200` 输出 `WATCHDOG_ARMED`（到期 `2026-12-03 18:11:00`）+ `EXPOSE_OK`；
   - `tailscale serve status --json` 核验仅配置 TCP 443 HTTPS 反代至 `http://127.0.0.1:8010`（无 `AllowFunnel`）；`expose.sh status` 输出 `WATCHDOG_OWNS_STATE pid=705459`。

### 3.3 阶段 3 · G1–G4 逐项真机实测结果

| 验收门 | 判据内容 | 实测结果 | 关键实测证据 |
|---|---|---|---|
| **G1** | Tailscale HTTPS 端点证书可信且 `/health` 精确返回 | **通过** | 首次请求触发 Tailscale 即时签发 Let's Encrypt 证书（`CN=fnos.tail9dc815.ts.net`，`issuer=Let's Encrypt CN=YE2`，`SSL certificate verify ok`；首次耗时超过 15s 超时）；证书签发完成后立即按手册重跑 `curl -s --max-time 15 https://fnos.tail9dc815.ts.net/health`，精确返回 `{"status":"ok","repository":"asyncpg"}` |
| **G2** | 真机 iPhone 按 P13 启动并成功下载/接收 3 个真实 v2 训练组 | **通过** | iPhone 经 `xcrun devicectl` 注入 `{"KLINE_BACKEND_BASE_URL":"https://fnos.tail9dc815.ts.net"}` 启动（PID `37309`，初始干净态 `0 局、胜率 —、¥100,000.00`）；在「设置 → 离线缓存下载」输入 `3` 点击下载后，NAS `kline-trainer-api-1` 日志完整记录 `GET /training-sets/meta?count=3`、`GET /training-set/{3,4,5}/download` 与 `POST /training-set/{3,4,5}/confirm?lease_id=fff3ef2e-24c3-4317-b2d4-ddb26e148736` 全部 `200 OK`；随后再次点击下载返回 `sets: []`（「完成 0 成功」），确认 3 组已全部消费 |
| **G3** | NAS PostgreSQL `training_sets` 3 行状态流转 | **通过** | 实查 NAS PG `training_sets`，`id = 3, 4, 5` 全部由 `unsent` 转为 **`status = sent`**（`reserved_at = 2026-12-03 08:21:39.925362+00`，`lease_expires_at = 2026-12-03 08:31:39.925362+00`） |
| **G4** | iPhone 打开真实 v2 训练组并渲染 K 线 | **通过（附真机 Bug #1 绕过说明）** | 下载完成后不重启直接点击「开始训练」触发下方真机 Bug #1；**冷重启 App 后**点击「开始训练」成功加载本地 v2 训练组、渲染多周期 K 线，并实测双图平移联动跟随 |

### 3.4 阶段 4 · P16 强制关闭暴露窗口与 NAS 终态

1. **P16 强制关闭实测**：
   - 在 `7200s` 窗口**尚未到期、看门狗仍在运行**的情况下执行 `expose.sh close`：耗时 `0m0.282s`，退出码 `0`，输出 **`CLOSE_OK`**，无 `LOCK_TIMEOUT`（现场验证 PR `#218` 修复生效）；
   - `tailscale serve status` 精确输出 **`No serve config`**；
   - `expose.sh status` 确认 **`No serve config`**、**`WATCHDOG_ABSENT`**、**`BOOT_GUARD_INSTALLED (/etc/cron.d/kline-trainer-boot-guard)`**；
   - 日志记录：`2026-12-03 16:35:17 CLOSE_CONFIRMED: No serve config（第 1 次尝试）`。
2. **NAS 收尾终态（按用户确认保持）**：
   - Tailscale Serve：已关闭（`No serve config`）；
   - `kline-trainer-api-1`：按用户确认保持运行，仅监听本机回环 `127.0.0.1:8010`；
   - `kline-trainer-db-1`：保持运行（healthy，`127.0.0.1:5433`），`training_sets` 3 行保留 `sent` 状态记录本次消费；
   - `scheduler` 与生成器 CLI：保持关闭（待轨道 B 路径语义统一后再另行评估）；
   - 开机兜底 `/etc/cron.d/kline-trainer-boot-guard`：保留；
   - 历史 v1 归档目录 `training-sets.v1-archive-*`：保留未动（仅作审计留档，不得用于恢复线上服务）。

---

## 四、真机验收暴露的问题与产品观察（待后续独立 PR 修复）

> ⚠️ 因轨道 D 严格隔离，本次验收未修改任何 `ios/**` 源码，以下定位仅作实证记录并移交后续独立 PR 跟进：

1. **真机 Bug #1（高优先）：下载完成后首页缓存快照未刷新，首次冷装必须重启 App 才能开始训练**
   - **真机现象**：冷装空缓存后在设置页下载 3 组成功，关闭设置页后首页「训练记录」为空（符合未完成局次的设计）且点击「开始训练」仍弹窗提示「暂无可用训练数据，请先在设置中下载离线缓存」；冷重启 App 后恢复正常可进入训练。
   - **代码定位**：
     - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift` (`L152–175`)：`startDownload()` 仅更新 `downloadStatus`，未通知 `AppRouter`；
     - `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift` (`L46–55`)：`settingsPopoverBinding` 关闭设置弹窗时仅将 `router.activeModal` 置 `nil`，未调用 `router.loadHome()` 刷新首页状态；
     - `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift` (`L107–115`)：`handlePrimaryAction()` 读取到未刷新的 `content.hasCachedSets == false`，拦截触发 `showEmptyCacheAlert = true`。
2. **真机 Bug #2（中优先）：日内小周期（`3m` / `15m` / `60m`）K 线纵轴按绝对价格 ±5% 扩展导致严重压扁**
   - **真机现象**：放大后观察 `3m`、`15m`、`60m` K 线实体与上下影线整体拉得很扁、接近一条平线。实查代码确认上下两图各自独立计算 Y 轴（并未共用同一 Y 轴，见 `ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder.swift` `L25–49` 与 `L358–363`）。
   - **代码定位**：
     - `ios/Contracts/Sources/KlineTrainerContracts/Geometry/Geometry.swift` (`L88–101`)：`PriceRange.calculate(from:)` 直接执行 `lo *= 0.95` 与 `hi *= 1.05`（按绝对股价上下各留 5%，总纵轴跨度强制 ≥ 10% 股价），而不是按可见区间振幅 `(hi - lo)` 留白；
     - 以本次真实包 `000001.SZ` 末 80 根 `3m` K 线实测数据为例，可见高低区间约为 `10.9292 ~ 11.0489`（振幅 ~`0.12` 元，约 `1.1%`），经 `0.95 / 1.05` 缩放后纵轴被拉宽到 `10.38 ~ 11.60`（跨度 `1.22` 元），真实 K 线被压缩在主图不足 10% 的高度内。
3. **真实数据产品观察 #3：高价股（`600519.SH`）与默认 10 万初始资金导致开局「买入 / 卖出」双灰**
   - **真机现象**：进入部分训练局后，「买入」与「卖出」按钮均为灰色不可点。
   - **代码定位**：
     - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift` (`L385–396`)：`buyEnabled` 要求 `flow.canBuySell()` 且 `TradeCalculator.maxBuyableShares(...) >= TradeCalculator.shareLotSize`（A 股最小交易单位 1 手 = **100 股**），`sellEnabled` 要求 `flow.canBuySell() && position.shares > 0`；
     - 本批 3 个真实训练组之一为贵州茅台 `600519.SH`（股价约 ¥1,373/股），1 手 100 股所需资金约 **¥13.73 万**，高于 App 默认初始资金 **¥100,000.00**。随机抽中该组时，开局既买不起 1 手又无持仓，因而买卖键同时置灰；抽中 `000001.SZ`（约 ¥11/股，1 手约 ¥1,100）时买入键可正常激活。建议后续产品迭代考虑支持按标的股价调整默认/可选初始资金或给出明确置灰原因提示。
   - **附加机制核实（双图平移联动对齐逻辑）**：
     - 真机观察到拖动一个周期面板时另一个周期同步平移，由 `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift` (`L804–821`, `propagateLinkage(fromLeader:)`) 配合 `ios/Contracts/Sources/KlineTrainerContracts/ChartEngine/PanLinkage.swift` (`L14–55`) 驱动，采用**「可视区最右侧 K 线覆盖结束时间戳（`coverageEnd`）对齐」**机制：取 `leader` 右缘 K 线的 `coverageEnd`，在 `follower` 中二分查找首个 `coverageEnd >= 目标时间戳` 的索引并换算钳位到 `[minOffset, maxOffset]`；当大周期左滑超出 `3m` 起始历史时，小周期安全停靠在自身最老边界 `maxOffset`。
