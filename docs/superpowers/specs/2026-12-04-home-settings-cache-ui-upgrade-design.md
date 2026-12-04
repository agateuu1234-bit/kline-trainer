# 首页、设置菜单与离线缓存管理 UI 全面升级设计规范

> **状态**：已通过独立 L2 Spec Review，待用户审批（Spec v2）
> **分支基线**：`feat/home-settings-cache-ui-upgrade`（基于 `origin/main` `3c13ecea`，含 `97b6f7fc` 及 PR #225 / #234 / #235 / #239）
> **工作流级别**：W3（`Workflow Routing V1.0.0`：`brainstorming` 拍板 → 正式 Spec + 独立 L2 Spec Review → 同步原型 → 正式 Plan + 独立 L2 Plan Review → TDD 实施 → 全套验证 + 独立 Pre-PR Review）
> **视觉原型**：[docs/superpowers/mockups/2026-12-04-home-settings-redesign.html](../mockups/2026-12-04-home-settings-redesign.html)
> **并发契约锚点**：`docs/governance/m05-concurrency-contract.md`（`@MainActor`、`Sendable`、跨 actor 传递、独立 `DatabaseQueue`、文件系统安全操作）

---

## 一、背景、目标、非目标与并行隔离红线

### 1.1 背景与目标

当前版本的首页（`HomeView`）、历史弹窗（`HistoryActionSheet`）与设置入口（`SettingsPanel` 以 Popover 承载）功能已完整但视觉密度与交互组织偏早期原型：
1. 首页仅有纯文本三行统计、普通主按钮与素面历史列表，缺少资金驾驶舱概览、收益走势可视化、历史筛选与快速缓存库存入口；
2. 设置入口受限于 `320×480` Popover 容器，无法承载离线缓存库存概览、批量下载实时逐项进度条与取消控制、缓存明细管理与删除、以及清晰的初始资金 / 佣金试算二级页；
3. 历史居中操作卡片缺乏本局盈亏、最大回撤与买卖次数摘要，用户需返回列表核对。

本次升级旨在：
- 将首页升级为 iOS HIG + A 股红涨绿跌风格的资金驾驶舱 + 筛选式训练记录列表，支持深浅主题与隐私遮罩；
- 将设置入口从锚定齿轮 Popover 升级为 iOS `Sheet` + `NavigationStack` + `InsetGrouped` 四分组菜单，并落成「离线缓存管理」「初始资金」「佣金与免 5」三大二级页及非破坏性重置资金确认窗；
- 在离线缓存管理页提供真实的磁盘占用与 `N / 20 组` 库存概览、支持 1~20 组批量下载的**逐项实时进度条 + 协作取消**、以及带**未完成对局保护规则**的单条删除与清空全部本地缓存功能；
- 保持所有纯格式化、筛选、Sparkline 归一化、佣金试算、缓存占用计算与下载进度状态机仅 `import Foundation`，可在 host `swift test` 下全覆盖单测。

### 1.2 非目标与冻结边界

1. **契约与 Schema 冻结**：不修改 `CONTRACT_VERSION`（保持 `"1.17"`），不修改 `TRAINING_SET_SCHEMA_VERSION`（保持 `2`），不新增任何 SQLite schema 迁移，不修改 `AppSettings` 的持久化字段结构。
2. **结算页不变**：本次不修改 `SettlementContent.swift` 与 `SettlementView.swift` 的格式与交互。
3. **不新增后端接口**：不修改 `APIClient` 协议与后端 REST API，批量下载继续复用 `reserveTrainingSets` + `DownloadAcceptanceRunner`。
4. **严格并行隔离禁区（严禁修改）**：
   - `backend/**`
   - `docs/runbooks/**`
   - `tools/**`
   - `ios/**/Drawing/**`
   - `ios/**/Render/**`
   - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
   - `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingEngine.swift`

---

## 二、用户已拍板的强制修订与细节决议（全部锁定）

| 编号 | 议题 | 最终拍板决议 | 对现有行为 / 原型的修订 |
|---|---|---|---|
| **强制修订 1 + 1A** | 盈亏金额与百分比正负号 | **金额与收益率百分比均不显示 `+` / `-` 正负号**；全部以 A 股**红涨绿跌**语义色表达（盈利红 / 亏损绿 / 持平默认色），资产卡累计收益率胶囊附带 `↗`（涨）/ `↘`（跌）箭头（持平无箭头）。历史弹窗「最大回撤」展示无符号回撤幅度（如 `2.85%`）。 | **需求变更声明**：显式修订 Wave 2 U1 决议 D8 与 `HomeContentTests` 原先断言 `+¥` / `-¥` / `+2.34%` 的用例，同步更新 `HomeContent.formatProfitAndRate` 及其单测；同步去掉 HTML 原型中的 `+`/`-` 正负号。结算页 `SettlementContent` 不改。 |
| **强制修订 2 + 默认 1** | 盲测防剧透红线 | 首页「继续训练」主按钮**严禁展示进行中对局的股票名称、股票代码、训练组文件名或时间区间**。副标题固定为匿名文案：`有未完成对局 · 点击继续训练`（零额外训练组 SQLite I/O）。**离线缓存管理页「已缓存明细列表」保留并正常展示股票名称、代码与起止日期**。 | 修订 HTML 原型中「继续训练」副标题与点击 Toast 里的 `000001.SZ` 剧透文本；`HomeContent` 与 `HomeView` 不向进行中主 CTA 传入任何标的标识。 |
| **决策 2A** | 资产隐私眼睛开关 | 首页资产卡「眼睛隐藏开关」为**仅内存会话态**（`HomeView` `@State`），每次冷启动默认显示金额；不持久化到 `AppSettings` / SQLite / `UserDefaults`。 | 与原型交互一致，零存储改动。 |
| **决策 3A** | P6 画线占位行 | 设置主菜单「外观与偏好」分组**不展示**「画线默认设置（P6 规划中）」灰态占位行，待 P6 落地时接入。 | 从 HTML 原型中移除该占位行。 |
| **决策 4A** | 缓存删除遇未完成对局保护 | 采用**单删保护 + 清空跳过**（详见 §4.5）：被 `pending_training` 或 `pending_replay` 引用的缓存行标「对局占用」徽标并禁用删除；「清空全部」二次确认说明会跳过占用项，仅清理空闲缓存并 Toast 诚实汇总；若读取 pending 状态失败则 **fail-closed 禁止删除**。 | 补充至 HTML 原型与生产删除门禁；清空全部不再错误假设清空全部可释放被占用的对局数据。 |
| **默认 2** | 缓存明细范围与容量上限 | 明细列表展示**全部已缓存项**（最多 `DefaultFileSystemCacheManager.maxCachedSets = 20` 组，后台只读 `.sqlite` `meta` 表），容量条对齐真实上限 `20` 组，展示 `已占 XX.X MB · N / 20 组`。 | 修订 HTML 原型硬编码的「前 4 组」与「100 MB 建议上限」。 |

---

## 三、架构方案对比（Approaches）

| 方案 | 描述 | 权衡与结论 |
|---|---|---|
| **方案 1（选用）**：Foundation-only 纯值层 + 模块化 SwiftUI Sheet/NavigationStack + 窄只读缓存元数据检视 & 可取消进度批下载 | 1. 保留并扩充 `HomeContent`、`HistoryActionContent`、`SettingsPanelContent` 纯值类型，新增 `HomeSparkline`、`CacheManagementContent`、`CacheDownloadProgressState`（均仅 `import Foundation`）；<br>2. 将 `SettingsPanel` 拆分为根菜单 + 3 个二级视图文件，控制单文件体积与复杂度符合 `.swiftlint.yml`；<br>3. 通过 `TrainingSessionCoordinator` / `AppRouter` 既有依赖提供只读缓存元数据读取与 `pending` 占用查询；在 `DownloadAcceptanceRunner` 新增 `runBatchDetailed` 支持逐项进度与协作取消。 | **选用理由**：<br>- 零 DB schema / `CONTRACT_VERSION` 变更，不破坏 `AppContainer.init` / `AppRouter.init` / `HomeView` 旧 5 参 init 等既有公开契约；<br>- 所有计算与状态机可在 macOS/Linux host `swift test` 确定性测试；<br>- 遵循 `m05-concurrency-contract.md`，后台打开训练组 SQLite 仅用既有 `TrainingSetDBFactory` 并在 `defer` 中关闭。 |
| **方案 2（拒绝）**：继续保留 Popover 或把元信息扫描硬塞进 `CacheManager.listAvailable()` | 修改 `CacheManager` 协议与 `DefaultFileSystemCacheManager` 内部列表扫描打开每个 SQLite `meta` 表。 | **拒绝理由**：<br>- `listAvailable()` 处于同步热路径（如 `AppRouter.loadHome()`、`startTraining()`），强制打开最多 20 个 SQLite 读取 `meta` 表会阻塞调用方与 serial `DispatchQueue`，并强迫修改 `InMemoryCacheManager` 与大量 P5 测试；<br>- Popover 空间无法合理承载进度条与明细列表。 |
| **方案 3（拒绝）**：引入 sidecar JSON 文件或新 SQLite 表记录缓存元信息 | 每次下载时额外写一份缓存索引文件或新增 `app.sqlite` 表。 | **拒绝理由**：违背 P5 「metadata filesystem-derived、无 sidecar」既定原则，且需要迁移与双写一致性维护，属于过度设计。 |

