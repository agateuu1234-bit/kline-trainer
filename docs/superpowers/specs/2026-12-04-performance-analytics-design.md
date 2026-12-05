# 战绩统计与复盘分析页（Performance Analytics — 方案 C 硬核进阶版）设计规范

> **状态**：已通过独立 L2 Spec Review，待用户审批（Spec v2）
> **分支基线**：`feat/performance-analytics-view`（基于 `origin/main` `15729706`，含 `9592c04f` 首页/设置/缓存 UI 升级）
> **工作流级别**：W3（`Workflow Routing V1.0.0`：`brainstorming` 口径对齐 → 同步方案 C 原型 → 正式 Spec + 独立 L2 Spec Review → 正式 Plan + 独立 L2 Plan Review → TDD 实施 → 全套验证 + 独立 L2 Pre-PR Review）
> **视觉原型**：[docs/superpowers/mockups/2026-12-04-analytics-redesign.html](../mockups/2026-12-04-analytics-redesign.html)
> **并发契约锚点**：`docs/governance/m05-concurrency-contract.md`（`@MainActor`、`Sendable`、单一 `DatabaseQueue`、后台只读异步加载回写主线程）

---

## 一、背景、目标、非目标与并行隔离红线

### 1.1 背景与目标

当前版本的 `HomeView` 仅在资产驾驶舱卡片提供总资金、累计收益率、总局次、胜率与 `HomeSparkline` 迷你走势图，缺乏独立、系统的战绩归因与交易行为诊断能力。用户无法在 App 内回答以下关键复盘问题：
1. 资金净值曲线在各局之间的真实演进轨迹，以及局部区间的胜率、盈亏比与单局期望；
2. 单局收益率是否符合「截断亏损、让利润奔跑」的分布结构；
3. 最深单局回撤、最长连胜/连败、交易节奏与复盘覆盖率等风控纪律指标；
4. **硬核逐笔交易诊断（方案 C 核心）**：基于真实成交明细（`TradeOperation`），拆解「盈利单持仓时长 vs 亏损单死扛时长」以及「佣金 + 印花税真实手续费磨损」；
5. 快速定位区间内最佳与最差单局并直达 `HistoryActionSheet` 进入复盘或再次训练。

本次交付目标：
- 在首页 `HomeAssetCardView` 挂载克制的 **「战绩分析 ›」** 入口胶囊，经 `NavigationStack` 推入独立页面 `AnalyticsView`；
- 在 `RecordRepository` 增加零 N+1、不读 `drawings` 的只读批量查询端口 `loadTradeOperations(recordIds:)`；
- 构建平台无关的 Foundation-only 纯函数统计与逐笔诊断引擎（`AnalyticsContent` + `AnalyticsTradeDiagnostics`），在 macOS host `swift test` 下全覆盖单测；
- 构建全平台原生 SwiftUI 5 卡片界面（完全沿用 `HomeSurfaceTheme` 浅灰 / OLED 深色双色板，零第三方图表库），同时通过 host `swift test`、Mac Catalyst `xcodebuild test` + `catalyst-gate`、iOS Simulator `xcodebuild build` 与 `./scripts/quality-check.sh --swift`。

### 1.2 非目标与冻结边界

1. **零 DB Schema 迁移与零契约版本变更**：不修改 `CONTRACT_VERSION`（保持 `"1.17"`），不新增 `AppDBMigrations` 迁移，不修改 `ios/sql/app_schema_v1.sql`。
2. **严禁修改 `Models.swift`**：`TradeOperation`、`Period`、`TradeDirection`、`PositionTier` 等模型字段与签名保持零改动。
3. **盲测防剧透红线（严格强制）**：仅统计已结束落库的 `training_records`、`trade_operations` 与 `review_archives` 标记；**严禁**在战绩分析数据加载、引擎计算或 UI 中读取、传入或暴露任何 `pending_training` 或 `pending_replay` 未完成对局的标的、日期、文件名或成交明细。
4. **金额与收益率无正负号红线**：所有盈亏金额、收益率与回撤百分比**严禁显示 `+` / `-` 正负号**，纯以 A 股红涨（盈利）/ 绿跌（亏损）/ 中性色 + 趋势小箭头（`↗` / `↘`）表达方向。
5. **并行隔离禁区（严禁触碰）**：
   - `SettingsPanel.swift`、`SettingsPanelContent.swift`、`SettingsRoute.swift`、`SettingsStore.swift`、`SettingsDAOImpl.swift`
   - `APIClient.swift`、`DefaultAPIClient.swift`、`AppConfig.swift`、`AppContainer.swift`、`KlineTrainerApp.swift`
   - `AppState.swift` 中的 `AppSettings` 定义
   - `Models.swift`、`SettlementView.swift`、`SettlementContent.swift`
   - `ios/**/Drawing/**`、`ios/**/Render/**`、`TrainingView.swift`
   - `backend/**`、`docs/runbooks/**`

---

## 二、用户已拍板口径与现状代码事实核实

### 2.1 用户已拍板决议（A1–A4）

| 编号 | 议题 | 拍板决议 |
|---|---|---|
| **A1** | 逐笔回合撮合口径 | **每局独立 FIFO 先进先出配对**（绝不跨局配对）。每笔 `.sell`（含局终自动强平与手动结束强平）按顺序消耗队列最早 `.buy` 批次，按股数加权计算该笔卖出的平均持仓 tick 步数与扣减买卖双边费用的净盈亏，并以「**每笔已实现平仓事件**」等权统计盈利均持时长 vs 亏损均扛时长。 |
| **A2** | 持仓时长展示单位 | **折合交易日为主显**（按 `.m3` 1:1 `globalTick` 计算，A 股 240 分钟 = **80 ticks = 1 交易日**，如 `2.4 天` vs `5.8 天`）；不足 1 交易日自动切换可读单位（`< 20 ticks` → 分钟，`20..<80 ticks` → 小时），副文案注明 `80 根 3m = 1 交易日`。 |
| **A3** | 手续费磨损率分母定义 | **主显「占毛盈利比 = 总费用 / 毛盈利」**（`毛盈利 = 区间净盈亏 + 总费用`；当 `毛盈利 <= 0` 时主显 `—` 并标注 `毛利为负`，严禁除零）；**副指标常驻「综合费率 = 总费用 / 累计双边成交额」**，以万分比展示（如 `万 3.80`，无成交时显示 `—`）。 |
| **A4** | 卡片组织与排列顺序 | **拆成 5 张独立卡片**（去掉原方案 Tab 与「按标的统计」），从上到下：<br>1. Card 1：战绩总览 & 资金净值曲线 + 三栏 KPI（胜率 / 盈亏比 / 单局期望）<br>2. Card 2：单局收益率分布直方图（5 档分桶）+ 均赚 vs 均亏<br>3. Card 3：风控与复盘纪律（2×2 指标格）<br>4. Card 4：硬核逐笔交易诊断（常驻展开：A. 盈利持仓 vs 亏损死扛；B. 手续费磨损分析）<br>5. Card 5：最佳 / 最差单局回顾清单（点击直达 `HistoryActionSheet`） |

