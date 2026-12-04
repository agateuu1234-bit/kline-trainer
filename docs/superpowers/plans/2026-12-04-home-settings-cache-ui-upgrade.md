# 首页、设置菜单与离线缓存管理 UI 全面升级 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 K-Line Trainer 的首页升级为资金驾驶舱与可筛选历史列表、升级历史居中弹窗摘要、将设置从 Popover 升级为 `Sheet` + `NavigationStack` + `InsetGrouped` 菜单并落地带进度条/协作取消/未完成对局保护的离线缓存管理及初始资金/佣金试算二级页。

**Architecture:** 沿用仓内「Foundation-only 纯值逻辑 + 薄 SwiftUI 视图壳」双层模式：所有格式化、筛选、Sparkline 归一化、佣金试算、缓存占用计算与批下载进度状态机仅 `import Foundation` 并在 host `swift test` 全测；`TrainingSessionCoordinator` 与 `AppRouter` 经窄 `@MainActor` 协议 `CacheManagementService` 暴露非阻塞 `Task.detached` 缓存元数据检视与保护性删除；`DownloadAcceptanceRunner.runBatchDetailed` 提供项间与落盘前协作取消并严格守住 Step 6 提交不变量。

**Tech Stack:** Swift 6 / SwiftPM (`KlineTrainerContracts`) / SwiftUI / Swift Testing (`Testing`) / `GRDB 6.29.3` / `ZipFoundation 0.9.20` / Xcode (Mac Catalyst & iOS Simulator) / SwiftLint

**Spec:** [docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md](../specs/2026-12-04-home-settings-cache-ui-upgrade-design.md)
**Mockup:** [docs/superpowers/mockups/2026-12-04-home-settings-redesign.html](../mockups/2026-12-04-home-settings-redesign.html)

---

## Global Constraints

1. **强制修订 1 + 1A（无正负号 + A 股红涨绿跌）**：`HomeContent` 与 `HistoryActionContent` 中**所有**盈亏金额、累计收益率百分比与最大回撤幅度**严禁包含 `+` 或 `-` 正负号**；盈利/亏/持平全靠 `ProfitSign` 语义色（浅色 `#D62828` / `#1F9D55`，深色 `#F24950` / `#2ECC71`）与资产卡收益胶囊 `↗`/`↘` 箭头表达。`SettlementContent.swift` 与 `SettlementView.swift` **禁止改动**。
2. **强制修订 2 + 默认 1（严格盲测防剧透）**：首页「继续训练」主 CTA **严禁展示**进行中对局的股票名称、股票代码、训练组文件名或起止日期；副标题固定使用 `HomeContent.anonymousResumeSubtitle = "有未完成对局 · 点击继续训练"`，不新增 SQLite I/O。离线缓存管理页明细列表正常展示股票名称、代码与时间段。
3. **决策 2A / 3A / 4A / 默认 2**：
   - 资产隐私眼睛开关为 `HomeView` `@State` 仅内存会话态，不持久化；
   - 设置「外观与偏好」不包含 P6 画线占位行；
   - 缓存单删与清空全部必须检查 `pending_training` 与 `pending_replay`（`loadReplaySlotInfo()`），任一读库异常按 `.unknown` **fail-closed 禁止删除**；
   - 离线缓存列表展示全部缓存（对齐 `DefaultFileSystemCacheManager.maxCachedSets = 20`），容量条显示 `已占 XX.X MB · N / 20 组`。
4. **冻结边界**：`CONTRACT_VERSION == "1.17"`、`TRAINING_SET_SCHEMA_VERSION == 2`，**零** SQLite schema 迁移，**不改** `AppSettings` 持久化字段与 `APIClient` REST 接口。`DownloadBatchFeedback.swift` 与 `DownloadBatchFeedbackTests.swift` **保留不变**（与既有的 `DownloadAcceptanceRunner.runBatch` 兼容契约共存，避免制造孤儿测试与无谓删除）。
5. **并发契约 (`docs/governance/m05-concurrency-contract.md`)**：所有文件大小读取、`.sqlite` `meta` 只读打开（`defer { reader.close() }`）与 `cache.delete` 均在 `Task.detached` 执行，闭包内**仅捕获 `Sendable` 值/协议**，严禁捕获 `@MainActor` 对象。
6. **SwiftLint 阈值 (`.swiftlint.yml`)**：所有新建/修改文件 `<= 500` 行，类型 `<= 350` 行，函数 `<= 60` 行，圈复杂度 `<= 10`，嵌套 `type <= 2`、`function <= 3`，**所有新增/改写公开函数与构造器参数 `<= 6`**（保留旧 `HomeContent.init` 8 参、旧 `HomeView.init` 5 参、旧 `SettingsPanel.init` 6 参向后兼容不删）。
7. **并行隔离禁区（严禁修改）**：`backend/**`、`docs/runbooks/**`、`tools/**`、`ios/**/Drawing/**`、`ios/**/Render/**`、`ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`、`ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`。

## Review Focus

以下 5 类高危边界条件必须由对应任务单测明确钉死：
1. **非有限值 (`NaN`/`Inf`) 与零初始资金边界**：`totalCapital`/`profit`/`maxDrawdown` 为 `NaN`/`Inf` 或 `initialCapital <= 0` 时，格式化与 Sparkline 确定性降级为 `"¥ 0.00"` / `"0.00%"` / `.zero` / 平滑基线，杜绝除以零或渲染异常（Task 1、Task 2 钉死）。
2. **`pending_replay` 坏档与仓储异常 fail-closed**：`pending_replay` payload 损坏但槽位名仍有效，或 `pendingRepo.loadPending()` 抛错时，`inspectCacheProtection()` 必须分别准确保护对应文件或返回 `.unknown` 阻止一切删除（Task 5 钉死）。
3. **批下载 Step 6 提交点后取消不变量**：`Task.cancel()` 发生在 `cache.store` 与 journal `.stored` 之后（包括 `confirmTrainingSet` 中途被取消）时，本地缓存 `.sqlite` 绝不可被误删，journal 留 `.confirmPending` 待重启恢复（Task 4 钉死）。
4. **单文件 `.sqlite` 损坏降级与 `cacheService == nil` 兼容态**：缓存目录中混入损坏 `.sqlite` 时，仅该项降级为 `isReadable == false`（展示文件名 + `"文件待校验"`）而不影响其余组列表（Task 5 钉死）；老 6 参 `SettingsPanel`（`cacheService == nil`）禁用删/清操作并由源码守卫钉死 fail-closed 分支与提示文案（Task 7 `TrackDUIViewSourceGuardTests` 钉死）。
5. **共享 `.sheet(item:)` 关闭去重、隐私/P6 红线与未完成下载离开取消**：`AppRootView` 经纯谓词 `HistoryDialogPresentation.shouldReloadHomeOnSheetDismiss(dismissedModalId:)` 保证仅关闭 `.settings` 时触发 `router.loadHome()`（关闭 `.settlement` 不重复 `loadHome()`）；`TrackDUIViewSourceGuardTests` 钉死隐私开关不落盘（决策 2A）、无 P6 画线占位行（决策 3A）以及 `SettingsCacheManagementView` `.onDisappear` 取消 `downloadTask`（Task 7 钉死）。

