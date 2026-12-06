// Kline Trainer Swift Contracts — M0.3 Application State
// Spec: kline_trainer_modules_v1.4.md §M0.3
//
// Codable key 命名契约（Plan 1c round 1 codex finding #2 回应）：
// 本文件内所有 struct **不含**显式 CodingKeys，遵循 spec M0.3。
// 模型层 JSON 默认输出 camelCase（`positionTier` 非 `position_tier`）。
// snake_case DB 列 ↔ camelCase Swift 属性的映射归 **Plan 3 P4 AppDB** 配置
// `ColumnDecodingStrategy.convertFromSnakeCase` + `ColumnEncodingStrategy.convertToSnakeCase`
// 在 GRDB `DatabaseMigrator` 层完成。若 P4 owner 发现某字段此规则不够（需显式
// 映射），bump Plan 1c 加 CodingKeys 再做。
// 参考：KLineCandle（Models.swift）和 RESTDTOs（RESTDTOs.swift）**有**显式
// CodingKeys 是特例（KLineCandle 防御性 spec 显式；RESTDTOs 走 JSONDecoder
// 非 GRDB，必须 struct 层桥接）。

import Foundation

// MARK: - Training Record

public struct TrainingRecord: Codable, Equatable, Sendable {
    public let id: Int64?
    public let trainingSetFilename: String
    public let createdAt: Int64
    public let stockCode: String
    public let stockName: String
    public let startYear: Int
    public let startMonth: Int
    public let totalCapital: Double
    public let profit: Double
    public let returnRate: Double
    public let maxDrawdown: Double
    public let buyCount: Int
    public let sellCount: Int
    public let feeSnapshot: FeeSnapshot
    public let finalTick: Int
    public private(set) var epochId: Int64? = nil
    public private(set) var epochRevision: Int64? = nil

    public init(
        id: Int64?, trainingSetFilename: String, createdAt: Int64,
        stockCode: String, stockName: String,
        startYear: Int, startMonth: Int,
        totalCapital: Double, profit: Double, returnRate: Double, maxDrawdown: Double,
        buyCount: Int, sellCount: Int,
        feeSnapshot: FeeSnapshot, finalTick: Int
    ) {
        self.id = id
        self.trainingSetFilename = trainingSetFilename
        self.createdAt = createdAt
        self.stockCode = stockCode
        self.stockName = stockName
        self.startYear = startYear
        self.startMonth = startMonth
        self.totalCapital = totalCapital
        self.profit = profit
        self.returnRate = returnRate
        self.maxDrawdown = maxDrawdown
        self.buyCount = buyCount
        self.sellCount = sellCount
        self.feeSnapshot = feeSnapshot
        self.finalTick = finalTick
    }

    public func withEpoch(id epochId: Int64?, revision epochRevision: Int64? = nil) -> TrainingRecord {
        var copy = self
        copy.epochId = epochId
        copy.epochRevision = epochRevision
        return copy
    }
}

// MARK: - Drawdown Accumulator（v1.3 新增）

public struct DrawdownAccumulator: Codable, Equatable, Sendable {
    public var peakCapital: Double
    public var maxDrawdown: Double

    public init(peakCapital: Double, maxDrawdown: Double) {
        self.peakCapital = peakCapital
        self.maxDrawdown = maxDrawdown
    }

    /// 每 tick 或每次交易后调用。peakCapital 单调上升；maxDrawdown 单调上升（候选 = peak - current）。
    public mutating func update(currentCapital: Double) {
        if currentCapital > peakCapital { peakCapital = currentCapital }
        let dd = peakCapital - currentCapital
        if dd > maxDrawdown { maxDrawdown = dd }
    }

    public static let initial = DrawdownAccumulator(peakCapital: 0, maxDrawdown: 0)
}

// MARK: - Pending Training（含 cashBalance + drawdown；v1.3 denormalize）
// v1.6（Wave 3 10a）：+sessionKey（durable session key，RFC §4.7c）