### 2.2 现状代码核实与修正项（以仓内代码为唯一事实源）

1. **`TradeOperation.totalCost` 不是手续费**（`TrainingEngine.swift:596-633`）：
   - 买入时 `totalCost = 成交额 + commission`（总现金支出），`stampDuty = 0`；
   - 卖出时 `totalCost = 成交额 - commission - stampDuty`（净回款 proceeds）。
   - 因此，统计单笔真实交易费用必须计算 `max(0, op.commission) + max(0, op.stampDuty)`，名义成交额必须计算 `Double(op.shares) * op.price`，严禁读取 `op.totalCost` 作为费用或成交额。
2. **`TrainingRecord.totalCapital` 是开局资金而非结算后资金**（`PendingSlotCleaner.swift:132-154`、`HomeSparkline.swift:51-52`）：
   - 结算记录中 `totalCapital` 存储该局开局时的 `engine.initialCapital`，而局后结算资金为 `max(0, record.totalCapital + record.profit)`。
   - 区间起始资金为区间首局的 `sliced[0].totalCapital`（而非原型初稿 JS 中的 `totalCapital - profit`）。
3. **`.m3` 与 `globalTick` 严格 1:1，且强平操作真实落库**（`TrainingEngine.swift:154-164, 689-709`）：
   - `TrainingEngine` 强制 `.m3` 轴连续（`globalIndex == endGlobalIndex == index`），1 根 3 分钟 K 线 = 1 tick，A 股标准交易日 4 小时（240 分钟）= `80` ticks。
   - 局终自动强平（`forceCloseIfEnded`）与手动结束（`forceCloseManually`）均通过 `performForceClose()` 写入 `.sell` 类型 `TradeOperation`（`positionTier == .tier5`），与主动卖出统一参与 FIFO 配对。

---

## 三、架构方案对比（Approaches）

| 方案 | 描述 | 权衡与结论 |
|---|---|---|
| **方案 1（选用）**：扩展 `RecordRepository` 只读批量查询 + Foundation-only 纯函数统计引擎 + 模块化 SwiftUI 5 卡视图 + `AppRouter` 后台异步加载 | 1. 在 `RecordRepository` 增加 `loadTradeOperations(recordIds:)` 并提供 `public extension` 默认兜底（保持所有现有 stub/mock 零破坏，不改 `AppContainer.init` 与 `AppRouter.init`）；<br>2. 在 `RecordRepositoryImpl` 单次 `dbQueue.read` 内分块（≤500 IDs/次）按 `WHERE record_id IN (...) ORDER BY record_id ASC, id ASC` 只查 `trade_operations`，不碰 `drawings`；<br>3. 新建 `AnalyticsContent.swift` + `AnalyticsTradeDiagnostics.swift`（严格仅 `import Foundation`）；<br>4. `AppRouter` 在 `openAnalytics()` / `loadHome()` 时后台 `Task.detached` 读取成交明细后回主线程计算，切换 `全部 / 近 10 局 / 近 30 局` 纯内存重算、零 DB 查询；<br>5. `AppRootView` 将 `NavigationStack` 升级为 `NavigationStack(path: $navPath)` 以安全承载 `Home → Analytics → Training` 多跳栈。 | **选用理由**：<br>- 零 DB schema / `CONTRACT_VERSION` 变更，不碰任何轨道 B 禁区文件；<br>- 避免 N+1 查询与 `drawings` 大字段解码开销；<br>- 纯统计与 FIFO 撮合逻辑可在 host `swift test` 100% 确定性测试；<br>- 严格遵守 `m05-concurrency-contract.md` 单一 `DatabaseQueue` 与 `@MainActor` 隔离规范。 |
| **方案 2（拒绝）**：循环调用 `RecordRepository.loadRecordBundle(id:)` | 对每条历史记录逐一执行 3 次 SQL 查询（`training_records` + `trade_operations` + `drawings`）并反序列化全部画线 JSON。 | **拒绝理由**：存在 N+1 查询放大，且把沉重的 `drawings` 解析塞入统计热路径，历史局数增多时明显卡顿。 |
| **方案 3（拒绝）**：新建独立 `AnalyticsQueryPort` 并改动 `AppContainer` / `AppRouter` 构造器 | 定义新仓储协议并注入 `AppContainer` 和 `AppRouter`。 | **拒绝理由**：直接违反「严禁修改 `AppContainer.swift`」的并行隔离红线，且增改多处测试组合根。 |
| **方案 4（拒绝）**：在 `app.sqlite` 增加预聚合表或引入第三方 SwiftUI 图表库 | 新增 SQLite 表缓存指标或引入外部 SPM 图表依赖。 | **拒绝理由**：违反零迁移与不引入第三方图表库约束，Wave 0 锁定 `Package.resolved` 不得随意变动。 |

---

## 四、详细模块设计与接口契约

> **代码规模守卫**：所有新建与修改的 Swift 文件均遵守仓内 `.swiftlint.yml` 阈值（单文件 `< 500` 行 warning、单类型 `< 350` 行 warning、单函数 `< 60` 行 warning、圈复杂度 `< 10` warning、嵌套 `type_level <= 2` / `function_level <= 3`、**所有公开函数与构造器参数 `<= 6`**，且禁用强解包 `!`）。

### 4.1 持久化只读批量加载契约

#### 4.1.1 `RecordRepository` 协议扩展（`ios/Contracts/Sources/KlineTrainerContracts/Persistence/RecordRepository.swift`）

在保留原有 4 个方法不变的基础上，新增批量查询端口及默认扩展（保证已有 `TrainingSessionCoordinatorTests.recordRepoShape()` 中仅实现 4 方法的 `Stub` 零破坏编译；同时对未实现该方法的未来持久化实现 fail-loudly 而非静默返回空字典）：