---

## File Structure

### 新建文件（Sources）
- `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeSparkline.swift` — 纯值资金曲线归一化与趋势判定（仅 `import Foundation`）
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift` — 设置 `NavigationStack` 路由枚举（仅 `import Foundation`）
- `ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementContent.swift` — 缓存保护状态、展示快照、容量汇总、单删/清空 outcome 与确定性格式化（仅 `import Foundation`）
- `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadBatchProgress.swift` — 逐项批下载进度契约模型 `DetailedAcceptanceOutcome` 与 `DownloadBatchProgressUpdate`（仅 `import Foundation`，归属 DownloadAcceptance 领域）
- `ios/Contracts/Sources/KlineTrainerContracts/UI/CacheDownloadProgressState.swift` — 逐项批下载进度/取消/三分结果纯值状态机（仅 `import Foundation`）
- `ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementService.swift` — `@MainActor` 窄缓存检视与删除服务协议
- `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeSurfaceTheme.swift` — A 股红涨绿跌与深浅模式画布/卡片表面色 Token 辅助
- `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeAssetCardView.swift` — 首页资产驾驶舱卡 + `HomeSparklineCanvas` 视图拆分
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCacheManagementView.swift` — 离线缓存管理二级页（库存bar / 1~20进度条+取消 / 明细+单删+清空）
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsInitialCapitalView.swift` — 初始资金设置二级页
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCommissionView.swift` — 佣金与免 5 二级页（含实时试算卡片）

### 修改文件（Sources）
- `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeContent.swift` — `HomeHistoryFilter`、`HomeHistoryRow.settledCapital`/`stockName`/`stockCode`、`HomeContentOptions`、`HomeSessionContext`、无正负号格式化、匿名恢复副标题、资产卡派生值
- `ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionContent.swift` — 股票名/代码拆分、副标题、无符号 `profitText`/`maxDrawdownText`、`tradesSummaryText`
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift` — `CommissionPreview` + `makeCommissionPreview(...)`
- `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift` — `DetailedAcceptanceOutcome`、`DownloadBatchProgressUpdate`、`runBatchDetailed(lease:onProgress:)`
- `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift` — `inspectCacheProtection()`、`inspectCachedItems(timeZone:)`
- `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift` — 遵从 `CacheManagementService`、`settingsInitialRoute`、`openSettings(route:)`、`dismissSettings()`、`buildHomeSnapshot` 完整注入、异步 `Task.detached` 单删/清空
- `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift` — `HomePrimaryActions` / `HomeSettingsNavigationActions` / `HomeViewActions`、主 2 参 init + 保留 5 参 init、全面视觉升级
- `ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionSheet.swift` — 毛玻璃居中卡片 + 3 列摘要条 + 带图标按钮
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift` — `SettingsPanelDependencies` / `SettingsPanelActions`、主 3 参 init + 保留 6 参 init、`NavigationStack` + `InsetGrouped` 4 分组菜单
- `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift` — 移除 Popover 绑定，`.sheet` 承载设置、`onDismiss` 仅对 `.settings` 刷新首页

### 测试与基线文件
- 新建：`HomeSparklineTests.swift`、`CacheManagementContentTests.swift`、`CacheDownloadProgressTests.swift`、`DownloadAcceptanceRunnerDetailedTests.swift`、`AppRouterCacheManagementTests.swift`（均放在 `ios/Contracts/Tests/KlineTrainerContractsTests/` 对应子目录下）
- 修改：`HomeContentTests.swift`、`HistoryActionContentTests.swift`、`HistoryDialogPresentationTests.swift`、`SettingsPanelContentTests.swift`、`AppRouterTests.swift`、`HomeViewSourceCompatTests.swift`；新增：`TrackDUIViewSourceGuardTests.swift`（覆盖决策 2A/3A、`cacheService == nil` fail-closed 与 `.onDisappear` 取消守卫）；并在 Task 8 按实测结果更新 `.github/scripts/catalyst-uikit-baseline.txt` 与 `.github/scripts/catalyst-total-baseline.txt`。

---

### Task 1: 首页纯值层 (`HomeSparkline` + `HomeContent`)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeSparkline.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeContent.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeSparklineTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeContentTests.swift`

**Interfaces:**
- Consumes: `TrainingRecord`, `ReviewMarker`, `AppSettings.defaultTotalCapital`
- Produces:
  - `HomeSparklinePoint`, `HomeSparkline.build(from: [TrainingRecord], maxPoints: Int = 30) -> HomeSparkline`
  - `HomeHistoryFilter` (`.all`, `.profit`, `.loss`, `.active`, `.reviewed`)
  - `HomeContentOptions(initialCapital:availableCacheCount:hasConfigError:)`
  - `HomeSessionContext(hasPending:hasCachedSets:replaySlotRecordId:reviewMarkers:)`
  - `HomeHistoryRow`（新增 `stockName`, `stockCode`, `settledCapital`；保留 `totalCapital`）
  - `HomeContent.init(statistics:configuredCapital:records:sessionContext:options:timeZone:)`（6 参）及既有 8 参 compat `init`
  - `HomeContent.anonymousResumeSubtitle`, `HomeContent.PrivacyMask`, `filteredRows(for:)`

