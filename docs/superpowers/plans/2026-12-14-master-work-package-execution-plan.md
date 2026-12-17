# K-Line Trainer · 全剩余任务细粒度拆包与实时并行实施总计划（V1.0 → V3.0）

> **For agentic workers:** 每个工作包（`WP-*`）设计为 **1 个独立会话 / 1 条独立分支与 Worktree / 1 个小而聚焦的 PR**，严格遵循 `writing-plans`、`workflow-routing`、`review-routing`、`engineering-quality` 与 `superpowers:executing-plans`（或 `subagent-driven-development`）推进，**绝不再把多个正交子系统打包成巨型单包**。

> **2026-12-17 基线刷新与路线锁定（路线 II · `WP-A7..A13`）：**
> - **最新基线：** `origin/main @ 9ce98b2ae6a1c7388448e657e34cd32801c79e6c`（`PR #298` `WP-A6` 已合入，Open PR = `0`，`CONTRACT_VERSION = "1.24"`，Catalyst 基线 `3069` 总测试 / `281` UIKit 测试）；参见 [PROJECT_STATUS.md](../../../PROJECT_STATUS.md)。
> - **已完成包：** 轨道 1 `WP-A1`–`WP-A6`（`PR #287, #289, #290, #291, #293, #296, #298`）与轨道 2 `WP-B1`–`WP-B5`（`PR #288, #292, #294, #295, #297`）均已合并，`WP-A12`/`WP-A13` 后端前置已完全解锁。
> - **锁定 P2 路线与边界：** 所有者已拍板采用 **路线 II（完整 `v1.0`）**，本轮 P2 自主开发仅覆盖 **`WP-A7` → `WP-A8` → `WP-A9` → `WP-A10` → `WP-A11` → `WP-A12` → `WP-A13`**（轨道 1 `ios/**` 严格串行，保持 `$0.00` 新增现金、独立对抗性 Review 与人工 PR Merge 门禁；`WP-C1..C6` 外部采购、`WP-L1..L2` 买云提审与 `v2.0+` 均在边界外）。
> *(下方保留 `2026-12-14` 原版拆包制定时基线与 `L2 Plan Review PASS` 历史记录作为溯源。)*

**Goal:** 将 [parallel-roadmap.md](../parallel-roadmap.md) 中尚待完成的全部 V1.0 → V3.0 任务拆分为粒度适中（单包约 400–1,000 行生产代码、或数据库迁移 `≤ 4` 张新表、预计 1–2 轮对抗性评审即可收敛 PASS）的可独立交付工作包（`WP-*`），给出一张低摩擦、可控并发的按波次（Wave）实时执行排期总表。

**Architecture:** 基于仓库已验证的 5 大物理热点（Catalyst 测试基线、SwiftPM 渲染域、PostgreSQL `0007+` 迁移与 M0.1 `CONTRACT_VERSION`、外部数据 `Schema v4` 边界、跨端独立目录）制定防冲突分轨协议：同一时间至多 **1 个轨道 1 (`ios/**`) PR** + **1 个轨道 2 (`backend/**`) PR** + **1 个轨道 3（外部数据选型/离线脚本）** 并行；云端资源采购与线上部署严格后置至上架前最后冲刺（`WP-L1/L2`）；移动端严守“零内置大模型”教育工具合规边界，桌面端（macOS `.dmg` 路线 C / Windows `.exe`）与海外 Web 端承接完整 AI 教练复盘。

**Tech Stack:** Swift 6 / SwiftUI / UIKit (`ios/Contracts` + `ios/KlineTrainer.xcodeproj`, iOS 17.6+ & Mac Catalyst), Python 3.11 / FastAPI / PostgreSQL 15.12 / Docker (`backend/`), TypeScript / Canvas / KLineChart / Tauri (v2.0+ Web & Windows).

**Spec / Authoritative Sources:**
- 全景需求真相文档：[parallel-roadmap.md](../parallel-roadmap.md)
- 形态与防偷窥皮肤原型：`docs/superpowers/mockups/2026-12-12-stealth-anti-peek-skins.html`（未入库本地原型）
- 数据库与契约版本规范：[m01-schema-versioning-contract.md](../../governance/m01-schema-versioning-contract.md)
- 轨道 2 在途高耦合拆包参考（只读 provenance）：`轨道B/docs/superpowers/state/wp-p0-3a-core-state.md`、`轨道B/docs/superpowers/specs/2026-12-13-wp-a-p0-3a-core-design.md`

---

## Global Constraints

1. **当前真实仓库基线**：`origin/main @ e82d4823`（`CONTRACT_VERSION = "1.20"`，PR #281–#286 已全部合入；`ipad` worktree 干净空闲；`轨道B` 当前停留在 `WP-A` 12 表大包 Spec Review R2，`CHANGES_REQUIRED`、**0 行已提交代码**）。
2. **平台兼容性硬线**：`IPHONEOS_DEPLOYMENT_TARGET = 17.6`（`ios/Contracts/Package.swift` `.iOS(.v17)`），严禁未加可用性守卫的 iOS 18+ API（必须同时兼容 2017 款 iPad Pro / iPadOS 17.7 与 iPad mini 7），`ios/Contracts/Sources/` 必须保持 **0 编译警告**（`.github/scripts/catalyst-gate.sh` 强制门禁）。
3. **既有交易与盲测不变量**：正常红绿盘模式下，盈亏金额与收益率不显示 `+`/`-` 号（红盈绿亏灰平）；进行中训练严格盲测防剧透（禁止泄露股票名称/代码/日期跨度）；`P0-S` **明确取消老板键、`H` 快捷键与顶栏双击急切**。
4. **合规与上架红线**：移动端（iPhone / iPad / 未来 Android）严守「纯历史图表模拟学习/教育工具」定位，**内置零大模型/BYOK 接口**，复盘采用纯数学规则引擎 + `.klreview.zip` 导出；macOS 走官网公证 `.dmg`（路线 C，复用 Catalyst 原生画线引擎），Windows 走官网 `.exe`，Web 部署在境外服务器，由桌面端/Web 端开放 AI 复盘教练 + BYOK/Ollama + 长期 Memory。
5. **成本与云部署时序**：开发阶段 `$0` 新增现金支出（仅本地 Docker / PostgreSQL 15.12 / 飞牛 NAS 联调）；云服务器/存储/域名采购与线上部署统一后置至上架前最后冲刺（`WP-L1`）；外部历史数据采购（`WP-C1`）需经所有者确认预算后执行。
6. **治理与交付标准**：每个 `WP-*` 必须在独立分支/Worktree 中开发，遵守 `workflow-routing`、`review-routing`（Spec/Plan/Pre-PR 独立评审）、`engineering-quality`，并在 PR 描述中提供**非程序员可执行中文验收清单**。

---

## Review Focus

1. **Catalyst 基线隐性碰撞风险（哪怕纯 Swift 算法包也不允许与另一条 iOS 包并行）**：任意 `ios/Contracts/Tests/**` 新增或修改测试都会变动 `.github/scripts/catalyst-total-baseline.txt` 与 `.github/scripts/catalyst-uikit-baseline.txt`。因此**轨道 1 内部同一时刻严格只跑 1 个 iOS PR**（包括 `WP-D1/D2/D3`、`WP-C2b`）。
2. **在途大包 `WP-A`（`轨道B` 工作区）的无损切分与切换**：`feat/wp-a-p0-3a-core` 尚无实现代码提交，但已经过 2 轮 L3 评审并收敛了 12 条后端安全共识（如 `users`-first 全局锁序、有界 `scrypt` 准入、Origin 钉死+HTTPS-before-redirect、A/B 水位协议、O(1) 计数配额）。切换为 **`WP-B1 → B2 → B3 → B4 → B5`** 时，不得继承未通过的旧评审结论，必须**将大包拆成 4 次增量迁移（`0008`~`0011`）+ 1 次运维加固**，并在 `WP-B1` 即锁定历史 `0007` 锚点 `9c6069c9`（防止后续 `P6b` 演进破坏 `0007` 演练）。
3. **M0.1 `CONTRACT_VERSION` Solution B（7 个精准文件名）与并行期隔离边界**：每次涉及 PG DDL 与 OpenAPI 变更的 `WP-B1..B4` 均按 M0.1 方案 B 递增 `CONTRACT_VERSION`（`"1.20"→"1.21"→"1.22"→"1.23"→"1.24"`），其在 `ios/Contracts/` 侧**严格仅修改 PR #284 已验证的 7 个文件**（且只改版本号字符串，不改业务逻辑与 Catalyst 基线）：
   - `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`（仅 `CONTRACT_VERSION` 常量行）
   - `ios/Contracts/Tests/KlineTrainerContractsTests/Drawing/CycleFibTimeRulerIntegrationTests.swift`
   - `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`
   - `ios/Contracts/Tests/KlineTrainerContractsTests/Render/RenderStateBuilderTests.swift`
   - `ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`
   - `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift`
   - `ios/Contracts/Tests/KlineTrainerPersistenceTests/PolylinePersistenceRoundtripTests.swift`
   **反向防撞铁律**：轨道 1（`WP-A1..A11`）在 `WP-B1..B4` 并行期间，不得修改 `CONTRACT_VERSION`；**所有新增模型枚举与单测（如 `CandleGlyphStyleTests.swift`、`StealthSkinTests.swift`、`DisplayTextSanitizerTests.swift`）一律建独立测试文件、并尽量把新枚举建独立 Swift 文件，避免与 `Models.swift` 第 7 行或 `ModelsTests.swift` / `RenderStateBuilderTests.swift` 的版本号断言相邻发生 merge 冲突**。