```swift
public protocol RecordRepository: Sendable {
    func insertRecord(_: TrainingRecord,
                      ops: [TradeOperation],
                      drawings: [DrawingObject]) throws -> Int64
    func listRecords(limit: Int?) throws -> [TrainingRecord]
    func loadRecordBundle(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject])
    func statistics() throws -> (totalCount: Int, winCount: Int, currentCapital: Double)
    func loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]]
}

public extension RecordRepository {
    func loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]] {
        throw AppError.internalError(
            module: "RecordRepository",
            detail: "loadTradeOperations(recordIds:) unimplemented"
        )
    }
}
```

#### 4.1.2 生产实现（`RecordRepositoryImpl.swift` + `DefaultAppDB.swift`）

- `DefaultAppDB.loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]]`：
  - 在 `dbQueue.read { db in try RecordRepositoryImpl.loadTradeOperations(db, recordIds: recordIds) }` 内执行（遵循 `m05-concurrency-contract.md` 单一 `DatabaseQueue` 串行化约定，不引入新 `actor`）；
  - 捕获非 `AppError` 并经 `PersistenceErrorMapping.translate(error)` 翻译，遵守 `m04-apperror-translation-gate.md`。
- `RecordRepositoryImpl.loadTradeOperations(_ db: Database, recordIds: [Int64]) throws -> [Int64: [TradeOperation]]`：
  1. 对 `recordIds` 去重并升序排列：`let uniqueIds = Array(Set(recordIds)).sorted()`；若 `uniqueIds.isEmpty` 直接返回 `[:]`（零 SQL 查询）。
  2. 为防止超长历史记录数触发 SQLite 默认 999 变量上限（`SQLITE_MAX_VARIABLE_NUMBER`），按每批最多 **500** 个 ID 切片（在同一 `dbQueue.read` 读事务内执行）。
  3. 每批仅执行单条只读 SQL（**不查询 `drawings` 表、不查询 `pending_training` / `pending_replay`**）：
     ```sql
     SELECT record_id, global_tick, period, direction, price, shares,
            position_tier, commission, stamp_duty, total_cost, created_at
     FROM trade_operations
     WHERE record_id IN (?, ?, ...)
     ORDER BY record_id ASC, id ASC
     ```
     （注：`app_schema_v1.sql` 中 `trade_operations.record_id` 当前无独立二级索引，为守住零 DB 迁移冻结红线，本地小库接受该全表扫描，与既有 `loadRecordBundle` 一致。）
  4. 逐行调用既有 `opFromRow(_:)` 进行 fail-closed 枚举与字段解码（遇到损坏 `period`/`direction`/`position_tier` 抛 `AppError.persistence(.dbCorrupted)`），按 `row["record_id"]` 分组追加到 `[Int64: [TradeOperation]]`。
  5. 无成交记录的 `recordId` 不占空数组键（或仅返回非空键，消费端以 `opsByRecordId[id] ?? []` 读取）。

#### 4.1.3 内存 Fake 同步实现（`InMemoryFakes.swift`）

- 在 `InMemoryRecordRepository` 中实现 `loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]]`：
  - `lock.lock(); defer { lock.unlock() }`；
  - 遍历 `Set(recordIds)`，仅当 `ops[id]` 存在且非空时写入返回字典，严格镜像生产端语义。

---

### 4.2 Foundation-only 纯函数统计引擎

拆分至两个职责清晰的 `Foundation`-only 文件（严禁 `import SwiftUI` / `UIKit`）：
1. `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsContent.swift`（区间过滤、总览净值曲线、收益分布、风控纪律、极值清单与主聚合模型）
2. `ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnostics.swift`（FIFO 持仓时长配对算法、手续费磨损汇总与纯格式化）

#### 4.2.1 公共类型与入口签名

```swift
public enum AnalyticsRange: String, Equatable, Sendable, CaseIterable {
    case all
    case last10
    case last30

    public var label: String {
        switch self {
        case .all: return "全部"
        case .last10: return "近 10 局"
        case .last30: return "近 30 局"
        }
    }
}
```

主聚合构建入口：
```swift
public static func build(
    records: [TrainingRecord],
    opsByRecordId: [Int64: [TradeOperation]],
    range: AnalyticsRange,
    reviewMarkers: [Int64: ReviewMarker] = [:]
) -> AnalyticsContent
```
（4 参 `<= 6` 守卫；同时提供静态 `AnalyticsContent.empty` 供初始空态/加载态使用。）

#### 4.2.2 记录过滤、排序与区间切片规则

1. **合法记录筛选（无强解包）**：通过 `compactMap` 使用 `guard let id = record.id` 解包，同时验证 `totalCapital.isFinite`、`profit.isFinite`、`returnRate.isFinite`、`maxDrawdown.isFinite`，将已解包的 `(id: Int64, record: TrainingRecord)` 元组沿管线向下游传递（全链路零 `!` 强解包，满足 `.swiftlint.yml` `force_unwrapping` 规则）。
2. **时间正序**：按 `(record.createdAt ASC, id ASC)` 排序，为全量有效历史赋予 1-based 序号 `seq = 1...N`。
3. **范围切片**：
   - `.all` → 全量正序切片
   - `.last10` → `Array(sorted.suffix(10))`（保持正序）
   - `.last30` → `Array(sorted.suffix(30))`（保持正序）
4. **空态降级**：当切片为空时返回 `isEmpty = true`、`sessionCount = 0`、全零/占位值，UI 展示「暂无已完成训练记录」引导卡。

#### 4.2.3 模块 1 · 战绩总览 & 资金净值曲线（Hero Card）

- **单局结算资金**：`settledCapital(r) = max(0, r.totalCapital + r.profit)`。
- **区间起始资金**：`startCapital = max(0, sliced[0].record.totalCapital)`（若首局 `totalCapital` 非正且无有效基线，收益率安全降级）。
- **区间累计净盈亏**：`totalProfit = sliced.reduce(0) { $0 + $1.record.profit }`；
  - `totalProfitSign`: `> 0` → `.positive`、`< 0` → `.negative`、`== 0`（含 `-0.0`）→ `.zero`；
  - `totalProfitText`: 无符号人民币（如 `"¥ 128,450"`，使用整型千分位四舍五入或保留与原型一致的清晰主数字；具体规则：金额主值 `formatUnsignedRoundedCurrency(totalProfit)` 四舍五入到元 `"¥ 128,450"`，单局期望 `formatUnsignedCurrency(expectancy)` 同格式，手续费明细保留 2 位小数 `"¥ 1,240.50"`）。