- [ ] **Step 1: 编写失败的 `HomeSparklineTests` 与更新 `HomeContentTests`**

创建 `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeSparklineTests.swift`，覆盖以下断言：
```swift
@Test("空列表与全非有限值返回空曲线与 zero 趋势")
func emptyAndNonFinite() { ... } // empty.isEmpty == true, trendSign == .zero

@Test("单局盈利/亏损/持平画出起点到结算两点曲线")
func singleRecordProducesTwoPoints() { ... } // profit > 0 -> points.count == 2, y: [0.0, 1.0], trendSign == .positive; profit == 0 -> y: [0.5, 0.5], trendSign == .zero

@Test("多局正序排序、超 maxPoints 截断与全部持平防除零")
func orderingTruncationAndFlatGuard() { ... }
```
更新 `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeContentTests.swift`：
- 将 `profitAndRatePositive`、`profitAndRateNegative`、`profitAndRateDoubleZero`、`profitAndRateMixedZero`、`profitAndRateULP` 改为断言**无正负号**格式（`"¥ 2,345.67（2.34%）"`、`"¥ 1,234.56（1.23%）"`、`"¥ 0.00（0.00%）"` 等，保留 `sign` 与 `-0.0` 测试）；
- 保留 `rowFields` 对 `row.totalCapital` 断言并新增 `row.settledCapital == "¥ 104,691.34"`、`row.stockName` / `row.stockCode` 断言；
- 新增：资产卡差额/累计收益率（正/负/零/`initialCapital <= 0`/`NaN`/`Inf` 降级 `"0.00%"` + `.zero`）、匿名「继续训练」副标题（显式负向断言 `!c.primaryActionSubtitle.contains("600519")` 与 `!c.primaryActionSubtitle.contains("贵州茅台")`）、空缓存引导标志 `shouldShowEmptyCacheGuide`、以及 `filteredRows(for:)` 5 种筛选态。

- [ ] **Step 2: 运行测试确认当前失败**

Run: `swift test --package-path ios/Contracts --filter "HomeContentTests|HomeSparklineTests"`
Expected: FAIL（`HomeSparkline` 未定义、`HomeContentOptions` / `settledCapital` 不存在，旧 `profitAndRate` 断言失败）。

- [ ] **Step 3: 实现 `HomeSparkline.swift` 与扩展 `HomeContent.swift`**

- 在 `HomeSparkline.swift`（仅 `import Foundation`）定义 `HomeSparklinePoint`、`HomeSparkline` 与 `static func build(from records: [TrainingRecord], maxPoints: Int = 30) -> HomeSparkline`（按 spec §4.1.3：过滤 `id != nil` 且 `totalCapital.isFinite && profit.isFinite`，`createdAt asc, id asc`，取末 `maxPoints` 条；节点序列 `[max(0, slice[0].totalCapital)] + slice.map { max(0, $0.totalCapital + $0.profit) }`，仅在 `slice.isEmpty` 时为空；按最小/最大值归一化，`max == min` 统一 `y = 0.5`）。
- 在 `HomeContent.swift` 实现 Spec §4.1.1–§4.1.2 全部字段与方法：
  - `HomeHistoryFilter`（`label: String`：`全部`/`盈利`/`亏损`/`进行中`/`已复盘`）；
  - `HomeHistoryRow` 增加 `stockName`、`stockCode`、`settledCapital`（保留 `totalCapital = formatCapital(record.totalCapital)`，非有限兜底 `"¥ 0.00"`）；
  - 无符号格式化 `formatProfitAndRate`、`formatUnsignedCapital`、`formatUnsignedPercent`、`formatInitialCapitalWanShort`（POSIX `maxFractionDigits = 2`）；
  - `HomeContentOptions` & `HomeSessionContext` + 6 参 `init` + 原 8 参 compat `init` 转发。

- [ ] **Step 4: 运行测试确认全绿**

Run: `swift test --package-path ios/Contracts --filter "HomeContentTests|HomeSparklineTests"`
Expected: PASS（0 failed）。

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/HomeSparkline.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/HomeContent.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeSparklineTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeContentTests.swift
git commit -m "feat(home): upgrade HomeContent unsigned formatting, filter and HomeSparkline"
```

---

### Task 2: 历史弹窗纯值层 (`HistoryActionContent`)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionContent.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HistoryActionContentTests.swift`

**Interfaces:**
- Consumes: `TrainingRecord`, `ProfitSign`（来自 Task 1）
- Produces: `HistoryActionContent.init(record: TrainingRecord, timeZone: TimeZone = .current)`，只读属性 `title`, `stockName`, `stockCode`, `subtitle`, `profitText`, `profitSign`, `maxDrawdownText`, `tradesSummaryText`

- [ ] **Step 1: 在 `HistoryActionContentTests.swift` 新增摘要字段失败单测**

保留现有 `title` 全角括号测试，新增以下测试：
- 固定时区 `utc` / `plus8` 下 `subtitle == "2024-03-15 20:00 · 起点 2021年08月"`；
- `profitText` **无正负号**且省去整元 `.00`（`48_620.50 -> "¥48,620.50"`、`-18_450.00 -> "¥18,450"`、`0 / -0.0 / .nan -> "¥0"`）及对应 `profitSign`（`.positive` / `.negative` / `.zero`）；
- `maxDrawdownText` 无符号（`-0.0285 -> "2.85%"`、`.nan -> "0.00%"`）；
- `tradesSummaryText == "买4 / 卖3"`。

- [ ] **Step 2: 运行测试确认失败**

Run: `swift test --package-path ios/Contracts --filter HistoryActionContentTests`
Expected: FAIL（新增属性与 `timeZone:` 参数尚未实现）。

- [ ] **Step 3: 升级 `HistoryActionContent.swift`**

仅 `import Foundation`，按 Spec §4.3 实现 `stockName`、`stockCode`、`subtitle`、`profitText`、`profitSign`、`maxDrawdownText`、`tradesSummaryText` 与 `init(record:timeZone: = .current)`，保留 `title = "\(record.stockName)（\(record.stockCode)）"`。