// codex whole-branch Finding 1 修复：恢复 Codable（public 契约类型，source-compat 面）。
// `lossy: LossyDrawingArray` 本身非 Codable，故不能 synthesize——显式 `init(from:)`/`encode(to:)`
// 走 `CodingKeys` 对齐 Task 11 之前的旧字段集（`drawings` 而非 `lossy`），保证旧快照仍可解码；
// `drawings` 用计算属性投影编码（legacy/source-compat 保留），解码侧优先用新增 `lossyRaw`
// （`lossy.encoded()` 完整字节文本，含 known+unknownRaw、保序）无损重建；旧快照无 `lossyRaw`
// key 时退化为 `LossyDrawingArray(drawings:)`（纯已知，codex whole-branch R13-medium 修复）。
// repo 边界字节级保真持久化走各字段独立 jsonEncode/jsonDecode + `p.lossy.encoded()` 列路径，
// 不受影响、不经本结构体的 Codable。
public struct PendingTraining: Codable, Equatable, Sendable {
    public let trainingSetFilename: String
    public let globalTickIndex: Int
    public let upperPeriod: Period
    public let lowerPeriod: Period
    public let positionData: Data
    public let cashBalance: Double
    public let feeSnapshot: FeeSnapshot
    public let tradeOperations: [TradeOperation]
    public let lossy: LossyDrawingArray                        // 携带有序 known+unknown → repo 往返无损（P1a Task 11）
    public let startedAt: Int64
    public let accumulatedCapital: Double
    public let drawdown: DrawdownAccumulator
    public let sessionKey: String
    /// D90/D91：本局画线默认样式。`nil` = 旧档 / 本局从未改过（→ 回落全局默认）。
    /// ⚠️ **落盘边界是 repo 的具名列 SQL，不是这个 Codable**（本类型的 Codable 生产上零消费者）；
    ///    但它是 `public`，故必须保持**无损**，否则未来第一个消费者会静默丢值。
    /// ⚠️ **这条 Codable 路径不具备列边界的逐字段容错**（D92 只覆盖 SQL 列那条）：
    ///    `DrawingDefaultStyle` 用的是合成 Codable，key 在但内容坏（未知 rawValue / 类型不匹配）时**会抛**；
    ///    `decodeIfPresent` 只兜「key 缺失或为 null」。今天零风险（本类型的 Codable 生产零消费者），
    ///    **若将来给它接生产消费者，必须先补容错**，否则踩的正是 D92 要消灭的失败模式。
    public let drawingDefaultStyle: DrawingDefaultStyle?
    public private(set) var epochId: Int64? = nil
    public private(set) var epochRevision: Int64? = nil

    public var drawings: [DrawingObject] { lossy.drawings }    // 计算属性（下游消费不变）

    public init(
        trainingSetFilename: String,
        globalTickIndex: Int,
        upperPeriod: Period,
        lowerPeriod: Period,
        positionData: Data,
        cashBalance: Double,
        feeSnapshot: FeeSnapshot,
        tradeOperations: [TradeOperation],
        lossy: LossyDrawingArray,
        startedAt: Int64,
        accumulatedCapital: Double,
        drawdown: DrawdownAccumulator,
        sessionKey: String,
        drawingDefaultStyle: DrawingDefaultStyle? = nil
    ) {
        self.trainingSetFilename = trainingSetFilename
        self.globalTickIndex = globalTickIndex
        self.upperPeriod = upperPeriod
        self.lowerPeriod = lowerPeriod
        self.positionData = positionData
        self.cashBalance = cashBalance
        self.feeSnapshot = feeSnapshot
        self.tradeOperations = tradeOperations
        self.lossy = lossy
        self.startedAt = startedAt
        self.accumulatedCapital = accumulatedCapital
        self.drawdown = drawdown
        self.sessionKey = sessionKey
        self.drawingDefaultStyle = drawingDefaultStyle
    }

