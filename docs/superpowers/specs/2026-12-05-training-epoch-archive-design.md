# 资金轮次与战绩存档（Training Epoch / Capital Ledger Archive）设计规范

> **状态**：BLOCKED（独立 L3 Spec Review 已达 8/8/8 终轮上限：0 Critical / 3 Major 局域实现与守卫细节待用户裁决；严禁视为 PASS）
> **分支基线**：`feat/training-epoch-archive`（基于 `origin/main` `2bd2f9bb`，含 #251 服务器配置与 #253 战绩统计与复盘分析页）
> **工作流级别**：W3（`Workflow Routing V1.0.0`：产品口径对齐 → 正式 Spec + 独立 L3 Spec Review → 正式 Plan + 独立 L3 Plan Review → TDD 实施 → 全套门禁 + 独立 L3 Pre-PR Review）
> **独立评审定级**：**L3**（`Review Routing V1.7.1`：涉及 SQLite Schema 迁移、核心资金账本事务一致性与不可逆整期级联删除）
> **契约锚点**：
> - `docs/governance/m01-schema-versioning-contract.md`
> - `docs/governance/m04-apperror-translation-gate.md`
> - `docs/governance/m05-concurrency-contract.md`

---

## 一、背景、目标、非目标与红线

### 1.1 问题背景与核心目标

当前版本的「重置资金 / 修改初始资金并重置」（`DefaultAppDB.resetAllTrainingProgress(toCapital:)`）仅清理未完成对局（`pending_training` / `pending_replay` / `review_archive.working_*`）并覆盖 `settings.total_capital`，同时将全部历史 `training_records` 保留在平坦无分界的单一池中，由此导致两项核心缺陷：

1. **首页与战绩分析页账目割裂与净值假断崖**：
   - `HomeContent` 依据 `settings.totalCapital - settings.initialCapital` 计算累计盈亏（重置后立即归零，且「仅保存初始资金」也会立即改变该差值）；
   - `AnalyticsView` 则把重置前与重置后的全部历史 `training_records` 混算为单一累计盈亏与净值曲线，导致「首页累计盈亏 ≠ 战绩分析页累计盈亏」，且净值曲线在重置点出现虚假的断崖式跳变。
2. **缺乏安全可控的历史清理粒度**：
   - 用户无法清理早期练手或测试轮次的历史记录；而在同一滚存资金链中删除单条中间记录又会破坏 `Σ单局盈亏 == 当前资金 - 初始资金` 与净值连续性。

本次设计通过引入一等持久实体 **「资金轮次 / 战绩存档（`TrainingEpoch`）」**，达成以下目标：
- **轮次隔离与原子开新期**：`training_records` 通过外键 `epoch_id` 严格归属到唯一资金轮次；重置资金原子完成「封存旧期 + 开启新期」（0 局空期原地更新）；
- **首页与战绩页 100% 账目强绑定**：首页资产卡、首页历史记录列表与战绩分析页默认视角均严格绑定**当前活跃期**，以 `activeEpoch.initialCapital` 为本期基准本金，彻底消除「仅保存初始资金」或资金重置造成的对账错位；
- **多视角切换与安全整期清理**：战绩分析页支持在 `当前期（默认） / 已封存历史存档 / 全生涯（1.00 复利归一化净值）` 之间切换；支持整期级联删除**已封存**历史存档，并支持轻量编辑期次自定义名称与阶段复盘备注。

### 1.2 用户已拍板决议（D1–D4）与现状核实适配（F1–F2）

| 编号 | 议题 | 已确认口径 |
|---|---|---|
| **D1** | 期次命名与自定义备注 | 数据库原生维护单调自增不可复用 `epoch_number`（默认显示 `第 N 期` + 起止日期），内置可空 `custom_name`（≤ 30 字符）与 `note`（≤ 120 字符阶段复盘备注）。重置资金时**不弹任何期次命名或备注输入框**（零摩擦）；`SettingsPanel` 仅保留既有轻量无输入二次确认 Alert（防误触清空进行中 `pending_training`，零文本框，保持 `SettingsPanelContentTests`），`SettingsInitialCapitalView` 点击「保存并重置当前资金」直接执行不弹窗；自定义名称与备注在存档管理 / 期次详情入口提供轻量编辑（当前期与已封存历史期均支持）。 |
| **D2** | 「全生涯（跨期）」视角 | 纳入，作为战绩分析页次级切换视角。从标准入口进入战绩分析页时**同时重置 `analyticsScope = .activeEpoch` 与 `analyticsRange = .all`**（保证与首页 100% 对账）；期次切换器提供 `当前期（默认） / 各已封存历史期 / 全生涯`。切至「全生涯」时，净值曲线自动切换为**基准 `1.00` 逐局复利归一化净值**（单局乘以 `max(0, 1 + returnRate)`），收益率指标按**收益率口径场均盈亏比（Payoff Ratio）** `avg(win.returnRate) / abs(avg(loss.returnRate))`（与单期金额口径 `avg(win) / abs(avg(loss))` 同义对齐）及局均收益率汇总，避免跨期不同本金量级失真；Card 4（FIFO 持仓时长与手续费综合费率）在全生涯模式下按**全量已完成对局（忽略区间切片，且绝不跨局配对 FIFO）**汇总。 |
| **D3** | 首页历史记录边界与存档入口 | 首页严格只展示**当前活跃期**资产数据与历史列表，保证「首页资产卡 ↔ 首页历史 ↔ 战绩分析默认视角」100% 同源。当存在已封存历史存档时，在首页历史区标题右侧挂载轻量「历史存档 (K) ›」入口直达战绩分析页历史存档视角；在战绩分析页切换到某个已封存历史期时，除 5 张统计卡片外底部附带「本期全部对局」清单并支持点击直达 `HistoryActionSheet` 进入复盘或再次训练（受既有本地缓存存在性守卫 `PendingSlotCleaner.cachedFile` 约束：若训练组文件已清理，则通过既有错误 Alert 提示 `AppError.trainingSet(.fileNotFound)` 并保留当前战绩分析视角，不承诺无缓存离线回放）。 |
| **D4** | 旧数据迁移 & 0 局空期重置 | 1. **老版本升级 `第 1 期` 起始本金与首屏对账一致**：若已有历史 `training_records`，按确定性结算序（`ORDER BY id ASC`）取首条历史记录的 `total_capital`（有限且 `> 0`）作为 `第 1 期` `initial_capital`（否则回退合法化后的 `settings.initial_capital` → `AppSettings.defaultTotalCapital`），`started_at` 取历史记录最小创建时间戳 `recs.map(\.createdAt).min() ?? firstRec.created_at`；全部已有记录无损归入 `第 1 期`。同时迁移阶段统一采用高精度容差 `LedgerNumericBounds.openingCapitalTolerance = 1e-6` 校验全链资金连续性、在途暂存开局资金一致性及与 `settings.total_capital` 的对账一致性：若检测到旧版重置造成历史断层或异常差额，保留全部原始历史记录在 `第 1 期（已存档）`，并自动以当前可信 `settings.total_capital` 开启 `第 2 期`活跃期，确保升级后首次打开 App 首页与战绩分析默认视角即 100% 对账一致。<br>2. **0 局空期再次重置**：当当前活跃期已完成局数为 **0 局** 时点击「重置资金 / 修改初始资金并重置」，**原地更新**当前空期的 `initial_capital`、`started_at`（递增 `revision`）与 `settings.total_capital`（照常清理 `pending_training` / `pending_replay` / `review_archive.working_*`），**不封存、不产生 0 局空存档**；保证不变量：**所有已封存历史存档至少包含 1 局已完成记录**。 |
| **F1** | 迁移编号、冻结基线与契约矩阵同步 | 现状 `AppDBMigrations.swift` 已注册至 `0010_v1.13_drawing_default_style`（`PRAGMA user_version = 8`），本次新增 **`0011_v1.18_training_epochs`**（`PRAGMA user_version = 9`）。`ios/sql/app_schema_v1.sql` 为 v1.4 冻结基线（受 `scripts/check_app_schema_drift.sh` 强制校验与 `v1_4_baselineDDL` 严格相等），沿用 `0006`–`0010` 惯例**只走 GRDB migration，不修改 `app_schema_v1.sql`**。`CONTRACT_VERSION` 由 `"1.17"` 升至 `"1.18"`，同步更新 `Models.swift`、`backend/qmt_pilot_db.py`、`docs/governance/m01-schema-versioning-contract.md`（实际矩阵文件）及对应三方一致性与 `user_version` 守卫测试。 |
| **F2** | 「仅保存初始资金」账目隔离 | `SettingsInitialCapitalView` 的「仅保存初始资金」仅修改 `settings.initialCapital`（作为下次重置 / 开启新期时的默认本金），**绝不修改当前活跃期的 `epoch.initialCapital`**。首页资产卡与战绩分析页当前期统一锚定 `activeEpoch.initialCapital`，避免「仅保存」制造虚假盈亏。 |

### 1.3 非目标与强制红线

1. **无正负号红线**：所有盈亏金额、收益率与回撤百分比**严禁显示 `+` / `-` 正负号**，纯以 `HomeSurfaceTheme` 语义色（红涨 / 绿跌 / 中性）与方向箭头（`↗` / `↘`）表达。
2. **盲测防剧透红线**：战绩分析、期次统计与存档摘要严禁读取、传入或暴露任何 `pending_training` / `pending_replay` 未完成对局的标的、日期、文件名或成交明细。
3. **删除粒度红线**：
   - 仅允许整期删除**已封存（`archived`）**历史存档；
   - **严禁**删除当前活跃期，**暂不开放**删除单条历史记录；
   - **仅允许在 `@MainActor` 统一操作状态机门卫（`OperationPhase`）处于可变更态时执行**（仅 `.idle` 且 `activeTraining == nil` 允许发起 `deleteArchivedEpoch` / 重置 / 启动会话；一旦进入 `.launchingSession` / `.activeSession` / `.finishingSession` / `.mutatingEpoch`，互斥拦截并发写盘或重叠会话启动，直到退场/结算确认完全结束后恢复 `.idle`）。
   - **Replay 保持纯粹非记账语义**：`ReplayFlow.shouldSaveRecord()` 为 `false`，`replaySettlementPayload` 仅构造内存结算窗口并通过 `clearReplay(ifRecordId:)` 仅清理匹配槽位，绝不改写历史记录或资金账本；若源记录已被整期删除，禁止 `PendingReplayRepositoryImpl.saveReplay` 重建孤儿 `pending_replay` 槽。
4. **并发与代码质量红线**：
   - 严格遵守 `docs/governance/m05-concurrency-contract.md`（单写者 `DatabaseQueue`、UI 与路由 `@MainActor`、核心模型 `Sendable`、后台 `Task.detached` 不在闭包内直接写 `@MainActor` 属性）；
   - 严格遵守 `docs/governance/m04-apperror-translation-gate.md`（所有持久化边界将 GRDB 错误翻译为 `AppError`）；
   - 严格遵守 `.swiftlint.yml` 阈值（单文件 `< 500` 行、单类型 `< 350` 行、单函数 `< 60` 行、公开方法与构造器参数 `<= 6`、圈复杂度 `< 10`、禁用 `!` 强解包）；
   - 零修改 `Package.resolved`，不引入第三方图表库，不改动 `TrainingEngine` / `Drawing` / `Render` 核心。

---

## 二、架构方案对比（Approaches）

| 方案 | 描述 | 权衡与结论 |
|---|---|---|
| **方案 A（选用）**：`training_epochs` 实体表 + `training_records.epoch_id` 外键列 + 独立 `EpochRepository` 协议 + Foundation-only 双模式引擎 | 1. GRDB migration `0011` 新建 `training_epochs` 表（含 `WHERE status = 'active'` 部分唯一索引），并以 `ALTER TABLE ADD COLUMN epoch_id REFERENCES training_epochs(id)` + 非空触发器为 `training_records` 绑定外键；<br>2. 新增独立协议 `EpochRepository`，由 `DefaultAppDB` 与 `InMemoryRecordRepository` 实现，`RecordRepository` 原方法保持全库兼容，`AppRouter.init` 保持 6 参数零破坏；<br>3. `AnalyticsContent` 支持单期真实资金（`.capital`）与全生涯基准 `1.00` 复利归一化（`.normalizedNAV`）双模式；<br>4. 新增模块化 SwiftUI 期次条、存档管理 Sheet 与历史期全对局列表。 | **选用理由**：<br>- 具备数据库引擎级唯一活跃期与外键约束；<br>- 避免重建已被三张子表引用的 `training_records` 父表；<br>- 保持 `RecordRepository` / `AppRouter.init` / `AppContainer.init` 现有调用点零破坏；<br>- 纯统计与归档逻辑可在 host `swift test` 100% 确定性单测。 |
| **方案 B（拒绝）**：在 `settings` KV 表用 JSON 存分界时间戳而不改表结构 | 在 `settings` 中保存轮次切分时间区间列表，按 `created_at` 范围过滤 `training_records`。 | **拒绝理由**：无 DB 外键约束与唯一活跃期保护；同一秒时间戳或设备时钟回拨下归属模糊；删除存档时容易误删跨期记录。 |
| **方案 C（拒绝）**：`DROP + RENAME` 重建 `training_records` 以声明列级 `NOT NULL` | 在 `0011` 中创建新 `training_records_new(epoch_id INTEGER NOT NULL ...)`、迁移数据、删旧表、改名。 | **拒绝理由**：`trade_operations`、`drawings`、`review_archive` 三张子表均存在指向 `training_records(id)` 的外键约束，在 `PRAGMA foreign_keys = ON` 模式下直接 `DROP TABLE training_records` 极易触发 FK 冲突或使子表悬空；`ALTER TABLE ADD COLUMN` + 回填强校验 + `BEFORE INSERT/UPDATE` 非空触发器等价强约束且零 FK 重建风险。 |

---

## 三、数据模型、SQLite 迁移与事务不变量（L3 核心）

### 3.1 Swift 契约模型（`KlineTrainerContracts`）

#### 3.1.1 新建 `Models/TrainingEpoch.swift`

仅 `import Foundation`，严格遵循 `Sendable` / `Equatable` / `Codable`：

```swift
public enum TrainingEpochStatus: String, Codable, Equatable, Sendable {
    case active
    case archived
}

public enum TrainingEpochMetadataLimits {
    public static let maxCustomNameLength = 30
    public static let maxNoteLength = 120

    public static func normalizeName(_ raw: String?) throws -> String?
    public static func normalizeNote(_ raw: String?) throws -> String?
}

public struct TrainingEpochDetails: Codable, Equatable, Sendable {
    public let customName: String?
    public let note: String?
    public let endedAt: Int64?
    public let revision: Int64

    public init(
        customName: String? = nil,
        note: String? = nil,
        endedAt: Int64? = nil,
        revision: Int64 = 1
    ) {
        self.customName = customName
        self.note = note
        self.endedAt = endedAt
        self.revision = revision
    }
}

public struct TrainingEpoch: Codable, Equatable, Identifiable, Sendable {
    public let id: Int64
    public let epochNumber: Int
    public let customName: String?
    public let note: String?
    public let initialCapital: Double
    public let startedAt: Int64
    public let endedAt: Int64?
    public let status: TrainingEpochStatus
    public let revision: Int64

    /// 跨模块公开构造器（6 参 <= SwiftLint/Lizard 阈值；revision 与可选元数据收口于 details）
    public init(
        id: Int64,
        epochNumber: Int,
        initialCapital: Double,
        startedAt: Int64,
        status: TrainingEpochStatus,
        details: TrainingEpochDetails = .init()
    ) {
        self.id = id
        self.epochNumber = epochNumber
        self.customName = details.customName
        self.note = details.note
        self.initialCapital = initialCapital
        self.startedAt = startedAt
        self.endedAt = details.endedAt
        self.status = status
        self.revision = details.revision
    }

    public var isActive: Bool { status == .active }
    public var defaultTitle: String { "第 \(epochNumber) 期" }
    public var displayName: String {
        if let customName, !customName.isEmpty { return customName }
        return defaultTitle
    }
}
```

- **规范化规则**：`normalizeName` / `normalizeNote` 对输入先执行 `trimmingCharacters(in: .whitespacesAndNewlines)`；若结果为空串则返回 `nil`；若 `count`（Swift `Character` 数）分别超过 `30` / `120`，抛出 `AppError.internalError(module: "P4-Epoch", detail: ...)`。

#### 3.1.2 `TrainingRecord`、`PendingTraining` 兼容扩展与在途轮次强绑定