- [ ] **Step 4: 运行测试确认全绿**

Run: `swift test --package-path ios/Contracts --filter HistoryActionContentTests`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionContent.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/HistoryActionContentTests.swift
git commit -m "feat(history): add summary metrics and unsigned profit format to HistoryActionContent"
```

---

### Task 3: 设置路由、佣金试算与离线缓存管理/进度纯值层

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadBatchProgress.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementContent.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/CacheDownloadProgressState.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/CacheManagementContentTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/CacheDownloadProgressTests.swift`

**Interfaces:**
- Consumes: `TrainingSetFile`, `AppError`, `AppSettings`
- Produces:
  - `SettingsRoute` (`.root`, `.cache`, `.capital`, `.commission`)
  - `DetailedAcceptanceOutcome`, `DownloadBatchProgressUpdate`（置于 `DownloadAcceptance/DownloadBatchProgress.swift`，供 Task 3 `CacheDownloadProgressState` 与 Task 4 `DownloadAcceptanceRunner` 共用，领域分层纯净、零循环依赖）
  - `SettingsPanelContent.CommissionPreview` + `makeCommissionPreview(rateTenThousandthInput:fallbackRate:minCommissionEnabled:sampleOrderAmount:)`
  - `CacheProtectionState`, `CachedSetDisplayMetadata`, `CachedSetDisplayItem`, `CacheStorageSummary`, `CacheDeleteOutcome`, `CacheClearOutcome`, `CacheManagementContent`（`formatByteSize`, `formatDateRange`, `clearConfirmMessage`, `makeSummary`）
  - `CacheDownloadProgressState`

- [ ] **Step 1: 编写 3 个测试套件的失败单测**

1. `SettingsPanelContentTests.swift` 扩充 `CommissionPreview` 测试：万1 + 收最低5元 + 1万委托 → `¥5.00`、`isMinimumTriggered == true`、`"（已触发最低 5 元限制）"`；万1 + 免5 → `¥1.00`、`"（免 5 生效，按实际比例收取）"`；万6 + 收最低5元 → `¥6.00`、`"（已超过 5 元起收线）"`；非法输入回退 `fallbackRate`。
2. `CacheManagementContentTests.swift`：
   - `formatByteSize`: `0 -> "0 B"`、`512 -> "512 B"`、`1536 -> "1 KB"`、`4_300_000 -> "4.1 MB"`；
   - `formatDateRange`: 正常区间（含固定时区）、`endEpoch < startEpoch` / `<= 0 -> "时间范围未知"`；
   - `CacheStorageSummary`: `capacityText == "已占 19.5 MB · 5 / 20 组"`、`capacityRatio` clamp `[0, 1]`；
   - `CacheDeleteOutcome.toastMessage` 与 `CacheClearOutcome.toastMessage`（含 `blockedByActiveTraining == true`、全保护、部分跳过、清空、unknown fail-closed）。
3. `CacheDownloadProgressTests.swift`：`begin`、`applyProgress`、`progressFraction`、`percentText`、取消保留已确认/待确认项、`pendingConfirmation` 不计入失败、超过 3 条相同/不同失败原因去重截断。

- [ ] **Step 2: 运行测试确认失败**

Run: `swift test --package-path ios/Contracts --filter "SettingsPanelContentTests|CacheManagementContentTests|CacheDownloadProgressTests"`
Expected: FAIL。

- [ ] **Step 3: 实现 `SettingsRoute`、`DownloadBatchProgress`、`CommissionPreview`、`CacheManagementContent` 与 `CacheDownloadProgressState`**

全部仅 `import Foundation`，严格遵守 Spec §4.4.1、§4.5.1、§4.5.3、§4.6(2) 定义。注意每个结构体构造器参数严格 `<= 6`。

- [ ] **Step 4: 运行测试确认全绿**

Run: `swift test --package-path ios/Contracts --filter "SettingsPanelContentTests|CacheManagementContentTests|CacheDownloadProgressTests"`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift \
        ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadBatchProgress.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementContent.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/CacheDownloadProgressState.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/CacheManagementContentTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/CacheDownloadProgressTests.swift
git commit -m "feat(settings-cache): add SettingsRoute, DownloadBatchProgress, CommissionPreview and CacheManagementContent"
```

---

### Task 4: 可取消逐项进度批下载 (`DownloadAcceptanceRunner.runBatchDetailed`)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/DownloadAcceptanceRunnerDetailedTests.swift`

**Interfaces:**
- Consumes: `DetailedAcceptanceOutcome`, `DownloadBatchProgressUpdate`（Task 3 已定义）
- Produces: `DownloadAcceptanceRunner.runBatchDetailed(lease: LeaseResponse, onProgress: @escaping @Sendable (DownloadBatchProgressUpdate) async -> Void) async -> [DetailedAcceptanceOutcome]`

- [ ] **Step 1: 编写 `DownloadAcceptanceRunnerDetailedTests.swift` 失败测试**

在 `DownloadAcceptanceRunnerDetailedTests.swift` 内自包含测试专用 `private final class FakeDownloadAPIClient: APIClient, @unchecked Sendable`（参照 `DownloadAcceptanceRunnerTests.swift` 的 `FakeAPIClient` 风格，因后者为文件 `private` 且不支持协同挂起/取消；结合 `Task.sleep` 或测试桩控制第 1/2 项暂停），覆盖 4 条核心场景：
1. **正常全批回调顺序**：3 项逐个推进，`onProgress` 收到每次项前（`latestOutcome == nil`）与项后通知，`completedCount` 依次增至 `3`，返回 `[.confirmed, .confirmed, .confirmed]`；
2. **协作取消点 1（项间取消）**：第 1 项落盘确认成功期间/第 2 项开始前触发 `task.cancel()`，第 2/3 项不再发起 `api.downloadTrainingSet`，结果 `[.confirmed(file1), .cancelled, .cancelled]`，且 `cache.listAvailable()` 仍包含 `file1`；
3. **协作取消点 2（Step 1–5 取消）**：第 2 项下载抛出 `CancellationError`（或 Step 2 CRC 前检测取消）→ `temp` 被清理，不写入 `cache`，返回 `.cancelled`（不计 `.failed`），第 1 项已存文件不受影响；
4. **Review Focus #3（Step 6 不可逆提交点后取消）**：`cache.store` 完成后（`confirmTrainingSet` 中）收到 `CancellationError` → journal 留 `.confirmPending`，`cache.listAvailable()` **仍保留该文件**，返回 `.pendingConfirmation(file, _)`，绝不触发 `delete`。