4. **`WP-A1`（形态）→ `WP-A2`（皮肤）→ `WP-A3`（脱敏与局内切换）隐藏耦合**：若 `WP-A1` 在新形态绘制中硬编码 `UIColor.red/green` 或写入与 `WP-A2` 冲突的存储键，会导致 `WP-A2` 返工。因此**强制锁定前置契约**：`WP-A1` 一切涨/跌/背景/边框色必须走 `UIChartPalette`；`WP-A2` 扩展 `AppPalette`/`UIChartPalette` 语义色阶并留出墨水屏线条区分标记；`WP-A3` 在前两者就位后统一叠加词典映射与局内弹窗。
5. **MVP 先行发版截断点（`v0.9 MVP`）vs 路线图锁定 `v1.0 完全体`**：为避免擅自改写 [parallel-roadmap.md](../parallel-roadmap.md) §3 决策 6 对 `v1.0` 的定义（含 `P1-1` 分时/VPVR 与 `P1-2` 仓位/条件单/竞价），Wave 6 后的分叉路线 I 明确命名为 **「路线 I · v0.9 MVP 先行公开版（先上架核心练盘+皮肤+多屏+云同步，后续再迭代 `WP-A7..A11` 升格为完整 `v1.0`）」**，而 **「路线 II · 完整 `v1.0` 上架版」** 则做完 `WP-A7..A11` 后统一发版；所有 `AppDBMigrations` 编号按实际执行合入顺序分配（跳包时仅需递增本地最大版本号）。

---

## 一、对当前正在跑的 `轨道B`（`WP-P0-3a-core`）的立即处置建议

我已核对历史 `轨道B` 工作区中的实时状态（`2026-12-14`）：
- **分支**：`feat/wp-a-p0-3a-core`（仅含 `docs/superpowers/specs/` 与 `state/`，**尚未开始写代码**）；
- **现状问题**：`WP-A` 原包一次性塞入了 **12 张新表 + 3 个序列 + 邮箱密码 + Refresh 族轮换 + Apple RS256 + 加密 Outbox 吊销 + A 路流 + B 路流 + 水位一致切面 + O(1) 配额 + CI 改造**，结果仅 Spec 阶段就触发了 **R1（16 条 findings）和 R2（11 条 findings）**，继续硬啃极难收敛。
- **执行处置（零浪费切换）**：
  1. **保留 `轨道B` 里这份 Spec 作为只读参考资产**（里面已被 L3 对抗性审出的锁序、`scrypt` 取消占坑、Origin 钉死、O(1) 配额、水位游标方案极其扎实，一字不废）；
  2. **立即拆成以下 5 个可独立 1–2 轮 PASS 的小包串行推进**：
     - **`WP-B1`**：纯邮箱注册/登录 + `scrypt` 有界池 + 复用 `P0-2` HS256 + Refresh 轮换/复用吊销 + 原子删号（**仅 `0008` 2 张表 `users`, `refresh_tokens`**）+ 本地 Compose 环境变量隔离；
     - **`WP-B2`**：Sign in with Apple RS256 验签/challenge/link + 加密 `apple_revocation_outbox` + `scheduler` worker（**仅 `0009` 3 张表 `user_identities`, `apple_auth_challenges`, `apple_revocation_outbox`**）；
     - **`WP-B3`**：跨设备同步 A 路已结算增量流 + 级联墓碑 + 拓扑分页拉取 + O(1) 字节/行数配额（**仅 `0010` 4 张表 `sync_training_epochs`, `sync_training_records`, `sync_trade_operations`, `sync_deleted_identities` + `sync_settled_seq`**）；
     - **`WP-B4`**：跨设备同步 B 路可变状态流 + 乐观锁 `409` + A/B 跨流一致切面水位（**仅 `0011` 3 张表 `sync_user_settings`, `sync_review_archives`, `sync_pending_states` + `sync_state_seq`**）；
     - **`WP-B5`**：生产/NAS 运维与部署加固（`docker-compose.prod.yml`、`DEPLOY_CLOUD.md`、NAS runbook、ops 守卫测试，正式解锁生产升级门禁）。

---

## 二、并行与冲突矩阵（5 大物理约束）

| 资源 / 文件热区 | 冲突本质 | 并发隔离铁律 |
|---|---|---|
| **1. `ios/**` 渲染域 + Catalyst 基线 (`catalyst-*-baseline.txt`)** | 任意 SwiftPM/UIKit 测试增删都会改写总测试计数；`TrainingView.swift` / `KLineView*.swift` 为共用枢纽 | **轨道 1 内部严格串行**：同一时刻全盘至多 **1 个修改 `ios/**` 的 PR** 在途（防止 Catalyst 测试基线计数与核心渲染/视图文件冲突） |
| **2. `backend/sql/` + `business_catalog_fingerprint.txt` + `M0.1 CONTRACT_VERSION`** | 迁移号（`0008..`）、5 类 DDL 联动快照与 `CONTRACT_VERSION` 全局单调递增 | **轨道 2 内部严格串行**：**仅纯 `backend/**` 轨道 2 PR 可与轨道 1 并行**；若轨道 2 PR 需联动修改 Solution B 的 7 个 `ios/**` 常量/断言文件，必须占用唯一的 `ios/**` 串行槽位并等待在途 iOS PR 合入（注：`WP-B1..B5` 均已合入，剩余 `WP-A7..A13` 严格在轨道 1 串行推进） |
| **3. 外部数据采购与纯后端脚本 (`WP-C1`, `WP-C2a`)** | `WP-C1` 无代码；`WP-C2a` 仅写 `backend/**` 离线生成脚本，不改 `ios/**`、Catalyst 基线或在线 API DDL | **轨道 3 `WP-C1`、`WP-C2a` 可在 Wave 1–3 与轨道 1/2 同步推进**；而带 iOS 读取占位与 `CONTRACT_VERSION` 联动的 **`WP-C2b`、`WP-C3`、`WP-C4`、`WP-C6` 必须排入轨道 1 串行槽位** |
| **4. 全新独立工程目录 (`web/`, `desktop-tauri/`, `android/`)** | 物理目录完全隔离 | 进入 v2.0/v3.0 后可与 `ios/`、`backend/` **3~4 轨同时并发** |
| **5. 人类与评审吞吐上限** | 每次开新会话需验收清单 + PR 合并，并行过多易积压或相互 rebase | **稳态推荐同时开 2 个编码会话（轨道 1 + 轨道 2）+ 1 个非代码线（轨道 3 采购）** |

---

## 三、全量细粒度工作包清单（1 Session = 1 PR）

### 🟦 轨道 1 · 苹果客户端（`ios/**`，内部严格串行，每包预计 1–2 轮收敛）