1. **`TrainingRecord`（`AppState.swift`）**：
   - 新增存储字段 `public private(set) var epochId: Int64? = nil` 与 `public private(set) var epochRevision: Int64? = nil`（其中 `epochId` 持久落盘 `training_records.epoch_id`，`epochRevision` 用于内存结算期次代际校对，不额外加列至 `training_records`）；
   - **严禁扩大 15 参构造器或新增多参全成员私有构造器**：保持既有 15 参数 `public init(...)` 签名完全不变（内部赋 `epochId = nil; epochRevision = nil`，**不新增任何 `> 6` 参数构造器**，严格满足 SwiftLint/Lizard `function_parameter_count` 阈值），仅提供 2 参值拷贝方法 **`public func withEpoch(id epochId: Int64?, revision epochRevision: Int64? = nil) -> TrainingRecord`**（函数体内执行 `var copy = self; copy.epochId = epochId; copy.epochRevision = epochRevision; return copy`）；
   - 合成 `Codable` 自动兼容缺失 `"epochId"` / `"epochRevision"` 键的旧 JSON；从 SQLite 读出的每条 `TrainingRecord` 均携带非空 `epochId`。
2. **`PendingTraining`（`AppState.swift`）**：
   - 新增存储字段 `public private(set) var epochId: Int64? = nil` 与 `public private(set) var epochRevision: Int64? = nil`；保持既有公开 `init(...)` 参数签名完全不变，同样采用值拷贝 **`public func withEpoch(id epochId: Int64?, revision epochRevision: Int64? = nil) -> PendingTraining`**（无多参构造器扩张）；手动 `Codable` 按 `decodeIfPresent(Int64.self, forKey: ...)` 向后兼容旧快照；
   - 配套在 `0011` 迁移中为 `pending_training` 表增加 `epoch_id INTEGER REFERENCES training_epochs(id)` 与 `epoch_revision INTEGER`（落盘与读出同步持久化原属期次 ID 与代次 `revision`）。
3. **`TrainingSessionCoordinator` 统一单一权威开局资金、`1e-6` 一致性与破产阻断**：
   - 新增 `private var activeEpochId: Int64?` 与 `private var activeEpochRevision: Int64?`，在 `endSession()` 同步清零；
   - **单一权威资金读取 `startingCapital()`**：当 `finalization` 遵循 `EpochRepository` 时，**直接调用 `try repo.activeBalance()`**（与首页资产卡、`loadLedgerSnapshot`、`finalizeSession` 完全同一持久化权威来源，不再对缺失 `total_capital` 键做无条件 100 万静默兜底）；仅旧非 `EpochRepository` 测试桩回退 `settingsDAO.loadSettings().totalCapital`；
   - **统一正数有限货币开局校验 helper `LedgerNumericBounds.openingCapitalMatches(_ candidate: Double, expected: Double) -> Bool`**：定义 `candidate.isFinite && candidate > 0 && expected.isFinite && expected > 0 && abs(candidate - expected) <= openingCapitalTolerance`（`openingCapitalTolerance = 1e-6`），由迁移暂存检查、`resumePending()` 与 `finalizeSession()` 三处共用，彻底阻断非有限值或零值通过差值比较；
   - **破产零余额开局/续局显式可操作报错**：`startNewNormalSession()` 与 `resumePending()` 当权威资金 `<= 0`（合法零余额破产态）时**立即 fail-closed 抛出 `AppError.trade(.insufficientCash)`**（`userMessage == "可用资金不足"`，配合首页 `isCapitalExhausted` 引导重置，不使用隐藏 `detail` 的 `.internalError`）；
   - `startNewNormalSession()` 与 `resumePending()` 当 `finalization` 遵循 `EpochRepository` 时，必须执行**抛出型** `let epoch = try repo.activeEpoch()`（**严禁使用 `try?` 吞掉 DB 读取错误**），并锁定 `activeEpochId = epoch.id`、`activeEpochRevision = epoch.revision`；
   - `resumePending()` 额外核验三重不变式（与迁移、结算同函数同阈值）：要求 **`pending.epochId == epoch.id && pending.epochRevision == epoch.revision`** 且 **`LedgerNumericBounds.openingCapitalMatches(pending.accumulatedCapital, expected: authoritativeBalance)`**（任一不满足立即 fail-closed 抛出 `AppError.internalError(module: "P4-Epoch", detail: "pending checkpoint belongs to inactive, superseded, or mismatched-capital epoch")`，绝不让能 `resume` 却无法 `finalize` 的暂存局开局）；
   - `saveProgress` 写入 `PendingTraining` 时附加 `.withEpoch(id: activeEpochId, revision: activeEpochRevision)`；`buildSettlementRecord` 产出结算 `TrainingRecord` 时附加 `.withEpoch(id: activeEpochId, revision: activeEpochRevision)`；当 `finalization is any EpochRepository` 时，若 `finalize` 时刻 `activeEpochId == nil || activeEpochRevision == nil` 直接 fail-closed 抛错。

### 3.2 SQLite 迁移 `0011_v1.18_training_epochs`（`AppDBMigrations.swift`）

在 `AppDBMigrations` 中新增统一迁移入口 **`migrate(_ dbQueue: DatabaseQueue, upTo target: String? = nil) throws`**（供 `DefaultAppDB.init` 与迁移测试统一调用）：在开启 GRDB 事务之前先侦测前置库来源（在 `dbQueue.read` 内分别绑定 `let hasMigrationsTable = try db.tableExists("grdb_migrations")` 与 `let userVersion = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0`，返回 `!hasMigrationsTable && userVersion == 0` 记为 `isFreshDatabase`），再传入 `AppDBMigrations.makeMigrator(isFreshDatabase: Bool? = nil)`（保持默认 `nil` 参数向后兼容既有直接调 `makeMigrator()` 的老测试：未显式传入时退回受 `NSLock` 保护的 `@unchecked Sendable` `MigrationRunState` 在 `0001_v1.4_baseline` 置位）。在其末尾注册 `0011_v1.18_training_epochs`（在 `PRAGMA foreign_keys = ON` + GRDB 事务上下文内执行，失败自动全库回滚）：

#### 3.2.1 建表与索引 DDL

```sql
CREATE TABLE IF NOT EXISTS training_epochs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    epoch_number INTEGER NOT NULL UNIQUE CHECK(epoch_number >= 1),
    custom_name TEXT,
    note TEXT,
    initial_capital REAL NOT NULL CHECK(initial_capital > 0),
    started_at INTEGER NOT NULL,
    ended_at INTEGER,
    status TEXT NOT NULL CHECK(status IN ('active', 'archived')),
    revision INTEGER NOT NULL DEFAULT 1 CHECK(revision >= 1),
    CHECK ((status = 'active' AND ended_at IS NULL) OR (status = 'archived' AND ended_at IS NOT NULL))
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_training_epochs_single_active
ON training_epochs(status) WHERE status = 'active';

-- 高水位单调序列（独立于 settings，避免污染 pristine 空库判定、删光末尾存档后期号不复用，并持久化记录是否允许全新首次未落盘前缺失 total_capital）
CREATE TABLE IF NOT EXISTS training_epoch_sequence (
    id INTEGER PRIMARY KEY CHECK(id = 1),
    next_number INTEGER NOT NULL CHECK(next_number >= 1),
    allows_missing_total_capital INTEGER NOT NULL DEFAULT 0 CHECK(allows_missing_total_capital IN (0, 1))
);
```

#### 3.2.2 升级回填、旧账断裂分期与合法零余额对账算法（严格实现 D4）

> **合法零余额不变量（与 `0005` / `SettingsDAOImpl` 对齐）**：`settings.total_capital` 允许合法为 `0`（仅非数字、非有限 `!isFinite` 或 `< 0` 视为损坏）；`settings.initial_capital` 要求有限且 `> 0`。

1. **区分「全新空库（Pristine）」与「非全新升级库」**：
   - 查询既有历史记录（严格按结算序）：
     ```sql
     SELECT id, created_at, total_capital, profit
     FROM training_records
     ORDER BY id ASC
     ```
   - 查询 `settings` 全行数量及已存在 `key IN ('initial_capital', 'total_capital')`；查询 `pending_training` 是否存在行（`SELECT COUNT(*)`、`accumulated_capital`）；
   - 设 `isPristineFreshInstall = effectiveIsFresh && recs.isEmpty && settingsRowCount == 0 && !hasPending`（`effectiveIsFresh` 取自迁移前 `isFreshDatabase`，因此 **全新安装为 `true`**，而**从未建过记录与设置项的 v8 升级空库 `effectiveIsFresh == false`，绝不误判为全新安装**）。
   - 计算合法基线 `validInitial`：若 `settings.initial_capital` 存在且解析为有限 `> 0` 则取之，否则 `AppSettings.defaultTotalCapital`（`1_000_000`）；若 `settings.initial_capital` 存在但损坏，则原地修复该行（在全新空库保持 `settings` 表全空，不写任何行）。
2. **分支 1：Pristine 全新安装（`isPristineFreshInstall == true`）**：
   - 仅插入第 1 期活跃期 `(epoch_number = 1, NULL, NULL, AppSettings.defaultTotalCapital, Int64(Date().timeIntervalSince1970), NULL, 'active', revision = 1)` 并初始化 `training_epoch_sequence(id = 1, next_number = 2, allows_missing_total_capital = 1)`；
   - **严禁写入任何 `settings` 行**（守住 `AppContainer+DebugSeed` 的 pristine 空库判定）。
3. **分支 2：非全新但无历史记录的升级空库（`recs.isEmpty && !isPristineFreshInstall`）**：
   - 解析 `liveTotal`：若 `settings.total_capital` 存在且有限 `>= 0` 则原样保留（**包括合法 `0` 余额**）；若 `settings.total_capital` 键缺失（如仅配置过 `initial_capital = 500_000`），写入 `settings(key='total_capital', value=String(validInitial))` 补齐持久化真值，令 `liveTotal = validInitial`（防 `TrainingSessionCoordinator.startingCapital()` 读默认 `1_000_000` 与 `500_000` 期初冲突）；若 `settings.total_capital` 存在但损坏，修复为 `liveTotal = validInitial`；
   - 第 1 期 `initialCapital = liveTotal > 0 ? liveTotal : validInitial`（满足 `CHECK(initial_capital > 0)` 同时保留 `settings.total_capital == 0` 真实可用余额），插入第 1 期活跃期（`revision = 1`）并取得 `activeEpochId`，初始化 `training_epoch_sequence(id = 1, next_number = 2, allows_missing_total_capital = 0)`；
   - 若存在 `pending_training` 行：仅当 `LedgerNumericBounds.openingCapitalMatches(pending.accumulated_capital, expected: liveTotal)` 时回填 `epoch_id = activeEpochId, epoch_revision = 1`；否则**清空不兼容 `pending_training`**（防旧暂存局、亚分差位或破产态开出后在结算期 `1e-6` 失败）。
4. **分支 3：存在既有历史记录（`!recs.isEmpty`）**：
   - **第 1 期基础字段**：`firstRec = recs[0]`；
     - `epoch1Initial = (firstRec.total_capital.isFinite && firstRec.total_capital > 0) ? firstRec.total_capital : validInitial`；
     - `epoch1StartedAt = recs.map(\.createdAt).min() ?? firstRec.created_at`；
   - **逐笔且总账防漂移连续性校验（统一货币精度 `1e-6`，禁止跨断点错误折叠 fallback）**：
     - 设规范滚存余额 `canonical = epoch1Initial`，`allStepsIntact = true`；
     - 同步求末条可信结算余额 `lastRecordEnding`（若末条 `lastRec` 的 `total_capital.isFinite && total_capital >= 0 && profit.isFinite && (total_capital + profit).isFinite` 取 `max(0, lastRec.total_capital + lastRec.profit)`，否则 `validInitial`）；
     - 遍历每条 `r`（`ORDER BY id ASC`）：
       - 要求 `r.total_capital.isFinite && r.total_capital >= 0 && r.profit.isFinite && (r.total_capital + r.profit).isFinite && (canonical + r.profit).isFinite` 且 `abs(r.total_capital - canonical) <= 1e-6`（收紧至货币精度 `1e-6`，杜绝含 `0.009` 级亚分偏差的旧账混入连续活跃期导致与首页账目微差）；
       - 一旦任意一笔不满足即置 **`allStepsIntact = false` 并立即 `break`**（**严禁在已断链后继续叠加 `canonical + r.profit`，防止断层前后盈亏被错误折算成 `liveTotal` 兜底值**）；
       - 否则规范推进 `canonical = max(0, canonical + r.profit)`；
     - 解析并持久化真实 `liveTotal`：若 `settings.total_capital` 存在且有限 `>= 0` 保留原值（含合法破产 `0`）；若缺失则补写持久化为 **`allStepsIntact ? canonical : lastRecordEnding`**（`liveTotal` 在断层缺键场景取真实末局结余，而非半截折叠值）；若存在但损坏则修复为 `allStepsIntact ? canonical : validInitial`；
     - 判定整链无断层：`chainIntact = allStepsIntact && abs(liveTotal - canonical) <= 1e-6`。
   - **情况 3a（`chainIntact == true`，连续旧账，含真实 `canonical == 0 && liveTotal == 0` 破产账）**：
     - 插入第 1 期为活跃期 `(1, NULL, NULL, epoch1Initial, epoch1StartedAt, NULL, 'active', revision = 1)`；`legacyEpochId = lastInsertedRowID`、`currentActiveEpochId = legacyEpochId`，初始化 `training_epoch_sequence(1, 2, 0)`。
   - **情况 3b（`chainIntact == false`，存在旧版重置或账面断层）**：
     - 将全部原始历史记录完整封入第 1 期已封存存档：`endedAt1 = max(epoch1StartedAt, recs.map(\.createdAt).max() ?? epoch1StartedAt)`，插入 `(1, NULL, NULL, epoch1Initial, epoch1StartedAt, endedAt1, 'archived', revision = 1)`，令 `legacyEpochId = lastInsertedRowID`；
     - 开启第 2 期活跃期：`newEpochInitial = liveTotal > 0 ? liveTotal : validInitial`（若此前旧期破产到 `settings.total_capital == 0`，保持 `settings.total_capital == 0` 且在用户显式重置正资金前由开局守卫阻止进入对局，首页 `isCapitalExhausted` 中性展示 `¥ 0.00` 并提示重置），`startedAt2 = max(endedAt1, Int64(Date().timeIntervalSince1970))`，插入 `(2, NULL, NULL, newEpochInitial, startedAt2, NULL, 'active', revision = 1)`，令 `currentActiveEpochId = lastInsertedRowID`，初始化 `training_epoch_sequence(1, 3, 0)`。
   - **在途 `pending_training` 对齐校验（统一使用 `LedgerNumericBounds.openingCapitalMatches`）**：若存在 `pending_training`，仅当 `LedgerNumericBounds.openingCapitalMatches(pending.accumulated_capital, expected: liveTotal)` 时回填 `epoch_id = currentActiveEpochId, epoch_revision = 1`，否则清理该不兼容旧槽。
5. **添加外键/代次列、回填并验证完整性**：
   ```sql
   ALTER TABLE training_records ADD COLUMN epoch_id INTEGER REFERENCES training_epochs(id);
   UPDATE training_records SET epoch_id = ? WHERE epoch_id IS NULL;

   ALTER TABLE pending_training ADD COLUMN epoch_id INTEGER REFERENCES training_epochs(id);
   ALTER TABLE pending_training ADD COLUMN epoch_revision INTEGER;
   UPDATE pending_training SET epoch_id = ?, epoch_revision = 1 WHERE id = 1 AND epoch_id IS NULL;
   ```
   校验 `SELECT COUNT(*) FROM training_records WHERE epoch_id IS NULL` 必须为 `0`（否则抛 `.dbCorrupted` 回滚整个迁移），并确认 `training_epoch_sequence` 已初始化为 `(1, MAX(epoch_number) + 1, isPristineFreshInstall ? 1 : 0)`。