- **区间累计收益率**：若 `startCapital > 0`，`cumRate = totalProfit / startCapital`；否则 `cumRate = 0`，`cumRateSign = .zero`；输出无符号百分比（如 `"12.85%"`），箭头语义由 `cumRateSign` 驱动。
- **净值曲线点列 (`equityPoints: [AnalyticsEquityPoint]`)**：
  - `baselineNormalizedY: Double`：对应 `startCapital` 在 `[minV, maxV]` 归一化后的纵坐标 `[0, 1]`（其中 `vals = [startCapital] + sliced.map { settledCapital($0.record) }`；若 `maxV == minV` 或 `span <= 0` 则恒为 `0.5`）。
  - 每个点对应切片内一局记录，携带：
    - `id: Int64`（来自已解包元组 `item.id`，零 `!`）
    - `index: Int`（切片内 `0..<count`）
    - `sequenceNumber: Int`（全历史 1-based 局号 `seq`）
    - `x: Double`（`count == 1 ? 0.5 : Double(index) / Double(count - 1)`）
    - `y: Double`（`isFlat ? 0.5 : (settledCapital - minV) / span`）
    - `stockLabel: String`（`"第 \(seq) 局 · \(r.stockName)（\(r.startYear)/\(String(format: "%02d", r.startMonth))）"`）
    - `settledCapitalText: String`（无符号 `"¥ XXX,XXX"`）
    - `sessionProfitText: String`（`r.profit == 0 ? "持平" : 无符号人民币`）
    - `profitSign: ProfitSign`
  - 默认选中末点（`selectedIndex = count - 1`）；支持用户在视图点击/拖拽选中任意节点并实时切换顶部 Callout 摘要。
- **三栏 KPI**：
  - **胜率**：`winCount = sliced.filter { $0.profit > 0 }.count`；`winRate = Double(winCount) / Double(count)` → `"58.33%"`（或 2 位小数无符号百分比），`winRateIsPositive = winRate >= 0.5`。
  - **盈亏比 (`profitFactorText`)**：
    - `avgWin = wins.isEmpty ? 0 : wins.sum(profit) / wins.count`
    - `avgLoss = losses.isEmpty ? 0 : abs(losses.sum(profit) / losses.count)`
    - 仅当 `avgWin > 0 && avgLoss > 0` 时计算 `avgWin / avgLoss` 并格式化 `"1.86"`；否则（全盈利 / 全亏损 / 全持平）返回 `"—"`。
  - **单局期望**：`expectancy = totalProfit / Double(count)`，输出无符号人民币与 `expectancySign`。

#### 4.2.4 模块 2 · 单局收益率分布直方图（5 档分桶）

分桶按 `record.returnRate` 严格互斥划分：
1. `大亏>5%`：`returnRate < -0.05`
2. `小亏`：`-0.05 <= returnRate < 0`
3. `持平`：`returnRate == 0`（含 `-0.0`）
4. `小赚`：`0 < returnRate <= 0.05`
5. `大赚>5%`：`returnRate > 0.05`

- 柱高归一化因子：`maxCount = max(1, buckets.max() ?? 1)`，每档携带 `count: Int`、`heightRatio: Double = Double(count) / Double(maxCount)`（视图层 `count == 0` 时渲染 4pt 占位底柱，`> 0` 时映射到 `12...66pt`）。
- 底部对比：`avgWinText`（`avgWin > 0` 时无符号人民币，否则 `"—"`）vs `avgLossText`（`avgLoss > 0` 时无符号人民币，否则 `"—"`）。

#### 4.2.5 模块 3 · 风控与复盘纪律（2×2 指标格）

1. **最深单局回撤 & 局均回撤**：
   - `TrainingRecord.maxDrawdown` 在持久化契约中为非正比率（如 `-0.0832`）；计算时统一取绝对值幅度 `abs(r.maxDrawdown)` 防止正负混合脏数据误导：
   - `maxDrawdownRatio = sliced.map { abs($0.maxDrawdown) }.max() ?? 0`
   - `avgDrawdownRatio = sliced.map { abs($0.maxDrawdown) }.reduce(0, +) / Double(count)`
   - 风险进度条比例：`min(1.0, maxDrawdownRatio / 0.22)`（与原型 `ddAbs * 4.5` 视觉映射对齐，满条约 `22.2%` 回撤；最小可见条宽在视图层保底）。
   - 主副文案均为**无符号**百分比（如 `"8.90%"` / `"局均回撤 3.45%"`）。
2. **连胜 / 连败极值**：
   - 按切片正序遍历：`profit > 0` 令 `curWin += 1, curLoss = 0`；`profit < 0` 令 `curLoss += 1, curWin = 0`；`profit == 0` 令 `curWin = 0, curLoss = 0`（持平打断连胜与连败）。记录 `maxWinStreak` 与 `maxLossStreak`。
3. **交易节奏**：
   - `avgBuy = sum(buyCount) / count`、`avgSell = sum(sellCount) / count`（格式化 `%.1f`，如 `"3.8 / 3.5"`）；
   - 空仓观望局数 `flatSessionCount = sliced.filter { $0.buyCount == 0 && $0.sellCount == 0 }.count`（清晰区分「有交易但打平」与「全程空仓未出手」）。
4. **复盘覆盖率**：
   - `reviewedCount = sliced.filter { reviewMarkers[$0.id] == .saved }.count`（`id` 已在 4.2.2 预先解包，无 `!`；仅 `.saved` 算已完成复盘，`.inProgress`/`.none` 不计入已覆盖）；
   - `reviewCoverageRatio = Double(reviewedCount) / Double(count)`，展示整数百分比（`Int((ratio * 100).rounded())%`）与青绿进度条。

#### 4.2.6 模块 4 · 硬核逐笔交易诊断（`AnalyticsTradeDiagnostics`，方案 C 核心）

##### A. 盈利持仓时长 vs 亏损死扛时长（FIFO 撮合算法）