#### `WP-A1`: K 线 12 种多形态渲染引擎与全局设置（P0-S 第 1/3 拆）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Files**:
  - Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/CandleGlyphStyle.swift`、`ios/Contracts/Sources/KlineTrainerContracts/Render/CandleGlyphRenderer.swift`（含 Heikin-Ashi 视觉变换纯函数）、`ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsChartStyleView.swift`
  - Create Tests: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/CandleGlyphStyleTests.swift`（独立新建测试文件，不与 `WP-B*` 修改 `ModelsTests.swift` / `RenderStateBuilderTests.swift` 撞行）
  - Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`（仅 `AppSettings` 末尾兼容新增 `candleGlyphStyle`）、`MainChartLayout.swift`、`KLineRenderState.swift`、`KLineView+Candles.swift`、`SettingsRoute.swift`、`SettingsPanel.swift`
- **Interfaces**:
  - Consumes: `UIChartPalette`、`KLineCandle`、`CoordinateMapper`
  - Produces: `public enum CandleGlyphStyle`（6 传统 + 6 去特征：紧贴瀑布块/圆角胶囊/哑铃/椭圆气泡/柔光3D圆柱/阶梯曲线+开收色块）、`HeikinAshiTransform.candles(from:)`（**纯视觉渲染，严禁改写撮合价/十字星 OHLC 读数/画线锚点价**）
- **Explicit Non-Goals**: 不做 4 套主题皮肤切换（归 `WP-A2`）；不做文案脱敏与局内快捷菜单（归 `WP-A3`）；**不做老板键 / `H` 键**；不碰 `backend/` 或 `CONTRACT_VERSION`。
- **Verification**: 12 种形态几何与极端行情（一字板/平盘/单根/极小宽度）单测 + Heikin-Ashi 撮合隔离断言；`swift test` + `catalyst-gate.sh` PASS + 真机 12 形态逐一验收清单。

#### `WP-A2`: 4 套主题皮肤语义色阶全端覆盖（P0-S 第 2/3 拆）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-A1`
- **Files**:
  - Create Tests: `ios/Contracts/Tests/KlineTrainerContractsTests/Theme/StealthSkinTests.swift`（独立测试文件，避免修改 `RenderStateBuilderTests.swift` 版本号区块）
  - Modify: `ios/Contracts/Sources/KlineTrainerContracts/Theme/Theme.swift`（新增 `AppChartSkin`: `.normal` / `.biReport` / `.grafana` / `.inkPaper`，扩展完整语义 `AppPalette` / `UIChartPalette`）、`Models.swift`（`AppSettings.chartSkin`）、`RenderStateBuilder.swift`、`KLineView+AxisGrid.swift`、`KLineView+SubCharts.swift`、`KLineView+Crosshair.swift`、`KLineView+Markers.swift`、`TradeActionBar.swift`、`TradeBoxView.swift`、`TrainingView.swift`、`SettingsChartStyleView.swift`
- **Interfaces**:
  - Consumes: `WP-A1` `CandleGlyphStyle`（所有 12 形态着色通过 `UIChartPalette` 获取，含墨水屏纹理/虚线差异化标志）
  - Produces: `public enum AppChartSkin`、全局零红绿泄露校验函数 `AppPalette.palette(for:skin:)`
- **Explicit Non-Goals**: 不做「买入→增配 / 收益率→偏差率」文字术语替换和局内快速切换弹窗（归 `WP-A3`）。
- **Verification**: 单元测试逐一扫描 3 套隐身皮肤在主图、副图（含量能/MACD 柱）、十字星卡片、买卖按钮、收益数值的 RGB 通道，断言**零红绿泄露**；`swift test` + `catalyst-gate.sh` + 真机双屏/横竖屏/iPad 验收。

#### `WP-A3`: 两档文案脱敏与局内快捷外观菜单（P0-S 第 3/3 拆）
- **Workflow / Review Tier**: `W2 — Standard` / `L1/L2`
- **Prerequisites**: `WP-A2`
- **Files**:
  - Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/DisplayTextSanitizer.swift`、`ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingAppearanceQuickSheet.swift`
  - Create Tests: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/DisplayTextSanitizerTests.swift`（独立测试文件）
  - Modify: `Models.swift`（`CopySanitizationMode`: `.off`/`.colorsOnly`/`.neutralTerms`）、`SettingsChartStyleView.swift`、`TrainingTopBarContent.swift`、`TradeBoxContent.swift`、`TradeActionBar.swift`、`CrosshairSidebarContent.swift`、`TrainingView.swift`
- **Interfaces**:
  - Consumes: `WP-A1` `CandleGlyphStyle`、`WP-A2` `AppChartSkin`
  - Produces: `DisplayTextSanitizer.label(for:skin:mode:)`、局内一键切换当前形态/皮肤/脱敏档位弹窗（严格保视口偏移/缩放/画线草稿/盲测不丢失）
- **Explicit Non-Goals**: **无老板键、无 `H` 键、无顶栏双击**。
- **Verification**: 脱敏词典覆盖率单测 + 老配置缺省向后兼容解码 + 切换瞬间视口/画线零重置测试 + 真机验收。

#### `WP-A4`: 多周期跨屏联动十字光标 · 方案 A（`P0-X`）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-A3`（与皮肤协同工作）
- **Files**:
  - Create: `ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairSyncCoordinator.swift`
  - Modify: `CrosshairLayout.swift`、`KLineRenderState.swift`、`KLineView+Crosshair.swift`、`ChartContainerView.swift`、`TrainingEngine.swift`、`TrainingView.swift`
- **Interfaces**:
  - Consumes: 各面板 `PanelId`、`KLineCandle.datetime`、`currentTick`
  - Produces: 跨面板广播状态 `SyncedCrosshairState(sourcePanel:targetTimestamp:rangeStart:rangeEnd:)`。规则：**小→大**落入涵盖大周期 K 线；**大→小**落入涵盖范围内**最后一根已披露 K 线（收盘对齐，`<= currentTick` 严防未来泄露）** + 淡色纵向区间高亮带；其余屏各自对齐对应 K 线中心画**贯穿主图+全部副图**竖线并更新图例/OHLC；目标在可视区外时自动温和滚入。
- **Explicit Non-Goals**: 不强行平移副屏做 X 像素硬对齐（已锁定文华/TV 标准方案 A）；不做多宫格布局（归 `WP-A5`）。
- **Verification**: 时间对齐边界单测（午盘休市/首尾 K 线/零未来泄露/跨日周月/视口自动滚入）+ 竖屏双屏 & 横屏左右双屏 Catalyst + 真机验收。

#### `WP-A5`: iPad 多宫格 `1×1~3×3` 布局内核、红框活跃格与动态副图（`D2b-1`）
- **Workflow / Review Tier**: `W3 — Full` / `L2 — Deep`
- **Prerequisites**: `WP-A4`
- **Files**:
  - Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/MultiGridLayoutConfig.swift`
  - Modify: `Models.swift`（`PaneDisplayMode` / 多格阵配置向后兼容迁移）、`SubChartCapacityPolicy.swift`、`SettingsPeriodPaneView.swift`、`TrainingPeriodQuickSheet.swift`、`TrainingEngine.swift`、`TrainingView.swift`
- **Interfaces**:
  - Produces: iPad 横/竖屏独立可选网格（`1×1 / 1×2 / 2×1 / 2×2 / 2×3 / 3×2 / 3×3`）、活跃格红框（含仅对红框格下单规则）与按单格高度自适应降级副图上限。
- **Explicit Non-Goals**: 暂不做单格点击临时放大还原切换与多格画线/性能批优化（归 `WP-A6`）；严禁做 `2×4`/`3×4`。
- **Verification**: 网格布局纯几何单测（含 Split View + 2017 iPad Pro 尺寸）+ 副图降级单测 + iPadOS 17.6 编译通过。

#### `WP-A6`: iPad 多宫格单格放大/还原、跨格画线与 9 屏性能优化（`D2b-2`）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-A5`
- **Files**:
  - Modify: `ChartContainerView.swift`、`KLineView.swift`、`DrawingEditRouter.swift`、`CrosshairSyncCoordinator.swift`、`TrainingView.swift`
- **Interfaces**:
  - Consumes: `WP-A4`、`WP-A5`
  - Produces: 任意格点顶条一键放大 `1×1` 并还原网格、9 格同屏联动十字光标与画线焦点隔离、按需脏矩形重绘优化（保障 2017 款 iPad Pro / iPadOS 17.7 流畅度）。