    /// 便捷 init：coordinator fresh save 用（纯已知；活编辑保住 unknown = P1b 引擎携带 lossy，§Y）。
    /// throws（codex whole-branch High fix）：`LossyDrawingArray(drawings:)` 现在 throws。
    public init(
        trainingSetFilename: String,
        globalTickIndex: Int,
        upperPeriod: Period,
        lowerPeriod: Period,
        positionData: Data,
        cashBalance: Double,
        feeSnapshot: FeeSnapshot,
        tradeOperations: [TradeOperation],
        drawings: [DrawingObject],
        startedAt: Int64,
        accumulatedCapital: Double,
        drawdown: DrawdownAccumulator,
        sessionKey: String,
        drawingDefaultStyle: DrawingDefaultStyle? = nil
    ) throws {
        self.init(
            trainingSetFilename: trainingSetFilename,
            globalTickIndex: globalTickIndex,
            upperPeriod: upperPeriod,
            lowerPeriod: lowerPeriod,
            positionData: positionData,
            cashBalance: cashBalance,
            feeSnapshot: feeSnapshot,
            tradeOperations: tradeOperations,
            lossy: try LossyDrawingArray(drawings: drawings),
            startedAt: startedAt,
            accumulatedCapital: accumulatedCapital,
            drawdown: drawdown,
            sessionKey: sessionKey,
            drawingDefaultStyle: drawingDefaultStyle
        )
    }

    public func withEpoch(id epochId: Int64?, revision epochRevision: Int64? = nil) -> PendingTraining {
        var copy = self
        copy.epochId = epochId
        copy.epochRevision = epochRevision
        return copy
    }

    // MARK: Codable（显式，非 synthesized——`lossy` 非 Codable；key 集对齐 Task 11 之前的旧字段名）

    private enum CodingKeys: String, CodingKey {
        case trainingSetFilename, globalTickIndex, upperPeriod, lowerPeriod, positionData
        case cashBalance, feeSnapshot, tradeOperations, drawings, lossyRaw, startedAt
        case accumulatedCapital, drawdown, sessionKey, drawingDefaultStyle
        case epochId, epochRevision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trainingSetFilename = try c.decode(String.self, forKey: .trainingSetFilename)
        globalTickIndex = try c.decode(Int.self, forKey: .globalTickIndex)
        upperPeriod = try c.decode(Period.self, forKey: .upperPeriod)
        lowerPeriod = try c.decode(Period.self, forKey: .lowerPeriod)
        positionData = try c.decode(Data.self, forKey: .positionData)
        cashBalance = try c.decode(Double.self, forKey: .cashBalance)
        feeSnapshot = try c.decode(FeeSnapshot.self, forKey: .feeSnapshot)
        tradeOperations = try c.decode([TradeOperation].self, forKey: .tradeOperations)
        // codex whole-branch R13-medium 修复：优先用 `lossyRaw`（完整字节文本，含 known+unknownRaw）
        // 无损重建；旧快照（无此 key）退化为纯已知重建（字节级保真走 repo 的 p.lossy.encoded() 列路径）。
        if let lossyRaw = try c.decodeIfPresent(String.self, forKey: .lossyRaw) {
            lossy = try LossyDrawingArray.decode(Data(lossyRaw.utf8))
        } else {
            lossy = try LossyDrawingArray(drawings: try c.decode([DrawingObject].self, forKey: .drawings))
        }
        startedAt = try c.decode(Int64.self, forKey: .startedAt)
        accumulatedCapital = try c.decode(Double.self, forKey: .accumulatedCapital)
        drawdown = try c.decode(DrawdownAccumulator.self, forKey: .drawdown)
        sessionKey = try c.decode(String.self, forKey: .sessionKey)
        drawingDefaultStyle = try c.decodeIfPresent(DrawingDefaultStyle.self, forKey: .drawingDefaultStyle)
        epochId = try c.decodeIfPresent(Int64.self, forKey: .epochId)
        epochRevision = try c.decodeIfPresent(Int64.self, forKey: .epochRevision)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(trainingSetFilename, forKey: .trainingSetFilename)
        try c.encode(globalTickIndex, forKey: .globalTickIndex)
        try c.encode(upperPeriod, forKey: .upperPeriod)
        try c.encode(lowerPeriod, forKey: .lowerPeriod)
        try c.encode(positionData, forKey: .positionData)
        try c.encode(cashBalance, forKey: .cashBalance)
        try c.encode(feeSnapshot, forKey: .feeSnapshot)
        try c.encode(tradeOperations, forKey: .tradeOperations)
        try c.encode(drawings, forKey: .drawings)   // 计算属性投影（legacy 已知条，旧解码器/source compat）
        // codex whole-branch R13-medium 修复：完整 lossy 字节文本（known+unknownRaw、保序）→ 无损往返。
        try c.encode(String(decoding: try lossy.encoded(), as: UTF8.self), forKey: .lossyRaw)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(accumulatedCapital, forKey: .accumulatedCapital)
        try c.encode(drawdown, forKey: .drawdown)
        try c.encode(sessionKey, forKey: .sessionKey)
        try c.encodeIfPresent(drawingDefaultStyle, forKey: .drawingDefaultStyle)
        try c.encodeIfPresent(epochId, forKey: .epochId)
        try c.encodeIfPresent(epochRevision, forKey: .epochRevision)
    }
}