对切片内每一局 `record` 独立执行（**绝不跨局配对**）：
1. 取出 `ops = opsByRecordId[recordId] ?? []`（已在仓储层按 `id ASC` 排好；引擎内对 `ops` 做防御性稳定检查，若 `globalTick` 乱序则按 `(globalTick ASC, originalIndex ASC)` 稳定排序，同 tick 保持 `.buy` 先于 `.sell` 的原始操作顺序）。
2. 维护本局 FIFO 买入队列 `lots: [BuyLot]`，其中 `BuyLot = (remainingShares: Int, entryTick: Int, unitCost: Double)`。
3. 顺序遍历每笔操作 `op`：
   - **防御过滤**：若 `!op.price.isFinite || op.price <= 0 || op.shares <= 0`，跳过该异常记录。
   - 提取有限非负费率：`comm = op.commission.isFinite ? max(0, op.commission) : 0`，`duty = op.stampDuty.isFinite ? max(0, op.stampDuty) : 0`。
   - **若 `op.direction == .buy`**：
     - `notional = Double(op.shares) * op.price`
     - `unitCost = (notional + comm) / Double(op.shares)`（将买入佣金摊入单位成本）
     - 入队 `BuyLot(remainingShares: op.shares, entryTick: op.globalTick, unitCost: unitCost)`
   - **若 `op.direction == .sell`**（包含主动卖出与强平 `.sell`）：
     - `notional = Double(op.shares) * op.price`
     - `sellUnitNet = (notional - comm - duty) / Double(op.shares)`（扣减卖出佣金与印花税后的单位净回款）
     - 初始化本次卖出平仓累积量：`need = op.shares`、`matchedShares = 0`、`weightedTickSum = 0.0`、`netPnL = 0.0`。
     - 循环从 `lots[0]` 消耗：`take = min(need, lots[0].remainingShares)`；
       - `holdTicks = Double(max(0, op.globalTick - lots[0].entryTick))`（防负 tick 异常）；
       - `matchedShares += take`；
       - `weightedTickSum += Double(take) * holdTicks`；
       - `netPnL += Double(take) * (sellUnitNet - lots[0].unitCost)`；
       - 扣减 `lots[0].remainingShares -= take`、`need -= take`，若耗尽则出队。
     - **越界/无对应买单防护（oversell）**：若队列已空而 `need > 0`，忽略多余卖出股数，仅对实际配对的 `matchedShares > 0` 结算该次平仓事件。
     - 若 `matchedShares > 0`：
       - `eventAvgHoldTicks = weightedTickSum / Double(matchedShares)`
       - 胜负判定带浮点容差 `1e-6`：`netPnL > 1e-6` → 归入 `winCloseEvents`；`netPnL < -1e-6` → 归入 `lossCloseEvents`；`abs(netPnL) <= 1e-6` 视为打平事件（不计入盈/亏单侧均持，避免零误差噪声污染）。
4. 局结束时，若 `lots` 仍有未平仓余股（历史遗留或异常数据）：不产生伪卖出事件，直接丢弃队列进入下一局。
5. **全区间汇总与格式化**：
   - `winAvgTicks = winCloseEvents.isEmpty ? nil : sum(winCloseEvents) / Double(winCloseEvents.count)`
   - `lossAvgTicks = lossCloseEvents.isEmpty ? nil : sum(lossCloseEvents) / Double(lossCloseEvents.count)`
   - `holdRatio = (if let w = winAvgTicks, let l = lossAvgTicks, l > 1e-6 { w / l } else { nil })`（严禁使用 `!` 强制解包）
   - **诊断标签 (`holdVerdict`)**：
     - `holdRatio == nil` → `"暂无双边样本"`（中性）
     - `holdRatio < 0.75` → `"偏赚快亏扛"`（警示橙）
     - `holdRatio > 1.25` → `"截断亏损 · 拿得住"`（青绿正向）
     - 其余 `0.75...1.25` → `"持仓节奏均衡"`（主题蓝）
   - **时长展示口径（A2 拍板：80 ticks = 1 交易日）**：
     - `nil` → `"—"`
     - `ticks >= 80` → `String(format: "%.1f 天", ticks / 80.0)`
     - `20 <= ticks < 80` → `String(format: "%.1f 小时", ticks * 3.0 / 60.0)`
     - `ticks < 20` → `"\(Int((ticks * 3.0).rounded())) 分钟"`

##### B. 手续费磨损分析

对切片内所有合法 `TradeOperation` 汇总（与是否有配对卖出无关，即使只买未卖的异常遗留操作也计入真实已支出费用）：
- `totalCommission = sum(max(0, op.commission))`
- `totalStampDuty = sum(max(0, op.stampDuty))`
- `totalFees = totalCommission + totalStampDuty`
- `totalNotional = sum(Double(op.shares) * op.price)`（仅有限且 `price > 0, shares > 0`）
- `avgFeePerSession = totalFees / Double(count)`（保留 2 位小数，如 `"¥ 1,240.50"`）
- **主指标 · 占毛盈利比（A3 拍板）**：
  - `grossProfit = totalProfit + totalFees`（还原扣费前毛利润）
  - 当 `grossProfit > 1e-6` 时，`feeToGrossProfitRatio = totalFees / grossProfit`，格式化为无符号百分比（如 `"4.85%"`），副标题 `"占毛盈利比"`；
  - 当 `grossProfit <= 1e-6` 时，`feeToGrossProfitRatio = nil`，主值显示 `"—"`，标签显示 `"毛利为负"`（严禁除零或显示负比例）。
- **副指标 · 综合费率（A3 拍板）**：
  - 当 `totalNotional > 1e-6` 时，`blendedFeeBp = (totalFees / totalNotional) * 10_000`，格式化为 `"万 \(String(format: "%.2f", blendedFeeBp))"`（如 `"万 5.01"`）；
  - 当 `totalNotional <= 1e-6`（如全区间空仓）时，`blendedFeeBp = nil`，显示 `"—"`。
- **费用结构占比条**：`commissionShare = totalFees > 1e-6 ? totalCommission / totalFees : 0`，`stampDutyShare = totalFees > 1e-6 ? max(0, 1 - commissionShare) : 0`。

#### 4.2.7 模块 5 · 最佳 / 最差单局回顾清单

- `bestSessions`: 从切片内 `profit > 0` 的记录中按 `(profit DESC, createdAt DESC, id DESC)` 取前 **2** 条（标签依次为 `"最佳"`、`"次佳"`）。
- `worstSessions`: 从切片内 `profit < 0` 的记录中按 `(profit ASC, createdAt DESC, id DESC)` 取前 **2** 条（标签依次为 `"最差"`、`"警示"`）。
- 因两集合按 `profit > 0` 与 `profit < 0` 严格互斥，天然保证同一局绝不同时出现在最佳与最差列表中；若区间全胜则 `worstSessions` 为空，全败则 `bestSessions` 为空，全平则展示安全提示文案 `"当前区间全部局次均为持平，暂无盈亏极值记录"`。
- 每行携带 `recordId: Int64`、`badgeLabel`、`isBest: Bool`、`stockName`、`stockCode`、`startMonthText`、`drawdownText`（无符号）、`profitText`（无符号）、`returnRateText`（无符号）、`profitSign`、`isReviewed: Bool`（`reviewMarkers[id] == .saved`）。
- 点击任意行触发 `onSelectRecord(row.recordId)`，直接复用 `AppRouter.selectRecord(id:)` 弹出居中毛玻璃 `HistoryActionSheet`。