- [ ] **Step 2: 运行测试确认失败**

Run: `swift test --package-path ios/Contracts --filter DownloadAcceptanceRunnerDetailedTests`
Expected: FAIL（`runBatchDetailed` 未定义）。

- [ ] **Step 3: 实现 `runBatchDetailed` 与私有 `runDetailed(meta:leaseId:)`**

保持既有 `run` / `runBatch` / `retryPendingConfirmations` 行为 100% 不变。抽取小辅助函数以遵守 `.swiftlint.yml` 函数行数 `<= 60` 与圈复杂度 `<= 10`；在 Step 6 `cache.store` 之前检查 `Task.isCancelled`，若取消清理 `tempURLs` 且仅在已写过临时 journal 行时标 `.rejected(lastError: "cancelled")` 并返回 `.cancelled`；Step 6 之后不因取消删除本地文件，按 `attemptConfirm` 输出 `.confirmed` / `.pendingConfirmation` / `.failed`。

- [ ] **Step 4: 运行新旧 DownloadAcceptanceRunner 全部测试确认通过**

Run: `swift test --package-path ios/Contracts --filter "DownloadAcceptanceRunner"`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/DownloadAcceptanceRunnerDetailedTests.swift
git commit -m "feat(download): add runBatchDetailed with progress callbacks and Step 6 commit cancellation safety"
```

---

### Task 5: 只读缓存检视、保护性删除与 `AppRouter` 接线

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementService.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/AppRouterTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/AppRouterCacheManagementTests.swift`

**Interfaces:**
- Consumes: `CacheProtectionState`, `CachedSetDisplayMetadata`, `CachedSetDisplayItem`, `CacheDeleteOutcome`, `CacheClearOutcome`, `SettingsRoute`, `HomeContentOptions`, `HomeSessionContext`
- Produces:
  - `@MainActor public protocol CacheManagementService: AnyObject` (`loadCacheInventory()`, `deleteCachedSet(_:)`, `clearDeletableCachedSets()`)
  - `TrainingSessionCoordinator.inspectCacheProtection() -> CacheProtectionState`
  - `TrainingSessionCoordinator.inspectCachedItems(timeZone: TimeZone = .current) async -> (items: [CachedSetDisplayItem], protection: CacheProtectionState)`
  - `AppRouter: CacheManagementService` + `settingsInitialRoute` + `openSettings(route: SettingsRoute = .root)` + `dismissSettings()`

- [ ] **Step 1: 编写 `AppRouterCacheManagementTests.swift` 与 `AppRouterTests.swift` 新增路由断言**

覆盖：
1. `pending_training` 占用时 `deleteCachedSet` 返回 `.blockedByPending` 且文件未被删；`clearDeletableCachedSets` 跳过占用文件、清理空闲文件并返回真实 `deletedCount` / `skippedProtectedCount`；
2. `pending_replay` 占用（含 `payload` 损坏但轻量元信息 `loadReplaySlotInfo()` 仍能返回文件名）时同样拦截单删与清空跳过（Review Focus #2）；
3. `pendingRepo.loadPending()` 抛错时 `inspectCacheProtection()` 返回 `.unknown`，`deleteCachedSet` 返回 `.blockedByProtectionUnknown`，`clearDeletableCachedSets` 跳过全部且零删除（fail-closed，Review Focus #2）；
4. 缓存文件读元数据成功展示 `stockName`/`stockCode`/`dateRangeText`，混入单个损坏文件时仅该项降级 `isReadable == false`、`stockName == file.filename`、`dateRangeText == "文件待校验"`，其余项正常加载（Review Focus #4）；
5. 活跃训练 (`activeTraining != nil`) 时 `deleteCachedSet` 返回 `.blockedByActiveTraining`，`clearDeletableCachedSets` 返回 `blockedByActiveTraining == true` 且零删除；
6. `AppRouterTests` 补充：`openSettings(route: .cache)` 设置 `settingsInitialRoute == .cache` 且 `activeModal == .settings`、`openSettings()` 默认 `.root`、`dismissSettings()` 清空 `activeModal`，以及 `buildHomeSnapshot` 正确透传 `settings.settings.initialCapital`、`availableCacheCount` 与 `hasConfigError: settings.loadError != nil`。

- [ ] **Step 2: 运行测试确认失败**

Run: `swift test --package-path ios/Contracts --filter "AppRouterTests|AppRouterCacheManagementTests"`
Expected: FAIL。

- [ ] **Step 3: 实现 `CacheManagementService`、`TrainingSessionCoordinator` 检视方法与 `AppRouter` 扩展**

- 确保 `Task.detached` 闭包内仅捕获 `Sendable` 的 `dbFactory` / `cache` / 值数组与 `TimeZone`，绝不捕获 `@MainActor` `self` / `coordinator`；
- 确保每打开 `TrainingSetReader` 必有 `defer { reader.close() }`；
- `deleteCachedSet` / `clearDeletableCachedSets` 在 `@MainActor` 完成 `activeTraining == nil` + `inspectCacheProtection()` TOCTOU 检查后再进 `Task.detached` 读 `FileManager.attributesOfItem` 与调用 `cache.delete(file)`；
- `loadHome()` 从单次 `let availableFiles = cache.listAvailable()` 计算 `hasCachedSets` 与 `availableCacheCount`。

- [ ] **Step 4: 运行测试确认全绿**

Run: `swift test --package-path ios/Contracts --filter "AppRouterTests|AppRouterCacheManagementTests"`
Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/CacheManagementService.swift \
        ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift \
        ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/AppRouterTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/AppRouterCacheManagementTests.swift