---

## 四、详细模块设计与接口契约

> **代码规模守卫**：所有新建与修改的 Swift 文件均遵守仓内 `.swiftlint.yml` 阈值（单文件 `< 500` 行 warning、单类型 `< 350` 行 warning、单函数 `< 60` 行 warning、圈复杂度 `< 10` warning、函数嵌套 `<= 3`、**所有新增/改写的公开函数与构造器参数 `<= 6`**；既有的 8 参旧 compat `HomeContent.init` 保持原样不增参）。

### 4.1 首页纯值层：`HomeContent.swift` + `HomeSparkline.swift`

#### 4.1.1 筛选与正负号规则

- 新增 `HomeHistoryFilter: String, Equatable, Sendable, CaseIterable`：
  - `.all`（`"全部"`）
  - `.profit`（`"盈利"`，过滤 `row.sign == .positive`）
  - `.loss`（`"亏损"`，过滤 `row.sign == .negative`）
  - `.active`（`"进行中"`，过滤 `row.replayInProgress || row.reviewMarker == .inProgress`）
  - `.reviewed`（`"已复盘"`，过滤 `row.reviewMarker == .saved`）
  - 静态顺序：`allCases = [.all, .profit, .loss, .active, .reviewed]`；提供 `label: String`。
- **正负号格式化规则（强制修订 1 + 1A）**：
  - `HomeContent.formatProfitAndRate(profit: Double, returnRate: Double) -> String`：
    - 返回格式：`"¥ \(groupedDecimal(abs(profit)))（\(String(format: "%.2f", abs(returnRate) * 100))%）"`。
    - 示例：`profit = 2345.67, returnRate = 0.0234` → `"¥ 2,345.67（2.34%）"`；`profit = -1234.56, returnRate = -0.0123` → `"¥ 1,234.56（1.23%）"`；`profit = 0, returnRate = 0` → `"¥ 0.00（0.00%）"`；`-0.0` 同理归零且无符号。
  - `HomeContent.formatUnsignedCapital(_ value: Double) -> String`：`"¥ \(groupedDecimal(abs(value)))"`，用于较初始资金差额。
  - `HomeContent.formatUnsignedPercent(_ ratio: Double) -> String`：`String(format: "%.2f%%", abs(ratio) * 100)`，用于累计收益率胶囊（不含 `+`/`-` 与箭头符号，箭头由视图层按 `cumulativeReturnSign` 渲染）。
  - `HomeContent.formatInitialCapitalWanShort(_ yuan: Double) -> String`：为保持 `HomeContent` 与 sibling UI content 解耦（沿用 U6 D4），`HomeContent` 自包含轻量 POSIX 万元格式化静态函数（`maxFractionDigits = 2`，去无意义尾零，如 `1_000_000 → "100 万"`、`105_000 → "10.5 万"`、`123_400 → "12.34 万"`；非法/负值 → `"0 万"`），与原型 `fmtWan` 保持一致。

#### 4.1.2 `HomeHistoryRow` 与 `HomeContent` 属性扩展

- `HomeHistoryRow` 保留全部既有字段（含 `id`、`dateTime`、`stock`、`startMonth`、`totalCapital`、`profitAndRate`、`sign`、`replayInProgress`、`reviewMarker`，其中 `totalCapital` 继续保持 `formatCapital(record.totalCapital)` 以守住既有 `HomeContentTests.rowFields()`），并新增：
  - `public let stockName: String`
  - `public let stockCode: String`
  - `public let settledCapital: String`（基于 `max(0, record.totalCapital + record.profit)` 计算；若任一值为非有限数兜底 `"¥ 0.00"`。因 `PendingSlotCleaner.buildSettlementRecord` 将 `TrainingRecord.totalCapital` 存为该局**起始资金**，故列表显示「结算资金」必须读 `row.settledCapital`）
  - 保留 `stock == "\(stockName)（\(stockCode)）"` 全角括号格式，便于卡片行分别控制主副字号与对齐，同时不破坏现有调用方/测试对 `row.stock` 的读取。
- `HomeContent` 参数包与构造器向后兼容（遵守 `function_parameter_count <= 6` 守卫，绝不突破 `.swiftlint.yml` 的 `error: 8`）：
  ```swift
  public struct HomeContentOptions: Equatable, Sendable {
      public let initialCapital: Double
      public let availableCacheCount: Int?
      public let hasConfigError: Bool

      public init(
          initialCapital: Double = AppSettings.defaultTotalCapital,
          availableCacheCount: Int? = nil,
          hasConfigError: Bool = false
      ) {
          self.initialCapital = initialCapital
          self.availableCacheCount = availableCacheCount
          self.hasConfigError = hasConfigError
      }
  }

  public struct HomeSessionContext: Equatable, Sendable {
      public let hasPending: Bool
      public let hasCachedSets: Bool
      public let replaySlotRecordId: Int64?
      public let reviewMarkers: [Int64: ReviewMarker]

      public init(
          hasPending: Bool,
          hasCachedSets: Bool,
          replaySlotRecordId: Int64?,
          reviewMarkers: [Int64: ReviewMarker]
      ) {
          self.hasPending = hasPending
          self.hasCachedSets = hasCachedSets
          self.replaySlotRecordId = replaySlotRecordId
          self.reviewMarkers = reviewMarkers
      }
  }
  ```
  - **保留**既有 8 参 `public init(statistics:configuredCapital:records:hasPending:hasCachedSets:replaySlotRecordId:reviewMarkers:timeZone:)` 原封不动（内部转发并传入 `options: .init()`），守住全部现有测试与调用点零改动编译。
  - 新增 **6 参**主 `public init(statistics:configuredCapital:records:sessionContext:options:timeZone:)`（参数数 `6 <= 6` 守卫），供 `AppRouter.buildHomeSnapshot` 与新增单测调用。
  - 当 `options.availableCacheCount` 为 `nil` 时，按 `hasCachedSets ? 1 : 0` 推导；`AppRouter` 明确传入 `availableCacheCount: files.count`。
- `HomeContent` 新增只读派生属性（全部 `Equatable, Sendable`）：
  - `public let initialCapitalShort: String`（如 `"100 万"`）
  - `public let capitalDeltaText: String`（如 `"¥ 89,000.00"`，基于 `configuredCapital - initialCapital` 绝对值，无正负号）
  - `public let capitalDeltaSign: ProfitSign`（`> 0` `.positive`、`< 0` `.negative`、`== 0` 或非有限 `.zero`）
  - `public let cumulativeReturnRateText: String`（如 `"8.90%"`，若 `initialCapital <= 0` 或非有限或 `configuredCapital` 非有限 → `"0.00%"` 且 `cumulativeReturnSign = .zero`）
  - `public let cumulativeReturnSign: ProfitSign`
  - `public let availableCacheCount: Int`（`max(0, availableCacheCount ?? (hasCachedSets ? 1 : 0))`）
  - `public let cachePillText: String`（`availableCacheCount > 0 ? "\(availableCacheCount) 组可用" : "无缓存"`）
  - `public let primaryActionSubtitle: String`：
    - 若 `isResuming`：`HomeContent.anonymousResumeSubtitle`（固定为 `"有未完成对局 · 点击继续训练"` —— **严禁包含股票名称、代码、文件名或时间区间**）；
    - 否则若 `hasCachedSets`：`"随机抽取真实 K 线 · 本地库存 \(availableCacheCount) 组"`；
    - 否则：`"请先从飞牛 NAS 下载离线训练组缓存后开始训练"`。
  - `public let shouldShowEmptyCacheGuide: Bool`（`!isResuming && !hasCachedSets`）
  - `public let hasConfigError: Bool`
  - `public let sparkline: HomeSparkline`
  - 隐私遮罩静态常量（`HomeContent.PrivacyMask`）：
    - `balance = "¥ ••••••••"`
    - `delta = "••••"`
    - `rate = "•••%"`
    - `rowProfitAndRate = "••••••"`
    - `rowCapital = "¥ ••••••"`
  - `public func filteredRows(for filter: HomeHistoryFilter) -> [HomeHistoryRow]`（纯函数过滤，保持 `rows` 既有倒序）。