6. **DB 引擎级非空守卫触发器与查询索引**：
   ```sql
   CREATE TRIGGER IF NOT EXISTS trg_training_records_epoch_id_not_null_insert
   BEFORE INSERT ON training_records
   FOR EACH ROW
   WHEN NEW.epoch_id IS NULL
   BEGIN
       SELECT RAISE(ABORT, 'training_records.epoch_id cannot be NULL');
   END;

   CREATE TRIGGER IF NOT EXISTS trg_training_records_epoch_id_not_null_update
   BEFORE UPDATE OF epoch_id ON training_records
   FOR EACH ROW
   WHEN NEW.epoch_id IS NULL
   BEGIN
       SELECT RAISE(ABORT, 'training_records.epoch_id cannot be NULL');
   END;

   CREATE INDEX IF NOT EXISTS idx_training_records_epoch_created
   ON training_records(epoch_id, created_at DESC, id DESC);

   CREATE INDEX IF NOT EXISTS idx_trade_operations_record_id
   ON trade_operations(record_id, id ASC);

   CREATE INDEX IF NOT EXISTS idx_drawings_record_id
   ON drawings(record_id, id ASC);

   PRAGMA user_version = 9;
   ```
   > **索引附带收益**：同时补齐 `idx_trade_operations_record_id` 与 `idx_drawings_record_id`，消除 `loadTradeOperations(recordIds:)`、`loadRecordBundle(id:)` 及整期级联删除时的全表扫描。

#### 3.2.3 既有测试、守卫谓词、后端切换与 DebugSeed 适配

- **冻结基线 `ios/sql/app_schema_v1.sql`**：保持 v1.4 基线零改动（`scripts/check_app_schema_drift.sh` 继续绿灯）。
- **契约矩阵 `docs/governance/m01-schema-versioning-contract.md`**：
  - 矩阵表格三行同步更新为：`CONTRACT_VERSION` = `"1.18"`、`app.sqlite GRDB migration` = `0011_v1.18_training_epochs`、`Swift 模型版本（M0.3）` = `1.5`；
  - 追加 bump 记录说明（A 类「影响 DDL / 改既有语义」）。
- **后端切换（Cutover）契约说明**：
  - 虽然 PostgreSQL 表结构与训练组 SQLite `TRAINING_SET_SCHEMA_VERSION` 均无变更，但 `backend/publish_export.py:151-154` 与 `backend/publish_manifest.py:188-199` 严格校验 `contract_version == CONTRACT_VERSION`；
  - 本次采取**显式 fail-closed 切换策略**：`"1.18"` 上线后，旧 `"1.17"` pilot report 与 publish bundle 均被明确拒绝，不作跨版本静默兼容；运维/发版顺序为「先升级后端脚本 → 重新生成并发布 `"1.18"` bundle → 再发布 `"1.18"` App」，已有训练组 SQLite 与 PG 数据无需迁移；
  - 将 `pytest backend/tests/test_frozen_contract_texts.py backend/tests/test_qmt_pilot_db.py backend/tests/test_publish_bundle.py` 纳入必跑后端测试集（`backend/tests/` 下实际存在 `test_publish_bundle.py` 统一覆盖导出与清单）。
- **全仓受影响测试与守卫同步清单**：
  1. `"1.17"` → `"1.18"`：`Models.swift`、`backend/qmt_pilot_db.py`、`backend/tests/test_frozen_contract_texts.py`、`backend/tests/test_qmt_pilot_db.py`、`backend/tests/test_publish_bundle.py`、`M01MatrixSyncGuardTests.swift`（三项全校：`"1.18"` / `0011_v1.18_training_epochs` / `1.5`）、`ModelsTests.swift`、`RenderStateBuilderTests.swift`、`CycleFibTimeRulerIntegrationTests.swift`、`PolylinePersistenceRoundtripTests.swift`、`GoldenWavePersistenceRoundtripTests.swift`；
  2. **`UserVersionAssertionGuardTests.swift` 与 `Migration0010Tests.swift` 真实断点和夹具同步**：
     - `UserVersionAssertionGuardTests.swift` 不存在 `latestVersion` 常量；更新其真实断言谓词与自检用例，**显式排除非 `app.sqlite` 训练组夹具（`TrainingSetSQLiteFixtureTests.swift` 的 `user_version == 2`）**，仅拒绝来自 `app.sqlite` / `AppDBMigrations` 套件且 `!afterPartialMigrate && (value ?? 0) < 9` 的非部分迁移旧终态断言；
     - **`Migration0010Tests.swift`（真部分迁移 vs 全量升级拆分）**：`Migration0010Tests.swift:26-27` 当前是唯一的 `upTo:` 断点（`0009` → `uv == 7`），其 L63-76 直接运行全量 `migrator.migrate(queue)` 并断言与默认 `1_000_000` 不匹配的 `100_000` 暂存槽仍存活（在 `0011` 分支 2 下会被正确清理）。因此将 `upgrade_from_v7_adds_column_to_both_tables_and_keeps_existing_rows` 第 ③ 步改用 **`migrator.migrate(queue, upTo: "0010_v1.13_drawing_default_style")`** 并改用**裸 SQL 校验 `pending_training.drawing_default_style` 列及既有行值**（不调用需要 `0011` `epoch_id`/`epoch_revision` 列的 `PendingTrainingRepositoryImpl.loadPending`），保留 `uv == 8` 作为真 `0010` 升级保槽断点；同时保留 `fresh_install_reaches_v9_with_column` 验证终态 `9`，另在 `AppDB0011EpochMigrationTests` 分别覆盖「匹配 `settings(total_capital = '100000')` 经 `0011` 保槽」与「不匹配 `100_000.009` / 默认 `1_000_000` 经 `0011` 清理」两条路径；
     - **`AppDB0005MigrationTests.swift`（替换自定义 DDL 辅助并适配 `0011`）**：将 `AppDB0005MigrationTests.swift` 既有的手写局部建表 `Self.migrateTo0004(q)` 替换为真实 **`migrator.migrate(q, upTo: "0004_v1.6_session_key")`**（消除跳过部分迁移注册或旧 `uv == 2` 假定），更新终态 `PRAGMA user_version` 至 `9`，并验证其 L69 非有限溢出历史记录（`.greatestFiniteMagnitude + .greatestFiniteMagnitude`）经 `0011` 断层探测安全封存入第 1 期存档、新开第 2 期活跃期；
     - 将其余全仓 `app.sqlite` 终态 `PRAGMA user_version` 更新为 `9`（`AppDBMigrationsTests`、`Migration0009Tests`、`TrainingResetPortTests.swift:76-77`、`PendingReplayPersistenceTests`、`ReviewArchiveMigrationTests`、`PolylinePersistenceRoundtripTests`、`GoldenWavePersistenceRoundtripTests`；`AppDBMigrationsTests.test_baseline_creates_six_tables_and_one_index` 补入 `"training_epochs"` 与 `"training_epoch_sequence"`，或拆分 baseline 与全量迁移后表清单断言）；
  3. 迁移后用裸 SQL 直插 `training_records` 的已有测试（`AppDBMigrationsTests.swift:246/257/264`、`FeeSnapshotSanitizeTests.swift:102`、`ReviewArchiveRepositoryTests.swift:14`）及**注入未绑定/异资金真库暂存槽的既有集成测试**（`CoordinatorCapitalIntegrationTests.swift:83-101` 将 DB 资金置 `3`、`CoordinatorLossyPreserveTests.swift:99-110, 368-372` 配置匹配开局资金 `100_000`；另保留 `CoordinatorLossyPreserveTests.swift:381-416` 对跨记录 `draw_uuid` 唯一冲突去重的原有回归语义，仅补 `.withEpoch(id: active.id, revision: active.revision)` 与 `100_000` 期初本金，绝不放宽生产校验）；
  4. `TrainingResetPortTests.swift`（`test_reset_keeps_records_and_sets_capital_100k` 保持记录留存断言并补充验证旧记录留在第 1 期存档、新活跃期以 `100_000` 开启，stub 实现必填原子方法；L76-77 更新 `user_version == 9`）；
  5. **`PendingReplayPersistenceTests` 与 `SessionFinalizationPortTests` 逐例迁移**：
     - `PendingReplayPersistenceTests.swift`（`resetAllTrainingProgress_clears_bothPendingAndPendingReplay` 先经正常记账路径插入真实 `TrainingRecord` 再 `db.saveReplay`）；
     - `SessionFinalizationPortTests.swift`（既有用例先对齐真实活跃期本金与 `.withEpoch(id: active.id, revision: active.revision)`：打开 `50_000` 用例先调用 `db.resetAllTrainingProgress(toCapital: 50_000)`；L74-82 `finalize_distinct_keys_insert_separately` 保留双不同 `sessionKey` 均应入库回归语义——`"SK-A"` 以 `50_000` 开局盈利 `1_000` 结算推进余额至 `51_000` 后，第二局 `"SK-B"` 以 `totalCapital = 51_000` 合法提交入库，过期/错本金拒收另在 `EpochRepositoryTests` 专测；L98-118 `finalize_failure_rolls_back_both_effects` 先对齐 `50_000` 开局使 `finalizeSession` 真正触达 `SQLITE_FULL` 回滚，并在 L111 继续显式断言抛出 `AppError.persistence(.diskFull)`）；
  6. **`AppContainer+DebugSeed` 与 `DebugFixtureData` 统一记账闭环与日期一致性**：
     - 将 `AppContainer.seedDebugFixtures` 参数由受限存在类型 `db: any AppDB` 扩展为完整复合能力（或直接注入 `DefaultAppDB` / `any AppDB & EpochRepository & TrainingResetPort & SessionFinalizationPort`）；
     - 注入过程严格经真实记账路径执行：先调用 `db.resetAllTrainingProgress(toCapital: 100_000)` 并读取 `active = try db.activeEpoch()`，再**统一对齐全部三组 seed 时间戳**（将 `DebugFixtureData.Seed.records`、关联的 `seed.ops` 与 `seed.pending.startedAt` 全部锚定为 `>= active.startedAt`，消除任意记录/成交/暂存时间戳早于新开期 `started_at`），并以确定性 `sessionKey` 与 `.withEpoch(id: active.id, revision: active.revision)` 依次调用 `db.finalizeSession` 落入 `seed.records` 与 `seed.recordOps`（使 `settings.total_capital` 真实推进到第 2 局结束结余 `finalSeededCapital`），最后以该真实 `finalSeededCapital` 及 `.withEpoch(id: active.id, revision: active.revision)` 构造写入 `seed.pending`（`accumulatedCapital == finalSeededCapital`、`cashBalance == finalSeededCapital`、`startedAt >= active.startedAt`），使 seed 出来的 `pending` 既能 `resumePending()` 也能合法 `finalize()` 结算入账；
     - 同步更新 `AppContainerDebugSeedTests.swift` 对 seeded `settings.totalCapital == finalSeededCapital`、`epoch.startedAt <= min(record.createdAt)` 与 `resumePending()` + `finalize()` 端到端通过的断言。
  7. **`Render/FinalizeFailureAlertSourceGuardTests.swift`（`L450-505`）同步更新**：
     - 保留 `.alert("结算入账失败")` 按钮计数、`.destructive` 角色及弹窗接线全部核心结构守卫；因安全退场/弃局流经由 `TrainingView+Teardown.swift` 统一收口为令牌化钩子，将受抽取影响的 4 条字面切片校验（`nonDestructiveExitExists`、`exitHandlesAllThreeOutcomes`、`discardExitsOnlyOnSuccess`、`noSwallowedDiscardAnywhere`）更新为联查 `TrainingView.swift + TrainingView+Teardown.swift` 对 `completeExit(token)` / `cancelTeardown(token)` 令牌化闭环（零 `try? await lifecycle.discard()`、`.cannotPreserve`/`.notApplicable` 绝不退出并释放令牌），并由 `AppRouterEpochsTests` 补齐成功退场、弃局失败保留会话及两类非退出路径（`.cannotPreserve`/`.notApplicable`）释放令牌的行为级单测。

### 3.3 `EpochRepository` 协议与仓储语义边界

新建 `ios/Contracts/Sources/KlineTrainerContracts/Persistence/EpochRepository.swift`：

```swift
public struct EpochStatistics: Equatable, Sendable {
    public let totalCount: Int
    public let winCount: Int
    public let currentCapital: Double

    public init(totalCount: Int, winCount: Int, currentCapital: Double) {
        self.totalCount = totalCount
        self.winCount = winCount
        self.currentCapital = currentCapital
    }
}

public struct EpochAuxiliaryContext: Equatable, Sendable {
    public let hasPending: Bool
    public let reviewMarkers: [Int64: ReviewMarker]
    public let replaySlotRecordId: Int64?

    public init(
        hasPending: Bool = false,
        reviewMarkers: [Int64: ReviewMarker] = [:],
        replaySlotRecordId: Int64? = nil
    ) {
        self.hasPending = hasPending
        self.reviewMarkers = reviewMarkers
        self.replaySlotRecordId = replaySlotRecordId
    }
}

public struct EpochLedgerSnapshot: Equatable, Sendable {
    public let epochs: [TrainingEpoch]
    public let activeEpoch: TrainingEpoch
    public let activeRecords: [TrainingRecord]
    public let activeStatistics: EpochStatistics
    public let allRecords: [TrainingRecord]
    public let auxiliary: EpochAuxiliaryContext

    /// 6 参 <= SwiftLint/Lizard function_parameter_count 阈值
    public init(
        epochs: [TrainingEpoch],
        activeEpoch: TrainingEpoch,
        activeRecords: [TrainingRecord],
        activeStatistics: EpochStatistics,
        allRecords: [TrainingRecord],
        auxiliary: EpochAuxiliaryContext = .init()
    ) {
        self.epochs = epochs
        self.activeEpoch = activeEpoch
        self.activeRecords = activeRecords
        self.activeStatistics = activeStatistics
        self.allRecords = allRecords
        self.auxiliary = auxiliary
    }
}

public protocol EpochRepository: Sendable {
    func listEpochs() throws -> [TrainingEpoch]
    func activeEpoch() throws -> TrainingEpoch
    func activeBalance() throws -> Double
    func listRecords(epochId: Int64, limit: Int?) throws -> [TrainingRecord]
    func statistics(epochId: Int64) throws -> EpochStatistics
    func loadLedgerSnapshot() throws -> EpochLedgerSnapshot
    func updateEpochMetadata(id: Int64, customName: String?, note: String?) throws -> TrainingEpoch
    func deleteArchivedEpoch(id: Int64) throws
    func repairActiveEpochPreservingSettings() throws
}
```

- **单事务一致性快照 `loadLedgerSnapshot()`（纯轻量元数据查询、零 JSON 全表解码）**：`AppRouter.loadHome()` 经 `loadLedgerSnapshot()` 在**单次 `dbQueue.read` 事务**内原子读取 `epochs`、`activeEpoch`、`activeRecords`、活跃期统计、`allRecords` 以及 `auxiliary`（其中 `hasPending` 仅执行轻量 `SELECT EXISTS(SELECT 1 FROM pending_training WHERE id = 1)`，`replaySlotRecordId` 仅调用 **`PendingReplayRepositoryImpl.loadReplaySlotInfo(db)?.recordId`** 轻量元信息查询，`reviewMarkers` 将 **`ReviewArchiveRepositoryImpl.loadMarkers(_ db:)` 升级为 SQL 空值投影 `SELECT record_id, (saved_drawings IS NOT NULL) AS has_saved, working_step_tick FROM review_archive`** —— **既不物化 `saved_drawings` JSON 字符串，亦不调用反序列化整帧的 `loadPending(db)` / `loadReplay(db)`**，同时**严禁在 `Task.detached` 中调用 `@MainActor` `coordinator` 方法**）。
- **单一活跃资金真值裁决 `EpochRepositoryImpl.authoritativeActiveCapital(_ db:, activeEpoch:)`**：
  - 查询 `SELECT value FROM settings WHERE key = 'total_capital'`；
  - 若行存在：必须解析为有限 `>= 0` 的 `Double`（含合法破产 `0`），否则抛 `AppError.persistence(.dbCorrupted)`；
  - 若行缺失：**仅当持久化标志与全新空库五项条件同时成立**（`training_epoch_sequence.allows_missing_total_capital == 1 && activeRecordCount == 0 && activeEpoch.epochNumber == 1 && activeEpoch.revision == 1 && totalEpochCount == 1 && totalRecordCount == 0`）才允许返回 `activeEpoch.initialCapital`；**其余任何状态**（包括已有已完成记录、非全新升级空库 `allows_missing_total_capital == 0`、第 2 期及以上、`revision > 1`、已写入/重置过 `total_capital` 或存在已存档期次）缺失 `total_capital` 键均视为损坏，立即 fail-closed 抛出 **`AppError.persistence(.dbCorrupted)`**，绝不静默重算或退回 `1_000_000` 清零历史盈亏！
  - `activeBalance()`、`statistics(_ db:, epochId:)`（当 `epoch.isActive`）、`loadLedgerSnapshot().activeStatistics.currentCapital`、`TrainingSessionCoordinator.startingCapital()` 及 `T1` `finalizeSession` **全部强制共用这一个权威真值来源**。