git commit -m "feat(cache-router): implement non-blocking cache inventory, pending protection and AppRouter settings routing"
```

---

### Task 6: 首页视觉视图与历史居中弹窗升级 (`HomeView` + `HistoryActionSheet`)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeSurfaceTheme.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeAssetCardView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionSheet.swift`
- Verify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeViewSourceCompatTests.swift`, `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HistoryActionSheetTests.swift`

**Interfaces:**
- Consumes: `HomeContent`, `HomeSparkline`, `HomeHistoryFilter`, `HomeHistoryRow`, `HistoryActionContent`, `ProfitSign`
- Produces:
  - `HomePrimaryActions`, `HomeSettingsNavigationActions`, `HomeViewActions`
  - `HomeView.init(content:actions:)`（2 参主入口）+ 保留既有 5 参 compat `init`（为保证 Task 6→Task 7 之间每个提交都能编通且设置入口保持可用，**Task 6 暂留原 7 参 Popover init 与齿轮 `.popover(isPresented:)` 渲染（非 7 参路径默认 `.constant(false)`）**，待 Task 7 切换 `AppRootView.swift` 后一并移除）
  - `HomeSurfaceTheme` 跨平台语义色与深浅模式令牌
  - `HistoryActionSheet` 保留既有 6 参 `init` 与 `nonisolated static func replayButtonTitle` / `reviewButtonTitle`

- [ ] **Step 1: 在 `HomeViewSourceCompatTests.swift` 确认旧 5 参 + 新增 `HomeViewActions` 主 init 编译期验证**

在 `HomeViewSourceCompatTests.swift` 保留原 `bareConcreteTypeAndLegacyInit()` 不改动其 5 参测试语义，再新增一个 `@Test` 验证 `HomeView(content:actions:)` 与 `HomeViewActions` 可正常构造且 `HomeView` 仍为 bare concrete 类型。

- [ ] **Step 2: 运行测试确认新增构造器测试失败**

Run: `swift test --package-path ios/Contracts --filter "HomeViewSourceCompatTests|HistoryActionSheetTests"`
Expected: FAIL（`HomeViewActions` 尚未定义）。

- [ ] **Step 3: 实现 `HomeSurfaceTheme.swift`、`HomeAssetCardView.swift`、升级 `HomeView.swift` 与 `HistoryActionSheet.swift`**

严格对齐 HTML 原型与 Spec §4.2–§4.3：
- `HomeSurfaceTheme` 映射浅色 `#F2F3F7` / `#FFFFFF`、深色 `#0B0C0F` / `#16181F`、A 股红 `#D62828`/`#F24950`、绿 `#1F9D55`/`#2ECC71`；
- `HomeView` 含顶栏（K 线双烛标 + `"K 线训练器"` + 缓存胶囊 + 设置齿轮）、`hasConfigError` 非阻塞恢复横幅（`"前往恢复"`）、`HomeAssetCardView`（`@State isPrivacyHidden` 仅内存切换、`.monospacedDigit()`、`↗/↘` 收益胶囊、`HomeSparklineCanvas`、`初始资金 >` 整格点击）、3 态 CTA（匿名继续训练 / 开始训练 / 空缓存引导卡）与交互筛选条 + 卡片历史行（左侧 3.5pt 竖条、`"结算资金 \(row.settledCapital)"`、正交角标）；
- `HistoryActionSheet` 保持半透明遮罩点按取消 + 居中 `.regularMaterial` 卡片（`maxWidth: 306`, 圆角 `22`），新增 3 列摘要条与带图标复盘/再次训练钮；
- 每个文件严格 `< 500` 行，每个视图辅助子属性 `< 60` 行。

- [ ] **Step 4: 运行包内与 iOS/Catalyst 编译测试确认全绿**

Run:
1. `swift test --package-path ios/Contracts --filter "HomeViewSourceCompatTests|HistoryActionSheetTests"`
2. `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
Expected: PASS / `** BUILD SUCCEEDED **`（验证 Task 6→Task 7 过渡态零断编）。

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/HomeSurfaceTheme.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/HomeAssetCardView.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionSheet.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeViewSourceCompatTests.swift
git commit -m "feat(ui): redesign HomeView asset cockpit, filterable history and HistoryActionSheet summary card"
```

---