#### 4.2.8 边界与异常场景全覆盖矩阵

| 场景 | 预期行为 |
|---|---|
| `0` 局历史记录 | `isEmpty = true`，展示空态引导卡与返回首页 CTA，不查询 `trade_operations`。 |
| `1` 局历史记录 | `equityPoints.count == 1`（居中绘制单点 + 基线虚线 + Callout），不连折线不崩溃。 |
| 全部空仓局 (`buy == 0 && sell == 0`) | 净值曲线水平；`profitFactor = "—"`；`holdVerdict = "暂无双边样本"`，双持仓均为 `"—"`；`blendedFeeBp = "—"`，`feeToGrossProfit = "—"`；极值清单显示全持平占位。 |
| 全盈利局（无亏损局） | `profitFactor = "—"`；`avgLossText = "—"`；`lossAvgTicks = nil` (`"—"`)；`worstSessions = []`。 |
| 全亏损局（无盈利局） | `profitFactor = "—"`；`avgWinText = "—"`；`winAvgTicks = nil` (`"—"`)；`grossProfit <= 0` 时 `feeToGrossProfit = nil` (`"—"` + `"毛利为负"`)；`bestSessions = []`。 |
| `-0.0` / `NaN` / `Inf` | 非有限记录在过滤阶段安全剔除；`-0.0` 归零为 `.zero` 且绝不出现 `-0.00` 或 `-¥`。 |
| `trade_operations` 缺失（无成交记录） / 仅买未卖 / 卖出超买 | 不报错，Card 4 优雅降级为 `"—"`；未卖余股不强造平仓时长；oversell 仅按可配对股数结算。 |
| `trade_operations` 存在损坏枚举行（未知 `period` / `direction` / `position_tier`） | `opFromRow` 按既有契约 fail-closed 抛 `AppError.persistence(.dbCorrupted)`，`AppRouter` 保留 Cards 1–3/5 并展示 `analyticsErrorMessage` 非阻塞错误提示（接受整批 fail-closed 权衡，不静默忽略损坏成交行）。 |
| 历史局数 > 500 局 | `RecordRepositoryImpl` 按 500 IDs/片在单次 `dbQueue.read` 内分批查询，避免 SQLite 变量超限。 |

---

### 4.3 首页入口、路由与模块化 SwiftUI 视图

#### 4.3.1 首页入口零冲突集成

- `HomePrimaryActions`（`HomeView.swift`）：
  - 新增 `public let onOpenAnalytics: () -> Void`，构造器参数加默认值 `onOpenAnalytics: @escaping () -> Void = {}`（4 参 `<= 6`，守住 `HomeViewSourceCompatTests` 与既有调用点零改动编译）。
- `HomeAssetCardView.swift`：
  - 新增 `onOpenAnalytics: () -> Void = {}`（4 参 `<= 6`）；
  - 在 `mainBalanceRow` 下方（`较初始资金` 副行右侧）放置克制的 **「战绩分析 ›」** 胶囊按钮（带柱状小图标，`accentSoftBackground` + `accentColor` 前景色，完全对齐原型）；隐私隐藏态下仍可点击跳转。
- **完全不触碰** `HomeSettingsNavigationActions`、`SettingsPanel*`、`AppContainer.swift`、`KlineTrainerApp.swift`。

#### 4.3.2 `AppRouter` 状态机与后台异步加载（`AppRouter.swift` + `AppRouter+Analytics.swift`）

为严守 `.swiftlint.yml` 单文件 `< 500` 行与单函数 `< 60` 行阈值（现有 `AppRouter.swift` 已 384 行）：
- 在 `AppRouter.swift`（`@MainActor @Observable`）仅声明必要的存储属性（Swift `extension` 不得声明存储属性），并将原本 file-scoped `private` 的 `recordRepo` 与 `records` 放宽为模块内可见（`internal let recordRepo`、`internal var records`），以便 `AppRouter+Analytics.swift` 同模块跨文件读取（公开对外 API 仍保持不变）：
  - `public private(set) var isAnalyticsPresented: Bool = false`
  - `public private(set) var analyticsRange: AnalyticsRange = .all`
  - `public private(set) var analyticsContent: AnalyticsContent = .empty`
  - `public private(set) var isLoadingAnalytics: Bool = false`
  - `public private(set) var analyticsErrorMessage: String?`
  - `internal var analyticsOpsByRecordId: [Int64: [TradeOperation]] = [:]`
  - `internal var analyticsLoadGeneration: UInt64 = 0`
  - `internal var analyticsReviewMarkers: [Int64: ReviewMarker] = [:]`
  - 并在 `buildHomeSnapshot` 返回或缓存 `reviewMarkers` 供 `AppRouter+Analytics.swift` 读取，以及在 `loadHome()` 更新后调用 `refreshAnalyticsIfNeeded()`。
- 在新建 `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Analytics.swift` 实现全部战绩分析方法（拆分小函数，遵守 `m05-concurrency-contract.md`）：
  1. `openAnalytics()`：
     - 置 `isAnalyticsPresented = true`、`analyticsErrorMessage = nil`；
     - 调用 `rebuildAnalyticsSnapshot()` 用当前内存 `records` + `analyticsOpsByRecordId` + `analyticsReviewMarkers` 立即生成一版乐观快照（Cards 1–3/5 即时可见，避免白屏闪烁），随后调用 `startAnalyticsLoad()`；
  2. `startAnalyticsLoad()`：
     - 若 `records.compactMap(\.id)` 为空，置 `isLoadingAnalytics = false` 直接返回；
     - 递增 `analyticsLoadGeneration`，置 `isLoadingAnalytics = true`；
     - 发起 `Task.detached(priority: .userInitiated)` 在后台线程调用 `recordRepo.loadTradeOperations(recordIds:)`（仅捕获 `Sendable` 的 `recordRepo` 与 `[Int64]` 值数组，**绝不在 detached 闭包捕获 `@MainActor self` 写属性**）；
     - 回到 `@MainActor` 后调用 `applyLoadedAnalyticsOps(result, generation:)`；
  3. `applyLoadedAnalyticsOps(_ result: Result<[Int64: [TradeOperation]], Error>, generation: UInt64)`：
     - 先校验 `guard generation == analyticsLoadGeneration, isAnalyticsPresented else { return }`（防过期覆盖与已关闭回写）；
     - 置 `isLoadingAnalytics = false`；
     - `.success(let loadedOps)`：合并写入 `analyticsOpsByRecordId` 并调用 `rebuildAnalyticsSnapshot()`；
     - `.failure(let error)`：写入 `analyticsErrorMessage = (error as? AppError)?.userMessage ?? "战绩明细加载失败"`，保留既有 `analyticsContent`（Cards 1–3/5 不丢失、不崩溃）；
  4. `selectAnalyticsRange(_ range: AnalyticsRange)`：
     - 更新 `analyticsRange = range`，调用 `rebuildAnalyticsSnapshot()` **纯内存同步重算**，零 SQLite I/O；
  5. `dismissAnalytics()`：
     - 置 `isAnalyticsPresented = false`，递增 `analyticsLoadGeneration` 使未完成后台任务结果自动作废；
  6. `refreshAnalyticsIfNeeded()`：
     - 由 `loadHome()` 末尾调用；仅当 `isAnalyticsPresented == true` 时同步刷新乐观快照并调用 `startAnalyticsLoad()`（例如在分析页点单局进入复盘/再次训练返回后自动同步新复盘角标与新对局）。