- **Explicit Non-Goals**: 不引入分时图或新交易类型（归 `WP-A7+`）。
- **Verification**: 9 格并发渲染帧耗时自测 + Catalyst UIKit 护盾/放大镜单测 + iPad mini 7 & 2017 iPad Pro 真机流畅度验收。

> **🏁 分叉检查点（Wave 6 起可自主选路线，不改写 [parallel-roadmap.md](../parallel-roadmap.md) 既定 `v1.0` 口径）：**
> 完成 `WP-A6` 后，只要后端已完成对应前提（`WP-B1/B2` 解锁 `WP-A12`、`WP-B4` 解锁 `WP-A13`、`WP-B5` 仅门控上云部署 `WP-L1`），**你可以二选一**：
> - **路线 I · 极速 `v0.9 MVP` 先行公开版**：直接跳去 **`WP-A12` → `WP-A13` → `WP-L1` → `WP-L2`** 先推出核心练盘+皮肤+多屏+云同步公开版（标注为 `v0.9 MVP`）；随后按计划补齐 `WP-A7..A11` 作为 **升格 `v1.0` 完全体** 的正式迭代更新；
> - **路线 II · 完整 `v1.0` 上架版**：按顺序做完下面的 `WP-A7..A11` 后再合流 **`WP-A12 → WP-A13 → WP-L1 → WP-L2`** 一次发出完全体 `v1.0`。
> *(注：`AppDBMigrations` 本地编号如 `0013` / `0014` 按实际合入次序递增分配；若先走路线 I，则同步表占 `0013`，条件单后续占 `0014`。)*

#### `WP-A7`: 当日分时图与五日分时（`P1-1a`，复用现有 v3 `1m` 数据）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-A6`
- **Files**: `IntradayRenderBuilder.swift` (New)、`KLineView+Intraday.swift` (New)、`MainChartLayout.swift`、`TrainingEngine.swift`、`PeriodPaneConfig`
- **Non-Goals**: 不做右侧筹码（归 `WP-A8`）；不改 backend v3 包格式。
- **Verification**: 均价线 VWAP 与昨收 0% 涨跌幅对齐单测 + 严格 `<= currentTick` 零泄露单测 + 真机视觉对比。

#### `WP-A8`: VPVR 右侧成交量价格分布筹码峰（`P1-1b`，复用现有 v3 数据）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-A7`（或可独立插在 `WP-A6` 后）
- **Files**: `VpvrCalculator.swift` (New)、`KLineView+VPVR.swift` (New)、`SubChartCapacityPolicy`/`SettingsChartIndicatorsView`
- **Non-Goals**: 不做换手率衰减式真实历史筹码（该能力归 v2.0 `WP-C4` 消费 `Schema v4`）。
- **Verification**: POC 峰值、VA70 价值区间纯计算单测 + 多皮肤配色兼容测试。

#### `WP-A9`: 自定义仓位快捷档（比例 / 金额 / 股数，`P1-2a`）
- **Workflow / Review Tier**: `W2 — Standard` / `L1/L2`
- **Prerequisites**: `WP-A6`（或 `WP-A8`）
- **Files**: `TradePositionPreset.swift` (New)、`TradeBoxView.swift`、`TradeBoxContent.swift`、`SettingsPanel`、`SettingsStore`
- **Non-Goals**: 不做条件单、止盈止损或集合竞价（归 `WP-A10`/`WP-A11`）。
- **Verification**: A 股 100 股整手截断、印花税/佣金边界、预设持久化单测 + 真机验收。

#### `WP-A10`: 条件单 & 止盈止损（TP/SL）与 `1m` 高低价撮合（`P1-2b`）
- **Workflow / Review Tier**: `W3 — Full` / `L3 — Flagship`（涉及资金撮合与不可逆复盘账本精确度）
- **Prerequisites**: `WP-A9`
- **Files**: `ConditionalOrder.swift` (New)、`ConditionalOrderMatcher.swift` (New)、`TrainingEngine.swift`、`TradeActionBar.swift`、`KLineView+Markers.swift`、`AppDBMigrations+0013.swift` (New, 按需记单条件单)
- **Explicit Non-Goals**: 不做开/收盘集合竞价（归 `WP-A11`）；不做做空/保证金（归 v3.0 `WP-E2`）。
- **Verification**: `1m` 步进高低价触发优先级、部分成交、撤单/改单、涨跌停/停牌拦截、严禁使用未披露未来 bar 的严格 TDD 单元测试（L3 级审）。

#### `WP-A11`: 开/收盘集合竞价轻量挂单（`P1-2c`）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-A10`
- **Files**: `CallAuctionOrderMatcher.swift` (New)、`TrainingEngine.swift`、`TradeBoxView.swift`
- **Explicit Non-Goals**: 不采购 L2 盘口逐笔数据；严格以真实 `open` / `close` + 滑点/涨跌停约束撮合。
- **Verification**: 开盘涨停/跌停封死不成交、正常按开/收盘价撮合单测 + 真机验收。

#### `WP-A12`: iOS 认证 UI、Keychain 会话、一键删号、`PR11-R1` 与缓存包轻量防扒（`P0-3b-1`）
- **Workflow / Review Tier**: `W3 — Full` / `L3 — Flagship`
- **Prerequisites**: `WP-B1` & `WP-B2` 已合入 `main`（**无需等待 `WP-B5` 运维包即可在轨道 1 顺位开做**）
- **Files**:
  - Create: `ios/Contracts/Sources/KlineTrainerPersistence/AuthSessionStore.swift`、`LocalZipObfuscator.swift`、`ios/Contracts/Sources/KlineTrainerContracts/UI/AccountAuthView.swift`
  - Modify: `DefaultAPIClient.swift`、`BackendURLConfig.swift`、`ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift` & `Info.plist` / `xcconfig`（**正式关闭遗留 `PR11-R1`**）、`SettingsPanel.swift`
- **Interfaces**:
  - Consumes: `WP-B1`/`WP-B2` OpenAPI `/auth/*` 端点（含 Sign in with Apple、`DELETE /auth/account`）
  - Produces: `AuthSessionStore`（自动 Bearer 注入、Refresh 轮换并发单飞锁 single-flight、登出/删号清零本地私有状态）
- **Explicit Non-Goals**: **暂不实现跨设备对局数据拉取/推送状态机**（归 `WP-A13`）；保留「先离线本地试玩再登录」体验，防止未登录卡死。
- **Verification**: Mock HTTP 全链路并发刷新/401 自动登出/一键删号本地清空/`PR11-R1` Release 构建无 `.local` 占位断言测试 + 真机 Sign in with Apple 登录测试。

#### `WP-A13`: iOS 双路离线同步引擎与跨设备静默续训（`P0-3b-2`）
- **Workflow / Review Tier**: `W3 — Full` / `L3 — Flagship`
- **Prerequisites**: `WP-A12` & `WP-B4` 已合入 `main`（不阻塞于 `WP-B5`）
- **Files**:
  - Create: `ios/Contracts/Sources/KlineTrainerPersistence/Sync/CloudSyncCoordinator.swift`、`PendingTrainingSetHydrator.swift`、`SyncOutboxRepository.swift`
  - Modify: 按实际合入顺序新增 `AppDBMigrations+0013.swift` 或 `+0014.swift`（本地同步游标与 outbox 表）、`AppContainer.swift`、`TrainingSessionLifecycle.swift`、`HomeView.swift`、`SettingsPanel.swift`
- **Interfaces**:
  - Consumes: `WP-B3`/`WP-B4` `/sync/settled/*` 与 `/sync/state/*`、`WP-A12` `AuthSessionStore`
  - Produces: 严格 **A-then-B 拉取顺序**、单一游标提交门槛（`M5`：仅本地事务成功后推进游标）、`409 Conflict` 明确分支处理与冲突提示、换设备点击「继续训练」自动按 `training_set_filename` 静默回拉同训练包。
- **Explicit Non-Goals**: 不在移动端做 AI 复盘面板（归桌面端）。
- **Verification**: 断网重连、并发写入 `409`、换机静默下载恢复对局与画线、A-then-B 事务回滚单测（L3 级审）。