- **与 `RecordRepository` 的语义边界**：
  - `RecordRepository.listRecords(limit:)` 与 `RecordRepository.statistics()` **继续保持全库语义**，保证非 Epoch 调用方行为一致；
  - 首页与战绩分析页的按期查询统一经 `EpochRepository` 执行；
  - `DefaultAppDB` 遵循 `EpochRepository`（内部逻辑封装至 `KlineTrainerPersistence/Internal/EpochRepositoryImpl.swift`；同步将全 4 份既有违例持久层文件迁移至完全满足 M0.4 Gate 2 规则 1/2/3 —— `DefaultAppDB.swift` 私有化 `openDatabase` 内的 `FileManager.default.createDirectory` 并用 `performRead`/`performWrite` 替换全部 `throw appErr` 与 public raw `try`；`PendingTrainingRepositoryImpl.swift:66-68` 与 `PendingReplayRepositoryImpl.swift:65-69` 改为单行 `throw (error as? AppError) ?? AppError.persistence(.dbCorrupted)`；`RecordRepositoryImpl.swift:295-315` 的 `DrawingStyle.init(from:)` 以 `do { ... } catch { throw PersistenceErrorMapping.translate(error) }` 包裹解码，连同 `SettingsDAOImpl.swift` 与 `EpochRepositoryImpl.swift` 做到 6 文件零豁免过门禁）。
- **读路径 fail-closed 规则**：
  - `activeEpoch(_ db:)` 执行 `SELECT * FROM training_epochs WHERE status = 'active'`，要求**恰有 1 行**；若 0 行、> 1 行、或解码出非有限/非正 `initial_capital` / 未知 `status` / 非正 `revision`，抛出 `AppError.persistence(.dbCorrupted)`；
  - `listEpochs(_ db:)` 按 `CASE WHEN status = 'active' THEN 0 ELSE 1 END ASC, epoch_number DESC` 排序；
  - `listRecords(_ db:, epochId:, limit:)` 按 `WHERE epoch_id = ? ORDER BY created_at DESC, id DESC` 查询；
  - `statistics(_ db:, epochId:)` 统计指定 `epoch_id` 下的 `COUNT(*)`、`winCount (profit > 0)` 与资金余额：若目标为活跃期，严格返回 `try authoritativeActiveCapital(db, activeEpoch: epoch)`（保证首页与统计零分歧）；若为已封存历史期，取末条结算记录（`ORDER BY id DESC LIMIT 1`）并**校验 `totalCapital.isFinite && totalCapital >= 0 && profit.isFinite && (totalCapital + profit).isFinite`**（防如 `AppDB0005MigrationTests` 非有限溢出导致归档统计产生 `inf`）后计算 `max(0, totalCapital + profit)`，非有限或 0 局异常回退 `epoch.initialCapital`。

### 3.4 核心写事务与状态不变量（原子边界）

#### T1 · `finalizeSession` 与 `insertRecord`（`DefaultAppDB` + `RecordRepositoryImpl`）

1. **`finalizeSession` 事务流程（保留全部既有幂等与 `pending` 清理不变量，严格零漂移、零代次逃逸与零余额拦截）**：
   - 先查 `existingId = SELECT id FROM training_records WHERE session_key = ?`（`alreadyExisted = (existingId != nil)`）；
   - **仅清理匹配本次 `sessionKey` 的 `pending_training`（无论新落盘还是幂等重试均执行）**：读取 `SELECT session_key FROM pending_training WHERE id = 1`，仅当 `pendingKey == sessionKey` 时调用 `PendingTrainingRepositoryImpl.clearPending(db)`（绝对保留既有 `SessionFinalizationPortTests` 对不相关 `pending` 槽位的保护语义）；
   - **分支 1 · 幂等重试（`alreadyExisted == true`）**：
     - 直接读取 `SELECT value FROM settings WHERE key = 'total_capital'`（**严禁走 `loadSettings()` 静默兜底默认值**），要求存在且解析为有限 `>= 0` 的 `Double`，否则 `throw AppError.persistence(.dbCorrupted)`；返回 `(existingId, authoritativeTotal)`，**绝不改动**既有记录与新期账本；
   - **分支 2 · 首次结算（`alreadyExisted == false`）**：
     - 读取当前唯一活跃期 `active = try EpochRepositoryImpl.activeEpoch(db)`；
     - **强制要求原属期次与代次双绑定**：要求 `record.epochId == active.id && record.epochRevision == active.revision`（任一为 `nil` 或不等于当前活跃期 `id`/`revision`，立即 fail-closed 抛出 `AppError.internalError(module: "P4-Epoch", detail: "stale or unbound epoch settlement")`；即使在 0 局空期原地改初始资金后 `id` 相同、或旧期已删除后新期开出同本金，过期结算重试均绝不可能落入新/新版期次！）；
     - 获取**唯一权威期初可用余额 `canonicalOpeningCapital = try EpochRepositoryImpl.authoritativeActiveCapital(db, activeEpoch: active)`**：仅当首次全新未开局态且 `total_capital` 键未写入时合法回退 `active.initialCapital`，其他任何 `total_capital` 缺失或损坏均立即抛 `.dbCorrupted`；**同时要求 `canonicalOpeningCapital > 0`**（若已破产归零 `<= 0` 则 fail-closed 抛 `AppError.trade(.insufficientCash)`，与 `startNewNormalSession` / `resumePending` 完全对齐）；
     - **货币精度严格校验（不重写 `record.totalCapital`，保 `returnRate` 一致性）**：
       - 要求 **`LedgerNumericBounds.openingCapitalMatches(record.totalCapital, expected: canonicalOpeningCapital)`** 且 `record.profit.isFinite && (canonicalOpeningCapital + record.profit).isFinite`（统一由共用 helper 保证正有限且与 `canonicalOpeningCapital` 偏差 `<= 1e-6`，既阻断 `±0.009` 亚分累积漂移带入账本，亦无需篡改 `record.totalCapital` / `returnRate`）；
     - 直接写入原 `record`（不改 `record.totalCapital` / `returnRate`）、`ops`、`drawings` 与 `session_key`，推进 `authoritativeCapital = max(0, canonicalOpeningCapital + record.profit)`，写回 `SettingsDAOImpl.setTotalCapital(db, authoritativeCapital)` 并将 **`training_epoch_sequence.allows_missing_total_capital` 置 `0`**，最后返回 `(id, authoritativeCapital)`。
2. **直插接口 `RecordRepositoryImpl.insertRecord`**：
   - 仅限内部持久化测试、迁移夹具与低阶仓储测试调用（生产结算与 DebugSeed 一律走 `finalizeSession`）；
   - 若 `rec.epochId == nil` 自动绑定同一事务内 `EpochRepositoryImpl.activeEpoch(db).id`；
   - 若 `rec.epochId` 非空，必须校验目标期次存在且 **`status == 'active'`**（拒绝向已封存只读存档追加记录，若需造历史存档夹具须先插入活跃期再执行重置封存）。

#### T2 · 原子重置、`updateInitialCapitalAndReset` 与腐坏自愈（`TrainingResetPort` + `DefaultAppDB`）

入口守卫：`guard toCapital.isFinite, toCapital > 0 else { throw AppError.internalError(module: "P4-Reset", detail: ...) }`。

- **单调期号分配 helper `EpochRepositoryImpl.allocateNextEpochNumber(db)`**：在同写事务内读取 `training_epoch_sequence` 的 `next_number` 与 `SELECT COALESCE(MAX(epoch_number), 0) + 1 FROM training_epochs`，取二者最大值 `n` 作为新期 `epoch_number`，并 `INSERT OR REPLACE INTO training_epoch_sequence(id, next_number) VALUES (1, n + 1)`。无论末尾已存档期次是否被 `deleteArchivedEpoch` 全数删除，期号永久单调递增、绝不复用。

1. **新增单事务原子「改初始资金并重置」必填端口方法（修复 `SettingsStore` 分裂事务）**：
   - 在 `TrainingResetPort` 协议新增 **`func updateInitialCapitalAndResetTrainingProgress(toCapital: Double) throws`** 为**必填协议方法（不提供静默仅重置进度而不改 `initial_capital` 的危险默认扩展）**，要求所有真实仓储与内存测试桩显式实现初始本金 + 轮次 + 可用资金三者原子同步；
   - `DefaultAppDB` 实现该函数在**单次 `dbQueue.write` 事务**内：检验 `AppSettings.initialCapitalRange.contains(toCapital)` → `SettingsDAOImpl.setInitialCapital(db, toCapital)` → 清理 `pending_training` / `pending_replay` / `review_archive.working_*` → 执行 `rolloverOrUpdateActiveEpoch(db, toCapital: toCapital)` → `SettingsDAOImpl.setTotalCapital(db, toCapital)` → `UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1`；
   - `SettingsStore.updateInitialCapitalAndReset(to:)` **不再先调 `dao.saveSettings` 再调 `resetPort`**，改为在校验并串行入队 `self.pendingMutations` 后直接调用单个 `resetPort.updateInitialCapitalAndResetTrainingProgress(toCapital:)`，仅在事务提交成功后同步更新内存 `settings.initialCapital` 与 `settings.totalCapital`（并将 `SettingsStoreProductionTests` 的旧「部分成功」断言更新为原子回滚测试：port 失败时 `initialCapital` 与 `totalCapital` 均保持原值）。
2. **`resetAllTrainingProgress(toCapital:)` 单事务执行**：
   - 清理 `pending_training`、`pending_replay` 与 `review_archive.working_*`（保留 `saved_drawings`）；
   - `EpochRepositoryImpl.rolloverOrUpdateActiveEpoch(db, toCapital: toCapital)`：
     - **0 局空期（`recordCount == 0`）**：原地更新当前活跃期 `initial_capital = toCapital, started_at = now, revision = revision + 1`（保留 `epoch_number` / `custom_name` / `note`；递增 `revision` 使任何旧期初本金下遗留的暂存快照与在途结算绝对失效）；
     - **非空期（`recordCount > 0`）**：封存旧期（`ended_at = max(now, active.startedAt), status = 'archived'`），并经 `allocateNextEpochNumber(db)` 插入新活跃期（`revision = 1`）；
   - `SettingsDAOImpl.setTotalCapital(db, toCapital)` 并置 `training_epoch_sequence.allows_missing_total_capital = 0`。
3. **`DefaultAppDB.resetCapital()`、`repairActiveEpochPreservingSettings()` 与 `repairAllToDefaults()` 统一清槽与无空存档自愈**：
   - **所有修复/重置写事务均首先清理兼容校验失效的在途槽位**：执行 `PendingTrainingRepositoryImpl.clearPending(db)`、`PendingReplayRepositoryImpl.clearReplay(db)` 与 `review_archive.working_*` 清理，确保任何重置或修复后 `resumePending()` 绝不会带着旧 epoch/旧 revision 的 `pending_training` 进入新期；
   - **自愈 helper `EpochRepositoryImpl.repairEpochsToDefault(db, defaultCapital:)`**：
     - 扫描所有 `status = 'active'` 行：
       - 若恰有 1 个合法活跃期：`recordCount == 0` 时原地更新为 `initial_capital = defaultCapital, started_at = now, revision = revision + 1`；`recordCount > 0` 时封存该期并经 `allocateNextEpochNumber(db)` 开出下一期（`initial_capital = defaultCapital, revision = 1`）；
       - 若存在 0 个或多个/损坏的 `'active'` 行：**仅将含 `recordCount > 0` 的活跃行封存为 `'archived'`**，**直接 `DELETE` 所有 0 局空异常活跃行（严禁制造 0 局空存档！）**，随后经 `allocateNextEpochNumber(db)` 插入新健康活跃期（`initial_capital = defaultCapital, status = 'active', revision = 1`，同步保持 `training_epoch_sequence` 单调高水位）。
     - **`DefaultAppDB.resetCapital()`**：清工作槽后读取并解析 `settings.initial_capital` 合法正值（缺失则 `AppSettings.defaultTotalCapital`）记为 `target`，写回 `settings.total_capital = target` 与 `allows_missing_total_capital = 0`，并**严格使用同一个 `target`** 调用 `rolloverOrUpdateActiveEpoch(db, toCapital: target)`（若 `training_epochs` 损坏缺活跃期亦走 **`repairEpochsToDefault(db, defaultCapital: target)`**，绝不误用全局默认 100 万覆盖用户自定义初始资金）；
     - **`DefaultAppDB.repairActiveEpochPreservingSettings()`**（专供 `settings` 正常、仅 `training_epochs` 缺失/多活跃行等结构损坏的定向自愈）：在**进入 `dbQueue.write` 锁后、任何清槽或轮转之前**先按抛出型探针复核 `EpochRepositoryImpl.activeEpoch(db)`（非 `.dbCorrupted` 的 I/O 错误直接向上抛出，绝不用 `try?` 吞错）：**若在并发等待写锁期间活跃期已恢复合法，则立即幂等返回，绝不误清进行中 `pending_training` 或新建多余轮次**；确认仍呈 `.dbCorrupted` 后才清理工作槽、读取健康 `settings.initial_capital`（否则 `AppSettings.defaultTotalCapital`）记为 `target`，调用 `repairEpochsToDefault(db, defaultCapital: target)`、`SettingsDAOImpl.setTotalCapital(db, target)` 并置 `allows_missing_total_capital = 0`，**完整保留用户 `commission_rate`、`min_commission_enabled`、`display_mode`、`initial_capital` 与 `backend_base_url`**；
     - **`DefaultAppDB.repairAllToDefaults()`**（专供 `settings` 自身已损坏的极限全量重建）：清理工作槽后调用 `SettingsDAOImpl.repairAllToDefaults(db)`、`repairEpochsToDefault(db, defaultCapital: AppSettings.defaultTotalCapital)`，并在写回 `total_capital` 后置 `allows_missing_total_capital = 0`。

#### T3 · `deleteArchivedEpoch(id:)` 与孤儿 `pending_replay` 防护

在单次 `dbQueue.write` 事务内执行，任一步失败整体回滚：
1. 查目标期次状态：`SELECT status FROM training_epochs WHERE id = ?`
   - 不存在 → `throw AppError.internalError(module: "P4-Epoch", detail: "epoch id=\(id) not found")`；
   - `status != "archived"` → `throw AppError.internalError(module: "P4-Epoch", detail: "cannot delete active epoch")`。
2. 按外键拓扑逆序级联清理该期全量附属数据（`pending_replay`、`review_archive`、`drawings`、`trade_operations`、`training_records`、`training_epochs`），验证 `db.changesCount == 1`。严禁修改 `pending_training`、`settings.total_capital`、`training_epoch_sequence` 或其他 `epoch_id`。
3. **`PendingReplayRepositoryImpl.saveReplay` 孤儿防护**：
   - 为 `PendingReplayRepositoryImpl.saveReplay(_ db:, replay:, requireExistingRecord: Bool = false)` 增加存在性检查；`DefaultAppDB.saveReplay(_ replay:)` 固定传 `requireExistingRecord: true`，若目标 `record_id` 不存在（例如所属期已被整期删除）则立即拒绝写入。

#### T4 · `updateEpochMetadata(id:customName:note:)`

1. 按 `TrainingEpochMetadataLimits` 规范化并校验长度（超长抛 `AppError.internalError`）；
2. 单事务执行 `UPDATE training_epochs SET custom_name = ?, note = ? WHERE id = ?`；`db.changesCount == 0` 抛未找到错误，否则重读返回最新 `TrainingEpoch`。

### 3.5 统一状态机 Fakes（`InMemoryFakes.swift`）与真库并发实证

1. **引入单一权威内存账本状态 `InMemoryAppLedger`**（`@unchecked Sendable` + `NSLock` 协调共享状态，含单调 `nextEpochNumber` 与每个 epoch 的 `revision`）：
   - `AppRouterTests.makeRouter` 让 `SettingsStore`、`TrainingSessionCoordinator`（含 coordinator 持有的 `InMemorySettingsDAO`）、`InMemoryRecordRepository`、`InMemoryTrainingResetPort`、`InMemorySessionFinalizationPort`、`InMemoryPendingTrainingRepository` 与 `InMemoryPendingReplayRepository` **全部共享同一份底层 `InMemoryAppLedger`**（同时 **`InMemorySessionFinalizationPort` 与 `InMemoryRecordRepository` 均遵循 `EpochRepository`**，确保 `TrainingSessionCoordinator` 读取 `finalization as? any EpochRepository` 与 `AppRouter` 读自同一真实期次状态）：
     - `resetAllTrainingProgress` / `updateInitialCapitalAndResetTrainingProgress` 同步清 pending/replay、0 局期递增 `revision` 原地更新、非空期单调递增期号封存/新开 epoch 并写 `initialCapital` 与 `totalCapital`；
     - `finalizeSession` 核验 `sessionKey` 幂等重放返回当前 `totalCapital`、校验 `pending.sessionKey == sessionKey` 条件清理、拒绝跨期/旧 `revision`/未绑定 `epochId` 结算、校验 `canonicalOpeningCapital > 0` 与 `1e-6` 一致性并推进 `ledger.totalCapital`；
     - 迁移 `AppRouterTests` 中既有重置测试直接断言更新后的真实账本/期次结果，而非仅检查 spy 调用标志。