### Task 7: 设置 `Sheet` + `NavigationStack`、三大二级页与 `AppRootView` 升级

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCacheManagementView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsInitialCapitalView.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCommissionView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift`（移除 Task 6 暂留的 7 参 Popover shim）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryDialogPresentation.swift`（新增纯函数 `shouldReloadHomeOnSheetDismiss(dismissedModalId:)`）
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/HistoryDialogPresentationTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrackDUIViewSourceGuardTests.swift`
- Verify: `ios/Contracts/Tests/KlineTrainerContractsTests/AppCompositionRootSourceGuardTests.swift`

**Interfaces:**
- Consumes: `SettingsRoute`, `CacheManagementService`, `CacheDownloadProgressState`, `DownloadAcceptanceRunner.runBatchDetailed`, `SettingsPanelContent.makeCommissionPreview`, `ToastOverlay`, `ToastState`, `SettingsStore`, `HomeViewActions`, `AppRouter`
- Produces:
  - `HistoryDialogPresentation.shouldReloadHomeOnSheetDismiss(dismissedModalId: String?) -> Bool`
  - `SettingsPanelDependencies` (5 参), `SettingsPanelActions` (4 参), `SettingsPanel.init(dependencies:actions:initialRoute:)` (3 参主入口) + 保留 6 参 legacy `init`
  - `AppRootView` `.sheet` 承载设置（移除 Popover 绑定，仅 `.settings` 关闭触发 `router.loadHome()`）
  - 彻底移除 `HomeView` 7 参 Popover shim

- [ ] **Step 1: 编写 `HistoryDialogPresentationTests` 与 `TrackDUIViewSourceGuardTests` 失败测试**

1. 在 `HistoryDialogPresentationTests.swift` 新增 3 条确定性断言：
   - `shouldReloadHomeOnSheetDismiss(dismissedModalId: "settings") == true`
   - `shouldReloadHomeOnSheetDismiss(dismissedModalId: "settlement-1") == false`
   - `shouldReloadHomeOnSheetDismiss(dismissedModalId: nil) == false`
2. 新建 `TrackDUIViewSourceGuardTests.swift`（**严格区分扫描器边界**：代码标识断言经 `SourceGuardScanner.swift` `squeezedSource` 验证；中文字符串文案断言直接读取原始 UTF-8 文件内容 `String(contentsOfFile:)` 匹配，因 `squeezedSource` 会剥离字符串字面量）：
   - 钉死 **决策 2A**（`squeezedSource`）：`HomeView.swift` 包含 `@StateprivatevarisPrivacyHidden=false` 且不含 `UserDefaults` 或 `settings.update`；
   - 钉死 **决策 3A**（原始文本）：`SettingsPanel.swift` 不包含 `"画线默认"` 与 `"P6 规划"` 字串；
   - 钉死 **Review Focus #4b**（原始文本 + `squeezedSource`）：`SettingsCacheManagementView.swift` 含 `"未接入对局占用保护服务，暂禁清理"` 字串且在 `cacheService == nil` 分支禁用单删/清空按钮；
   - 钉死 **Review Focus #5**（`squeezedSource`）：`SettingsCacheManagementView.swift` 在 `.onDisappear` 调用 `downloadTask?.cancel()`；`AppRootView.swift` 在 `.sheet` `onDismiss` 调用 `HistoryDialogPresentation.shouldReloadHomeOnSheetDismiss` 且已清理 `settingsPopoverBinding` 与 `.popover`；`HomeView.swift` 已移除 7 参 `isSettingsPresented` Popover init 与 `.popover`。

- [ ] **Step 2: 运行 Step 1 新增测试确认失败**

Run: `swift test --package-path ios/Contracts --filter "HistoryDialogPresentationTests|TrackDUIViewSourceGuardTests"`
Expected: FAIL。

- [ ] **Step 3: 实现 3 个二级页、升级 `SettingsPanel` / `HistoryDialogPresentation` / `AppRootView` 并清理 `HomeView` 7 参 shim**

严格对齐 Spec §4.4–§4.6（控制每个文件 `<= 500` 行、`DownloadBatchFeedback` 保持不变）：
1. **`HistoryDialogPresentation.swift`**：新增 `public static func shouldReloadHomeOnSheetDismiss(dismissedModalId: String?) -> Bool { dismissedModalId == "settings" }`。
2. **`SettingsPanel.swift`**：
   - `NavigationStack(path: $path)`（首次出现时若 `initialRoute != .root` 压入 `[initialRoute]`）；
   - `List` + `#if canImport(UIKit) .listStyle(.insetGrouped) #endif` 四分组（不含 P6 画线占位行）：交易与资金（初始资金 / 佣金与免 5 / 重置资金）、训练数据与缓存（离线缓存管理；`cacheService == nil` 时显示 `"\(cache.listAvailable().count) 组"`）、外观与偏好（内联 `.segmented` 显示模式）、系统与状态（本地数据完整性 + `settings.loadError != nil` 两步受控恢复 + `Contract 1.17 · Schema v2`）；
   - 非破坏性重置资金确认弹窗（明确标注恢复初始资金、清未完成对局、保留全部历史记录）。
3. **`SettingsCacheManagementView.swift`**：
   - 卡片 1 库存与 `已占 XX.X MB · N / 20 组` 线性容量条；
   - 卡片 2 快捷 3/5/10/20 + `1~20` 输入 + 调用 `acceptance.runBatchDetailed` 驱动 `CacheDownloadProgressState`（逐项线性 `ProgressView` +「取消下载」钮触发 `downloadTask?.cancel()` + `.onDisappear { downloadTask?.cancel() }` + `ToastOverlay`）；
   - 卡片 3 全量已缓存列表（展示 `stockName`/`stockCode`/`dateRangeText`/`sizeText`；受占用显示「对局占用」并禁用单删；空闲显示删除钮；`cacheService == nil` 时 fail-closed 展示 `"未接入对局占用保护服务，暂禁清理"` 并禁用单删与清空全部；底部清空全部含二次确认弹窗）。
4. **`SettingsInitialCapitalView.swift`**：10/50/100/500 万快捷档位 + 万元实时校验 +「仅保存初始资金」与「保存并重置当前资金」。
5. **`SettingsCommissionView.swift`**：万1/1.5/2.5/3 快捷档位 + 万分之一输入 + 原生 `Toggle("最低 5 元佣金")` + 实时 `CommissionPreview` 卡片 +「保存佣金设置」统一提交费率与 Toggle。
6. **`HomeView.swift` & `AppRootView.swift`**：
   - 删除 `HomeView.swift` 的 7 参 Popover shim；
   - `AppRootView` 用 `HomeView(content:actions:)` 接线 4 个设置/缓存/初始资金/恢复导航意图；移除 `settingsPopoverBinding` 与 `.settings` 过滤；
   - 追踪 `@State private var lastPresentedSheetId: String?`（随 `.sheet(item:)` 内容同步更新），在 `.sheet(..., onDismiss:)` 中通过 `HistoryDialogPresentation.shouldReloadHomeOnSheetDismiss(dismissedModalId: lastPresentedSheetId)` 决定是否调 `Task { await router.loadHome() }`，保证 `.settlement` 关闭不重复 `loadHome()`（Review Focus #5）；
   - `.settings` 分支呈现 `SettingsPanel(dependencies:actions:initialRoute:)`。

- [ ] **Step 4: 运行 Host `swift test` 全量回归确认通过**

Run: `swift test --package-path ios/Contracts`
Expected: PASS（全量 host 测试通过）。

- [ ] **Step 5: Commit**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCacheManagementView.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsInitialCapitalView.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsCommissionView.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryDialogPresentation.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView.swift \
        ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/HistoryDialogPresentationTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrackDUIViewSourceGuardTests.swift
