// Kline Trainer Swift Contracts — M0.3 PendingReplay
// Split out from AppState.swift to respect the < 500-line file_length guard.

import Foundation

// MARK: - Pending Replay（新需求10 replay 续局；镜像 PendingTraining，去 sessionKey，加 recordId）

// codex whole-branch Finding 1 修复：恢复 Codable（同 PendingTraining 上方注释，含 R13-medium
// lossyRaw 无损重建）。
public struct PendingReplay: Codable, Equatable, Sendable {
    public let recordId: Int64
    public let trainingSetFilename: String
    public let trainingSetSchemaVersion: Int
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
    public let periodPaneState: SessionPeriodPaneState?
    public var writerVersion: Int? = nil
    public var replaySessionKey: String? = nil

    public var drawings: [DrawingObject] { lossy.drawings }    // 计算属性（下游消费不变）

    public init(
        recordId: Int64,
        trainingSetFilename: String,
        trainingSetSchemaVersion: Int = 2,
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
        drawingDefaultStyle: DrawingDefaultStyle? = nil,
        periodPaneState: SessionPeriodPaneState? = nil,
        writerVersion: Int? = nil,
        replaySessionKey: String? = nil
    ) {
        self.recordId = recordId
        self.trainingSetFilename = trainingSetFilename
        self.trainingSetSchemaVersion = trainingSetSchemaVersion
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
        self.periodPaneState = periodPaneState
        self.writerVersion = writerVersion
        self.replaySessionKey = replaySessionKey
    }

    /// 便捷 init：coordinator fresh save 用（纯已知；活编辑保住 unknown = P1b 引擎携带 lossy，§Y）。
    /// throws（codex whole-branch High fix）：`LossyDrawingArray(drawings:)` 现在 throws。
    public init(
        recordId: Int64,
        trainingSetFilename: String,
        trainingSetSchemaVersion: Int = 2,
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
        drawingDefaultStyle: DrawingDefaultStyle? = nil,
        periodPaneState: SessionPeriodPaneState? = nil,
        writerVersion: Int? = nil,
        replaySessionKey: String? = nil
    ) throws {
        self.init(
            recordId: recordId,
            trainingSetFilename: trainingSetFilename,
            trainingSetSchemaVersion: trainingSetSchemaVersion,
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
            drawingDefaultStyle: drawingDefaultStyle,
            periodPaneState: periodPaneState,
            writerVersion: writerVersion,
            replaySessionKey: replaySessionKey
        )
    }

    // MARK: Codable（显式，非 synthesized——`lossy` 非 Codable；key 集对齐 Task 11 之前的旧字段名）

    private enum CodingKeys: String, CodingKey {
        case recordId, trainingSetFilename, trainingSetSchemaVersion, globalTickIndex, upperPeriod, lowerPeriod, positionData
        case cashBalance, feeSnapshot, tradeOperations, drawings, lossyRaw, startedAt
        case accumulatedCapital, drawdown, drawingDefaultStyle, periodPaneState
        case writerVersion, replaySessionKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recordId = try c.decode(Int64.self, forKey: .recordId)
        trainingSetFilename = try c.decode(String.self, forKey: .trainingSetFilename)
        trainingSetSchemaVersion = try c.decodeIfPresent(Int.self, forKey: .trainingSetSchemaVersion) ?? 2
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
        periodPaneState = try c.decodeIfPresent(SessionPeriodPaneState.self, forKey: .periodPaneState)
        writerVersion = try c.decodeIfPresent(Int.self, forKey: .writerVersion)
        replaySessionKey = try c.decodeIfPresent(String.self, forKey: .replaySessionKey)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(recordId, forKey: .recordId)
        try c.encode(trainingSetFilename, forKey: .trainingSetFilename)
        try c.encode(trainingSetSchemaVersion, forKey: .trainingSetSchemaVersion)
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
        try c.encodeIfPresent(periodPaneState, forKey: .periodPaneState)
        try c.encodeIfPresent(writerVersion, forKey: .writerVersion)
        try c.encodeIfPresent(replaySessionKey, forKey: .replaySessionKey)
    }
}