2. **职责明确分层**：Swift 内存 Fakes 负责验证上层路由状态机与联动契约；**真实 SQLite 单事务原子回滚、FK/触发器拦截与高并发读/删隔离严格由 `EpochRepositoryTests` 与 `EpochLedgerIntegrationTests`（真实 `DefaultAppDB`）实证**。

### 3.6 对账恒等式、`creditedProfit` 与 `rawProfit`（货币精度）

- **严格货币精度资金恒等式**（`currencyPrecisionEpsilon = 1e-6`，与 `LedgerNumericBounds.openingCapitalTolerance = 1e-6` 及迁移校验同口径）：
  - 设每局实付净变动为 `creditedProfit_i = max(0, openingCapital_i + r_i.profit) - openingCapital_i`，记录账面盈亏为 `rawProfit_i = r_i.profit`；
  - 任意未触底且经 `0011` 校验通过的连续活跃期均恒满足 `abs((settings.totalCapital - activeEpoch.initialCapital) - Σ creditedProfit_i) <= Double(max(1, n)) * 1e-6`（且非破产期逐局 `creditedProfit_i == rawProfit_i`），且活跃期场景下首页资产卡与战绩分析页默认（`.activeEpoch` + `.all`）末端共同以持久化权威 `authoritativeBalance` 封顶对账，故 **首页资产卡累计盈亏与战绩分析页当前期（`.all`）累计盈亏完全一致**。
- **已知两类明确边界**：
  1. 退化触底破产局（`settings.totalCapital == 0` 而 `training_records.profit` 按规则保存理论亏损 `rawProfit`，故 `creditedProfit_i` 被截断于 `-openingCapital_i`）；
  2. 破产 0 局空活跃期（断层旧库在 `settings.total_capital == 0` 状态升级后的第 2 期：0 局空期首页与战绩页均中性显示累计盈亏 `¥ 0.00` 及可用资金耗尽提示，待用户重置正本金后恢复开局）；其余所有旧版断层历史记录已在迁移中整期封存入第 1 期存档。

---

## 四、纯逻辑统计与视图模型引擎（Foundation-only）

以下所有模块均严格遵守 **仅 `import Foundation`（无 `SwiftUI` / `UIKit`）、零 `!` 强解包、零 `pending_training` / `pending_replay` 引用、无正负号展示**。

### 4.1 `AnalyticsScope`、`AnalyticsEquityMode` 与全生涯复利引擎

在 `AnalyticsContent.swift`（或拆分为 `AnalyticsEpochModels.swift` + `AnalyticsContent.swift` 以保证单文件 `< 500` 行）：

```swift
public enum AnalyticsScope: Equatable, Hashable, Sendable {
    case activeEpoch
    case epoch(Int64)
    case career
}

public enum AnalyticsEquityMode: Equatable, Sendable {
    case capital       // 单期真实资金（¥）
    case normalizedNAV // 全生涯基准 1.00 复利净值
}

public struct AnalyticsBuildOptions: Equatable, Sendable {
    public let equityMode: AnalyticsEquityMode
    public let epochInitialCapital: Double?
    public let authoritativeBalance: Double?

    /// 3 参 <= SwiftLint/Lizard function_parameter_count 阈值
    public init(
        equityMode: AnalyticsEquityMode = .capital,
        epochInitialCapital: Double? = nil,
        authoritativeBalance: Double? = nil
    ) {
        self.equityMode = equityMode
        self.epochInitialCapital = epochInitialCapital
        self.authoritativeBalance = authoritativeBalance
    }
}
```

- **模块文件控制（SwiftLint `< 500` 行）**：将新增 Epoch 类型与全生涯复利计算拆入 `UI/AnalyticsEpochModels.swift` 与 `UI/AnalyticsCareerEngine.swift`，保持 `AnalyticsContent.swift` 单文件 `< 500` 行且每函数 `<= 60` 行、`<= 6` 参数、零 `!`。
- **结算时序口径分工**：
  - `HomeSparkline` 保持既有 `createdAt ASC, id ASC` 排序（守住 `HomeSparklineTests` 既有契约）；
  - `AnalyticsContent` 的 `validChronologicalRecords` 在内部改为确定性结算序 `id ASC`（当 `record.id == nil` 时按原数组顺序、`createdAt ASC` 兜底），避免同秒内结算两局因秒级时间戳相同导致净值折线乱序。
- **向后兼容入口**：保留既有 4 参数签名 `AnalyticsContent.build(records:opsByRecordId:range:reviewMarkers:)`（内部转发至默认 `AnalyticsBuildOptions()`）；同时提供 5 参数重载 `AnalyticsContent.build(records:opsByRecordId:range:reviewMarkers:options:)`（`<= 6` 参）。
- **单期模式（`.capital`）计算口径、溢出防护与全过滤权威余额保底**：
  - `.capital` 净值样本过滤除要求 `returnRate` / `maxDrawdown` 有限外，**必须同步校验 `r.totalCapital.isFinite && r.totalCapital >= 0 && r.profit.isFinite && (r.totalCapital + r.profit).isFinite`**（拦截 `.greatestFiniteMagnitude` 相加溢出 `Double.infinity` 的脏数据行），且在生成图表归一化坐标前校验 `settledValues` 与 `(maxV - minV).isFinite`（非有限跨度安全回退空曲线点阵，绝不产生 `NaN` 坐标）；
  - `range == .all` 且 `options.epochInitialCapital` 有限且 `> 0` 时：`startCapital = epochInitialCapital`；若同时提供有限 `>= 0` 的 `options.authoritativeBalance`（当前活跃期口径），则 Hero 卡片直接按 **`totalProfit = authoritativeBalance - epochInitialCapital`**、**`cumReturnRate = (authoritativeBalance - epochInitialCapital) / epochInitialCapital`** 且曲线末端点值同步锚定 **`authoritativeBalance`**，确保触底/精度极限下首页与战绩页 `.all` 零位差；
  - **全部记录均因数值异常被过滤时的权威 Hero 保底（`AnalyticsContent.hasAuthoritativeHero`）**：新增只读属性 `public let hasAuthoritativeHero: Bool`（默认 `false`）；当 `options.equityMode == .capital && range == .all && !records.isEmpty && sliced.isEmpty` 且具备有效 `epochInitialCapital > 0` 与 `authoritativeBalance >= 0` 时，即使因样本均无法绘制折线而走空曲线分支，**仍在早退前构出携带真实 `totalProfit = authoritativeBalance - epochInitialCapital` 与 `cumReturnRate` 的 `overview` 并置 `hasAuthoritativeHero = true`**，配合 `AnalyticsView` 保持首页与战绩页账目绝对一致；
  - `range == .last10` / `.last30` 时：`startCapital = max(0, sliced[0].record.totalCapital)`；
  - Card 1–5 全部按当前期切片渲染。
- **全生涯模式（`.normalizedNAV`）计算口径**（严格执行 D2）：
  1. **基准 1.00 逐局复利净值序列与溢出安全**：
     - 起点 `nav_0 = 1.0`，设置安全上限 `maxCompoundedNAV = 1e12`；
     - 对所选窗口内时间正序有效记录（`.all` / `.last10` / `.last30`，基线均为窗口起点 `1.00`）：
       - 取有限 `returnRate`，单局净值乘子 `factor = max(0.0, 1.0 + r.returnRate)`（归零下界防爆仓转负，非有限时安全退化 `1.0`）；
       - `let rawNext = nav_{i-1} * factor`；若 `rawNext.isFinite` 则取 `min(rawNext, maxCompoundedNAV)`，否则安全钳位至 `maxCompoundedNAV`（杜绝 `Double.infinity` 导致图表坐标 `NaN`）；
     - `cumRate = nav_final - 1.0`，`cumSign = profitSign(cumRate)`；
     - `baselineNormalizedY` 对应 `1.00` 基线在 `[minV, maxV]` 中的位置（其中 `allValues = [1.0] + navSeries`）。
  2. **Hero 卡片显示字段（扩展 `AnalyticsOverviewSummary`，保持既有默认构造/静态 `.empty` 兼容）**：
     - `equityMode: AnalyticsEquityMode`
     - `heroTitleText`: `.capital` → `"区间累计净盈亏 (CNY)"`；`.normalizedNAV` → `"全生涯复利净值 (基准 1.00)"`
     - `heroPrimaryText`: `.normalizedNAV` 时显示无符号 2 位小数净值（如 `"1.28"`），语义色由 `cumSign` 驱动；`totalProfitSign` 同步取 `cumSign` 以统一净值折线颜色；
     - `cumReturnRateText`：显示无符号累计复利收益率 `abs(cumRate) * 100`（如 `"28.00%"`），箭头 `↗` / `↘` 由 `cumSign` 驱动；
     - 每个 `AnalyticsEquityPoint` 在 `.normalizedNAV` 模式下：`settledCapitalText = String(format: "净值 %.2f", nav_i)`，`sessionProfitText = r.returnRate == 0 ? "持平" : formatUnsignedPercent(r.returnRate)`（严禁 `+`/`-` 号，色语义由 `r.returnRate` 正负决定）。
  3. **跨期三栏 KPI、分布副对比与 Card 4 全生涯口径**：
     - 胜率：`winCount / count`；
     - 盈亏比：`.normalizedNAV` 模式下按单局收益率计算 `avg(win.returnRate) / abs(avg(loss.returnRate))`（条件：`winCount > 0 && lossCount > 0 && abs(avgLossRate) > 0`，否则展示 `"—"`）；
     - 第三 KPI：`.capital` 模式为 `"单局期望"`（`¥`）；`.normalizedNAV` 模式标题为 `"局均收益"`，值为无符号百分比 `formatUnsignedPercent(avgReturnRate)`（语义色按 `avgReturnRate` 正负决定）；
     - 分布卡底部：`avgWinText` / `avgLossText` 在 `.normalizedNAV` 模式下分别展示盈利局平均收益率与亏损局平均亏损率（无符号 `%`）；
     - Card 3 与 Card 5 基于所选切片计算；
     - **Card 4（FIFO 持仓时长与手续费汇总诊断）独立口径与空收益容错**：
       - 在 `.normalizedNAV` 全生涯模式下，Card 4 **直接消费全量已完成历史记录（`record.id != nil`）**，**独立于 `last10`/`last30` 区间切片**；
       - 在 `AnalyticsContent.build` 中，`.normalizedNAV` 模式下必须在任何 `validChronologicalRecords` / `sliced` 空集早退**之前**先以全部 `completedRecords`（`record.id != nil`）计算 `diagnostics = AnalyticsTradeDiagnostics.build(...)`，即使某些记录因 `returnRate` 或 `maxDrawdown` 畸形被净值曲线过滤，仍保留其可配对成交流水，并返回携带有效 `diagnostics`（`hasDiagnosticData == hold.hasTradeSamples || fees.totalFees > 0`）的 `AnalyticsContent`（保持 `content.isEmpty` 语义专指无净值/统计样本）；
       - 严格按单局 `record_id` 独立执行 FIFO（`opsByRecordId[id]`，**严禁跨局或跨期撮合买卖批次**）；
       - 手续费占比分母 `grossProfit` 取**同一批 Card 4 所选记录集合上**的真实货币毛利总和 `Σ(有限 profit) + totalFees`（货币金额口径，不与归一化净值混用）。

### 4.2 `EpochArchiveContent`（新建 `UI/EpochArchiveContent.swift`）

仅 `import Foundation`，提供纯值呈现模型与构造函数：
- `EpochSummaryRow: Identifiable, Equatable, Sendable`：
  - `id: Int64`、`epochNumber: Int`、`titleText: String`（`displayName`）、`subtitleText: String`（明确时间区间口径：已封存期固定取 `epoch.startedAt` 至 `epoch.endedAt`，活跃期固定取 `epoch.startedAt` 起；如 `"第 1 期 · 2026-11-01 至 2026-12-05"` 或 `"进行中 · 2026-12-05 起"`）、`note: String?`、`isActive: Bool`、`sessionCountText: String`（`"12 局"`）、`sessionCount: Int`、`initialCapitalText: String`（`"¥ 1,000,000"`）、`netProfitText: String`（无符号）、`returnRateText: String`（无符号 `%`）、`profitSign: ProfitSign`、`canDelete: Bool`（仅 `!isActive` 为 `true`）；
  - 汇总口径：由该期所属已结束 `TrainingRecord` 列表直接聚合（`totalProfit = Σprofit`、`cumRate = totalProfit / epoch.initialCapital`），**绝不读 `pending_*` 表**。
- `EpochSessionRow: Identifiable, Equatable, Sendable`（用于已封存历史期底部的「本期全部对局」清单）：
  - `id: Int64`、`stockName`、`stockCode`、`dateTimeText`、`startMonthText`、`settledCapitalText`、`profitAndRateText`（无正负号）、`profitSign`、`reviewMarker`。

### 4.3 `HomeContent` 与 `HomeContentOptions` 扩展

- `HomeContentOptions`（`HomeContent.swift`）新增两个带默认值的参数（总计 5 参 `<= 6`）：
  ```swift
  public let activeEpochTitle: String?
  public let archivedEpochCount: Int
  ```
- `HomeContent` 新增数值与只读展示字段（注意既有 `HomeContent.totalCapital` 为格式化字符串，禁止拿 `String` 做数值大小比较，统一使用数值字段 `configuredCapital: Double`）：
  - `public let configuredCapital: Double`（有限非负 `Double` 权威资金值，配置错误时为 `0`）
  - `public let activeEpochBadgeText: String?`（`activeEpochTitle` 非空时原样透传）
  - `public let archivedEpochCount: Int`
  - `public var hasArchivedEpochs: Bool { archivedEpochCount > 0 }`
  - `public var isCapitalExhausted: Bool { configuredCapital.isFinite && configuredCapital <= 0 && !hasConfigError }`（驱动首页直接提示可用资金耗尽与引导点击重置资金）；
  - **0 局破产活跃期边界一致性**：当 `records.isEmpty && configuredCapital.isFinite && configuredCapital <= 0` 时，总资金显示 `"¥ 0.00"`，**`capitalDeltaText`（`"¥ 0.00"`）与 `cumulativeReturnRateText`（`"0.00%"`）均固定以 `.neutral` 中性色展示**（与 0 局 `AnalyticsView` 零盈亏保持一致，不误报 `-epoch.initialCapital` 亏损或 `-100.00%` 收益率）。
- `HomeSparkline` 仅传入当前活跃期 `activeEpochRecords` 构建；当活跃期为 0 局时 `sparkline.isEmpty == true`，显示虚线基线。

---

## 五、路由协调与模块化 SwiftUI 视图

### 5.1 `AppRouter` 与 `AppRootView` 协调（`AppRouter.swift` + `AppRouter+Analytics.swift` + `AppRootView.swift` + 新建 `AppRouter+Epochs.swift`）

1. **零签名破坏注入**：
   - `AppRouter.init` **保持原有 6 个参数不变**（`coordinator, settings, acceptance, recordRepo, pendingRepo, cache`）；
   - 新增计算属性 `internal var epochRepo: (any EpochRepository)? { recordRepo as? any EpochRepository }`；若测试桩未实现 `EpochRepository`，自动降级为单虚拟活跃期（`id = 0, epochNumber = 1, initialCapital = settings.settings.initialCapital`），保持全仓老测试零破坏。