#### 4.1.3 `HomeSparkline`（新建 `HomeSparkline.swift`，仅 `import Foundation`）

- 结构定义：
  ```swift
  public struct HomeSparklinePoint: Equatable, Sendable {
      public let x: Double // [0, 1]
      public let y: Double // [0, 1]，0 = 底部（最小值），1 = 顶部（最大值）
  }

  public struct HomeSparkline: Equatable, Sendable {
      public let points: [HomeSparklinePoint]
      public let trendSign: ProfitSign
      public var isEmpty: Bool { points.isEmpty }
      public var isSinglePoint: Bool { points.count == 1 }
  }
  ```
- 计算规则（`HomeSparkline.build(from records: [TrainingRecord], maxPoints: Int = 30)`）：
  1. 过滤 `record.id != nil` 且 `totalCapital.isFinite`、`profit.isFinite`，按时间正序排序（`createdAt asc, id asc`）；若超过 `maxPoints`（默认 30），取最近 `maxPoints` 条。
  2. 空列表 → `points = []`, `trendSign = .zero`。
  3. 对每一局提取其局后资金值 `max(0, record.totalCapital + record.profit)`；同时为体现从首局起点的变化，若序列仅有 1 条记录，点列为 `[startCap, endCap]`（仅当两者不同且有效时绘制 2 点线段；若相等或仅 1 个有效值则呈水平线/单点），或更简洁统一地：**首局起点 `records[0].totalCapital` + 各局结算后资金 `[max(0, r.totalCapital + r.profit)]`**（仅取有限值）。
     - 这样即使只有 1 局盈利/亏损记录，Sparkline 也能真实画出从该局起始资金到结算资金的一段上升/下降斜线（若该局持平，两点等值映射到 `y = 0.5` 水平线）；0 局时 `points = []` 优雅降级为虚线水平引导线。
  4. 归一化：`count == 1` 时 `x = 0.5, y = 0.5`；`count > 1` 时 `x = Double(i) / Double(count - 1)`，若 `maxVal == minVal` 则全部 `y = 0.5`（杜绝除零），否则 `y = (v - minVal) / (maxVal - minVal)`。
  5. `trendSign`：比较末点与首点原值（`last > first → .positive`，`last < first → .negative`，否则 `.zero`）。

---

### 4.2 首页视图层：`HomeView.swift` + `HomeAssetCardView.swift` + `HomeSurfaceTheme.swift`

#### 4.2.1 跨平台色彩与样式辅助（`HomeSurfaceTheme.swift`）

- 遵循 `Theme.swift` 已有双色板语义与 `#if canImport(UIKit)` 模式，定义语义色与表面 token（仅供首页/设置/历史弹窗等 UI 消费，不修改 `AppPalette` / `AppColorTokens`）：
  - 红涨绿跌语义色映射函数：`profitSemanticColor(for sign: ProfitSign, colorScheme: ColorScheme)`：
    - `.positive` → 浅色 `#D62828` / 深色 `#F24950`
    - `.negative` → 浅色 `#1F9D55` / 深色 `#2ECC71`
    - `.zero` → `.primary`
  - 卡片底色、画布底色、分割线、弱强调底色等按 `ColorScheme`（`.light` / `.dark`）分别映射原型 CSS Token（如浅色画布 `#F2F3F7` / 卡片 `#FFFFFF`，深色画布 `#0B0C0F` / 卡片 `#16181F`），保证白天与夜间模式下层级、对比度与原型高度一致。

#### 4.2.2 `HomeView.swift` 接口兼容与结构拆分

- **类型与旧 init 兼容守卫**：
  - `public struct HomeView: View` 保持**非泛型 concrete 类型**（满足 `HomeViewSourceCompatTests`）。
  - 保留旧 5 参 `public init(content:onStartTraining:onContinueTraining:onSelectRecord:onOpenSettings:)`（无 `@available(*, deprecated)`），默认将 `onOpenCacheManagement` / `onOpenInitialCapital` / `onRecoverSettings` 路由至 `onOpenSettings()`。
  - 新增主 `public init(content: HomeContent, actions: HomeViewActions)`（仅 **2 参**，彻底避免 SwiftLint `function_parameter_count` warning/error；取代原携带 `isSettingsPresented` / `settingsContent` 的 7 参 Popover init，因全仓 grep 确认仅 `AppRootView.swift` 与 `HomeView.swift` `#Preview` 使用该 7 参 init）：
    ```swift
    public struct HomePrimaryActions {
        public let onStartTraining: () -> Void
        public let onContinueTraining: () -> Void
        public let onSelectRecord: (Int64) -> Void
        public init(
            onStartTraining: @escaping () -> Void,
            onContinueTraining: @escaping () -> Void,
            onSelectRecord: @escaping (Int64) -> Void
        )
    }

    public struct HomeSettingsNavigationActions {
        public let onOpenSettings: () -> Void
        public let onOpenCacheManagement: () -> Void
        public let onOpenInitialCapital: () -> Void
        public let onRecoverSettings: () -> Void
        public init(
            onOpenSettings: @escaping () -> Void,
            onOpenCacheManagement: @escaping () -> Void,
            onOpenInitialCapital: @escaping () -> Void,
            onRecoverSettings: @escaping () -> Void
        )
    }

    public struct HomeViewActions {
        public let primary: HomePrimaryActions
        public let settings: HomeSettingsNavigationActions
        public init(primary: HomePrimaryActions, settings: HomeSettingsNavigationActions)
    }
    ```
    - 保留旧 5 参 `HomeView.init(content:onStartTraining:onContinueTraining:onSelectRecord:onOpenSettings:)`（5 参 <= 6，无 `@available(*, deprecated)`）构造 `HomeViewActions` 转发给新 `init`（默认将 cache/capital/recover 路由至 `onOpenSettings`）。所有新老公开 `init` 参数数均 `<= 5`。
- **状态**：
  - `@State private var isPrivacyHidden = false`（决策 2A：仅内存会话态）
  - `@State private var selectedFilter: HomeHistoryFilter = .all`
  - `@Environment(\.colorScheme) private var colorScheme`
- **布局分区（从上到下，装在 `ScrollView` 内，保持各区域间距与可滚动性）**：
  1. **顶栏 (`homeHeader`)**：
     - 左侧：K 线双烛品牌图标（红阳线 + 绿阴线）+ 标题 `"K 线训练器"` + 副标题 `"A 股多周期实战复盘训练"`。
     - 右侧：`cachePillButton`（状态圆点：有缓存绿色 / 无缓存橙黄色 + `content.cachePillText` 等宽字体 + 点击触发 `onOpenCacheManagement()`）+ 圆形 `gearshape` 设置按钮（`.accessibilityLabel("设置")`，点击触发 `onOpenSettings()`）。
  2. **配置异常非阻塞恢复横幅（仅 `content.hasConfigError == true` 时显示）**：
     - 文案：`"本地设置读取异常，当前使用安全默认值，历史对局未受影响"`。
     - 右侧按钮：`"前往恢复"`（点击触发 `onRecoverSettings()`，打开设置 Sheet 并定位/高亮系统与状态中的「重试加载 / 重置默认」受控恢复流程，**严禁**跳过 `SettingsStore.retryReload` 两步守卫直接重置）。
  3. **资产驾驶舱卡 (`HomeAssetCardView`)**（拆至独立文件控制单文件行数）：
     - 顶行：`"总资金 (CNY)"` + 眼睛图标按钮（切换 `isPrivacyHidden`，`.accessibilityLabel(isPrivacyHidden ? "显示资金" : "隐藏资金")`）+ 右侧累计收益率胶囊（隐私态显示 `•••%`；非隐私态：`cumulativeReturnSign` 为正显示 `↗ XX.XX%` 红底红字、为负显示 `↘ XX.XX%` 绿底绿字、为零显示 `0.00%` 灰底）。
     - 主数值行：大字号等宽 `.monospacedDigit()` `content.totalCapital`（隐私态 `¥ ••••••••`）+ 副行 `"较初始资金 "` + 语义色等宽差额 `content.capitalDeltaText`（无正负号，隐私态 `••••`）；右侧 `HomeSparklineCanvas`（SwiftUI `Path` 绘制填充渐变与折线 + 末点圆点；`isEmpty` 时绘制淡色水平虚线基线）。
     - 三栏 KPI 条：`"总局次"`（`content.totalSessions`）、`"胜率"`（`content.winRate`）、`"初始资金 >"`（`content.initialCapitalShort`，整格可点触发 `onOpenInitialCapital()`）。
  4. **主操作 CTA (`primaryCTASection`)**：
     - 当 `content.shouldShowEmptyCacheGuide == true`：展示虚线橙黄边框引导卡（标题 `"暂无可用离线训练数据"` + 副标题 + 实心按钮 `"前往下载离线缓存"` 触发 `onOpenCacheManagement()`）。
     - 当 `content.isResuming == true`：蓝色渐变主按钮，左侧播放图标 + 绿色在线脉冲圆点，标题 `"继续训练"`，副标题固定匿名 `"有未完成对局 · 点击继续训练"`，右侧 `"继续"` 徽章，点击触发 `onContinueTraining()`。**严禁出现任何股票名称、代码或进度数字。**
     - 其余态：蓝色渐变主按钮，标题 `"开始训练"`，副标题 `"随机抽取真实 K 线 · 本地库存 \(content.availableCacheCount) 组"`，右侧 `"开局"` 徽章，点击触发 `onStartTraining()`。
  5. **训练记录区 (`historySection`)**：
     - 标题行：`"训练记录"` + 右侧 `"显示 \(filtered.count) / \(content.rows.count) 条"`。
     - 横向滚动筛选胶囊：`HomeHistoryFilter.allCases`（`全部 / 盈利 / 亏损 / 进行中 / 已复盘`）。
     - 记录列表：`LazyVStack(spacing: 9)`（或全量卡片行）；空过滤态提示 `"当前筛选下暂无训练记录"`（总空历史提示 `"暂无训练记录"`）。
     - 单行卡片：左侧 `3.5pt` 竖条（红/绿/灰按 `row.sign`）+ 首行左侧 `row.stockName` + `row.stockCode`、右侧 `row.profitAndRate`（等宽数字、语义色、无正负号；隐私态 `••••••`）+ 次行 `row.dateTime` 与 `"起点 \(row.startMonth)"` + 末行 `"结算资金 \(row.settledCapital)"`（隐私态 `¥ ••••••`）与右侧正交角标（`再次训练中` / `复盘中` / `已复盘`）。点击整行触发 `onSelectRecord(row.id)`。