---

### 🟩 轨道 2 · 云端后端账号、同步与运维（`backend/**`，内部严格串行，可与轨道 1 并发）

> ⚠️ **统一前提与 DDL 连带快照清单（继承自 `WP-P0-3a-core` 与 M0.1 契约，适用于所有 `WP-B1..B4` 及后续带库迁移的 `WP-C5`）**：
> 1. **零花费本地验证**：`WP-B1..B4` 均在**本地 Docker + PostgreSQL 15.12** 跑通，`0` 现金支出；保留 `AUTH_MODE=legacy_compat` 向下兼容现有未登录 NAS App。
> 2. **固定 DDL 连带快照清单（每次新增数据库迁移 PR 必同步）**：
>    - `backend/sql/schema.sql` & `backend/sql/pilot_init.sh`；
>    - `backend/qmt_pilot_db.py`（`CANONICAL_BUSINESS_CATALOG_SHA256` + `CONTRACT_VERSION`）& `backend/tests/fixtures/business_catalog_fingerprint.txt`（三方对齐，由 `test_qmt_pilot_db.py` 强制校核）+ `backend/publish_manifest.py`；
>    - `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`（HEAD 列/约束/序列数 + `schema.sql md5` 同步，由 `test_schema.py` 强制校核）；
>    - `.github/workflows/schema-smoke.yml`（更新新表数量断言 + 新增该次迁移 `rehearse.sh` 演练步；同时每条历史迁移演练的 post-check P6b 一律钉死在**该次迁移合入 `main` 时的历史 commit SHA**，首步在 `WP-B1` 把 `0007` 锚定到 `9c6069c9`，绝不跟随移动中的 HEAD）；
>    - M0.1 方案 B：更新 `docs/governance/m01-schema-versioning-contract.md`、`kline_trainer_modules_v1.4.md`、`backend/tests/test_frozen_contract_texts.py`、`test_publish_bundle.py`，并在 `ios/Contracts/` **仅更新 Review Focus §3 列出的 7 个 Solution B 文件中的 `CONTRACT_VERSION` 字符串**（绝不碰任何 iOS 业务逻辑或 Catalyst 基线）；
>    - **运维重置提醒**：每次 `CONTRACT_VERSION` 递增后，QMT Pilot Gate-1 会 fail-closed 拒绝旧版本本地/试运行 Pilot 库（重建测试 Pilot 库需执行 `--reset` 刷新 `pilot_meta.contract_version`，绝不盲目在未跑完 `WP-B5` 前升级现网 NAS 生产库）。

#### `WP-B1`: 邮箱基础账号、有界 `scrypt`、Refresh 族轮换与本地原子删号（P0-3a 第 1/5 拆）
- **Workflow / Review Tier**: `W3 — Full` / `L3 — Flagship`
- **Prerequisites**: 无（基于当前 `origin/main @ e82d4823`，**建议立刻替换 `轨道B` 中的大包并启动**）
- **Files**:
  - Create: `backend/sql/migrations/0008_auth_core/`（`forward.sql`, `rollback.sql`, `rehearse.sh`, `README.md`）、`backend/app/scrypt_pool.py`、`backend/app/auth_routes.py`、`backend/app/auth_repo.py`
  - Modify: 上述固定「DDL 连带快照清单」全部文件（`CONTRACT_VERSION` `"1.20"→"1.21"`）、`backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh`（将 post-0007 校验锚定至 `9c6069c9`）、`.github/workflows/schema-smoke.yml`（将 `0007` 演练内**全部两处** post-0007 P6b 比较点均锚定至 `9c6069c9` 并逐一核对，新增 `0008` 演练及新表断言 + `fetch-depth: 0`）、`backend/app/auth.py`、`config.py`、`routes.py`、`main.py`（含 `/auth/*` 64 KiB 请求体 ASGI 截断）、`backend/openapi.yaml`、`backend/docker-compose.yml`（解除 `db` 全量 `.env` 注入，按需透传 JWT 配置）、`.env.example`
- **DB Footprint（仅 2 张新表 + 0 序列）**: `public.users`（先含核心身份列与 `status`）、`public.refresh_tokens`（SHA-256 哈希、整族绝对有效期、复用优先即吊销整族）。
- **Explicit Non-Goals**: **暂不做 Sign in with Apple / JWKS / `apple_revocation_outbox`**（归 `WP-B2`）；**暂不做 `sync_*` 同步表与同步端点**（归 `WP-B3/B4`）；**严禁改 `docker-compose.prod.yml` / `DEPLOY_CLOUD.md` / `2026-08-24-qmt-nas-deployment.md` / `0007/README.md`**（归 `WP-B5`）。
- **Verification**: `scrypt` 并发满槽 `503 Retry-After: 1` & 取消不泄槽单测、Refresh 复用整族吊销先于过期测试、原子 `DELETE /auth/account`（与 `/training-sets/meta` / `confirm` 在 `users`-first 锁序下并发无 `40P01`）+ `0008/rehearse.sh` + `0007/rehearse.sh` + 全量 `pytest`。

#### `WP-B2`: Sign in with Apple RS256 验签、一次性防重放 Challenge 与加密吊销 Outbox（P0-3a 第 2/5 拆）
- **Workflow / Review Tier**: `W3 — Full` / `L3 — Flagship`
- **Prerequisites**: `WP-B1`
- **Files**:
  - Create: `backend/sql/migrations/0009_apple_auth_and_outbox/`（含 `rehearse.sh`）、`backend/app/apple_auth.py`、`backend/app/apple_revoker.py`、`backend/app/outbox_crypto.py`
  - Modify: `backend/requirements*.txt`（锁定 `cryptography` 精确版本）+ `test_requirements_api.py`、上述固定「DDL 连带快照清单」全部文件（`CONTRACT_VERSION` `"1.21"→"1.22"`）、`.github/workflows/schema-smoke.yml`（将 `0008` post-check 锚定至 `WP-B1` 合入 `main` 时的实际 commit SHA，并新增 `0009` 演练与表数断言）、`auth_routes.py`、`scheduler_main.py`（挂载 Apple outbox 重试 worker）、`openapi.yaml`
- **DB Footprint（仅 3 张新表 + 1 属主序列）**: `public.user_identities`（带 `user_identities_id_seq`）、`public.apple_auth_challenges`（一次性服务端 `nonce`）、`public.apple_revocation_outbox`（HKDF+AES-256-GCM 密文、`pending_retry` 持久化后台重试、`202` 语义）。
- **Explicit Non-Goals**: 不做 `sync_*` 表；不碰 `docker-compose.prod.yml` / `DEPLOY_CLOUD.md`（归 `WP-B5`）。
- **Verification**: 本地自签 TLS HTTPS 服务端测试（Origin 钉死、HTTPS-before-redirect 拦截明文跳转、隐藏邮箱重登绑定、`nonce` 重放拒绝、删号 + Outbox 重试成功）+ `0009/rehearse.sh` + 全量 `pytest`。

#### `WP-B3`: 跨设备同步 A 路（已结算不可变流 + 级联墓碑 + O(1) 配额，P0-3a 第 3/5 拆）
- **Workflow / Review Tier**: `W3 — Full` / `L3 — Flagship`
- **Prerequisites**: `WP-B2`
- **Files**:
  - Create: `backend/sql/migrations/0010_sync_settled_stream/`（含 `rehearse.sh`）、`backend/app/sync_settled_repo.py`、`backend/app/sync_routes.py`、`backend/tests/fixtures/sync_settled_v1.json`
  - Modify: 上述固定「DDL 连带快照清单」全部文件（`CONTRACT_VERSION` `"1.22"→"1.23"`）、`.github/workflows/schema-smoke.yml`（将 `0009` post-check 锚定至 `WP-B2` 合入 `main` 时的实际 commit SHA，并新增 `0010` 演练与表数断言；`backend/sql/schema.sql` 为 `users` 补 A 路 O(1) 计数列与 `settled_seq_watermark`）、`main.py`（扩展 `/sync/*` 2 MiB 请求体流式截断）、`openapi.yaml`