2. **新增 `@Observable` 状态、跨文件可见性与 5 态 `@MainActor` 单所有者状态机（`AppRouter.swift`）**：
   - `public enum OperationPhase: Equatable, Sendable { case idle, launchingSession, activeSession, finishingSession, mutatingEpoch }`
   - `public internal(set) var operationPhase: OperationPhase = .idle`（`AppRouter.swift` 同时提供 `internal` 状态转换/清错 helper，供 `AppRouter+Epochs.swift` 与 `AppRouter+Analytics.swift` 调用，严禁跨文件写 `private` 成员）；
   - `public internal(set) var hasEpochCorruption: Bool = false`（仅当 `activeEpoch()` 实证抛出 `.persistence(.dbCorrupted)` 时置位，允许在保留 `settings` 偏好前提下进入定向账本恢复）；
   - `public internal(set) var epochs: [TrainingEpoch] = []`
   - `public internal(set) var activeEpoch: TrainingEpoch?`
   - `public internal(set) var allRecords: [TrainingRecord] = []`（全库记录，仅供 `selectRecord(id:)`、`.career` 与已封存期筛选）
   - `public internal(set) var analyticsScope: AnalyticsScope = .activeEpoch`
   - `public internal(set) var isPerformingEpochMutation: Bool = false`
   - `public internal(set) var epochActionErrorMessage: String?`
   - `internal var loadedAnalyticsOpRecordIds: Set<Int64> = []`（**仅**在对应代次 `gen == analyticsLoadGeneration` 成功返回时写入，区分“0 笔交易已完成局”与“尚未查询 `trade_operations`”）
   - `internal var analyticsLoadGeneration: UInt64 = 0`、`internal var homeLoadGeneration: UInt64 = 0`、`private var activeTeardownToken: UUID?`；
   - 既有 `internal var records: [TrainingRecord] = []` 专门存放**当前活跃期**记录，与首页严格对齐。
   - **唯一收尾令牌 `activeTeardownToken`、原子结算交接与全路径 `OperationPhase` 状态机**：
     - `AppRouter` 提供 `@MainActor` 令牌与原子交接接口：`beginSessionTeardown() -> UUID?`（仅当 `operationPhase == .activeSession || operationPhase == .launchingSession` 时同步置位 `operationPhase = .finishingSession` 并生成 `activeTeardownToken`，已被占用或非活跃期返回 `nil`）、`cancelSessionTeardown(token: UUID)`（当抛错或非退出路径留在界面时若令牌匹配则清 `activeTeardownToken` 并回退 `.activeSession` / `.idle`）、`completeExitTraining(token: UUID)`（消耗同一令牌清 `activeTraining = nil`、`await loadHome()` 后经 `transitionToIdleAndRefreshAnalyticsIfNeeded()` 归 `.idle` 并重启缺失分析明细拉取）、`sessionEnded(recordId: Int64?, token: UUID)`、`presentReplaySettlement(record: TrainingRecord, token: UUID)` 与统一收尾辅助 **`transitionToIdleAndRefreshAnalyticsIfNeeded()`**（先将 `operationPhase = .idle`、复位变更标志，再于 `isAnalyticsPresented == true` 时立即调用 `startAnalyticsLoad()`）；
     - 将上述 5 个 `@MainActor` 回调封装为单一值类型 **`TrainingTeardownHooks`**，作为带默认值 `.noop` 的第 5 参传入 `TrainingView.init`（保持 `5 <= 6` 参且向后兼容既有调用点）：
       - **纯退出动作（`back`、`exitPreservingProgress`、`discard`、`performReviewEnd` 三分支、Alert 内 `abandonReview`）**：均在首个 `await` 前同步调 `beginTeardown()` 获取 `token`；一旦抛错留驻界面重试，**或进入 `exitPreservingProgress()` 的非退出不抛错分支 `.cannotPreserve` / `.notApplicable`（`TrainingView.swift:214-224`）**，立即调用 `cancelTeardown(token)` 退回 `.activeSession`（绝不把界面锁死在 `.finishingSession`）；成功释放 reader 后调 `completeExit(token)` 完成收尾；
       - **结算动作（`runFinalize` 与 `runReplaySettlement`，`TrainingView.swift:867-903`）**：同样在首个 `await` 前同步调 `beginTeardown()` 获取 `token`，若抛出失败则 `cancelTeardown(token)` 退回 `.activeSession` 重试；若成功则将**同一 `token`** 连同结果交给 `handleSessionEnded(token, id)` / `presentReplaySettlement(token, record)`：
         - 当 `router.sessionEnded(recordId: id, token: token)` 成功加载出结算 `record`（或 `presentReplaySettlement(record:token:)` 被调用）时，校验 `operationPhase == .finishingSession && activeTeardownToken == token` 后**在同一步内原子释放令牌（`activeTeardownToken = nil`）、切回 `operationPhase = .activeSession` 并弹出 `activeModal = .settlement(record)`**（使之后确认结算 `confirmSettlement()` 合法从 `.activeSession` 再次申领新令牌，同时继续封锁期间一切开局与删改）；
         - 当 `id == nil` 或 `loadRecordBundle` 失败时，**直接消费已持有的同一 `token` 在 `.finishingSession` 完成收尾**（调 `endAfterSettlement()`、置 `activeTraining = nil`、设 `errorMessage`、`await loadHome()`、清除令牌并归 `.idle`，绝不二次调用 `beginSessionTeardown()`）；
     - 全状态转移总结如下：
       - **`.idle`**（不变量 `activeTraining == nil`）：唯一允许触发 `startTraining()`、`continueTraining()`、`review(id:)`、`replay(id:)`、`selectRecord(id:)`，以及全部期次/设置写入（`deleteArchivedEpoch`、`updateEpochMetadata`、`resetAllProgressAndReload`、`updateInitialCapitalAndResetAndReload`、`repairEpochLedgerAndReload`、`forceResetSettingsAndReload`）。
       - **`.launchingSession`**：在起跳动作首次 `await` 前**同步置位**；若成功激活 `activeTraining` 则转 `.activeSession`，若失败或无可继续存档则回到 `.idle`。
       - **`.activeSession`**（不变量 `activeTraining != nil`）：涵括正常对局、Replay、Review 全过程及 `.settlement(record)` 弹窗确认前滞留期；
       - **`.finishingSession`**：所有退出/结算分支在首个 `await` 前独占抢占 `activeTeardownToken`；外部触发入口（`router.confirmSettlement()` 与 `AppRootView.handleNavPathChange` 触发的 `abortTrainingFromExternalPop()`）由 `.activeSession` 入口申领新令牌并清场（因 `TrainingView` 正常/复盘退出早已抢占并持有令牌，外部 pop 绝不会并发重入）；**全部退回 `.idle` 的出口**（`completeExitTraining`、`sessionEnded` 失败收尾、`confirmSettlement`、`abortTrainingFromExternalPop`）统一调用 `transitionToIdleAndRefreshAnalyticsIfNeeded()`，确保从 Replay/Review/结算退回若 `isAnalyticsPresented == true` 立即重拉未缓存 `trade_operations`；
       - **`.settlement` Sheet 防误滑与兜底清理（`AppRootView`）**：在 `.settlement` Sheet 上附加 `.interactiveDismissDisabled(true)`，且在 `handleSheetDismiss()` 守护 `dismissedModalId?.hasPrefix("settlement-") == true && router.activeTraining != nil` 触发 `confirmSettlement()`；
       - **`.mutatingEpoch`**：所有期次/资金/恢复变更在首次 `await` 前**同步置位**、`activeModal` 关闭不安全弹窗，操作完成或异常撤出时经 `transitionToIdleAndRefreshAnalyticsIfNeeded()` 归 `.idle` 并按需重拉分析明细。
3. **代际隔离的 `loadHome()` 单事务原子流与误差分类（`HomeLoadOutcome` + `ActiveEpochProbeResult`）**：
   - 定义 `internal enum HomeLoadOutcome: Equatable, Sendable { case committed, superseded }`，内部核心 `performLoadHome() async throws -> HomeLoadOutcome`：仅当 `gen == homeLoadGeneration` 成功将完整快照提交至 `@MainActor` 时返回 `.committed`；若读取或故障分类阶段因并发新代次被抢占（`gen != homeLoadGeneration`）则返回 `.superseded`；若遇到 `.dbCorrupted` 或其他错误则经 `ActiveEpochProbeResult` 分类后**显式抛出错误**（绝不返回 `.committed`）；公开 `loadHome()` 调用之并在 `catch` 中记录错误提示；
   - `performLoadHome()` 在入口记录 `homeLoadGeneration &+= 1; let gen = homeLoadGeneration`；
   - 若 `epochRepo` 可用，在后台 `Task.detached` 执行**纯 `Sendable` 单次读取**：`let snapshot = try epochRepo.loadLedgerSnapshot()` 与 `let availableCount = cache.listAvailable().count`（**绝不在 detached task 内触碰 `@MainActor` `coordinator`**）；
   - 回 `@MainActor` 时无论成功或失败分支，均**先检查 `guard gen == homeLoadGeneration else { return .superseded }`**（防止旧并发读取在 delete/reset 后迟到覆盖新首页）；
   - 成功应用：`hasEpochCorruption = false`、`epochs`、`activeEpoch`、`records = snapshot.activeRecords`、`allRecords = snapshot.allRecords`、`analyticsReviewMarkers = snapshot.auxiliary.reviewMarkers`、`settings.refreshTotalCapital(snapshot.activeStatistics.currentCapital)`，构建当前活跃期 `homeContent`（其中 `hasConfigError: settings.loadError != nil || hasEpochCorruption`）；若 `isAnalyticsPresented` 为真则同步调用 `cancelAnalyticsLoadAndResetSpinner()` 并重建 `analyticsContent`，且**当 `operationPhase == .idle` 时立即调用 `startAnalyticsLoad()`**（非 `.idle` 场景则在退出 `.finishingSession`/`.mutatingEpoch` 归 `.idle` 时由 `transitionToIdleAndRefreshAnalyticsIfNeeded()` 触发，确保任何路径都不漏掉未缓存诊断数据），最后返回 **`.committed`**；
   - **严禁使用 `try? repo.activeEpoch()`**：捕获 `.persistence(.dbCorrupted)` 后，在 `Task.detached` 执行抛出并明确分型的 `probeActiveEpoch()` 返回 **`ActiveEpochProbeResult`**（`case valid(TrainingEpoch)` / `case dbCorrupted(AppError)` / `case otherError(AppError)`，缺失 SQLite 表导致的 `SQLITE_ERROR` rawValue 1 经 `PersistenceErrorMapping` 映射为 `.persistence(.ioError("sqlite_error_1"))` 归类 `.otherError`，不触发 Epoch 修复提示）；回 `@MainActor` 校验 `guard gen == homeLoadGeneration else { return .superseded }` 后，**仅当探针返回 `.dbCorrupted` 时才置 `hasEpochCorruption = true`** 并抛出错误；若属于历史表 row 级坏数据（探针 `.valid`）或其他 I/O 错误，置 `hasEpochCorruption = false` 并经 `setError` 上报并抛出原错；
   - `refreshHomePreservingSnapshotOnError()`（用于 `review`/`replay` 缺失缓存报错时）同样严格在 `@MainActor` 读取活跃期上下文，绝不把已封存或全库记录混入首页。
4. **定向保留偏好的 Epoch 修复、`SettingsStore` M0.4 队列串联与真值校验恢复路径**：
   - **严禁破坏 `SettingsStore.forceResetAndReload` 既有契约**：`forceResetAndReload(confirmation:)` 继续维持 `loadError != nil && _retryReloadFailed && isDBCorrupted` 守卫；
   - 在 `SettingsStore` 新增 `public func serializeLedgerMutation(_ operation: @escaping @Sendable () throws -> Double) async throws`（与 `update()` / `resetAllProgress()` 完全一致：**通过构造新 `task` 并赋值给 `self.pendingMutations = task` 串行化前后所有偏好读写**，严格遵守 M0.4：捕获失败时显式保留取消语义 `if error is CancellationError { throw CancellationError() }`，非 `AppError` 一律在单行表达式翻译 `throw (error as? AppError) ?? AppError.persistence(.ioError(error.localizedDescription))`）：提交成功后刷新 `settings.totalCapital` 且**完整保留全部偏好设置（`commissionRate` / `minCommissionEnabled` / `displayMode` / `initialCapital` / `backendBaseURL`）**；
   - `SettingsPanel` 新增可选恢复参数 `epochCorruptionMessage: String? = nil`（当 `settings.loadError != nil || epochCorruptionMessage != nil` 时展示对应恢复区：`epochCorruptionMessage` 明确提示「账本轮次状态损坏，仅修复活跃轮次，保留个人偏好与服务器配置」），`SettingsPanelActions` 新增可选 `onRetryLedgerReload: (() async -> Void)? = nil` 与 `onForceResetSettings: (() async throws -> Void)? = nil`（均带默认 `nil`，向后兼容既有测试）；
   - `AppRouter.forceResetSettingsAndReload() async throws` 经 `.mutatingEpoch` 预留门卫执行：
     - **分流 1（`settings.loadError != nil`）**：走 `try await settings.forceResetAndReload(confirmation: SettingsResetConfirmation())`，再执行 `guard try await performLoadHome() == .committed else { throw AppError.internalError(module: "P4-Epoch", detail: "post-reset reload superseded") }`；
     - **分流 2（`settings.loadError == nil && hasEpochCorruption`）**：
       1. 将非破坏探测与 `.superseded` 判定放在修复 `catch` 之外，**仅由当次抛出且证实的 Epoch `.dbCorrupted` 才授权进入修复**：
          - 执行 `let preOutcome: HomeLoadOutcome?`：`do { preOutcome = try await performLoadHome() } catch let err { if case .persistence(.dbCorrupted) = err as? AppError, hasEpochCorruption { preOutcome = nil } else { throw err } }`；
          - 在 `do/catch` **之外**检查 `preOutcome`：若为 `.committed`（瞬态故障已自愈）则直接 `return` 保留原数据；若为 `.superseded`（被并发读写抢占）则立即抛出 `"pre-repair reload superseded"` 绝不进入修复；
       2. 仅当 `preOutcome == nil` 时，执行 `try await settings.serializeLedgerMutation { try repo.repairActiveEpochPreservingSettings(); return try repo.activeBalance() }` 修复活跃轮次（底层写锁内已前置复核，不误拆并发恢复态）；
       3. 设置 `analyticsScope = .activeEpoch`，**最后调用 `let postOutcome = try await performLoadHome()` 并强制校验 `guard postOutcome == .committed else { throw AppError.internalError(module: "P4-Epoch", detail: "post-repair reload superseded") }`**（若仍有行级坏账则 `performLoadHome()` 直接抛错，若被并发抢占同样显式抛错，绝不假报恢复成功并关闭面板）。
5. **生产根视图与 `navPath` 组合（`AppRootView.swift`）**：
   - **`AppRootView` 继续保有 `@State private var navPath: [AppNavigationDestination] = []`**，沿用 `AppNavigationPathReducer.desiredPath(isAnalyticsPresented: router.isAnalyticsPresented, isTrainingActive: router.activeTraining != nil)` 驱动进退栈（`AppRouter` 不额外持有 `navigationPath`）；
   - `homeScreen` 为 `HomePrimaryActions` 显式传入第 5 参 `onOpenArchiveHistory: { router.openArchiveHistory() }`；
   - `destinationView(for: .training)`（`AppRootView.swift:133-138`）为 `TrainingView` 传入绑定 `router` 令牌生命周期的 **`teardownHooks: TrainingTeardownHooks`**；`destinationView(for: .analytics)` 注入 `AnalyticsEpochPresentation` 与 `AnalyticsEpochActions`；`sheetContent` 向 `.settlement` 附加 `.interactiveDismissDisabled(true)`，向 `.settings` 传入 `epochCorruptionMessage` 与恢复回调，`handleSheetDismiss` 同时覆盖 `.settlement` 意外关闭兜底；
   - 点击已封存存档底部对局发起复盘/重演时，若本地缓存缺失，触发 `AppError.trainingSet(.fileNotFound)` Alert 且保持 `router.isAnalyticsPresented == true`、`analyticsScope == .epoch(id)` 与 `navPath == [.analytics]` 不变；缓存存在时完成交互 `pop()` 回 `[.analytics]` 后仍在原 `.epoch(id)` 存档视角。