---

### 4.3 历史居中操作弹窗：`HistoryActionContent.swift` + `HistoryActionSheet.swift`

- **`HistoryActionContent`（仅 `import Foundation`）**：
  - 新增默认参数 `timeZone` 保持单参调用兼容性：
    ```swift
    public init(record: TrainingRecord, timeZone: TimeZone = .current)
    ```
  - 新增只读属性（全部 `Equatable, Sendable`）：
    - `public let stockName: String`
    - `public let stockCode: String`
    - `public let subtitle: String`（`"\(dateTime) · 起点 \(startMonth)"`，`dateTime` 使用 `yyyy-MM-dd HH:mm` + POSIX locale + 注入 `timeZone`）
    - `public let profitText: String`（**无正负号**，如 `"¥48,620.50"` 或整元去 `.00` `"¥48,620"` —— `¥` 接 `abs(profit)` POSIX 千分位；`abs(profit)` 保留 2 位小数并省略无意义 `.00` 尾零，与原型 `fmtCapitalShort` 一致。**格式差异说明**：首页卡片列表 `formatProfitAndRate` 固定保留 2 位小数以对齐金额列，弹窗 3 列紧凑摘要卡参照原型省略整元 `.00` 以节省横向宽度）
    - `public let profitSign: ProfitSign`（`> 0` `.positive`、`< 0` `.negative`、其余 `.zero`）
    - `public let maxDrawdownText: String`（**无正负号**回撤幅度：`String(format: "%.2f%%", abs(record.maxDrawdown) * 100)`，非有限值兜底 `"0.00%"`）
    - `public let tradesSummaryText: String`（`"买\(record.buyCount) / 卖\(record.sellCount)"`）
- **`HistoryActionSheet`（SwiftUI 壳）**：
  - 保持全屏 `ZStack` + 半透明遮罩（点击调 `onCancel()`）+ 居中 `.regularMaterial` 卡片（圆角 `22`、`maxWidth: 306`、描边 + 阴影），保持原有 `init(record:hasResumableReplay:hasReviewInProgress:onReview:onReplay:onCancel:)` 与 `nonisolated static func replayButtonTitle` / `reviewButtonTitle`。
  - 卡片内容按原型升级：
    - 顶部标题（`stockName` 粗体 + `stockCode` 次要等宽色）与 `subtitle`；
    - 3 列摘要条（灰色圆角容器）：`本局盈亏`（语义红/绿/默认色 + 等宽 `profitText`，无正负号）、`最大回撤`（等宽 `maxDrawdownText`）、`买卖次数`（等宽 `tradesSummaryText`）；
    - 两枚全宽带图标操作按钮：
      1. 蓝色弱强调主钮：`chart.line.uptrend.xyaxis` + `Self.reviewButtonTitle(inProgress: hasReviewInProgress)` + 右箭头；
      2. 卡片常规钮：`arrow.counterclockwise` + `Self.replayButtonTitle(hasResumableReplay: hasResumableReplay)` + 右箭头。

---

### 4.4 设置入口、路由与二级页架构

#### 4.4.1 路由与呈现方式升级 (`SettingsRoute.swift` + `AppRouter.swift` + `AppRootView.swift`)

- 新建 `SettingsRoute.swift`（仅 `import Foundation`）：
  ```swift
  public enum SettingsRoute: Hashable, Sendable {
      case root
      case cache
      case capital
      case commission
  }
  ```
- **`AppRouter` 变更**：
  - 保持 `AppRouter.Modal`（`.settings` / `.history(TrainingRecord)` / `.settlement(TrainingRecord)`）零关联值 `.settings` 不变，守住 `HistoryDialogPresentationTests` 与既有用例。
  - 新增 `public private(set) var settingsInitialRoute: SettingsRoute = .root`。
  - `openSettings(route: SettingsRoute = .root)`：设置 `settingsInitialRoute = route` 并 `activeModal = .settings`（保持无参 `openSettings()` 源兼容，默认 `.root`）。
  - 新增关闭设置方法：`public func dismissSettings()`（置 `activeModal = nil`），并仅在**设置 Sheet 关闭**时触发 `Task { await router.loadHome() }`（`AppRootView` 记录最近一次通过 `.sheet(item:)` 打开的 modal 类型或仅在从 `.settings` 关闭时触发，避免 `.settlement` 关闭时与 `confirmSettlement()` 发生重复 `loadHome()`；同时覆盖点「完成」关闭、手势下滑关闭与「保存并重置当前资金」后自动关闭）。
  - **显式数据注入（`AppRouter.buildHomeSnapshot` / `loadHome`）**：
    - `loadHome()` 从单次 `let availableFiles = cache.listAvailable()` 中同时派生 `hasCachedSets = !availableFiles.isEmpty` 与 `availableCacheCount = availableFiles.count`（零额外目录扫描）；
    - `buildHomeSnapshot` 明确通过 `HomeSessionContext` 与 `HomeContentOptions(initialCapital: settings.settings.initialCapital, availableCacheCount: availableCount, hasConfigError: settings.loadError != nil)` 注入当前初始资金与设置异常状态，确保首页资产卡收益率、较初始资金差额与顶部配置异常恢复横幅真实生效。
  - **异步保护性缓存管理契约（`CacheManagementService`）**：
    - 为消除 `SettingsPanel` 对完整 `AppRouter` 的双向耦合与参数选型歧义，在 `KlineTrainerContracts` 定义窄 `@MainActor` 协议 `CacheManagementService`：
      ```swift
      @MainActor
      public protocol CacheManagementService: AnyObject {
          func loadCacheInventory() async -> (items: [CachedSetDisplayItem], protection: CacheProtectionState)
          func deleteCachedSet(_ file: TrainingSetFile) async -> CacheDeleteOutcome
          func clearDeletableCachedSets() async -> CacheClearOutcome
      }
      ```
    - 由 `AppRouter` 直接遵从 `CacheManagementService` 并作为单一注入源传入 `SettingsPanel`。
- **`HistoryDialogPresentation`**：
  - 保持中立行为不变（`.settings` 和 `.settlement` 经 `sheetItem` 透传，`.history` 返 `nil` 并经 `.overlay` 呈现）。
- **`AppRootView` 变更**：
  - 移除 `settingsPopoverBinding` 及 `sheetModalBinding` 中本地过滤 `.settings` 的逻辑（因为设置已从 Popover 正式升级为原生 `.sheet`）。
  - `HomeView` 通过 `HomeViewActions` 注入：
    - `onOpenSettings: { router.openSettings(route: .root) }`
    - `onOpenCacheManagement: { router.openSettings(route: .cache) }`
    - `onOpenInitialCapital: { router.openSettings(route: .capital) }`
    - `onRecoverSettings: { router.openSettings(route: .root) }`
  - `.sheet(item: sheetModalBinding, onDismiss: { Task { await router.loadHome() } })` 中 `case .settings:` 呈现升级版 `SettingsPanel(dependencies: SettingsPanelDependencies(...), actions: SettingsPanelActions(...), initialRoute: router.settingsInitialRoute)`（仅 3 参，严格 `<= 6`）。
  - 遵循 `HomeView` / `AppRootView` 既定 `.preferredColorScheme(displayModePrefersDark(settings.settings.displayMode).map { $0 ? .dark : .light })`，保证在设置主菜单切换三段式 `DisplayMode` 时 Sheet 内外即时同步深浅主题。

