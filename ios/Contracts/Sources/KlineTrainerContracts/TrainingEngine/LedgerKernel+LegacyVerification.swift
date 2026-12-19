import Foundation

/// 幂等比较结果：`.matched` 表示已有入账与原请求完全一致，`.mismatched` 表示存在字段/流水/画线/writer 差异。
public enum IdempotentRecordMatchResult: Sendable, Equatable {
    case matched
    case mismatched
}

/// 已落盘记录的完整快照（供全字段不可变幂等比较使用）。
public struct PersistedSettlementSnapshot: Sendable {
    public let record: TrainingRecord
    public let ops: [TradeOperation]
    public let drawings: [DrawingObject]
    public let digest: String?

    public init(
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        digest: String?
    ) {
        self.record = record
        self.ops = ops
        self.drawings = drawings
        self.digest = digest
    }
}

/// 待核对的会话提交请求（GRDB 与 InMemory 共用）。
public struct CandidateSettlementRequest: Sendable {
    public let record: TrainingRecord
    public let ops: [TradeOperation]
    public let drawings: [DrawingObject]
    public let sessionKey: String

    public init(
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String
    ) {
        self.record = record
        self.ops = ops
        self.drawings = drawings
        self.sessionKey = sessionKey
    }
}

/// 跨 GRDB 与 InMemory 共享的 pre-0014 原始 `pending_training` 检查点快照（未做 legacy 费率清洗）。
public struct RawLegacyPendingCheckpoint: Equatable, Sendable {
    public let trainingSetFilename: String
    public let trainingSetSchemaVersion: Int?
    public let globalTickIndex: Int
    public let upperPeriod: Period
    public let lowerPeriod: Period
    public let position: PositionManager
    public let rawFeeSnapshot: FeeSnapshot
    public let ops: [TradeOperation]
    public let drawings: [DrawingObject]
    public let cashBalance: Double
    public let accumulatedCapital: Double
    public let drawdown: DrawdownAccumulator
    public let sessionKey: String
    public let epochId: Int64?
    public let epochRevision: Int64?
    public let writerVersion: Int?

    public init(
        trainingSetFilename: String,
        trainingSetSchemaVersion: Int?,
        globalTickIndex: Int,
        upperPeriod: Period,
        lowerPeriod: Period,
        position: PositionManager,
        rawFeeSnapshot: FeeSnapshot,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        cashBalance: Double,
        accumulatedCapital: Double,
        drawdown: DrawdownAccumulator,
        sessionKey: String,
        epochId: Int64?,
        epochRevision: Int64?,
        writerVersion: Int?
    ) {
        self.trainingSetFilename = trainingSetFilename
        self.trainingSetSchemaVersion = trainingSetSchemaVersion
        self.globalTickIndex = globalTickIndex
        self.upperPeriod = upperPeriod
        self.lowerPeriod = lowerPeriod
        self.position = position
        self.rawFeeSnapshot = rawFeeSnapshot
        self.ops = ops
        self.drawings = drawings
        self.cashBalance = cashBalance
        self.accumulatedCapital = accumulatedCapital
        self.drawdown = drawdown
        self.sessionKey = sessionKey
        self.epochId = epochId
        self.epochRevision = epochRevision
        self.writerVersion = writerVersion
    }
}

public extension LedgerKernel {
    /// 验证 `v1` 结算请求并生成 pre-remint `SettlementRequestFingerprint` 摘要（GRDB 与 InMemory 共用）。
    static func verifyV1SettlementRequest(
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String,
        openingCapital: Double
    ) throws -> (closingCash: Double, digest: String) {
        guard record.finalTick >= 0 else {
            throw AppError.internalError(module: "P4-Epoch", detail: "negative finalTick in v1 settlement")
        }
        let metrics: VerifiedSettlementMetrics
        switch verifyExactSettlementWithoutCandles(record: record, ops: ops, expectedOpeningCapital: openingCapital) {
        case .success(let verified):
            metrics = verified
        case .failure(let reason):
            throw AppError.internalError(module: "P4-Epoch", detail: "v1 settlement invalid: \(reason)")
        }
        if ops.isEmpty {
            guard record.maxDrawdown == 0.0,
                  record.buyCount == 0,
                  record.sellCount == 0,
                  metrics.closingCash == openingCapital else {
                throw AppError.internalError(module: "P4-Epoch", detail: "zero-op v1 settlement mismatch")
            }
        }
        let digest = try SettlementRequestFingerprint.digest(
            record: record,
            ops: ops,
            drawings: drawings,
            sessionKey: sessionKey
        )
        return (metrics.closingCash, digest)
    }