git commit -m "feat(settings): upgrade SettingsPanel to Sheet + NavigationStack and wire AppRootView"
```

---

### Task 8: 全套验证门禁（Host / Catalyst Gate / iOS Simulator / SwiftLint / 隔离核查）

**Files:**
- Modify (if test count / UIKit tests changed): `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/catalyst-uikit-baseline.txt`

- [ ] **Step 1: 运行 Host 全量单元测试**

Run: `swift test --package-path ios/Contracts`
Expected: 全绿，0 failed，0 skipped。

- [ ] **Step 2: 运行 Mac Catalyst 测试与 Gate 脚本**

Run:
1. `rm -rf /tmp/catalyst.xcresult /tmp/trackd-catalyst.log && xcodebuild test -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -resultBundlePath /tmp/catalyst.xcresult > /tmp/trackd-catalyst.log 2>&1`（显式对齐 `.github/workflows/catalyst-build.yml` `-only-testing:KlineTrainerContractsTests` 统计口径）
2. 如有 UIKit-gated 测试增删：运行 `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt`；若 `grep '✔ Test run with' /tmp/trackd-catalyst.log` 显示用例总数超出当前 `catalyst-total-baseline.txt` ±30 区间，同步写入 `.github/scripts/catalyst-total-baseline.txt`
3. `bash .github/scripts/catalyst-gate.sh /tmp/trackd-catalyst.log`
4. `bash .github/scripts/catalyst-gate.test.sh`
5. `rm -rf /tmp/catalyst.xcresult /tmp/trackd-catalyst.log`
Expected: 全部 exit 0，`GATE PASS`。

- [ ] **Step 3: 运行 iOS Simulator 编译构建**

Run: `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
Expected: `** BUILD SUCCEEDED **`。

- [ ] **Step 4: 运行 SwiftLint / 工程质量门禁与隔离禁区核查**

Run:
1. `./scripts/quality-check.sh --swift`
2. `git diff --name-only $(git merge-base HEAD origin/main)..HEAD`（本分支自 `3c13ecea` 分叉以来的全部变更）
Expected: `./scripts/quality-check.sh --swift` 0 error / 无新增 SwiftLint 债务；变更列表**绝对不含** `backend/`、`docs/runbooks/`、`tools/`、`Drawing/`、`Render/`、`TrainingView.swift`、`TrainingEngine.swift`、`SettlementContent.swift`、`SettlementView.swift`。

- [ ] **Step 5: Commit（如有基线同步文件）**

```bash
git add .github/scripts/catalyst-total-baseline.txt .github/scripts/catalyst-uikit-baseline.txt
git commit -m "chore(ci): sync catalyst baselines for Track D tests"
```

---

## Self-Review Checklist

- [x] **Spec coverage**：Spec §4.1–§4.6 全部类型/函数/文案/保护规则与 §5 全部验证门禁均有明确 Task 承接。
- [x] **Step scan**：每步只含明确测试断言、签名、文件路径与检查命令，无 `TBD`/`handle edge cases` 空洞措辞，亦未把百行视图源码直接抄成脚本。
- [x] **Type consistency**：`HomeContentOptions`、`HomeSessionContext`、`HomeViewActions`、`CachedSetDisplayMetadata`、`CacheDeleteOutcome`、`CacheClearOutcome`、`CacheManagementService`、`DetailedAcceptanceOutcome`、`SettingsPanelDependencies`、`SettingsPanelActions` 在前置定义与后续消费任务中名称、参数列表和返回值完全一致。
- [x] **Review Focus pinned**：5 条高危边界分别明确钉死于 Task 1、Task 2、Task 4、Task 5、Task 7 的单测与检查中。
- [x] **Proportion**：Plan 聚焦接口签名、约束与测试断言，篇幅紧凑于 Spec。

---

## Plan Review 记录

### Review Routing V1.7.1 报告摘要

- **Review**: `Plan Review`（W3 阶段实施计划独立评审）
- **Tier**: `L2`
- **Reviewer requested**: `opencode-go/glm-5.3`（`go_glm53`，thinking `high`，只读工具 `read, grep, glob`）
- **Runtime observed**:
  - Round 1: `opencode-go` / `glm-5.3`（exit 0，6909 JSONL events，48 次只读工具调用：`read: 31, grep: 14, glob: 3`）
  - Round 2: `opencode-go` / `glm-5.3`（exit 0，4480 JSONL events，26 次只读工具调用：`read: 12, grep: 11, glob: 3`）
  - Round 3: `opencode-go` / `glm-5.3`（exit 0，798 JSONL events，6 次只读工具调用：`read: 3, grep: 3`）
- **Reason**: W3 Plan Review 强制门禁；核查 Spec 覆盖度、Task 顺序可编译性、SwiftLint/并发契约、`catalyst-gate.sh` 与基线脚本可执行性及 TDD/源码守卫钉死程度。
- **Outcome**: `PASS`（Round 3 确认 Critical = 0, Major = 0, Remaining blockers = none）
- **Rounds**: `3`
- **Failed invocations**: `0`
- **Fallback / escalation**: `none`
- **Budget extensions**: `none`
- **Unresolved blockers**: `none`

### Round 1 → Round 3 关键闭环

1. **Task 6→Task 7 过渡态全平台可编译**：Task 6 暂留无 deprecation 的 7 参 `HomeView` Popover init 与 `.popover(isPresented:)` 渲染并通过 iOS Simulator 编译门，Task 7 切换 `AppRootView` 后再一并移除。
2. **源码守卫扫描器精确分流**：修正 `SourceGuardScanner.squeezedSource` 丢弃字符串字面量的陷阱——代码标识守卫走 `squeezedSource`，而 3A/4b 中文 UI 文案守卫直接读取原始 UTF-8 文件内容校验。
3. **Catalyst 门禁与 CI 同口径基线同步**：明确 `-only-testing:KlineTrainerContractsTests`、`-resultBundlePath /tmp/catalyst.xcresult` 与 `.github/scripts/catalyst-gate.sh <log-path>`，并区分 `uikit-expected-tests.py`（`catalyst-uikit-baseline.txt`）与总用例数基线（`catalyst-total-baseline.txt`）。
4. **领域分层与边界钉死**：将 `DownloadBatchProgress.swift` 归入 `DownloadAcceptance/` 消除 UI 分层耦合；明确保留 `DownloadBatchFeedback` 向后兼容契约；补充 `HistoryDialogPresentation.shouldReloadHomeOnSheetDismiss` 与 `TrackDUIViewSourceGuardTests` 钉死 Review Focus #4/#5 与决策 2A/3A。