#### 4.4.2 设置主菜单 (`SettingsPanel.swift`)

  - `SettingsPanel` 保持向后兼容原有 **6 参** `init(settings:api:cache:acceptance:onConfirmReset:onSaveAndResetInitialCapital:)`（转发至新主构造器，`cacheService` 为 `nil`），并新增一个仅 **3 参**（严格 `<= 6`）的主构造器 `init(dependencies: SettingsPanelDependencies, actions: SettingsPanelActions, initialRoute: SettingsRoute = .root)`：
  - **`cacheService == nil` 降级契约**（兼容老 6 参调用与 SwiftUI `#Preview`）：主菜单「离线缓存管理」行摘要降级显示 `"\(cache.listAvailable().count) 组"`，进入二级页后按 `cache.listAvailable()` 展示文件名但**严格 fail-closed 禁用单删与清空全部按钮**（提示 `"未接入对局占用保护服务，暂禁清理"`）。
  ```swift
  public struct SettingsPanelDependencies {
      public let settings: SettingsStore
      public let api: any APIClient
      public let cache: any CacheManager
      public let acceptance: DownloadAcceptanceRunner
      public let cacheService: (any CacheManagementService)?

      public init(
          settings: SettingsStore,
          api: any APIClient,
          cache: any CacheManager,
          acceptance: DownloadAcceptanceRunner,
          cacheService: (any CacheManagementService)? = nil
      )
  }

  public struct SettingsPanelActions {
      public let onConfirmReset: () async throws -> Void
      public let onSaveAndResetInitialCapital: (Double) async throws -> Void
      public let onClose: (() -> Void)?
      public let onDataChanged: (() -> Void)?

      public init(
          onConfirmReset: @escaping () async throws -> Void,
          onSaveAndResetInitialCapital: @escaping (Double) async throws -> Void,
          onClose: (() -> Void)? = nil,
          onDataChanged: (() -> Void)? = nil
      )
  }
  ```
  使所有新老公开构造器均 `<= 6` 参数，且现有 `#Preview` 与旧构造点零编译破坏。
- 内部结构：`NavigationStack(path: $path)`：
  - 若 `initialRoute != .root`，在 `init` 或 `.onAppear`（仅初始化一次）将 `[initialRoute]` 写入 `path`，实现从首页库存胶囊直达「离线缓存管理」、从首页 KPI 直达「初始资金」。
  - 根视图使用 `List` + `#if canImport(UIKit) .listStyle(.insetGrouped) #endif`（macOS host 编译兜底），4 个分组：
    1. **交易与资金**：
       - `初始资金`（橙色钱包 SF Badge + 右侧 `\(SettingsPanelContent.formatInitialCapitalWan(...)) 万元 >`）→ push `.capital`
       - `佣金与免 5`（蓝色百分号 SF Badge + 右侧 `万\(formatCommissionUIInput) · \(minCommissionEnabled ? "收最低5元" : "免5") >`）→ push `.commission`
       - `重置资金`（红色刷新 SF Badge + 红色标题 + 右侧 `→ \(formatCapitalYuan(initialCapital)) >`）→ 弹出居中/Alert 非破坏性重置确认弹窗（点击确认调 `onConfirmReset()`；失败显示行内/Toast 错误，成功调 `onDataChanged` 并可收起弹窗）。
    2. **训练数据与缓存**：
       - `离线缓存管理`（青绿云下载 SF Badge + 右侧 `\(summaryText)` 如 `12 组 · 46.8 MB >`）→ push `.cache`
    3. **外观与偏好**：
       - `显示模式`（紫色调色板 SF Badge + 内联 `Picker` `.segmented`：`系统 / 白天 / 夜间`，绑定 `settings.settings.displayMode`，即时生效；`settings.loadError != nil` 时失败弹 Toast 提示先恢复配置）。
       - **不包含**任何「画线默认设置（P6 规划中）」占位行（决策 3A）。
    4. **系统与状态**：
       - `本地数据完整性`（绿色/红色盾牌 SF Badge + `settings.loadError == nil ? "正常" : "配置待恢复"`）。
       - 当 `settings.loadError != nil` 时，紧邻展示受控恢复行：**「重试读取设置」**；仅当 `retryReload()` 失败后才暴露破坏性**「恢复为默认设置」**（严格复用 `SettingsStore.retryReload()` 与 `SettingsStore.forceResetAndReload(confirmation: SettingsResetConfirmation())` 两步守卫，保留现有并发防双触 `isRecovering`）。
       - `契约与数据版本`（灰色 info SF Badge + 右侧 `Contract \(CONTRACT_VERSION) · Schema v\(TRAINING_SET_SCHEMA_VERSION)`）。
  - 顶栏右侧提供 `"完成"` 按钮（调用 `onDismiss` 或 `@Environment(\.dismiss)`），确保二级页与根页都可一键关闭 Sheet。

---

### 4.5 二级页 1 · 离线缓存管理（进度条 / 可取消下载 / 磁盘占用 / 单删与清空保护）

#### 4.5.1 纯值模型与格式化 (`CacheManagementContent.swift`，仅 `import Foundation`)

- `CacheProtectionState: Equatable, Sendable`：
  - `.known(Set<String>)`（已知受保护的 `trainingSetFilename` 集合，来自 `pending_training` 与 `pending_replay`）
  - `.unknown`（任一 pending 仓储读取抛错时的 **fail-closed** 态）
- `CachedSetDisplayMetadata: Equatable, Sendable`（将股票元信息打包，使 `CachedSetDisplayItem` 构造参数严格 `<= 5`，符合 `.swiftlint.yml` `function_parameter_count <= 6`）：
  - `stockName: String`（读取自 `.sqlite` `meta` 表；若单个文件打开/读取失败，降级显示 `file.filename` 并标 `isReadable = false`）
  - `stockCode: String`
  - `dateRangeText: String`（`"yyyy-MM-dd → yyyy-MM-dd"`，POSIX + 注入 `timeZone`；不可读时显示 `"文件待校验"`）
  - `isReadable: Bool`
- `CachedSetDisplayItem: Identifiable, Equatable, Sendable`：
  - `file: TrainingSetFile`（提供派生属性 `id: Int { file.id }`、`stockName`、`stockCode`、`dateRangeText`、`isReadable` 方便视图调用）
  - `metadata: CachedSetDisplayMetadata`
  - `sizeBytes: Int64`
  - `sizeText: String`（如 `"4.1 MB"` / `"512 KB"`）
  - `isProtectedByPending: Bool`（命中 `protectedFilenames` 或 `protectionState == .unknown` 时视为受保护）
- `CacheStorageSummary: Equatable, Sendable`：
  - `totalCount: Int`
  - `maxCount: Int`（默认 `20`，对齐 `DefaultFileSystemCacheManager.maxCachedSets`）
  - `totalBytes: Int64`
  - `totalSizeText: String`（`formatByteSize(totalBytes)`）
  - `capacityText: String`（`"已占 \(totalSizeText) · \(totalCount) / \(maxCount) 组"`）
  - `capacityRatio: Double`（`clamp(Double(totalCount) / Double(max(1, maxCount)), 0...1)`）
  - `protectedCount: Int`
  - `deletableCount: Int`
- `CacheDeleteOutcome: Equatable, Sendable`：
  - `.deleted(freedBytes: Int64)`
  - `.blockedByPending`
  - `.blockedByProtectionUnknown`
  - `.blockedByActiveTraining`
  - `.failed(AppError)`
  - 纯函数 `toastMessage: String`：`.deleted` 返回 `"已删除缓存，释放 \(CacheManagementContent.formatByteSize(freedBytes))"`、`.blockedByPending` 返回 `"该训练组正被进行中对局占用，请先完成训练或重置资金后再删除"`、`.blockedByProtectionUnknown` 返回 `"无法确认进行中对局状态，已保护本地缓存不被删除"`、`.blockedByActiveTraining` 返回 `"当前有进行中训练页面，暂不可删除缓存"`、`.failed(let err)` 返回 `err.userMessage`（避免使用 `AppError.internalError.userMessage` 泛化文案内联覆盖业务提示）。