// MARK: - Pending Replay（新需求10 replay 续局；镜像 PendingTraining，去 sessionKey，加 recordId）

// codex whole-branch Finding 1 修复：恢复 Codable（同 PendingTraining 上方注释，含 R13-medium
// lossyRaw 无损重建）。
public struct PendingReplay: Codable, Equatable, Sendable {
    public let recordId: Int64
    public let trainingSetFilename: String
    public let globalTickIndex: Int
    public let upperPeriod: Period
    public let lowerPeriod: Period
    public let positionData: Data
    public let cashBalance: Double
    public let feeSnapshot: FeeSnapshot
    public let tradeOperations: [TradeOperation]
    public let lossy: LossyDrawingArray                        // 携带有序 known+unknown → repo 往返无损（P1a Task 11）
    public let startedAt: Int64
    public let accumulatedCapital: Double
    public let drawdown: DrawdownAccumulator
    /// D90/D91：本局画线默认样式。`nil` = 旧档 / 本局从未改过（→ 回落全局默认）。
    /// ⚠️ **落盘边界是 repo 的具名列 SQL，不是这个 Codable**（本类型的 Codable 生产上零消费者）；
    ///    但它是 `public`，故必须保持**无损**，否则未来第一个消费者会静默丢值。
    /// ⚠️ **这条 Codable 路径不具备列边界的逐字段容错**（D92 只覆盖 SQL 列那条）：
    ///    `DrawingDefaultStyle` 用的是合成 Codable，key 在但内容坏（未知 rawValue / 类型不匹配）时**会抛**；
    ///    `decodeIfPresent` 只兜「key 缺失或为 null」。今天零风险（本类型的 Codable 生产零消费者），
    ///    **若将来给它接生产消费者，必须先补容错**，否则踩的正是 D92 要消灭的失败模式。
    public let drawingDefaultStyle: DrawingDefaultStyle?

    public var drawings: [DrawingObject] { lossy.drawings }    // 计算属性（下游消费不变）

    public init(
        recordId: Int64,
        trainingSetFilename: String,
        globalTickIndex: Int,
        upperPeriod: Period,
        lowerPeriod: Period,
        positionData: Data,
        cashBalance: Double,
        feeSnapshot: FeeSnapshot,
        tradeOperations: [TradeOperation],
        lossy: LossyDrawingArray,
        startedAt: Int64,
        accumulatedCapital: Double,
        drawdown: DrawdownAccumulator,
        drawingDefaultStyle: DrawingDefaultStyle? = nil
    ) {
        self.recordId = recordId
        self.trainingSetFilename = trainingSetFilename
        self.globalTickIndex = globalTickIndex
        self.upperPeriod = upperPeriod
        self.lowerPeriod = lowerPeriod
        self.positionData = positionData
        self.cashBalance = cashBalance
        self.feeSnapshot = feeSnapshot
        self.tradeOperations = tradeOperations
        self.lossy = lossy
        self.startedAt = startedAt
        self.accumulatedCapital = accumulatedCapital
        self.drawdown = drawdown
        self.drawingDefaultStyle = drawingDefaultStyle
    }