6. **战绩分析与存档管理交互（`AppRouter+Analytics.swift` & `AppRouter+Epochs.swift`）**：
   - **按 `analyticsScope` 精确筛选源记录集合**：新增计算属性 `scopedAnalyticsRecords`——`.activeEpoch` 读 `records`，`.epoch(id)` 读 `allRecords.filter { $0.epochId == id }`，`.career` 读 `allRecords`；`startAnalyticsLoad()` 与 `buildAnalytics(...)` **统一消费 `scopedAnalyticsRecords`（不再误读仅含当前期的 `self.records`）**，从而为已封存历史期与全生涯按需加载 `trade_operations` 与 `reviewMarkers`；
   - **`cancelAnalyticsLoadAndResetSpinner()` 统一辅助**：任何主动取消 `analyticsLoadTask` 并递增 `analyticsLoadGeneration` 的路径，**必须同步置 `analyticsLoadTask = nil; isLoadingAnalytics = false`**（消除因丢弃旧完成回调而导致菊花永久卡转）；
   - `openAnalytics(initialScope: AnalyticsScope = .activeEpoch)`：**无条件调用 `cancelAnalyticsLoadAndResetSpinner()`**，同时重置 **`analyticsScope = initialScope` 与 `analyticsRange = .all`**；
   - `openArchiveHistory()`：当存在已封存期次时，取期号最新的已封存期调用 `openAnalytics(initialScope: .epoch(latestArchived.id))`；否则 `openAnalytics(initialScope: .activeEpoch)`；
   - `selectAnalyticsScope(_ scope: AnalyticsScope)` / `selectAnalyticsRange(_ range: AnalyticsRange)` / `startAnalyticsLoad()`：首先守卫 **`guard operationPhase == .idle else { return }`（防止期次变更 `.mutatingEpoch` 期间并发触发切换或拉取脏期数据）**，随后**无条件调用 `cancelAnalyticsLoadAndResetSpinner()`**（即便命中全缓存或空期次亦递增 `analyticsLoadGeneration` 并复位 spinner），仅将成功完成查询且 `gen == analyticsLoadGeneration` 的 `recordId` 写入 `loadedAnalyticsOpRecordIds`；
   - `deleteArchivedEpoch(id: Int64) async`：
     - 入口校验 `guard operationPhase == .idle, activeTraining == nil`、`guard let repo = epochRepo`、`guard activeEpoch?.id != id`；
     - **首次 `await` 前同时使双路代次失效并复位加载状态**：调用 `AppRouter` 内部 helper 同步置位 `operationPhase = .mutatingEpoch`, `isPerformingEpochMutation = true`, `homeLoadGeneration &+= 1`、**`cancelAnalyticsLoadAndResetSpinner()`**，若 `activeModal` 属于将删期次记录立即置 `nil`；
     - 后台 `Task.detached` 调用 `try repo.deleteArchivedEpoch(id: id)`，提交成功后**先再次调用 `cancelAnalyticsLoadAndResetSpinner()` 并立即同步裁剪全部内存状态、双路重算 UI**：收集已删 `deletedRecordIds`，从 `epochs` 与 `allRecords` 剔除已删期及其记录、从 `analyticsOpsByRecordId` / `analyticsReviewMarkers` / `loadedAnalyticsOpRecordIds` 剔除全部 `deletedRecordIds`；若 `analyticsScope == .epoch(id)` 则切回 `.activeEpoch` 与 `analyticsRange = .all`；随后**无论当前 `analyticsScope` 为 `.career`、`.activeEpoch` 还是其他已封存期，均立即基于裁剪后数据同步重建 `analyticsContent` 与更新 `archivedEpochCount` 后的 `homeContent`**；随后调用 `_ = try await performLoadHome()`；
     - 在返回 `.idle` 时统一调用 `transitionToIdleAndRefreshAnalyticsIfNeeded()`（确保即使前面 `performLoadHome()` 失败亦先复位 `operationPhase = .idle` 与 `isPerformingEpochMutation = false`，随后若 `isAnalyticsPresented == true` 立即调用 `startAnalyticsLoad()` 补拉回退/留存视角下尚未缓存的 `trade_operations`），保证战绩页始终完整且不卡死在空诊断或加载中。

### 5.2 模块化 SwiftUI 视图拆分（严格 `< 500` 行/文件）

所有视图仅 `import SwiftUI`，使用 `HomeSurfaceTheme` 语义色与 `.monospacedDigit()`，禁用 `!`：

1. **`HomeAssetCardView.swift`**：
   - 在 `topRow` 的 `"总资金 (CNY)"` 旁展示轻量期次胶囊（如 `第 2 期` 或自定义名称，基于 `content.activeEpochBadgeText`）；
   - 保持 `HomeAssetCardView.init` 原有 4 参数不变；资产总额、较初始资金盈亏、累计收益率与 KPI `初始资金` 全部反映当前活跃期数据（资产卡右下角 KPI `初始资金` 显示当前活跃期的 `epoch.initialCapital`，点击仍跳转至设置面板的初始资金页，用于设置下期默认本金）；当 `content.isCapitalExhausted` 为 `true` 时，在资产卡底部展示明确操作引导条「当前可用资金已耗尽，请重置资金开启新期」（点击跳转设置初始资金/重置页）。
2. **`HomeView.swift`**：
   - `HomePrimaryActions` 显式属性与**显式 `init` 参数表**均新增第 5 参 `onOpenArchiveHistory: @escaping () -> Void = {}`（5 参 `<= 6`，保持所有旧调用点及 `HomeViewSourceCompatTests` 全绿）；
   - `HomeView` 保持 bare concrete 类型与既有旧 5 参 init 不变；
   - `HomeHistorySection` 标题行右侧在 `content.hasArchivedEpochs` 时展示轻量胶囊按钮 `历史存档 (\(content.archivedEpochCount)) ›`（点击调用 `onOpenArchiveHistory()`）。
3. **`AnalyticsView.swift` & `AnalyticsEquityCardView.swift`**：
   - 将期次切换/存档管理相关状态与事件收口入值结构体 `AnalyticsEpochPresentation`（`epochs`, `allRecords`, `selectedScope`, `isMutating`, `actionErrorMessage`）与动作结构体 `AnalyticsEpochActions`（`onSelectScope`, `onUpdateMetadata`, `onDeleteArchivedEpoch`, `onClearEpochError`），`AnalyticsView.init` 采用默认空实现参数保持调用/预览零破坏，参数个数严格 `<= 6`；
   - `AnalyticsView` 将顶部 `AnalyticsEpochBarView` 放在 `if content.isEmpty && !content.hasAuthoritativeHero` 分支**之前**（保证新开 0 局空期与全过滤活跃期均可一键切换历史存档与全生涯）；**当 `!content.isEmpty || content.hasAuthoritativeHero` 时渲染 `AnalyticsEquityCardView`**（`content.isEmpty && content.hasAuthoritativeHero` 时在零折线状态提示之外仍保底渲染与首页一致的权威 Hero 净盈亏与收益率，Card 2–5 仅在 `!content.isEmpty` 时渲染）；**在 `content.isEmpty` 分支中，若 `epochPresentation.selectedScope == .career && content.diagnostics.hasDiagnosticData`，额外渲染 `AnalyticsTradeDiagnosticsCardView`**（确保全生涯全部有效收益率缺失时 Card 4 真实交易诊断仍可见）；**同样当 `selectedScope == .epoch(id)` 且该期为已封存存档时，`AnalyticsEpochRecordsCardView`（「本期全部对局」）始终独立渲染于 `if content.isEmpty` 分支之外**；
   - 当 `selectedScope == .epoch(id)` 且该期为已封存存档时，即使 `content` 非空或为空，5 张分析卡片 / 空状态卡下方始终显示 `AnalyticsEpochRecordsCardView`（「本期全部对局」）；
   - `AnalyticsEquityCardView` 根据 `overview.equityMode` 切换主标题、主数字与第三 KPI 标签（`"单局期望"` vs `"局均收益"`）。
4. **新建 `AnalyticsEpochBarView.swift`**：
   - 顶部紧凑期次切换条：左侧显示当前视角标签（`第 2 期（当前）` / `第 1 期（已存档）` / `全生涯（复利净值）`）及时间区间与期初本金副文案；右侧「切换 / 存档 ›」按钮打开 `EpochArchiveSheetView`；若当前期带有 `note` 备注，下方轻柔展示一行复盘备注摘要。
5. **新建 `EpochArchiveSheetView.swift`**：
   - 展示三组入口：
     - **全生涯视角**（复利净值汇总行，点击切换至 `.career` 并关闭 Sheet）；
     - **当前活跃期**（展示期号/名称、备注、起止日期、本金、累计盈亏与「编辑名称与备注」按钮；**无删除按钮**）；
     - **已封存历史存档列表**（按期号倒序，展示每期名称、备注、起止日期、局数、期初本金、无符号净盈亏与收益率胶囊；每期提供「查看战绩」、「编辑名称与备注」、「删除整期存档」按钮，删除触发二次确认 Alert 说明「将永久删除该期全部对局、成交记录与复盘画线且不可恢复」）。
   - 内含轻量子弹层/Form 编辑 `customName`（限制 30 字即时计数）与 `note`（限制 120 字即时计数）。
6. **新建 `AnalyticsEpochRecordsCardView.swift`**：
   - 在已封存历史期视图底部展示该期全部已完成对局行（复用无正负号规则与 `HomeSurfaceTheme` 色板，展示复盘角标，点击任意行触发 `onSelectRecord(row.id)` 打开 `HistoryActionSheet`）。
7. **`SettingsPanelContent.swift`、`SettingsPanel.swift` & `SettingsInitialCapitalView.swift`**（严格零摩擦 D1）：
   - 重置资金时**不弹出任何期次命名或备注输入框**：
     - `SettingsPanel.swift` 保持既有轻量无输入二次确认 Alert（0 个文本框，保留 `SettingsPanelContentTests` 对文案与取消/确认语义的保护，仅将说明文案更新为「有已完成对局时将封存为历史存档并开启新一期；0 局空期将原地更新本期初始资金」）；`SettingsPanel` 新增可选 `epochCorruptionMessage: String? = nil`，`SettingsPanelActions` 新增可选 `onRetryLedgerReload: (() async -> Void)? = nil` 与 `onForceResetSettings: (() async throws -> Void)? = nil`，保证纯账本损坏（`settings.loadError == nil && hasEpochCorruption`）时同样展示恢复卡片并受 `AppRouter` `.mutatingEpoch` 门卫保护；
     - `SettingsInitialCapitalView.swift` 点击「保存初始资金并重置账户」直接原子执行重置，不弹附加命名弹窗；「仅保存初始资金」文案同步说明「仅作下次重置开启新期时的默认本金，不改变当前进行中轮次的初始资金与当前资金」。
8. **新建 `TrainingView+Teardown.swift`（隔离既有大文件 `< 500` 行基线）**：
   - 将新增 `TrainingTeardownHooks` 令牌抢占、撤回、完成与结算交接胶水代码全部封装入独立 `< 150` 行扩展文件 `UI/TrainingView+Teardown.swift`；对历史既有 `1,115` 行的 `TrainingView.swift` 仅做最少行数的 `teardownHooks` 参数接线与触发调用（`TrackDEpochSourceGuardTests` 的 `< 500` 行守卫覆盖全部新增文件与重构涉及的 `AnalyticsView.swift` / `AnalyticsContent.swift` / `SettingsPanel.swift` / `HomeView.swift`，显式豁免既有的历史大文件 `TrainingView.swift`）。

---

## 六、测试与全量门禁计划

1. **Persistence 迁移、事务与集成测试（`KlineTrainerPersistenceTests`）**：
   - `AppDB0011EpochMigrationTests.swift`：
     - Pristine fresh install vs untouched v8 upgrade（双路径必测）：全新库经 `AppDBMigrations.migrate` 验证 `training_epochs` 存在第 1 期（`epoch_number=1, status='active', ended_at IS NULL`）、`training_epoch_sequence.allows_missing_total_capital == 1`、`PRAGMA user_version == 9`、**绝不预先插入缺失的 `settings` 行**（守住 `AppContainer+DebugSeed` pristine 判定）、单 active 约束、`BEFORE INSERT/UPDATE` 触发器拒绝 `epoch_id IS NULL`；**零记录零设置 v8 空库升级**则经 `migrate` 识别非全新来源，置 **`allows_missing_total_capital == 0` 并落盘 `total_capital = 1_000_000`**；
     - 非空与空升级场景覆盖：
       - 合法零余额破产历史升级（`settings.total_capital == 0` 与末尾结余 `0` 一致 → 保留 `total_capital == 0`、不误覆写 `1_000_000`）；
       - 仅有 `settings.initial_capital = 500_000` 而缺 `total_capital` 的非空/空升级库（持久化补写 `total_capital = 500_000` 并开启 `500_000` 第 1 期）；
       - 存在历史记录但缺 `total_capital`（按规范滚存余额持久化补齐 `total_capital`）；
       - 存在 `pending_training` 与升级后开局资金不匹配（自动清空不兼容槽）及匹配（回填 `epoch_id`）；
       - 老库连续账与连续 `±0.009` 亚分累积漂移/大数溢出（识别总账断层并封存入第 1 期、开启第 2 期活跃期）；
       - 迁移幂等与 `0001..0010` 数据无损。
   - `EpochRepositoryTests.swift`：
     - 非空期 `resetAllTrainingProgress`：封存旧期（`ended_at >= started_at`）、创建第 2 期活跃期、保留旧期全部 `records`/`ops`/`drawings`/`saved_drawings`、清空 `pending_training` / `pending_replay` / `working_*`、更新 `settings.total_capital`；
     - `updateInitialCapitalAndResetTrainingProgress`（及 `SettingsStore.updateInitialCapitalAndReset`）原子提交与失败回滚（`settings.initial_capital` 与 `total_capital` 同成同败）；
     - 0 局空期 `resetAllTrainingProgress`：原地更新 `initial_capital` 与 `started_at`，不创建新期、不产生 0 局空存档；
     - 删除历史期后再重置：验证 `epoch_number` 单调递增不复用；
     - `deleteArchivedEpoch`：单事务级联删尽该期全部子表与匹配 `pending_replay`、不碰 `pending_training`/其他期/`settings.total_capital`、拒删活跃期、中段故障全回滚；
     - `PendingReplayRepositoryImpl.saveReplay` / `DefaultAppDB.saveReplay` 对不存在或已随整期删除的 `record_id` 拒写孤儿槽位；
     - `DefaultAppDB.resetCapital()`、`repairActiveEpochPreservingSettings()` 与 `DefaultAppDB.repairAllToDefaults()`：验证清空旧在途 `pending_training`/`pending_replay`/`review_archive.working_*`、`resetCapital` 与缺失活跃期兜底严格使用同一个用户自定义 `initial_capital`、`repairActiveEpochPreservingSettings` 完整保留 `commission_rate` / `backend_base_url` 等设置、多/缺活跃期自愈且不制造 0 局空存档；
     - **单一权威资金读取与防静默基准重置**：`activeBalance()` 与 `finalizeSession()` 对已存在记录/第 2 期+/`revision > 1` 场景下缺失 `settings.total_capital` 键一律抛 `.dbCorrupted`（仅首次全新未开局态允许回退 `epoch.initialCapital`）；
     - `updateEpochMetadata` 边界（空白归 `nil`、超 30/120 字抛错、不存在 ID 抛错）；
     - `finalizeSession`：幂等重试校验严格读取 `settings.total_capital`（缺失抛 `.dbCorrupted`）、条件仅清匹配 `pending`（保 unrelated `pending`）、同开局资金在存档整期删除后迟到重试仍拒绝落入新期、0 局原地重置递增 `revision` 后旧结算与旧暂存局均被拒、破产 `0` 余额抛出 `.trade(.insufficientCash)`、非突破精度漂移严格走 `1e-6` 且不篡改 `totalCapital`/`returnRate`、禁止 `insertRecord` 向 `'archived'` 期追加记录；
     - `loadLedgerSnapshot()` 单事务快照一致性（含纯 SQL 投影轻量元数据 `auxiliary`，并验证陈旧/损坏 `pending_replay` JSON 不会阻断首页读取）、**M0.4 Gate 1 运行时失败注入测试与 `docs/acceptance/feat-training-epoch-archive-m04.md` API→测试证据映射表**（同时覆盖 `EpochRepository` 全方法与 `SettingsStore.serializeLedgerMutation` 取消保留及非 `AppError` 翻译），以及 **M0.4 Gate 2 源码静态脚本 `scripts/check_p4_apperror_gate.sh` + 自测 `tests/scripts/test-check-p4-apperror-gate.sh`**（纳检 6 文件清单：`DefaultAppDB.swift`、`EpochRepositoryImpl.swift`、`SettingsDAOImpl.swift`、`PendingReplayRepositoryImpl.swift`、`PendingTrainingRepositoryImpl.swift`、`RecordRepositoryImpl.swift`；显式完成 `DefaultAppDB.swift`、`PendingTrainingRepositoryImpl.swift:66-68`、`PendingReplayRepositoryImpl.swift:65-69` 与 `RecordRepositoryImpl.swift:295-315` `DrawingStyle.init(from:)` 边界收口，保证全 6 文件零豁免通过规则 1/2/3），并在全量门禁直接执行 `bash scripts/check_p4_apperror_gate.sh` 与 `bash tests/scripts/test-check-p4-apperror-gate.sh`。
   - `EpochLedgerIntegrationTests.swift`：
     - 使用真实 SQLite `DefaultAppDB` 串联 `AppContainer+DebugSeed`（覆盖 seed → `resumePending()` → 正常结算 `finalize()` 闭环）、`TrainingSessionCoordinator`、`SettingsStore` 与 `AppRouter`，端到端验证开局 → 结算对账 → 重置封存 → 切换存档查看 → 整期删档真实 DB 闭环。
   - 同步既有 Persistence 测试与守卫文件：`UserVersionAssertionGuardTests`（更新真实扫描谓词拒收 `app.sqlite` Suites 中 `!afterPartialMigrate && (value ?? 0) < 9` 残留断言并附双向自检，显式保留非 app 库 `TrainingSetSQLiteFixtureTests` 的 `uv == 2`）、`M01MatrixSyncGuardTests`（`"1.18"` / `0011_v1.18_training_epochs` / `1.5`）、`Migration0010Tests`（`upgrade_from_v7_adds_column_to_both_tables_and_keeps_existing_rows` 改停 `upTo: "0010_v1.13_drawing_default_style"` 并用裸 SQL 检列与行值，保留 `uv == 8` 与 100k 暂存槽；同时保留 `fresh_install` 终态为 `9`）、`Migration0009Tests`、`AppDBMigrationsTests`（含 `epoch_id`、`epoch_revision` 与迁移后表清单）、`AppDB0005MigrationTests`（去手写 `migrateTo0004` 改用 `upTo: "0004_v1.6_session_key"` 并更新终态 `9`）、`CoordinatorCapitalIntegrationTests`（真库注入配齐活跃期本金与 `.withEpoch` 戳）、`CoordinatorLossyPreserveTests`（保持 `381-416` 跨记录 `draw_uuid` 碰撞去重回归并配齐 `.withEpoch` 与 `100_000`）、`TrainingResetPortTests`（含 `L76-77` 终态 `9`）、`SessionFinalizationPortTests`（`50_000` 对齐重置、`L74-82` 第二局以 `51_000` 提交维持双密钥入库回归语义、L111 维持 `SQLITE_FULL` → `.diskFull` 断言）、`PendingReplayPersistenceTests`、`ReviewArchiveMigrationTests`、`ReviewArchiveRepositoryTests`、`FeeSnapshotSanitizeTests`、`PolylinePersistenceRoundtripTests`、`GoldenWavePersistenceRoundtripTests`、`SettingsStoreProductionTests`（原子回滚替换旧部分成功测试，另补 `serializeLedgerMutation` 并发写串联、异常翻译与保持 `forceResetAndReload` 既有守卫）、`AppContainerDebugSeedTests`（含 `records`/`ops`/`pending.startedAt` 全时间戳对齐）、`FinalizeFailureAlertSourceGuardTests`（`L450-505` 联查 `TrainingView.swift + TrainingView+Teardown.swift` 对 `completeExit(token)` / `cancelTeardown(token)` 与零 `try? await lifecycle.discard()` 守卫，保留按钮/role/Wiring 守卫）。