- `CacheClearOutcome: Equatable, Sendable`：
  - `deletedCount: Int`
  - `skippedProtectedCount: Int`
  - `failedCount: Int`
  - `freedBytes: Int64`
  - `blockedByActiveTraining: Bool = false`
  - 纯函数 `toastMessage`（如全空/全占用/部分跳过/全清的诚实文案：`blockedByActiveTraining == true` 时提示 `"当前有进行中训练页面，暂不可清空缓存"`；其余返回 `已清空 X 组（保留 Y 组进行中对局占用）`、`当前缓存均被进行中对局占用，未清理` 等）。
- `CacheManagementContent` 纯格式化函数：
  - `formatByteSize(_ bytes: Int64) -> String`（POSIX 固定确定性规则：`<= 0` → `"0 B"`；`< 1024` → `"\(bytes) B"`；`< 1_048_576` → `"\(bytes / 1024) KB"`；`>= 1_048_576` → `String(format: "%.1f MB", Double(bytes) / 1_048_576.0)`。注：总库存容量文案 `capacityText` 统一经 `formatByteSize(totalBytes)` 输出，如 `"已占 19.5 MB · 5 / 20 组"` 或空仓 `"已占 0 B · 0 / 20 组"`）
  - `formatDateRange(startEpoch: Int64, endEpoch: Int64, timeZone: TimeZone) -> String`（`"yyyy-MM-dd → yyyy-MM-dd"`，epoch 秒按 POSIX 格式化；若 `endEpoch < startEpoch` 或 `<= 0` 返回 `"时间范围未知"`）
  - `clearConfirmMessage(summary: CacheStorageSummary, protection: CacheProtectionState) -> String`：
    - 若 `protection == .unknown`：明确告知无法确认进行中对局占用，清空操作已暂停；
    - 若 `summary.protectedCount > 0`：明确告知共 `totalCount` 组（`totalSizeText`），将清理 `deletableCount` 组空闲缓存并**自动保留 `protectedCount` 组进行中对局占用**，历史训练记录保留；
    - 若 `summary.protectedCount == 0`：告知将删除全部 `totalCount` 组（释放 `totalSizeText`），历史训练记录保留，后续可随时重新下载。

#### 4.5.2 只读缓存检视与保护性删除门禁 (`CacheInventoryService` / `TrainingSessionCoordinator` & `AppRouter`)

为遵守 `m05-concurrency-contract.md` 并保持 `AppRouter.init` / `AppContainer.init` 签名向后兼容：
- 在 `TrainingSessionCoordinator`（持有 `dbFactory`、`pendingRepo`、`pendingReplayRepo`、`cache`）新增两个窄方法（或抽成 `CacheInventoryController` helper 被 `TrainingSessionCoordinator` 与 `AppRouter` 复用）：
  1. `public func inspectCacheProtection() -> CacheProtectionState`（`@MainActor` 同步只读）：
     - 读取 `try pendingRepo.loadPending()?.trainingSetFilename` 与 `try pendingReplayRepo.loadReplaySlotInfo()?.trainingSetFilename`；
     - 任一抛错 → 返回 `.unknown`（**fail-closed**，不放行删除）；
     - 两者成功 → 合并非空文件名返回 `.known(Set)`。
     - 注：使用 `loadReplaySlotInfo()` 仅读轻量元信息列，即使 `pending_replay` payload 损坏也能正确拿到被占用的 `trainingSetFilename`，不会误删或误报错。
  2. `public func inspectCachedItems(timeZone: TimeZone = .current) async -> (items: [CachedSetDisplayItem], protection: CacheProtectionState)`：
     - 先在 `@MainActor` 获取 `protection = inspectCacheProtection()` 与快照 `files = cache.listAvailable()`，同时捕获 `dbFactory = self.dbFactory`。
     - 在 `Task.detached(priority: .userInitiated)` 中逐一读取每个 `file` 的磁盘大小（`FileManager.default.attributesOfItem` 读 `.size`，缺失时兜底 `0`）与调用 `try dbFactory.openAndVerify(file: file.localURL, expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION)` + `defer { reader.close() }` + `try reader.loadMeta()`。
     - 单个 SQLite 文件损坏或读失败不导致整个列表失败，该条目降级为 `isReadable = false`、展示 `file.filename` 与 `"文件待校验"`。
     - 严格遵守 `m05`：不在 `Task.detached` 闭包内捕获 `@MainActor` 引用（仅传值类型 `TrainingSetFile`、`Sendable` `TrainingSetDBFactory`、`CacheProtectionState`、`TimeZone`）。
- 在 `AppRouter` 遵从 `CacheManagementService` 并暴露供设置页调用的异步非阻塞接口（遵守 `m05-concurrency-contract.md`：全部 `FileManager` 属性读取与 `cache.delete` 均移入 `Task.detached(priority: .userInitiated)` 执行，不在 `@MainActor` 做阻塞文件 I/O，闭包内仅捕获 `Sendable` 的 `cache` 与 `[TrainingSetFile]` 值快照，**严禁**捕获 `@MainActor` `self` 或 `coordinator`）：
  - `public func loadCacheInventory() async -> (items: [CachedSetDisplayItem], protection: CacheProtectionState)`
  - `public func deleteCachedSet(_ file: TrainingSetFile) async -> CacheDeleteOutcome`（类型化返回释放字节数或具体拦截/失败原因）：
    - **TOCTOU 防护（`@MainActor` 前置校验）**：检查 `activeTraining == nil`（若否返 `.blockedByActiveTraining`）并**重新调用** `coordinator.inspectCacheProtection()`；
    - `.unknown` → 返回 `.blockedByProtectionUnknown`；
    - `.known(protected)` 且 `protected.contains(file.filename)` → 返回 `.blockedByPending`；
    - 通过保护校验后捕获 `Sendable` `cache` 与 `file`，在 `Task.detached` 中读取文件字节大小并调用 `try cache.delete(file)`（`DefaultFileSystemCacheManager` 内部 serial queue 同步删除，离开主线程执行），成功返 `.deleted(freedBytes: bytes)`，异常经 `AppError` 兜底映射返 `.failed(appError)`。
  - `public func clearDeletableCachedSets() async -> CacheClearOutcome`：
    - 同样在 `@MainActor` 执行前校验 `activeTraining == nil` 并即时重查 `coordinator.inspectCacheProtection()` 与快照 `files = cache.listAvailable()`；
    - 若有活跃训练（`activeTraining != nil`）→ 零删除并返回 `CacheClearOutcome(..., blockedByActiveTraining: true)`；若 `.unknown` → 零删除（`skippedProtectedCount = files.count`）；
    - 将未命中 `protected` 的 `[TrainingSetFile]` 传入 `Task.detached` 逐一读取大小并调 `cache.delete(file)`，统计 `deletedCount` / `freedBytes` / `failedCount` 后回传结果（不自动清除 `pending_training` / `pending_replay`，保留进行中对局）。
    - **TOCTOU 并发说明**：设置 Sheet 仅在首页开启（覆盖期间 `startTraining()` 无法被用户触发），即便极端并发下训练开局恰好选走刚被异步删除的缓存文件，也只会触发可恢复的开局读盘报错并允许重抽/重新下载，无数据损坏风险。
    - 注：原型 `isItemProtected` 仅以 `hasPending` 模拟 `pending_training` 简写，生产代码严格同时覆盖 `pending_training` 与 `pending_replay`。

#### 4.5.3 可取消逐项进度批下载 (`DownloadAcceptanceRunner` + `CacheDownloadProgressState`)