#### 4.3.3 `AppRootView` 多级 `NavigationStack` 协调与安全退场不变量（`AppRootView.swift`）

- 将原本单布尔值 `navigationDestination(isPresented: trainingBinding)` 升级为基于路径的 `NavigationStack(path: $navPath)`：
  ```swift
  enum AppNavigationDestination: Hashable {
      case analytics
      case training
  }
  ```
- **核心安全不变量（守住 `AppRouter.exitTraining()` 契约）**：
  - `.training` 目的视图 **必须继续保留 `.navigationBarBackButtonHidden(true)`**（与现有 `AppRootView.swift:79` 严格一致），彻底禁止系统返回手势或导航栏返回键直接 pop `.training`（因为 `AppRouter.exitTraining()` 故意不调用 `lifecycle.back()`，存档与关闭 reader 必须由 `TrainingView` 内部返回按钮的 `lifecycle.back()` 或结算流程触发）。
- **单向协调与状态对账规则**（抽出平台无关纯函数 `AppNavigationPathReducer` 置于 `HistoryDialogPresentation.swift` 或同级纯值文件以便 host `swift test` 验证）：
  - 权威期望路径由 `router` 派生：`desiredPath(isAnalyticsPresented: Bool, isTrainingActive: Bool) -> [AppNavigationDestination]`：
    - `var path: [AppNavigationDestination] = []`
    - `if isAnalyticsPresented { path.append(.analytics) }`
    - `if isTrainingActive { path.append(.training) }`
  - **程序化推进/退场（`router → navPath`）**：
    - `AppRootView` 监听 `.onChange(of: router.isAnalyticsPresented)` 与 `.onChange(of: router.activeTraining != nil)`，调用 `reconcileNavPath()` 将 `navPath` 同步为 `desiredPath(...)`（仅在不等时赋值，避免循环重入）。
    - 覆盖全部既有流转：`openAnalytics()` → `[.analytics]`；分析页内经 `HistoryActionSheet` 触发复盘/再次训练 (`activeTraining != nil`) → `[.analytics, .training]`；`exitTraining()` / `confirmSettlement()` (`activeTraining == nil`) → 自动移除 `.training` 回退至 `[.analytics]`（或从首页直接训练时回退至 `[]`）；`dismissAnalytics()` → `[]`。
  - **用户手势/返回键退场（`navPath → router`）**：
    - 监听 `.onChange(of: navPath)`：
      - 若 `router.isAnalyticsPresented && !navPath.contains(.analytics)`（用户在 `AnalyticsView` 点击「‹ 首页」或右滑返回）：调用 `router.dismissAnalytics()`；
      - 防御性兜底：若 `router.activeTraining != nil && !navPath.contains(.training)`（在 `.navigationBarBackButtonHidden(true)` 下正常不可达），`Task { await router.exitTraining() }`。
  - **既有契约全保留**：保留 `HistoryDialogPresentation` 全部现有静态谓词、`sheet(item: sheetModalBinding)`、根视图 `.overlay { if case .history(let record) = router.activeModal { HistoryActionSheet(...) } }` 以及 `TrackDUIViewSourceGuardTests` 全部断言。

#### 4.3.4 模块化 SwiftUI 子视图拆分（全平台原生，零第三方库）

全部新建 SwiftUI 视图放置于 `ios/Contracts/Sources/KlineTrainerContracts/UI/`，均仅 `import SwiftUI`，使用 `HomeSurfaceTheme` 令牌与 `.monospacedDigit()`，确保 macOS host + Mac Catalyst + iOS Simulator 全平台编过，且每文件控制在 120–240 行内（远低于 SwiftLint 500 行阈值）：

1. `AnalyticsView.swift`：顶部导航条（返回首页 + 标题 `"战绩统计与分析"` + 局数胶囊）、`全部 / 近 10 局 / 近 30 局` 分段控制条、加载指示/降级横幅、0 局空态卡、垂直滚动的 5 张卡片组装。
2. `AnalyticsEquityCardView.swift`：Card 1（Hero 累计净盈亏 + 趋势收益率胶囊 + SwiftUI `Canvas` 可交互净值折线图与点击/拖拽节点 Callout + 三栏 KPI）。
3. `AnalyticsDistributionCardView.swift`：Card 2（5 档收益率柱状直方图 + 底部「均赚 vs 均亏」对比）。
4. `AnalyticsDisciplineCardView.swift`：Card 3（2×2 风控与复盘纪律格：最深/局均回撤进度条、连胜/连败、交易节奏、复盘覆盖率进度条）。
5. `AnalyticsTradeDiagnosticsCardView.swift`：Card 4（硬核逐笔交易诊断：A. 盈利持仓 vs 亏损死扛横向对比条 + 持仓比诊断胶囊；B. 手续费总量、佣金/印花税双色占比条、占毛盈利比 & 综合万分比费率）。
6. `AnalyticsExtremesCardView.swift`：Card 5（最佳 Top 2 / 最差 Top 2 单局清单行 + 已复盘角标 + 点击回调 `onSelectRecord`）。

---

## 五、测试与质量门禁策略