- **DB Footprint（4 张新表 + 1 独立 `CREATE SEQUENCE`）**:
  - 独立序列：`public.sync_settled_seq`（`CREATE SEQUENCE`）
  - 4 张业务表：`sync_training_epochs`、`sync_training_records`、`sync_trade_operations`、`sync_deleted_identities`（防止级联删子行后旧 ID 复用）
- **Explicit Non-Goals**: 不做 B 路可变状态流与 `sync_user_settings`/`review_archives`/`pending_states`（归 `WP-B4`）。
- **Verification**: 严格落地 `WP-A` R2 已核验的核心不变量测试集——① 拓扑顺序分段拉取（`epochs -> records -> ops`）、② `base_epoch_version` 严格 CAS 禁 `archived -> active`、③ UUID 幂等重推 + 级联删子行后写入 `sync_deleted_identities` 拒收复用 ID (`409`)、④ 跨维 O(1) 字节+活跃/物理(`10×`)行数配额（零租户全表扫描）、⑤ `/sync/*` 2 MiB Content-Length 与 chunked 流式截断 (`413`) + `0010/rehearse.sh` + Docker PG 15.12 并发集成。

#### `WP-B4`: 跨设备同步 B 路（可变状态、画线载体、乐观锁 `409` 与 A/B 一致水位，P0-3a 第 4/5 拆）
- **Workflow / Review Tier**: `W3 — Full` / `L3 — Flagship`
- **Prerequisites**: `WP-B3`
- **Files**:
  - Create: `backend/sql/migrations/0011_sync_state_stream/`（含 `rehearse.sh`）、`backend/app/sync_state_repo.py`、`backend/tests/fixtures/sync_state_v1.json`
  - Modify: 上述固定「DDL 连带快照清单」全部文件（`CONTRACT_VERSION` `"1.23"→"1.24"`）、`.github/workflows/schema-smoke.yml`（将 `0010` post-check 锚定至 `WP-B3` 合入 `main` 时的实际 commit SHA，并新增 `0011` 演练与表数断言；`schema.sql` 为 `users` 补 B 路配额与 `state_seq_watermark`）、`sync_settled_repo.py`（级联删盘同步清理 B 路存档与 `sync_pending_states` 全部 3 列）、`sync_routes.py`、`openapi.yaml`（正式收敛 `1.6`）
- **DB Footprint & 画线载体说明（3 张新表 + 1 独立 `CREATE SEQUENCE`）**:
  - 独立序列：`public.sync_state_seq`（`CREATE SEQUENCE`）
  - 3 张业务表：`sync_user_settings`、`sync_review_archives`（承载已结束对局 `ReviewArchiveWrapper` 中的 `working_drawings` / `saved_drawings` / `hiddenIds` 画线数据）、`sync_pending_states`（承载进行中对局/复盘的画线草稿与即时画线 `payload` + `training_set_filename` / `training_set_schema_version`）
- **Explicit Non-Goals**: 不改生产运维文件（归 `WP-B5`）；不写客户端同步代码（归 `WP-A13`）。
- **Verification**: A/B 跨流一致切面水位协议（`at_settled_seq`, `max_state_seq`, `409 snapshot_expired`）、并发写入 `409` 返回最新快照、级联清盘全部 3 可空列清零单测 + `0011/rehearse.sh` + 全量 `pytest`。

#### `WP-B5`: 生产容器出网隔离、云/NAS 运维手册与 ops 守卫门禁加固（P0-3a 第 5/5 拆，原 `WP-B`）
- **Workflow / Review Tier**: `W2 — Standard` / `L3 — Flagship`
- **Prerequisites**: `WP-B4`
- **Files**:
  - Modify: `backend/docker-compose.prod.yml`（Apple 出站网络边界与加密密钥分离）、`backend/DEPLOY_CLOUD.md`、`docs/runbooks/2026-08-24-qmt-nas-deployment.md`、`backend/tests/test_compose_deployment.py`、`backend/tests/test_deployment_source_texts.py`
- **Interfaces**: 正式关闭 `SD-R8-OPEN-Major-M1`，签发“生产 NAS / Cloud 升级与切流许可”。
- **Explicit Non-Goals**: 仅改配置模板与文档测试，**先不购买云服务器**（购买在 `WP-L1`）。
- **Verification**: `docker compose -f docker-compose.prod.yml config` 静态校验 + ops 守卫测试全绿 + 中文生产部署前检查清单。

---

### 🟨 轨道 3 · 外部数据采购、v4 契约与定向战法训练

#### `WP-C1`: 外部全 A 股历史数据采购与本地完整性验收（非代码 · 随时可开）
- **Workflow / Review Tier**: 人工/数据验收（不修改仓库代码）
- **Scope**: 采购全 A 股（含退市股）5–10 年**不复权 `1m` + 日线 + 每日复权因子 + 每日换手率 + 中文名映射表**，到本地飞牛 NAS 验算停牌/除权除息/缺失率。
- **Non-Goals**: 不买 L2 逐笔 Tick。

#### `WP-C2a`: 外部数据纯后端适配器、`Schema v4` 产包脚本与清理 `import_csv.py` 2A（`P1-3a` · 轨道 3 可并行）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-C1`
- **Files**: Create `backend/external_ingest.py`、`backend/sql/training_set_schema_v4.sql`、`backend/tests/test_external_v4_ingest.py`；Modify `generate_training_sets.py`、`training_set_validate.py`、`backend/import_csv.py`（顺手收口 `2A` 特殊名称边界）。
- **Explicit Non-Goals**: **严禁修改 `ios/**`、`Models.swift`、`CONTRACT_VERSION` 或 Catalyst 基线**（iOS 读取占位与契约联动拆入轨道 1 串行包 `WP-C2b`），从而保证 `WP-C2a` 在 Wave 2+ 可与轨道 1 `WP-A2..A6` 安全并行；不破坏既有 v2/v3 产包格式。

#### `WP-C2b`: `Schema v4` 客户端 Reader 基础适配 & M0.1 v4 契约联动（排入轨道 1 串行槽位）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-C2a` + 轨道 1 前置槽位空闲
- **Files**: Modify `ios/Contracts/Sources/KlineTrainerPersistence/DefaultTrainingSetReader.swift`、`DefaultTrainingSetDataVerifier.swift`、M0.1 训练组 SQLite `SCHEMA_VERSION` 双/多代兼容与跨端 v4 夹具校验、同步 Catalyst 基线。
- **Non-Goals**: 不做前/后/不复权切换 UI 或 CYQ 渲染（分别归 `WP-C3`、`WP-C4`）。

#### `WP-C3`: 客户端 `Schema v4` 前复权 / 后复权 / 不复权自由切换与画线等比缩放（`P1-3b`）
- **Workflow / Review Tier**: `W3 — Full` / `L2 — Deep`
- **Prerequisites**: `WP-C2b`（在轨道 1 队列串行）
- **Files**: `AdjustFactorTransformer.swift` (New)、`DefaultTrainingSetReader.swift`、`TrainingEngine.swift`、`DrawingObject` 等比坐标映射、`SettingsPanel`。
- **Verification**: 前/后/不复权切换后真实成交盈亏不变、画线位置严格跟随除权缺口缩放单测。

#### `WP-C4`: 换手率衰减式经典侧边 CYQ 筹码分布（`P1-3c`）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-C3`（消耗 v4 每日换手率）
- **Files**: `CyqCalculator.swift` (New)、`KLineView+CYQ.swift` (New)、皮肤适配配色。

#### `WP-C5`: 离线全市场战法形态打标 & 后端筛选抽题 API（`P1-4a`）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-C2a` & `WP-B1`（若涉及后端 DB migration `0012`，须等 `WP-B5` 合入后接续后端迁移单列，并同步上述「DDL 连带快照清单」与 `.github/workflows/schema-smoke.yml`）
- **Files**: `backend/strategy_tagger.py` (New)、`backend/sql/migrations/0012_strategy_tags/`（含 `rehearse.sh`）+ 固定 DDL 连带快照清单 + `.github/workflows/schema-smoke.yml`、`routes.py`、`openapi.yaml`。

#### `WP-C6`: 客户端定向自定义训练 UI（`P1-4b`）
- **Workflow / Review Tier**: `W2 — Standard` / `L2 — Deep`
- **Prerequisites**: `WP-C5` & `WP-A12`
- **Files**: `CustomTrainingView.swift` (New)、`HomeView.swift`、`DefaultAPIClient.swift`（支持指定代码/名称、战法标签、日期跨度、初始资金、周期；严格保留历史盲测边界提示）。