1. **`DownloadAcceptanceRunner` 扩展**（保持原有 `run` 与 `runBatch` 完全向后兼容）：
   - 新增类型（`Sendable, Equatable`）：
     ```swift
     public enum DetailedAcceptanceOutcome: Equatable, Sendable {
         case confirmed(TrainingSetFile)
         case pendingConfirmation(TrainingSetFile, AppError)
         case failed(AppError)
         case cancelled
     }

     public struct DownloadBatchProgressUpdate: Equatable, Sendable {
         public let completedCount: Int
         public let totalCount: Int
         public let currentItemLabel: String
         public let latestOutcome: DetailedAcceptanceOutcome?
     }
     ```
   - 新增方法：
     ```swift
     public func runBatchDetailed(
         lease: LeaseResponse,
         onProgress: @escaping @Sendable (DownloadBatchProgressUpdate) async -> Void
     ) async -> [DetailedAcceptanceOutcome]
     ```
   - 执行语义与取消不变量（遵守 `m05`）：
     - 逐项顺序执行（`concurrency = 1`，避免同时写入或竞争串口），每项开始前发送一次 `onProgress(completedCount: i, totalCount: total, currentItemLabel: meta.filename, latestOutcome: nil)`。
     - **协作取消点 1（项间）**：进入下一项前检查 `Task.isCancelled`；若已取消，停止发起剩余项的 `api.downloadTrainingSet` 请求，剩余未开始项填充 `.cancelled` 并立即结束循环。
     - **协作取消点 2（项内 Step 1–5 落盘前）**：调用内部 `runDetailed(meta:leaseId:)`：
       - 若在 `api.downloadTrainingSet` 抛出 `CancellationError` 或 Step 1–5 完成 `cache.store` 前检测到 `Task.isCancelled`：清理 `tempURLs`；若已有临时 journal 行则标记 `.rejected`（reason: `"cancelled"`），若在 Step 1 前尚无 journal 行则直接退出，返回 `.cancelled`（**不计入失败，不删已有缓存**；**不变量说明**：由于 Step 6 `cache.store` 尚未发生，此时不存在与该 `leaseId` 关联的正式本地缓存文件，后续即使经 `.rejected` 路径触发 `deleteByIdLease` 清理或跳过，均绝对不会误删任何已落盘缓存）。
       - **不可逆提交点（Step 6 `cache.store` 成功后）**：一旦本地 `.sqlite` 已通过 CRC32 + 解压 + DB 校验并原子落盘进入 `cache`（journal 已记 `.stored`）：
         - **绝不因用户取消而删除该已落盘成功的包**；
         - 仍执行 `attemptConfirm`（若 `confirmTrainingSet` 自身因任务取消或断网走 `.pending(e)`，journal 留在 `.confirmPending`，本地缓存保留可供训练，下次启动由 `retryPendingConfirmations()` 自动补确认）；
         - 返回 `.confirmed(file)` 或 `.pendingConfirmation(file, error)`（若 `attemptConfirm` 收到 404/409 `.rejected`，仍按既有 13a-R2 `deleteCachedFileIfUnowned` 清理）。
     - 每项结束后发送 `onProgress(completedCount: ..., totalCount: total, currentItemLabel: meta.filename, latestOutcome: outcome)`。
2. **纯值进度状态机 (`CacheDownloadProgressState.swift`，仅 `import Foundation`)**：
   - 追踪：`isRunning: Bool`、`isCancelling: Bool`、`completedCount: Int`、`totalCount: Int`、`currentItemLabel: String`、`confirmedCount: Int`、`pendingCount: Int`、`failedCount: Int`、`cancelledCount: Int`、`failureReasons: [String]`、`summaryText: String?`、`toastMessage: String?`。
   - 提供纯值方法：
     - `mutating func begin(totalCount: Int, firstLabel: String)`
     - `mutating func applyProgress(_ update: DownloadBatchProgressUpdate)`
     - `mutating func markCancelling()`
     - `mutating func finish(outcomes: [DetailedAcceptanceOutcome], wasCancelled: Bool)`：
       - `confirmed` / `pendingConfirmation` / `failed` 诚实三分（不把 `pendingConfirmation` 误报为失败！）；
       - 若 `wasCancelled`：`summaryText = "已取消下载（已保存 \(confirmed + pending) 组，待确认 \(pending) 组）"`（简化：`pending == 0` 时 `"已取消下载（已保存 \(confirmed) 组）"`），`toastMessage = "已取消剩余下载任务"`；
       - 若正常完成：`summaryText = "完成：成功 \(confirmed) · 待确认 \(pending) · 失败 \(failed)"`，有失败或待确认原因时按去重最多 3 条生成 `toastMessage`，全部成功时 `toastMessage = "离线缓存下载完成（+\(confirmed) 组）"`；
     - `mutating func setValidationError(_ message: String)` / `setRequestError(_ message: String)`。
   - 计算属性：`progressFraction: Double`（`totalCount > 0 ? min(1, Double(completedCount) / Double(totalCount)) : 0`）、`percentText: String`（`"\(Int((progressFraction * 100).rounded()))%"`）。
3. **视图层 (`SettingsCacheManagementView.swift`)**：
   - **卡片 1 · 本地训练组库存**：总可用组数大字号展示 + `capacityText`（`已占 XX.X MB · N / 20 组`）+ 线性占用进度条（`capacityRatio`）。
   - **卡片 2 · 批量下载离线训练组**：4 个快捷档位胶囊（`3 / 5 / 10 / 20 组`）+ 输入框（复用 `SettingsPanelContent.validateDownloadCount`，范围 `1~20`）；运行中显示「正在下载 X/Y · 文件名」「百分比」「线性 `ProgressView(value:)`」「取消下载」按钮（点击置 `isCancelling` 并 `downloadTask?.cancel()`）；非运行态显示「开始下载」与 `summaryText`。
   - **卡片 3 · 已缓存明细列表**：显示全部已缓存训练组（最多 20 组），每行展示 `stockName` + `stockCode`（保留正常展示！）、`dateRangeText · sizeText`；被进行中对局占用时显示「`对局占用`」胶囊并禁用删除按钮（点击展示不可删除提示 Toast），空闲项右侧红色垃圾桶删除按钮（下载中禁用防并发竞争）；底部提供「清空全部本地缓存」按钮，点击弹二次确认对话框（提示将清理可删组数并自动保留进行中对局占用组，历史记录保留）。
   - `.onDisappear` 时若仍有下载任务在飞，自动 `downloadTask?.cancel()`，确保不泄漏悬空异步任务。

---

### 4.6 二级页 2 & 3：初始资金与佣金试算

1. **`SettingsInitialCapitalView.swift`**：
   - 快捷档位：`10 / 50 / 100 / 500 万`。
   - 万元文本输入框（实时调用 `SettingsPanelContent.validateInitialCapitalWan` 显示行内校验错误）。
   - 按钮 1：**「仅保存初始资金」**（仅当 `validateInitialCapitalWan` 返回 `.valid(yuan)` 可用，调 `settings.update { $0.initialCapital = yuan }`，刷新首页并 Toast `"已保存初始资金：XX 万元"`）。
   - 按钮 2：**「保存并重置当前资金」**（调 `onSaveAndResetInitialCapital(yuan)`，即 `AppRouter.updateInitialCapitalAndResetAndReload(yuan)`，成功后 Toast 并关闭或停留在清晰态——若按既有约定关闭 Sheet 需确保首页即时体现）。
   - 底部规则说明卡片：明确「仅保存」与「保存并重置当前资金（保留全部历史训练记录）」的区别。
2. **`SettingsCommissionView.swift` + `SettingsPanelContent.swift` 扩展**：
   - 在 `SettingsPanelContent` 新增纯值结构体与函数（仅 `import Foundation`）：
     ```swift
     public struct CommissionPreview: Equatable, Sendable {
         public let sampleOrderAmount: Double
         public let effectiveRateTenThousandth: Double
         public let estimatedFeeText: String     // 如 "¥5.00" 或 "¥1.00"
         public let ruleHintText: String         // "（已触发最低 5 元限制）" / "（已超过 5 元起收线）" / "（免 5 生效，按实际比例收取）"
         public let isMinimumTriggered: Bool
     }
     ```
     - 计算：`let rawFee = sampleOrderAmount * rate * 0.0001`（若 `rate` 非有限或 `< 0` 兜底当前已保存费率或 `0`）；`effectiveFee = minCommissionEnabled ? max(5.0, rawFee) : rawFee`；`isMinimumTriggered = minCommissionEnabled && rawFee < 5.0`；`estimatedFeeText = String(format: "¥%.2f", effectiveFee)`。
   - 视图层：
     - 快捷档位：`万1` / `万1.5` / `万2.5` / `万3`（`"1.000"`, `"1.500"`, `"2.500"`, `"3.000"`）；
     - 万分之一输入框（支持 3 位小数，复用 `SettingsPanelContent.parseCommissionUIInput` 实时校验，非法/空/负显示错误提示并禁用保存）；
     - 原生 `Toggle("最低 5 元佣金", ...)`（保持既有极性不变：`true = 不免 5 / 收最低 5 元`，`false = 免 5`，副标题明确写明 `"开启=单笔不足 5 元收 5 元；关闭=免 5"`）；
     - 实时佣金试算预览卡片（基于 `CommissionPreview(sampleOrderAmount: 10_000, ...)`）；
     - **「保存佣金设置」**按钮（将待编辑费率与开关状态持久化，若在编辑态切换开关，直接同步或连同保存，建议明确：费率输入 + 开关均通过「保存佣金设置」或开关即时绑定 + 费率按钮保存——为与既有 `SettingsPanel` 行为兼容且不意外丢编辑，保持开关即时写 `settings.update` 或局部草稿与保存钮统一提交；**设计决策**：Toggle 绑定即时更新试算，与费率一起由「保存佣金设置」提交，或 Toggle 即时保存 + 保存钮提交费率——采用**Toggle 与费率同由「保存佣金设置」保存**更符合二级子页表单心智，避免刚改完 Toggle 未点保存却部分生效的割裂感；若退出未点保存不污染配置）。

---