    /// 便捷 init：coordinator fresh save 用（纯已知；活编辑保住 unknown = P1b 引擎携带 lossy，§Y）。
    /// throws（codex whole-branch High fix）：`LossyDrawingArray(drawings:)` 现在 throws。
    public init(
        recordId: Int64,
        trainingSetFilename: String,
        globalTickIndex: Int,
        upperPeriod: Period,
        lowerPeriod: Period,
        positionData: Data,
        cashBalance: Double,
        feeSnapshot: FeeSnapshot,
        tradeOperations: [TradeOperation],
        drawings: [DrawingObject],
        startedAt: Int64,
        accumulatedCapital: Double,
        drawdown: DrawdownAccumulator,
        drawingDefaultStyle: DrawingDefaultStyle? = nil
    ) throws {
        self.init(
            recordId: recordId,
            trainingSetFilename: trainingSetFilename,
            globalTickIndex: globalTickIndex,
            upperPeriod: upperPeriod,
            lowerPeriod: lowerPeriod,
            positionData: positionData,
            cashBalance: cashBalance,
            feeSnapshot: feeSnapshot,
            tradeOperations: tradeOperations,
            lossy: try LossyDrawingArray(drawings: drawings),
            startedAt: startedAt,
            accumulatedCapital: accumulatedCapital,
            drawdown: drawdown,
            drawingDefaultStyle: drawingDefaultStyle
        )
    }

    // MARK: Codable（显式，非 synthesized——`lossy` 非 Codable；key 集对齐 Task 11 之前的旧字段名）

    private enum CodingKeys: String, CodingKey {
        case recordId, trainingSetFilename, globalTickIndex, upperPeriod, lowerPeriod, positionData
        case cashBalance, feeSnapshot, tradeOperations, drawings, lossyRaw, startedAt
        case accumulatedCapital, drawdown, drawingDefaultStyle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recordId = try c.decode(Int64.self, forKey: .recordId)
        trainingSetFilename = try c.decode(String.self, forKey: .trainingSetFilename)
        globalTickIndex = try c.decode(Int.self, forKey: .globalTickIndex)
        upperPeriod = try c.decode(Period.self, forKey: .upperPeriod)
        lowerPeriod = try c.decode(Period.self, forKey: .lowerPeriod)
        positionData = try c.decode(Data.self, forKey: .positionData)
        cashBalance = try c.decode(Double.self, forKey: .cashBalance)
        feeSnapshot = try c.decode(FeeSnapshot.self, forKey: .feeSnapshot)
        tradeOperations = try c.decode([TradeOperation].self, forKey: .tradeOperations)
        // codex whole-branch R13-medium 修复：优先用 `lossyRaw`（完整字节文本，含 known+unknownRaw）
        // 无损重建；旧快照（无此 key）退化为纯已知重建（字节级保真走 repo 的 p.lossy.encoded() 列路径）。
        if let lossyRaw = try c.decodeIfPresent(String.self, forKey: .lossyRaw) {
            lossy = try LossyDrawingArray.decode(Data(lossyRaw.utf8))
        } else {
            lossy = try LossyDrawingArray(drawings: try c.decode([DrawingObject].self, forKey: .drawings))
        }
        startedAt = try c.decode(Int64.self, forKey: .startedAt)
        accumulatedCapital = try c.decode(Double.self, forKey: .accumulatedCapital)
        drawdown = try c.decode(DrawdownAccumulator.self, forKey: .drawdown)
        drawingDefaultStyle = try c.decodeIfPresent(DrawingDefaultStyle.self, forKey: .drawingDefaultStyle)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(recordId, forKey: .recordId)
        try c.encode(trainingSetFilename, forKey: .trainingSetFilename)
        try c.encode(globalTickIndex, forKey: .globalTickIndex)
        try c.encode(upperPeriod, forKey: .upperPeriod)
        try c.encode(lowerPeriod, forKey: .lowerPeriod)
        try c.encode(positionData, forKey: .positionData)
        try c.encode(cashBalance, forKey: .cashBalance)
        try c.encode(feeSnapshot, forKey: .feeSnapshot)
        try c.encode(tradeOperations, forKey: .tradeOperations)
        try c.encode(drawings, forKey: .drawings)   // 计算属性投影（legacy 已知条，旧解码器/source compat）
        // codex whole-branch R13-medium 修复：完整 lossy 字节文本（known+unknownRaw、保序）→ 无损往返。
        try c.encode(String(decoding: try lossy.encoded(), as: UTF8.self), forKey: .lossyRaw)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(accumulatedCapital, forKey: .accumulatedCapital)
        try c.encode(drawdown, forKey: .drawdown)
        try c.encodeIfPresent(drawingDefaultStyle, forKey: .drawingDefaultStyle)
    }
}