---

### 🚀 阶段收敛 · 上架前最后冲刺（仅在计划内前后端全部本地测通后启动）

#### `WP-L1`: 云服务器/对象存储采购、一键部署联调 & Wave 3 `formal-closure`（`P0-4a`）
- **Prerequisites**: 轨道 1（走 **路线 I · `v0.9 MVP`** 则需完成至 `WP-A6 + WP-A12 + WP-A13`；走 **路线 II · 完整 `v1.0`** 则需完成至 `WP-A11 + WP-A12 + WP-A13`）+ **`WP-B5` 运维与部署加固**
- **Files**: Release `.env` / `xcconfig` 线上域名注入验证、`docs/acceptance/2026-06-14-wave3-runtime-matrix.md`、`docs/governance/2026-06-14-wave3-completion.md` 实测关闭（全量通过 20 GB 训练包上传云端对象存储并预签名直下实测）。
- **Authorization**: 需所有者显式批准云主机/存储/域名采购预算。

#### `WP-L2`: UI 终检、教育工具合规备案与 App Store 提审（`P0-4b`）
- **Prerequisites**: `WP-L1`
- **Scope**: 启动页/引导页/图标/iPhone+iPad 截图、大陆 App ICP 备案（「纯历史图表模拟学习工具」定位 + 非投资建议声明 + 一键删号验证）、TestFlight 外部验证、App Store 提审（路线 I 标记为 `v0.9 MVP`，路线 II 标记为 `v1.0`）。

---

### 🟣 v2.0 进阶阶段 · 分层智能复盘、自定义公式、macOS 路线 C & 海外 Web

| WP ID | 模块名称 | 核心范围与物理边界 | 前置依赖 | 级别 |
|---|---|---|---|---|
| **`WP-D1`** | 移动端纯数学规则复盘诊断引擎 | 本地统计追高率/扛单比/止损纪律/盈亏归因诊断卡，**0 大模型调用**（若先做基础版仅统计普通买卖；待 `WP-A10` 到位后补全条件单/止损触发纪律项） | `WP-A6`（基础版）或 `WP-A10`（含 TP/SL 纪律） | `W2 / L2` |
| **`WP-D2`** | 标准复盘导出包 `.klreview.zip` 生成器 | `成交 CSV` + `candleIndex→timestamp` 化画线坐标 JSON + 画线自然语言语义翻译 MD + 关键帧带画线截图 PNG（完美复用用户自有 Kimi/DeepSeek 订阅） | `WP-D1` | `W2 / L2` |
| **`WP-D3`** | 安全表达式自定义指标纯算法内核 | 仅 `Foundation`：`MA/EMA/REF/HHV/LLV/CROSS/STD/IF` 词法/语法分析与无循环安全求值沙箱（注意：因触及 `ios/Contracts/Tests`，仍按轨道 1 串行槽位排期） | 仅需轨道 1 串行槽位 | `W2 / L2` |
| **`WP-D4`** | 自定义指标公式编辑器 UI 与主副图挂载 | 公式管理页、参数预览、报错提示与主/副图动态渲染接入 | `WP-D3` | `W2 / L2` |
| **`WP-D5`** | macOS 桌面端（路线 C 基础打磨 + `.dmg` 公证分发） | 复用 Mac Catalyst 全部原生渲染/画线/皮肤、多窗口、滚轮缩放、菜单栏快捷键与官网 Apple Notarization `.dmg` 打包 | `WP-A6`（`D2b` 就绪后随时可开） | `W2 / L2` |
| **`WP-D6`** | macOS AI 复盘教练侧边栏 + 长期 Memory + BYOK | 右侧 AI 对话面板、消费 `.klreview.zip` / `WP-A13` 云同步对局、OpenAI 兼容 BYOK（DeepSeek/Kimi/本地 Ollama）+ 跨局交易员 Memory | `WP-D5` + `WP-D2` | `W3 / L2` |
| **`WP-D7a`** | 海外 Web 端 1/3 · K 线与画线还原核心 (`web/`) | 独立 `web/` TS 工程，采用 `KLineChart` + 自研画线/Marker/分时还原渲染消费 `.klreview.zip` | `WP-D2` + `WP-B4` | `W2 / L2` |
| **`WP-D7b`** | 海外 Web 端 2/3 · 云账号同步与 AI 复盘教练面板 | 对接 `WP-B1..B4` 登录与同步 API + AI 复盘侧边栏 + BYOK（部署境外） | `WP-D7a` | `W3 / L2` |
| **`WP-D7c`** | 海外 Web 端 3/3 · 完整网页模拟交易交互 | 在 Web 端补齐步进模拟训练、下单与历史复盘联动 | `WP-D7b` | `W3 / L2` |

---

### 🟠 v3.0 远期蓝图 · 多市场扩展 & 全终端（P3）

| WP ID | 模块名称 | 核心范围与进入条件 | 前置依赖 | 级别 |
|---|---|---|---|---|
| **`WP-E1`** | 多市场规则配置层 & 分市场/分币种独立资金账本 | 币种/最小跳动/合约乘数/动态手数/`T+0` 配置抽象 + 隔离账本（在 `WP-A11` 之后统一重构，绝不破坏既有 A 股账本） | `WP-A11` | `W3 / L3` |
| **`WP-E2`** | 双向做空 + 保证金/强平爆仓引擎 + 跨时区交易日历 | 做空开平、维持保证金率、逐 `1m` 强平检测、夜盘归次交易日 & 美东夏冬令时映射 | `WP-E1` | `W3 / L3` |
| **`WP-E3`** | 国内期货清洗管线与训练包接入 | 清洗脚本可随多市场筹备先行并行；接入引擎需等 `WP-E2`（主力连续切换、夜盘归属与手续费，商用前补授权） | 清洗独立并行；接入等 `WP-E2` | `W2 / L2` |
| **`WP-E4`** | 港股清洗管线与变手数规则接入 | 清洗脚本可并行；接入引擎等 `WP-E2`（港币账本、可变每手股数、印花税与交易费规则） | 清洗独立并行；接入等 `WP-E2` | `W2 / L2` |
| **`WP-E5`** | 美股清洗管线与美东盘前/盘后/拆合股复权接入 | 清洗脚本可并行；接入引擎等 `WP-E2`（美元账本、美东夏冬令时、1 股最小单位） | 清洗独立并行；接入等 `WP-E2` | `W2 / L2` |
| **`WP-E6`** | 期权专项独立大模块（进入前再细拆 3 子包） | T 型期权报价链、IV/希腊字母面板、组合策略盈亏图、到期行权/归零与大容量分发 | `WP-E5` | `W3 / L3` |
| **`WP-E7`** | Windows 桌面端（Tauri 打包 `web/`） | 借 `WP-D7c` 用 Tauri 打包官网 `.exe`，完整含 AI 复盘教练 + BYOK | `WP-D7c` | `W2 / L2` |
| **`WP-E8`** | Android 客户端（纯训练口径，沿用路线图 P3-4 排期） | Kotlin / Jetpack Compose 或 KMP 复刻纯 K 线训练 + 规则复盘 + `.klreview.zip` 导出（严禁内置大模型），待 `WP-D7c` Web 成熟且 `WP-B4` 稳定后开启（若后续提前有需求可经用户确认提前） | `WP-D7c` + `WP-B4` | `W3 / L2` |

---

### 📌 在案历史遗留关闭映射

| 遗留编号 | 内容 | 指定关闭归属 |
|---|---|---|
| **`PR11-R1`** | [KlineTrainerApp.swift](../../../ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift) Release 占位地址 `http://kline-trainer.local` | **`WP-A12`**（配置注入 + 测试守卫正式收口） |
| **Wave 3 `formal-closure`** | 运行时矩阵实测账本补齐 | **`WP-L1`**（上线前联调验收收口） |
| **`import_csv.py` (`2A`)** | 极少数特殊股票名/文件名清洗边缘细节 | **`WP-C2a`**（`Schema v4` 后端适配器开发时顺手收口） |
| **飞牛 NAS `backups/` 清理** | `training-sets-before-stock-name-backfill-20261207_101500/` (~20 GB) 旧备份 | **独立手工操作**：需所有者显式确认后清理 |