## 五、测试策略、源码守卫与验证门禁

### 5.1 受影响现有测试与守卫核查

1. **`HomeContentTests.swift`**：
   - 更新原断言 `+¥` / `-¥` / `+2.34%` / `-1.23%` 的用例（`profitAndRatePositive`、`profitAndRateNegative`、`profitAndRateDoubleZero`、`profitAndRateMixedZero`、`profitAndRateULP`），改为断言无正负号新格式（如 `"¥ 2,345.67（2.34%）"`、`"¥ 1,234.56（1.23%）"`、`"¥ 0.00（0.00%）"`），并保留 `sign` 语义色枚举与 signed-zero 测试；
   - 新增资产卡差额、累计收益率、除以零/非有限保护、匿名「继续训练」副标题（显式负向断言**不含**测试股票名与代码）、筛选函数 `filteredRows(for:)` 单测。
2. **`HomeViewSourceCompatTests.swift`**：保持通过（`HomeView` 仍为 bare concrete 类型 + 5 参 init 可用无 deprecation）。
3. **`HistoryActionContentTests.swift`**：保留原全角括号 `title` 用例，新增 `subtitle`（固定时区）、`profitText`（无正负号、正/负/零/小数与整元）、`profitSign`、`maxDrawdownText`（无符号）、`tradesSummaryText` 单测。
4. **`HistoryDialogPresentationTests.swift`**：`.settings` 透传 `sheetItem`、`.history` 滤除 `nil`、`sheetDismissMayApply` 守卫保持不变，验证通过。
5. **`AppRouterTests.swift`**：补充 `openSettings(route:)` 路由测试、新增 `AppRouterCacheManagementTests.swift` 覆盖：
   - `pending_training` 占用时单删拦截 + 清空跳过保护；
   - `pending_replay` 占用时单删拦截 + 清空跳过保护；
   - `pendingRepo.loadPending()` 抛错时 **fail-closed** 禁止删除；
   - 空闲缓存正常删除并刷新 `homeContent.availableCacheCount`。
6. **新增 Host 单测文件（全部仅 `import Foundation`，`swift test` 直跑）**：
   - `HomeSparklineTests.swift`（空、单局盈利/亏损/持平、多局排序、超 30 局截断、全相等防除零、非有限过滤）；
   - `CacheManagementContentTests.swift`（字节格式化、日期范围格式化、保护与容量统计、清空确认文案）；
   - `CacheDownloadProgressTests.swift`（进度百分比、取消保留已成功、pendingConfirmation 与 failed 诚实区分、最多 3 条原因去重）；
   - `DownloadAcceptanceRunnerDetailedTests.swift`（真实协同取消：`Task.cancel()` 在第 2 项下载前取消 → 第 1 项已落盘保留，剩余 `.cancelled`；取消发生在 Step 6 落盘之后 → 本地缓存保留不被误删；confirm 中断留 `.confirmPending`）；
   - `SettingsPanelContentTests.swift` 扩展 `CommissionPreview` 实时试算单测（免 5 / 最低 5 元触发线上下 / 零费率 / 非法输入兜底）。

### 5.2 四项强制验证门禁

1. **Host 单元测试**：`swift test --package-path ios/Contracts` 全绿，无跳过/放松断言。
2. **Mac Catalyst 测试与 Gate**：
   - `xcodebuild test -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'platform=macOS,variant=Mac Catalyst' ...`
   - 若新增/修改 `KlineTrainerContractsTests` 影响预期总数基线，按仓内流程通过 `python3 .github/scripts/uikit-expected-tests.py` / 更新 `.github/scripts/catalyst-total-baseline.txt` 并跑通 `bash .github/scripts/catalyst-gate.sh` 与 `bash .github/scripts/catalyst-gate.test.sh`。
3. **iOS Simulator 构建验证**：
   - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`。
4. **Swift 工程质量检查**：
   - `./scripts/quality-check.sh --swift` 核查改动范围无新增 SwiftLint 债务、无高复杂度/超长函数或类型回归。

---

## 六、风险与回滚

- **风险 1（Mac Catalyst 基线变更）**：新增 host 单测会增加测试总数，导致 `catalyst-gate.sh` 总数校验提醒更新基线。
  - **缓解**：在实施后用真实 Catalyst `xcodebuild test` 输出核对并同步基线文件，同时跑 `catalyst-gate.test.sh` 验证 gate 逻辑本身无损。
- **风险 2（后台读取缓存 SQLite `.meta` 的并发与文件锁）**：在缓存管理页打开多个 `.sqlite` 只读时，必须确保 `reader.close()` 立即释放。
  - **缓解**：统一通过 `dbFactory.openAndVerify` + `defer { reader.close() }` 同步读取后立刻关闭，且单文件异常只降级该行展示、不中断列表；下载期间禁止删除/清空按钮操作。
- **风险 3（设置 Sheet 交互变更与老消费者退路）**：移除 `HomeView` 7 参 Popover init 后，仅 `AppRootView` 需同步更新（`HomeViewSourceCompatTests` 测 5 参 init 不受影响）。
  - **回滚**：本分支完全独立且未改 DB schema 与 `CONTRACT_VERSION`，任何问题均可安全 `git revert` 或丢弃分支，不影响既有数据。

---

## 七、Spec Review 记录

### Review Routing V1.7.1 报告摘要

- **Review**: `Spec Review`（W3 阶段正式设计与交互原型独立评审）
- **Tier**: `L2`
- **Reviewer requested**: `opencode-go/glm-5.3`（`go_glm53`，thinking `high`，只读工具 `read, grep, glob`）
- **Runtime observed**:
  - Round 1: `opencode-go` / `glm-5.3`（exit 0，7751 JSONL events，66 次只读工具调用：`read: 46, grep: 14, glob: 6`）
  - Round 2: `opencode-go` / `glm-5.3`（exit 0，6995 JSONL events，56 次只读工具调用：`read: 34, glob: 6, grep: 16`）
- **Reason**: W3 Spec Review 强制门禁；核查需求覆盖度、用户已拍板修订（强制修订 1+1A / 2+默认1 / 2A / 3A / 4A / 默认2）、`m05-concurrency-contract.md` 并发安全性、`.swiftlint.yml` 规模与参数上限及既有源码/测试兼容契约。
- **Outcome**: `PASS`（Round 2 确认 Critical = 0, Major = 0；4 条落地细节 Minor 已在 Spec v2 同步澄清）
- **Rounds**: `2`
- **Failed invocations**: `0`
- **Fallback / escalation**: `none`
- **Budget extensions**: `none`
- **Unresolved blockers**: `none`

### Round 1 → Round 2 关键修订闭环

1. **Critical（已解决）**：核对 `PendingSlotCleaner.buildSettlementRecord` 后确认 `TrainingRecord.totalCapital` 实际存放该局**起始资金**，故在 `HomeHistoryRow` 新增 `settledCapital`（`max(0, totalCapital + profit)`）供首页行渲染「结算资金」，同时保留 `row.totalCapital` 以守住 `HomeContentTests.rowFields()`；HTML 原型 `SAMPLE_RECORDS` 与 `capDisplay` 已同步对齐真实语义。
2. **Major 1（已解决）**：按 `.swiftlint.yml` `function_parameter_count`（warning 6 / error 8）收敛全部新增公开构造器参数至 `<= 6`（引入 `HomeContentOptions`、`HomeSessionContext`、`HomeViewActions`、`CachedSetDisplayMetadata`、`SettingsPanelDependencies`、`SettingsPanelActions`），并原样保留旧版 8 参 `HomeContent.init`、5 参 `HomeView.init` 与 6 参 `SettingsPanel.init`。
3. **Major 2（已解决）**：将 `AppRouter.deleteCachedSet` / `clearDeletableCachedSets` 升级为 `async`，在 `@MainActor` 完成 `activeTraining == nil` 与 `inspectCacheProtection()` TOCTOU 校验后，将 `FileManager` 与 `cache.delete` 移入 `Task.detached` 执行且仅捕获 `Sendable` 值，严格遵守 `m05-concurrency-contract.md`。
4. **Major 3（已解决）**：明确 `AppRouter.loadHome()` / `buildHomeSnapshot` 从单次 `cache.listAvailable()` 派生 `availableCacheCount`，并注入 `initialCapital` 与 `hasConfigError: settings.loadError != nil`。
5. **Minor 收口**：补全跨界面盈亏格式差异说明、`formatByteSize` 确定性阈值、单路径收敛的设置 `.sheet` 关闭刷新（不重复触发 `.settlement` 刷新）、`CacheManagementService` 单一协议注入与 `cacheService == nil` fail-closed 降级、`CacheClearOutcome.blockedByActiveTraining` 诚实提示，以及原型重置弹窗留存文案色彩 token 修正。