    /// 共享全字段不可变幂等比较器（GRDB 与 InMemory 共用单一真源）。
    static func verifyIdempotentRecordMatch(
        existing: PersistedSettlementSnapshot,
        candidate: CandidateSettlementRequest
    ) throws -> IdempotentRecordMatchResult {
        switch existing.record.writerVersion {
        case LedgerWriterVersion.v1ExactCash:
            guard let digest = existing.digest else {
                throw AppError.persistence(.dbCorrupted)
            }
            return try verifyV1RecordMatch(existing: existing, existingDigest: digest, candidate: candidate)
        case nil:
            guard existing.digest == nil, existing.record.closingCash == nil else {
                throw AppError.persistence(.dbCorrupted)
            }
            let legacyMatch = candidate.record.writerVersion == nil
                && candidate.record.closingCash == nil
                && existing.record.trainingSetSchemaVersion == candidate.record.trainingSetSchemaVersion
            return legacyMatch ? .matched : .mismatched
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private static func verifyV1RecordMatch(
        existing: PersistedSettlementSnapshot,
        existingDigest: String,
        candidate: CandidateSettlementRequest
    ) throws -> IdempotentRecordMatchResult {
        guard v1MetadataMatches(existing.record, candidate.record),
              v1NumericColumnsMatch(existing.record, candidate.record),
              v1EpochAndCountersMatch(existing.record, candidate.record),
              existing.ops == candidate.ops,
              existing.drawings == candidate.drawings else {
            return .mismatched
        }
        let candidateDigest = try SettlementRequestFingerprint.digest(
            record: candidate.record,
            ops: candidate.ops,
            drawings: candidate.drawings,
            sessionKey: candidate.sessionKey
        )
        return candidateDigest == existingDigest ? .matched : .mismatched
    }

    private static func v1MetadataMatches(_ lhs: TrainingRecord, _ rhs: TrainingRecord) -> Bool {
        lhs.writerVersion == LedgerWriterVersion.v1ExactCash
            && rhs.writerVersion == LedgerWriterVersion.v1ExactCash
            && lhs.trainingSetFilename == rhs.trainingSetFilename
            && lhs.trainingSetSchemaVersion == rhs.trainingSetSchemaVersion
            && lhs.createdAt == rhs.createdAt
            && lhs.stockCode == rhs.stockCode
            && lhs.stockName == rhs.stockName
    }

    private static func v1NumericColumnsMatch(_ lhs: TrainingRecord, _ rhs: TrainingRecord) -> Bool {
        lhs.closingCash != nil
            && rhs.closingCash != nil
            && lhs.totalCapital == rhs.totalCapital
            && lhs.profit == rhs.profit
            && lhs.returnRate == rhs.returnRate
            && lhs.maxDrawdown == rhs.maxDrawdown
            && lhs.closingCash == rhs.closingCash
    }

    private static func v1EpochAndCountersMatch(_ lhs: TrainingRecord, _ rhs: TrainingRecord) -> Bool {
        lhs.startYear == rhs.startYear
            && lhs.startMonth == rhs.startMonth
            && lhs.buyCount == rhs.buyCount
            && lhs.sellCount == rhs.sellCount
            && lhs.feeSnapshot == rhs.feeSnapshot
            && lhs.finalTick == rhs.finalTick
            && lhs.epochRevision != nil
            && lhs.epochId == rhs.epochId
            && lhs.epochRevision == rhs.epochRevision
    }

    /// pre-0014 `nil` `.m1` 结算门控：验证 raw pending 检查点 + 完整离线 B3 镜像 + 零现金丢失门控。
    static func verifyPre0014LegacyM1Settlement(
        record: TrainingRecord,
        ops: [TradeOperation],
        sessionKey: String,
        canonicalOpening: Double,
        activeEpoch: TrainingEpoch,
        pending: RawLegacyPendingCheckpoint?
    ) throws {
        guard let pending else {
            throw AppError.internalError(
                module: "P4-Epoch",
                detail: "new nil writerVersion m1 session is forbidden"
            )
        }
        try validateRawPre0014Pending(
            pending,
            record: record,
            ops: ops,
            sessionKey: sessionKey,
            canonicalOpening: canonicalOpening,
            activeEpoch: activeEpoch
        )
        try verifyLegacyB3MirrorAndZeroCashLoss(
            record: record,
            ops: ops,
            canonicalOpening: canonicalOpening
        )
    }

    private static func validateRawPre0014Pending(
        _ pending: RawLegacyPendingCheckpoint,
        record: TrainingRecord,
        ops: [TradeOperation],
        sessionKey: String,
        canonicalOpening: Double,
        activeEpoch: TrainingEpoch
    ) throws {
        guard rawPendingIdentityMatches(pending, record: record, sessionKey: sessionKey, activeEpoch: activeEpoch),
              rawPendingFeesAndCapitalValid(pending, record: record, canonicalOpening: canonicalOpening),
              rawPendingPositionAndDrawdownValid(pending),
              ops.count >= pending.ops.count,
              Array(ops.prefix(pending.ops.count)) == pending.ops else {
            throw AppError.internalError(module: "P4-Epoch", detail: "invalid pre-0014 pending checkpoint")
        }
        let pendingReplay = try replayHistoricalM1Ops(
            pending.ops,
            openingCapital: pending.accumulatedCapital,
            feeSnapshot: pending.rawFeeSnapshot,
            maxTick: pending.globalTickIndex
        )
        let cashTol = max(1e-6, 1e-6 * max(1.0, abs(pendingReplay.cash), abs(pending.cashBalance)))
        guard abs(pendingReplay.cash - pending.cashBalance) <= cashTol,
              pendingReplay.position.shares == pending.position.shares else {
            throw AppError.internalError(module: "P4-Epoch", detail: "pre-0014 pending replay mismatch")
        }
    }

    private static func rawPendingIdentityMatches(
        _ pending: RawLegacyPendingCheckpoint,
        record: TrainingRecord,
        sessionKey: String,
        activeEpoch: TrainingEpoch
    ) -> Bool {
        guard pending.writerVersion == nil,
              pending.trainingSetSchemaVersion == 3,
              pending.sessionKey == sessionKey,
              pending.trainingSetFilename == record.trainingSetFilename else {
            return false
        }
        return pending.epochId == activeEpoch.id
            && pending.epochRevision == activeEpoch.revision
            && pending.globalTickIndex >= 0
            && pending.globalTickIndex <= record.finalTick
    }

    private static func rawPendingFeesAndCapitalValid(
        _ pending: RawLegacyPendingCheckpoint,
        record: TrainingRecord,
        canonicalOpening: Double
    ) -> Bool {
        pending.rawFeeSnapshot.commissionRate.isFinite
            && pending.rawFeeSnapshot.commissionRate >= 0
            && pending.rawFeeSnapshot == record.feeSnapshot
            && pending.cashBalance.isFinite
            && pending.cashBalance >= 0
            && pending.accumulatedCapital.isFinite
            && pending.accumulatedCapital > 0
            && pending.accumulatedCapital == record.totalCapital
            && LedgerNumericBounds.openingCapitalMatches(pending.accumulatedCapital, expected: canonicalOpening)
    }

    private static func rawPendingPositionAndDrawdownValid(_ pending: RawLegacyPendingCheckpoint) -> Bool {
        let posOk = PositionManager.invariantsHold(
            shares: pending.position.shares,
            averageCost: pending.position.averageCost,
            totalInvested: pending.position.totalInvested
        )
        let dd = pending.drawdown
        return posOk
            && dd.peakCapital.isFinite
            && dd.peakCapital >= pending.accumulatedCapital
            && dd.maxDrawdown.isFinite
            && dd.maxDrawdown >= 0.0
            && dd.maxDrawdown <= dd.peakCapital
    }

    private static func verifyLegacyB3MirrorAndZeroCashLoss(
        record: TrainingRecord,
        ops: [TradeOperation],
        canonicalOpening: Double
    ) throws {
        guard legacyM1EnvelopeValid(record, canonicalOpening: canonicalOpening) else {
            throw AppError.internalError(module: "P4-Epoch", detail: "invalid legacy m1 record envelope")
        }
        let recordReplay = try replayHistoricalM1Ops(
            ops,
            openingCapital: record.totalCapital,
            feeSnapshot: record.feeSnapshot,
            maxTick: record.finalTick
        )
        guard recordReplay.position.shares == 0,
              recordReplay.buys == record.buyCount,
              recordReplay.sells == record.sellCount else {
            throw AppError.internalError(module: "P4-Epoch", detail: "legacy m1 unclosed position or op count mismatch")
        }
        if ops.isEmpty && record.maxDrawdown != 0.0 {
            throw AppError.internalError(module: "P4-Epoch", detail: "zero-op legacy m1 requires zero drawdown")
        }
        try verifyLegacyB3ProfitAndZeroLoss(record: record, ops: ops, recordCash: recordReplay.cash, canonicalOpening: canonicalOpening)
    }

    private static func legacyM1EnvelopeValid(_ record: TrainingRecord, canonicalOpening: Double) -> Bool {
        let headerOk = record.writerVersion == nil
            && record.closingCash == nil
            && record.trainingSetSchemaVersion == 3
            && record.finalTick >= 0
            && record.buyCount >= 0
            && record.sellCount >= 0
        let numericOk = record.totalCapital.isFinite
            && record.totalCapital > 0
            && record.feeSnapshot.commissionRate.isFinite
            && record.feeSnapshot.commissionRate >= 0
            && record.profit.isFinite
            && record.returnRate.isFinite
        let ddOk = record.maxDrawdown.isFinite
            && -1.0 <= record.maxDrawdown
            && record.maxDrawdown <= 0.0
            && LedgerNumericBounds.openingCapitalMatches(record.totalCapital, expected: canonicalOpening)
        return headerOk && numericOk && ddOk
    }

    private static func verifyLegacyB3ProfitAndZeroLoss(
        record: TrainingRecord,
        ops: [TradeOperation],
        recordCash: Double,
        canonicalOpening: Double
    ) throws {
        let expectedProfit = recordCash - record.totalCapital
        let profitTol = max(1e-6, 1e-6 * max(1.0, abs(expectedProfit), abs(record.profit)))
        let expectedReturn = expectedProfit / record.totalCapital
        let returnTol = max(1e-5, 1e-5 * abs(expectedReturn))
        guard abs(record.profit - expectedProfit) <= profitTol,
              abs(record.returnRate - expectedReturn) <= returnTol else {
            throw AppError.internalError(module: "P4-Epoch", detail: "legacy m1 profit or return rate mismatch")
        }
        let canonicalReplay = try replayHistoricalM1Ops(
            ops,
            openingCapital: canonicalOpening,
            feeSnapshot: record.feeSnapshot,
            maxTick: record.finalTick
        )
        let foldedCapital = canonicalOpening + record.profit
        guard foldedCapital.isFinite,
              foldedCapital >= 0.0,
              LedgerNumericBounds.normalizedZero(foldedCapital) == LedgerNumericBounds.normalizedZero(canonicalReplay.cash) else {
            throw AppError.internalError(module: "P4-Epoch", detail: "pre-0014 legacy m1 failed zero cash-loss gate")
        }
    }

    private struct HistoricalM1ReplayResult {
        let cash: Double
        let position: PositionManager
        let buys: Int
        let sells: Int
    }

    private static func replayHistoricalM1Ops(
        _ ops: [TradeOperation],
        openingCapital: Double,
        feeSnapshot: FeeSnapshot,
        maxTick: Int
    ) throws -> HistoricalM1ReplayResult {
        let bounds = LedgerTickRange(startTick: 0, cutoffTick: maxTick)
        guard let sortedOps = sortedOpsWithinBounds(ops, tickRange: bounds) else {
            throw AppError.internalError(module: "P4-Epoch", detail: "op tick out of bounds for legacy m1 replay")
        }
        var cash = openingCapital
        var position = PositionManager()
        var buys = 0
        var sells = 0
        for op in sortedOps {
            switch validateOperation(
                op,
                cash: cash,
                position: position,
                feeSnapshot: feeSnapshot,
                tickRange: bounds,
                mode: .m1HistoricalRead
            ) {
            case .failure(let reason):
                throw AppError.internalError(module: "P4-Epoch", detail: "legacy m1 replay failed: \(reason)")
            case .success(let step):
                cash = step.nextCash
                position = step.nextPosition
                if op.direction == .buy {
                    buys += 1
                } else {
                    sells += 1
                }
            }
        }
        return HistoricalM1ReplayResult(cash: cash, position: position, buys: buys, sells: sells)
    }
}