---

## 四、实时波次并行推进总图与排期表（从此刻 Wave 1 开始）

```mermaid
flowchart LR
    subgraph W1["Wave 1 · 此刻立即并行"]
        A1["WP-A1 (ipad): 12种K线形态"]
        B1["WP-B1 (轨道B): 邮箱账号+scrypt+0008"]
        C1["WP-C1 (商务): A股不复权数据采购"]
    end

    subgraph W2["Wave 2 · 并行"]
        A2["WP-A2: 4套主题皮肤"]
        B2["WP-B2: Apple RS256+Outbox+0009"]
        C2a["WP-C2a: 纯后端Schema v4适配器 (待C1到位, 不碰iOS)"]
    end

    subgraph W3["Wave 3 · 并行"]
        A3["WP-A3: 两档文案脱敏+局内切换"]
        B3["WP-B3: 跨设备A路同步+0010"]
    end

    subgraph W4["Wave 4 · 并行"]
        A4["WP-A4: 多周期跨屏联动十字光标"]
        B4["WP-B4: 跨设备B路同步+水位+0011"]
    end

    subgraph W5["Wave 5 · 并行"]
        A5["WP-A5: iPad多宫格布局内核 D2b-1"]
        B5["WP-B5: 生产/NAS运维与ops加固"]
    end

    subgraph W6["Wave 6 · 收敛/分叉"]
        A6["WP-A6: iPad单格放大与性能 D2b-2"]
        A711["路线II(完整v1.0): WP-A7分时 -> A8 VPVR -> A9仓位 -> A10条件单 -> A11竞价"]
        A12["WP-A12: iOS认证UI + PR11-R1"]
        A13["WP-A13: iOS双路同步 + 静默续训"]
        L12["最后冲刺: WP-L1买云部署 -> WP-L2合规提审"]
    end

    A1 --> A2 --> A3 --> A4 --> A5 --> A6
    B1 --> B2 --> B3 --> B4 --> B5
    C1 -.-> C2a
    A6 -->|"路线I: 极速v0.9 MVP先上"| A12
    B2 --> A12
    A6 -->|"路线II: 补齐完整v1.0"| A711 --> A12
    A12 --> A13
    B4 --> A13
    A13 --> L12
    B5 --> L12
```

### 实时操作指令表（一会话一任务）

| 波次 | 左侧会话（`ipad` 工作区 · 轨道 1 客户端） | 右侧会话（`轨道B` 工作区 · 轨道 2 后端） | 轨道 3（可同步穿插） |
|---|---|---|---|
| **Wave 1（此刻立刻）** | **`WP-A1`**：K 线 12 种多形态 + Heikin-Ashi 视觉隔离 + 全局预览 | **切分 `WP-A` → 先做 `WP-B1`**：邮箱账号 + 有界 `scrypt` + 轮换/删号 + `0008`（2 表） | **`WP-C1`** 采购询价验收 |
| **Wave 2** | **`WP-A2`**：4 套皮肤完整语义 Token & 零红绿泄露 | **`WP-B2`**：Sign in with Apple RS256 + 加密 Outbox + `0009`（3 表） | （`C1` 到位后可开 **`WP-C2a`** 纯后端 v4 适配器，不碰 iOS） |
| **Wave 3** | **`WP-A3`**：两档文案脱敏 + 局内快捷菜单 | **`WP-B3`**：同步 A 路已结算增量流 + O(1) 配额 + `0010`（4 表） | — |
| **Wave 4** | **`WP-A4`**：多周期跨屏联动十字光标（方案 A） | **`WP-B4`**：同步 B 路乐观锁 + A/B 跨流切面水位 + `0011`（3 表） | — |
| **Wave 5** | **`WP-A5`**：iPad 多宫格 `1×1~3×3` 与红框 (`D2b-1`) | **`WP-B5`**：生产 Compose/NAS 运维加固 (`SD-R8-OPEN-Major-M1`) | — |
| **Wave 6–10** | **`WP-A6` (`D2b-2`)** →（选路线 I 先上 `v0.9 MVP` 直接接 **`WP-A12→A13`**；或选路线 II 补全 **`WP-A7→A8→A9→A10→A11→A12→A13`** 再上 `v1.0`） | `WP-B5` 完成后轨道 2 阶段空闲；**仅当 `WP-C1` 采购完成且 `WP-C2a` 已完工合入后**，才开启 **`WP-C5`**（战法打标后端 + `0012`） | **`WP-C2b→C3→C4→C6`** 在发版后依次排入轨道 1 串行槽位 |
| **Wave 11（上架前最后）** | **`WP-L1`** 购买云服务器/对象存储/域名一键部署联调 → **`WP-L2`** 合规备案 + UI 终检 + App Store 提审 | （配合 `WP-L1` 上云部署，需 `WP-B5` 已 PASS） | — |
| **v2.0 并发波次** | 轨道 1 依次 **`WP-D1→D2→D3→D4`**（规则复盘/导出包/公式），然后进入 **`WP-D5→D6`**（macOS `.dmg` 路线 C + AI 侧边栏） | 可**第 3 轨并发**独立新建 **`web/`**（`WP-D7a→D7b→D7c` 海外 Web 端） | — |
| **v3.0 并发波次** | **`WP-E1→E2→E3/E4/E5→E6`**（多市场核心/做空/期货/港美股/期权；E3/E4/E5 清洗脚本可并行先行） | **`WP-E7`**（Windows Tauri `.exe`）与 **`WP-E8`**（Android 纯训练端，在 `WP-D7c` + `WP-B4` 后）跨目录并发 | — |

---

## Self-Review Check（自检结果）

1. **需求覆盖度**：核对 [parallel-roadmap.md](../parallel-roadmap.md) 全部 P0–P3 模块及 4 项在案历史遗留，`P0-S`（拆为 `WP-A1..A3`）、`P0-X`（`WP-A4`）、`D2b`（`WP-A5..A6`）、`P1-1`（`WP-A7..A8`）、`P1-2`（`WP-A9..A11`）、`P0-2/P0-3`（后端 `WP-B1..B5` + 前端 `WP-A12..A13`）、`P0-4`（`WP-L1..L2`）、`P1-3/P1-4`（`WP-C1..C6` 含 `C2a/C2b` 隔离）、`P2-1..P2-3`（`WP-D1..D7c`）、`P3-1..P3-4`（`WP-E1..E8`）**100% 全覆盖，无一遗漏**。
2. **粒度收敛评估**：每个编码 WP 严格控制为单聚焦关注点（iOS 每包聚焦单一渲染/交易/UI 子域；后端每次迁移仅 2–4 张关联表并逐次钉死固定 DDL 连带快照清单），大幅降低对抗性评审返工率。
3. **跨包接口与并发防撞**：`WP-A1/A2/A3` 配色/文案契约、独立测试文件与 `WP-B1..B4` Solution B 7 文件精准边界、`WP-B4` 对 `drawings` 的双重存储载体、`WP-C2a`/`WP-C2b` 对 Catalyst 基线的物理隔离、以及 `WP-B5` 仅门控 `WP-L1` 上线而不阻塞 `WP-A12/A13` 开发，全部验证闭环。

---

## Plan Review Ledger (`review-routing` §5)

```text
Review: Plan (docs/superpowers/plans/2026-12-14-master-work-package-execution-plan.md, R1->R2)
Tier: L2 — Deep
Reviewer requested: omp_review / opencode-go / glm-5.3 / effort=high (with strict non-retry runtime_overlay)
Runtime observed: provider=opencode-go, model=glm-5.3, exit_code=0 across R1 (5295 JSONL lines, 10 read/grep/glob calls) & R2 (3586 JSONL lines, 9 read/grep/glob calls), zero disallowed tools, zero substitutions
Reason: Master cross-track decomposition, M0.1 Solution B boundaries, DDL migration staging, and parallel schedule require L2 Plan review
Outcome: PASS (after Round 2 closure of R1 Major #1–#4 & Minor/Suggestion #5–#10; R2 non-blocking polish S1/S2/C1 applied inline)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