// MARK: - Training Set File (NOT Codable: localURL is runtime filesystem reference; P5 CacheManager scope)

public struct TrainingSetFile: Equatable, Sendable {
    public let id: Int
    public let filename: String
    public let localURL: URL
    public let schemaVersion: Int
    public let lastAccessedAt: Int64
    public let downloadedAt: Int64

    public init(
        id: Int, filename: String, localURL: URL,
        schemaVersion: Int, lastAccessedAt: Int64, downloadedAt: Int64
    ) {
        self.id = id
        self.filename = filename
        self.localURL = localURL
        self.schemaVersion = schemaVersion
        self.lastAccessedAt = lastAccessedAt
        self.downloadedAt = downloadedAt
    }
}

// MARK: - App Settings (NOT Codable: stored per-field in app.sqlite settings table; P6 SettingsStore scope)

public struct AppSettings: Equatable, Sendable {
    public var commissionRate: Double
    public var minCommissionEnabled: Bool
    public var totalCapital: Double
    public var displayMode: DisplayMode
    public var initialCapital: Double
    public var backendBaseURL: String?
    public var drawingGlobalDefaults: DrawingGlobalDefaults
    public var chartIndicatorConfig: ChartIndicatorConfig

    public init(commissionRate: Double,
                minCommissionEnabled: Bool,
                totalCapital: Double,
                displayMode: DisplayMode,
                initialCapital: Double = AppSettings.defaultTotalCapital,
                backendBaseURL: String? = nil,
                drawingGlobalDefaults: DrawingGlobalDefaults = .default,
                chartIndicatorConfig: ChartIndicatorConfig = .default) {
        self.commissionRate = commissionRate
        self.minCommissionEnabled = minCommissionEnabled
        self.totalCapital = totalCapital
        self.displayMode = displayMode
        self.initialCapital = initialCapital
        self.backendBaseURL = backendBaseURL
        self.drawingGlobalDefaults = drawingGlobalDefaults.normalized()
        self.chartIndicatorConfig = chartIndicatorConfig.normalized()
    }
}

public extension AppSettings {
    /// 单一来源：初始/重置资金 100 万元（自定义初始资金默认值，替代原 10 万元）。
    /// AppSettings.default、loadSettings 缺键默认、resetCapital、TrainingResetPort 重置目标 统一引用，杜绝魔法数漂移。
    static let defaultTotalCapital: Double = 1_000_000
    /// 自定义初始资金允许范围（1 ~ 10000 万元 → ¥10,000 ~ ¥100,000,000）。
    static let minInitialCapital: Double = 10_000
    static let maxInitialCapital: Double = 100_000_000
    static let initialCapitalRange: ClosedRange<Double> = minInitialCapital...maxInitialCapital
}

// MARK: - Named default (Wave 2 顺位 10 引入；P6 forceResetAndReload reset 目标值)
// RFC docs/superpowers/specs/2026-06-03-wave2-pr1-baseline-h1-rfc-design.md §四：
// 含合理起始本金（非 0 资本）的命名默认值；不复用 capital 0 的 SettingsStore.zeroDefault。
public extension AppSettings {
    static let `default` = AppSettings(
        commissionRate: 0.0001,      // §6.4 佣金初始值 1（万分之一）
        minCommissionEnabled: false, // §6.4 未规定 免5 初始值；false=免5（无最低 5 元）
        totalCapital: AppSettings.defaultTotalCapital,   // 默认/重置资金 → 100 万元
        displayMode: .system,
        initialCapital: AppSettings.defaultTotalCapital,
        backendBaseURL: nil)
}