2. **纯逻辑与路由测试（`KlineTrainerContractsTests`）**：
   - `AnalyticsEpochCareerTests.swift`：单期 `.all` 与 `HomeContent` 货币精度（`1e-6`）一致；同秒按 `id ASC` 排布；`.career` 1.00 复利净值与上界溢出钳位、`abs(avgLossRate) > 0` 盈亏比、`局均收益`、**全生涯 Card 4 按全部已完成 `record.id` 且容忍全库 `returnRate`/`maxDrawdown` 均损坏时仍对可配对成交执行单局独立 FIFO 并保持货币毛利分母**；全字符串无 `+`/`-` 号；
   - `HomeSparklineTests.swift` & `AnalyticsContentTests.swift`：确认 `HomeSparkline` 维持 `createdAt ASC, id ASC` 排序，`AnalyticsContent` 对同秒多局按 `id ASC` 顺序结算；
   - `EpochArchiveContentTests.swift`：期次摘要、自定义名称与默认期号回退、日期区间、无正负号、盲测零泄露；
   - `AppRouterEpochsTests.swift`：基于统一 `InMemoryAppLedger`（含 `InMemorySessionFinalizationPort: EpochRepository`）测试首页资产/历史严格绑定活跃期、「仅保存初始资金」不漂移、重置后归零、切换已封存存档与全生涯 `startAnalyticsLoad` 真实读取对应期 `trade_operations` 与复盘角标、重叠 `loadHome()` 被 `homeLoadGeneration` 正确裁决、`OperationPhase` 全路径状态机（含成功退场、弃局失败保留会话、`.cannotPreserve`/`.notApplicable` 非退出分支释放令牌、失败重试留 `.activeSession`、Replay 结算留 `.activeSession`、`Settlement` 交互关闭防御、Replay/Review 返回后 `.idle` 重拉未缓存分析明细、外部导航 pop 收尾）、删除存档同时失效 `analyticsLoadGeneration` 与防重载失败回填、仅 Epoch 损坏路径经 `repairActiveEpochPreservingSettings` + `SettingsStore.serializeLedgerMutation` 保留偏好修复（含 `.superseded` 重载绝不误触发修复、非 Epoch 坏行不诱导全量重置）、破产 0 余额报 `.trade(.insufficientCash)` 与首页 `isCapitalExhausted`、缺少缓存的 Replay/Review 报错停留在战绩分析且首页仍保活跃期隔离、盲测防剧透断言；
   - `TrackDEpochSourceGuardTests.swift`：新增纯逻辑文件仅 `import Foundation`、无 SwiftUI/UIKit、无 `pending_*` 泄露、零 `!` 强解包、`HomeView` 保持 bare concrete 类型、全数新增文件（含 `TrainingView+Teardown.swift`）及 `AnalyticsView` / `AnalyticsContent` / `SettingsPanel` / `HomeView` 等 `< 500` 行（显式豁免历史既有 1,115 行 `TrainingView.swift`）。
3. **跨语言与 CI 全量门禁**：
   - `swift test`（`ios/Contracts`）
   - `pytest backend/tests/test_frozen_contract_texts.py backend/tests/test_qmt_pilot_db.py backend/tests/test_publish_bundle.py`（验证 `"1.18"` 同步及拒收旧 `"1.17"` pilot report / publish bundle 的显式切换规则）
   - `bash scripts/check_app_schema_drift.sh`
   - `bash scripts/check_p4_apperror_gate.sh && bash tests/scripts/test-check-p4-apperror-gate.sh`
   - Mac Catalyst `xcodebuild test` + `bash .github/scripts/catalyst-gate.sh` + `bash .github/scripts/catalyst-gate.test.sh`：
     - **严禁篡改 `2026-09-01-finalize-alert-truthful-exit.md` 历史验收正文，并保持 `.github/scripts/catalyst-gate.test.sh` 离线夹具自洽**；
     - 因 `.github/scripts/catalyst-gate.test.sh` 末尾 `pass-main-current.log` live probe（约 L654）与 `FinalizeFailureAlertSourceGuardTests.acceptanceDocCountsMatchReality` 当前均显式依赖 `.github/scripts/catalyst-total-baseline.txt` 数值 `2380`，若本次新增测试超出 `±30` 阈值需刷新 `catalyst-total-baseline.txt`：必须同步将 `FinalizeFailureAlertSourceGuardTests` 中「历史验收数字校对」与「实时 `catalyst-total-baseline.txt`」解耦，并相应保持 `catalyst-gate.test.sh` 夹具测试通过；仅当有意新增/改名 UIKit-gated 测试时同步维护 `catalyst-gate.test.sh` 清单；
   - iOS Simulator `xcodebuild build`（`generic/platform=iOS Simulator`, `CODE_SIGNING_ALLOWED=NO`）
   - `./scripts/quality-check.sh --swift`（零新增 SwiftLint / Lizard 债务）

---

## 七、Spec Review 记录（Review Routing V1.7.1）

> **Round 1（已完成 — `CHANGES_REQUIRED`）**：由 `openai-codex/gpt-6.2-sol`（`--thinking high`, read-only tools）执行独立 L3 Spec Review，指出 10 项问题，已在第 2 版闭环修订。
> **Round 2（已完成 — `CHANGES_REQUIRED`）**：由 `openai-codex/gpt-6.2-sol`（`--thinking high`, read-only tools）执行深度代码对照复审，指出 14 项实证缺陷（6 Critical / 8 Major），已于第 3 版闭环修订。
> **Round 3（已完成 — `CHANGES_REQUIRED`）**：由 `openai-codex/gpt-6.2-sol`（`--thinking high`, read-only tools）执行深度复审，指出 12 项实证交互缺陷（5 Critical / 7 Major），已于第 4 版闭环修订。
> **Round 4（已完成 — `CHANGES_REQUIRED`）**：由 `openai-codex/gpt-6.2-sol`（`--thinking high`, read-only tools）执行复审（确认 Round 3 各项修复），指出 11 项细节契约问题（3 Critical / 6 Major / 2 Minor：统一迁移/续局/结算 `1e-6` 开局资金阈值、单一 `activeBalance()` 真值权威与缺失键禁静默重置、`.finishingSession` 全路径唯一收尾所有者、快照内聚 `auxiliary` 与跨文件可见性、定向保留偏好的 Epoch 修复 + `pendingMutations` 队尾串联 + `resetCapital()` 同参、删档双代次同步失效、必填原子重置端口与真库夹具迁移、`Migration0010Tests` `upTo: 0010` 断点拆分、`TrainingRecord` 无多参私有构造器 + M0.4 Gate 1/2 落地、DebugSeed 时间戳一致及破产可操作 UX），已于本第 5 版逐项闭环修订。
> **Round 5（已完成 — `CHANGES_REQUIRED`）**：由 `openai-codex/gpt-6.2-sol`（`--thinking high`, read-only tools）执行深度对照复审，确认 Round 4 各项主要修复并指出 12 项边界与闭环问题（3 Critical / 7 Major / 2 Minor：`activeTeardownToken` 独占抢占涵括 `TrainingView.abandonReview` 等全部退场、`loadLedgerSnapshot` 仅读轻量元数据防坏重放 JSON 阻塞首页、`HomeContent.isCapitalExhausted` 改用数值 `configuredCapital`、持久化标志 `allows_missing_total_capital` 区分全新未落盘与升级/重置空库、`ActiveEpochProbeResult` 替代 `try?`、`repairActiveEpochPreservingSettings` 锁内先复核、删档后双路同步重算与 `operationPhase == .idle` 门卫、`SettingsStore.serializeLedgerMutation` M0.4 翻译与 `performLoadHome -> Bool`、`LedgerNumericBounds.openingCapitalMatches` 与 `.capital` 溢出/权威余额封顶、未图化存档清单展示、`Migration0010Tests` 裸 SQL 检列 + `AppDB0005MigrationTests` + `TrainingResetPortTests` + `SessionFinalizationPortTests` + `DebugSeed` 全时间戳对齐、及 M0.4 Gate 2 纳检清单与直接执行），已于本第 6 版逐项闭环修订。
> **Round 6（已完成 — `CHANGES_REQUIRED` → 用户批准一次性延长至 8 轮）**：由 `openai-codex/gpt-6.2-sol`（`--thinking high`, read-only tools）执行终轮复审，确认 numeric bankruptcy check、`ActiveEpochProbeResult`、`LedgerNumericBounds.openingCapitalMatches` 与 M0.4 记录闭环，同时指出 8 项边界遗留（1 Critical / 6 Major / 1 Minor：结算令牌成功交接与 `exitPreservingProgress` 非抛错分支释放、`performLoadHome` 持续损坏修复可达性与 `HomeLoadOutcome`、`AppDBMigrations.migrate` 区分全新安装与未改动 v8 升级、删档后清 `isLoadingAnalytics` 与 `.idle` 后重启 ops 加载、全过滤活跃期 `.all` Hero 对账与归档 `statistics` 溢出防护、3 处既有回归夹具语义修正、`DefaultAppDB` & `PendingTrainingRepositoryImpl` M0.4 改造 + `TrainingView+Teardown.swift` 隔离基线、及 `ReviewArchiveRepositoryImpl.loadMarkers` SQL `IS NOT NULL` 投影）。依据 `Review Routing V1.7.1` 用户已批准方案 A 延长总上限至 8 轮，已于本第 7 版全面闭环修订。
> **Round 7（已完成 — `CHANGES_REQUIRED`）**：由 `openai-codex/gpt-6.2-sol`（`--thinking high`, read-only tools）执行扩展轮复审，确认 Round 6 的令牌交接与非抛错退出、删档防卡死、无图化 Hero 与归档溢出防护、3 处旧回归修正与 `IS NOT NULL` SQL 投影均已闭环，并发现 0 Critical / 5 Major 细节问题（`.superseded` 重载放在修复 `catch` 之外防误触修复、迁移来源 `try` 分句独立绑定编译通过、M0.4 Gate 2 补入 `PendingReplayRepositoryImpl.swift:66` 与 `RecordRepositoryImpl.swift:296`、任何退出/刷新回 `.idle` 时经 `transitionToIdleAndRefreshAnalyticsIfNeeded()` 重拉未缓存分析明细、以及 `Render/FinalizeFailureAlertSourceGuardTests.swift:450-505` 与 `TrainingView+Teardown.swift` 同步）。已于本第 8 版逐项闭环修订。
> **Round 8（已完成 — `CHANGES_REQUIRED` → 终轮门禁 `BLOCKED`）**：由 `openai-codex/gpt-6.2-sol`（`--thinking high`, read-only tools `read,grep,glob`）执行终轮扩展复审。确认 Round 7 #1（`.superseded` 移出修复 `catch`）与 #2（`isFreshDatabase` 两句独立 `try` 绑定）均已关闭，0 Critical，尚余 3 项局域实现/守卫细节 Major（#3 `RecordRepositoryImpl.swift:295-316` `DrawingStyle.init(from:)` 需短 helper 将 `catch` 收进 Gate 2 ±10 行窗内 + `DefaultAppDB.swift:256-317` `ReviewArchiveRepository` 10 处裸 `throw e` 一并走 `performRead`/`performWrite`；#4 `cancelSessionTeardown` 与 `continueTraining()` 回 `.idle` 一并走 `transitionToIdleAndRefreshAnalyticsIfNeeded()` + `selectAnalyticsRange` 切换区间不取消同 scope 在途拉取；#5 `FinalizeFailureAlertSourceGuardTests.swift:488-493` `destructiveButtonIsMarked` 同步校验 `.destructive` 与 `TrainingView+Teardown.swift` 真实 `lifecycle.discard()`）。已达 `Review Routing V1.7.1` 绝对硬上限 `8 / 8 / 8`，按规暂停并升级用户裁决。

```text
Review: Spec / docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md (Revision 8)
Tier: L3
Reviewer requested: omp_review / openai-codex/gpt-6.2-sol / high (read-only: read,grep,glob)
Runtime observed: provider=openai-codex, model=gpt-6.2-sol, stopReason=stop, exit=0, stderr='', events=1117, tools=52 (glob,grep,read), disallowed_tools=[], errors=[]
Reason: W3 formal spec touching SQLite migration 0011 (user_version 8->9), CONTRACT_VERSION 1.17->1.18, capital ledger & cross-epoch invariants
Outcome: BLOCKED (Round 8 verdict: CHANGES_REQUIRED; 0 Critical / 3 Major)
Rounds: 8 / 8 / 8
Failed invocations: 0
Fallback / escalation: none (user approved Option A extension with openai-codex/gpt-6.2-sol after Round 6)
Budget extensions: Round 4-6 auto-extended for concrete blockers; Round 7-8 one-time +2 user-authorized extension (max 8 reached; no further rounds allowed)
Unresolved blockers: 3 localized implementation/test-guard Majors (#3 Gate 2 ±10-line helper in RecordRepositoryImpl:295-316 & DefaultAppDB:256-317 performRead/Write; #4 cancelSessionTeardown/continueTraining idle analytics restart & keeping in-flight fetch on range-only switch; #5 FinalizeFailureAlertSourceGuardTests.destructiveButtonIsMarked sync for TrainingView+Teardown)
```