1. **Host `swift test`（`ios/Contracts`）**：
   - `AnalyticsContentTests.swift`：覆盖空态（0 局）、1 局、range 切换（`.all` / `.last10` / `.last30`）、全历史序号保留、5 档分桶精确边界（`-0.05` / `0` / `0.05`）、盈亏比 `nil` 降级、连胜/连败打断、空仓局识别、复盘覆盖率仅统计 `.saved`、`maxDrawdown` 绝对值化、`-0.0`/`NaN`/`Inf` 防护、无正负号断言（不含 `+`/`-`）。
   - `AnalyticsTradeDiagnosticsTests.swift`：覆盖 FIFO 单笔配对、分批加仓 + 分批减仓跨批次按股数加权、局终强平合并配对、多局隔离不跨局、80 ticks 交易日/小时/分钟换算、持仓比诊断标签阈值（`<0.75` / `0.75...1.25` / `>1.25` / 单边 `nil`）、异常价格/股数/oversell/负 tick 防御、手续费 `commission + stampDuty`（与 `totalCost` 隔离验证）、`grossProfit <= 0` 防除零降级为 `"—"` + `"毛利为负"`、综合万分比费率。
   - `RecordRepositoryBatchOpsTests.swift`（`KlineTrainerPersistenceTests` + `InMemoryDBFakesTests`）：覆盖空入参、重复 ID 去重、只读不碰 `drawings`、超 500 条分片查询（如 520 条记录）、按 `(record_id ASC, id ASC)` 保序、`opFromRow` 损坏 fail-closed、`InMemoryRecordRepository` 行为一致性；同步更新 `TrainingSessionCoordinatorTests.swift` 中 `recordRepoShape` 测试标题与注释以准确反映 4 个核心方法 + `loadTradeOperations` 默认扩展兜底。
   - `AppRouterAnalyticsTests.swift`：覆盖 `openAnalytics()` 异步加载、`selectAnalyticsRange` 零 DB 重查、并发快速开关/切换 generation 防覆盖、`selectRecord(id:)` 弹窗、`loadHome()` 刷新与失败降级、`AppNavigationPathReducer` 多级导航对账，以及**盲测防剧透断言**（`pending_training` 存在时绝不出现在 `AnalyticsContent`）。
   - `TrackDAnalyticsSourceGuardTests.swift`：静态源码守卫，校验 `AnalyticsContent.swift` / `AnalyticsTradeDiagnostics.swift` 仅 `import Foundation`（无 SwiftUI/UIKit）、无 `pending_training` / `pending_replay` 引用、`HomeView` 保持 bare concrete 类型兼容。
2. **全仓构建与门禁验证**：
   - `swift test`（`ios/Contracts`）
   - Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh` + `bash .github/scripts/catalyst-gate.test.sh`（按需同步基线）
   - iOS Simulator `xcodebuild build`（`generic/platform=iOS Simulator`, `CODE_SIGNING_ALLOWED=NO`）
   - `./scripts/quality-check.sh --swift` 核查零新增 SwiftLint / Lizard 债务。

---

## 六、Spec Review 记录（Review Routing V1.7.1）

### Review Record

- **Review**: `Spec Review`（W3 阶段正式设计与方案 C 原型独立评审）
- **Tier**: `L2`
- **Reviewer requested**: `opencode-go/glm-5.3`（`thinking: high`，`repository_read_only`，仅允许 `read, grep, glob`）
- **Runtime observed**:
  - Round 1: `glm-5.3`（exit 0，6840 JSONL events，43 次只读工具调用：`read: 28, grep: 14, glob: 1`，`stopReason: stop`，0 errors）→ `CHANGES_REQUIRED`
  - Round 2: `glm-5.3`（exit 0，1737 JSONL events，14 次只读工具调用：`read: 9, grep: 4, glob: 1`，`stopReason: stop`，0 errors）→ `CHANGES_REQUIRED`
  - Round 3: `glm-5.3`（exit 0，600 JSONL events，5 次只读工具调用：`read: 3, grep: 2`，`stopReason: stop`，0 errors）→ **`PASS`**
- **Reason**: W3 Spec Review 强制门禁；核查需求覆盖度、用户已拍板规则（A1–A4）、FIFO 撮合与手续费磨损统计口径、盲测防剧透、无正负号展示、`m05-concurrency-contract.md`、`RecordRepository` 源码兼容性、`AppRootView` 多级 `NavigationStack` 安全退场不变量及 `.swiftlint.yml` 规模约束。
- **Outcome**: `PASS`（Round 3 确认 Critical = 0, Major = 0, Minor = 0）
- **Rounds**: `3`（在 L2 soft limit `3` 轮内通过）
- **Failed invocations**: `0`
- **Fallback / escalation**: `none`
- **Budget extensions**: `none`
- **Unresolved blockers**: `none`

### Round 1 → Round 3 关键修订闭环

1. **Major-1（已闭环）**：明确 `AppRootView` 升级为 `NavigationStack(path: $navPath)` 后，`.training` 目的视图继续强制保留 `.navigationBarBackButtonHidden(true)`，守住 `AppRouter.exitTraining()` 契约；并抽取平台无关纯函数 `AppNavigationPathReducer.desiredPath(isAnalyticsPresented:isTrainingActive:)` 与双向 `.onChange` 对账流转，保留既有 `.popover` / `onDismiss` / `shouldReloadHomeOnSheetDismiss` 等全部 `TrackDUIViewSourceGuardTests` 守卫。
2. **Minor-1 & Suggestion-1/2（已闭环）**：补齐 `opFromRow` 损坏记录 fail-closed（`AppError.persistence(.dbCorrupted)`）与非阻塞降级语义；`RecordRepository` 默认扩展兜底明确抛出 `AppError.internalError(module: "RecordRepository", detail: ...)`；客观记录 `trade_operations.record_id` 无索引现状及零迁移权衡。
3. **Minor-2 / Minor-3 / Minor-4（已闭环）**：修正 `.swiftlint.yml` 实际阈值（`type_level: 2` / `function_level: 3`、`force_unwrapping` opt-in）；将 `AppRouter` 分析逻辑拆分至 `AppRouter+Analytics.swift` 并明确 `recordRepo` 与 `records` 放宽为 `internal` 以便同模块跨文件编译；排期同步 `TrainingSessionCoordinatorTests.swift` 中 `recordRepoShape` 标题与注释。
4. **Minor-5（已闭环）**：全规范改用 `guard let id = record.id` 沿管线传递已解包元组，并将 `§4.2.6 A` `holdRatio` 改写为无 `!` 条件绑定表达式，实现全 Spec 零强解包 `!`。
