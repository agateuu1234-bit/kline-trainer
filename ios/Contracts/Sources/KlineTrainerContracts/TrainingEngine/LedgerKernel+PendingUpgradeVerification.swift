import Foundation

public struct RawPre0014NormalUpgradeInput: Sendable {
    public let schemaVersion: Int
    public let writerVersion: Int?
    public let sessionKey: String
    public let epochId: Int64?
    public let epochRevision: Int64?
    public let expectedEpoch: TrainingEpoch?
    public let expectedOpeningCapital: Double?
    public let globalTickIndex: Int
    public let accumulatedCapital: Double
    public let cashBalance: Double
    public let rawFeeSnapshot: FeeSnapshot
    public let position: PositionManager
    public let ops: [TradeOperation]
    public let oldDrawdown: DrawdownAccumulator
    public let upgradedDrawdown: DrawdownAccumulator

    public init(
        schemaVersion: Int,
        writerVersion: Int?,
        sessionKey: String,
        epochId: Int64?,
        epochRevision: Int64?,
        expectedEpoch: TrainingEpoch?,
        expectedOpeningCapital: Double?,
        globalTickIndex: Int,
        accumulatedCapital: Double,
        cashBalance: Double,
        rawFeeSnapshot: FeeSnapshot,
        position: PositionManager,
        ops: [TradeOperation],
        oldDrawdown: DrawdownAccumulator,
        upgradedDrawdown: DrawdownAccumulator
    ) {
        self.schemaVersion = schemaVersion
        self.writerVersion = writerVersion
        self.sessionKey = sessionKey
        self.epochId = epochId
        self.epochRevision = epochRevision
        self.expectedEpoch = expectedEpoch
        self.expectedOpeningCapital = expectedOpeningCapital
        self.globalTickIndex = globalTickIndex
        self.accumulatedCapital = accumulatedCapital
        self.cashBalance = cashBalance
        self.rawFeeSnapshot = rawFeeSnapshot
        self.position = position
        self.ops = ops
        self.oldDrawdown = oldDrawdown
        self.upgradedDrawdown = upgradedDrawdown
    }
}

public struct RawPre0014ReplayUpgradeInput: Sendable {
    public let schemaVersion: Int
    public let writerVersion: Int?
    public let existingReplaySessionKey: String?
    public let newReplaySessionKey: String
    public let filename: String
    public let globalTickIndex: Int
    public let accumulatedCapital: Double
    public let cashBalance: Double
    public let rawFeeSnapshot: FeeSnapshot
    public let position: PositionManager
    public let ops: [TradeOperation]
    public let oldDrawdown: DrawdownAccumulator
    public let upgradedDrawdown: DrawdownAccumulator
    public let sourceRecord: TrainingRecord

    public init(
        schemaVersion: Int,
        writerVersion: Int?,
        existingReplaySessionKey: String?,
        newReplaySessionKey: String,
        filename: String,
        globalTickIndex: Int,
        accumulatedCapital: Double,
        cashBalance: Double,
        rawFeeSnapshot: FeeSnapshot,
        position: PositionManager,
        ops: [TradeOperation],
        oldDrawdown: DrawdownAccumulator,
        upgradedDrawdown: DrawdownAccumulator,
        sourceRecord: TrainingRecord
    ) {
        self.schemaVersion = schemaVersion
        self.writerVersion = writerVersion
        self.existingReplaySessionKey = existingReplaySessionKey
        self.newReplaySessionKey = newReplaySessionKey
        self.filename = filename
        self.globalTickIndex = globalTickIndex
        self.accumulatedCapital = accumulatedCapital
        self.cashBalance = cashBalance
        self.rawFeeSnapshot = rawFeeSnapshot
        self.position = position
        self.ops = ops
        self.oldDrawdown = oldDrawdown
        self.upgradedDrawdown = upgradedDrawdown
        self.sourceRecord = sourceRecord
    }
}

public extension LedgerKernel {
    static func isNonEmptyTrimmedKey(_ value: String?) -> Bool {
        guard let value else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func verifyPre0014NormalPendingUpgrade(_ input: RawPre0014NormalUpgradeInput) throws {
        guard input.schemaVersion == 3,
              input.writerVersion == nil,
              isNonEmptyTrimmedKey(input.sessionKey),
              let epochId = input.epochId,
              let epochRevision = input.epochRevision,
              epochRevision >= 1 else {
            throw AppError.persistence(.dbCorrupted)
        }
        if let expectedEpoch = input.expectedEpoch {
            guard epochId == expectedEpoch.id, epochRevision == expectedEpoch.revision else {
                throw AppError.internalError(module: "P4-PendingCAS", detail: "epoch mismatch on pending upgrade")
            }
        }
        if let expectedOpening = input.expectedOpeningCapital {
            guard LedgerNumericBounds.exactOpeningCapitalMatches(input.accumulatedCapital, expected: expectedOpening) else {
                throw AppError.internalError(module: "P4-PendingCAS", detail: "opening capital mismatch on pending upgrade")
            }
        }
        try validateRawV3CheckpointAndDrawdown(
            RawV3CheckpointCheck(
                globalTickIndex: input.globalTickIndex,
                maxTickLimit: Int(Int32.max),
                accumulatedCapital: input.accumulatedCapital,
                cashBalance: input.cashBalance,
                rawFeeSnapshot: input.rawFeeSnapshot,
                position: input.position,
                ops: input.ops,
                oldDrawdown: input.oldDrawdown,
                upgradedDrawdown: input.upgradedDrawdown
            )
        )
    }

    static func verifyPre0014ReplayPendingUpgrade(_ input: RawPre0014ReplayUpgradeInput) throws {
        let src = input.sourceRecord
        guard input.schemaVersion == 3,
              input.writerVersion == nil,
              input.existingReplaySessionKey == nil,
              isNonEmptyTrimmedKey(input.newReplaySessionKey),
              src.trainingSetSchemaVersion == 3,
              src.trainingSetFilename == input.filename,
              src.feeSnapshot.commissionRate.isFinite,
              src.feeSnapshot.commissionRate >= 0.0,
              src.totalCapital.isFinite,
              src.totalCapital > 0.0,
              src.finalTick >= 0,
              src.finalTick <= Int(Int32.max),
              input.rawFeeSnapshot == src.feeSnapshot,
              LedgerNumericBounds.exactOpeningCapitalMatches(input.accumulatedCapital, expected: src.totalCapital) else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "replay source binding mismatch on upgrade")
        }
        if src.writerVersion == LedgerWriterVersion.v1ExactCash {
            _ = try src.resolvedClosingCash()
        }
        try validateRawV3CheckpointAndDrawdown(
            RawV3CheckpointCheck(
                globalTickIndex: input.globalTickIndex,
                maxTickLimit: src.finalTick,
                accumulatedCapital: input.accumulatedCapital,
                cashBalance: input.cashBalance,
                rawFeeSnapshot: input.rawFeeSnapshot,
                position: input.position,
                ops: input.ops,
                oldDrawdown: input.oldDrawdown,
                upgradedDrawdown: input.upgradedDrawdown
            )
        )
    }

    private struct RawV3CheckpointCheck {
        let globalTickIndex: Int
        let maxTickLimit: Int
        let accumulatedCapital: Double
        let cashBalance: Double
        let rawFeeSnapshot: FeeSnapshot
        let position: PositionManager
        let ops: [TradeOperation]
        let oldDrawdown: DrawdownAccumulator
        let upgradedDrawdown: DrawdownAccumulator
    }

    private static func validateRawV3CheckpointAndDrawdown(_ check: RawV3CheckpointCheck) throws {
        guard check.globalTickIndex >= 0,
              check.globalTickIndex <= check.maxTickLimit,
              check.accumulatedCapital.isFinite,
              check.accumulatedCapital > 0.0,
              check.cashBalance.isFinite,
              check.cashBalance >= 0.0,
              check.rawFeeSnapshot.commissionRate.isFinite,
              check.rawFeeSnapshot.commissionRate >= 0.0,
              PositionManager.invariantsHold(
                  shares: check.position.shares,
                  averageCost: check.position.averageCost,
                  totalInvested: check.position.totalInvested
              ),
              isValidDrawdownDomain(check.oldDrawdown, openingCapital: check.accumulatedCapital),
              isValidDrawdownDomain(check.upgradedDrawdown, openingCapital: check.accumulatedCapital) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let bounds = LedgerTickRange(startTick: 0, cutoffTick: check.globalTickIndex)
        guard let sortedOps = sortedOpsWithinBounds(check.ops, tickRange: bounds) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let (replayedCash, replayedPosition) = try replayV3Operations(
            sortedOps,
            openingCapital: check.accumulatedCapital,
            feeSnapshot: check.rawFeeSnapshot,
            bounds: bounds
        )
        let totalTol = PositionManager.invariantTolerance * max(1.0, abs(check.position.totalInvested))
        guard LedgerNumericBounds.normalizedZero(replayedCash) == LedgerNumericBounds.normalizedZero(check.cashBalance),
              replayedPosition.shares == check.position.shares,
              abs(replayedPosition.totalInvested - check.position.totalInvested) <= totalTol else {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private static func replayV3Operations(
        _ sortedOps: [TradeOperation],
        openingCapital: Double,
        feeSnapshot: FeeSnapshot,
        bounds: LedgerTickRange
    ) throws -> (cash: Double, position: PositionManager) {
        var cash = LedgerNumericBounds.normalizedZero(openingCapital)
        var position = PositionManager()
        for op in sortedOps {
            switch validateOperation(
                op,
                cash: cash,
                position: position,
                feeSnapshot: feeSnapshot,
                tickRange: bounds,
                mode: .v3Versioned
            ) {
            case .failure:
                throw AppError.persistence(.dbCorrupted)
            case .success(let step):
                cash = step.nextCash
                position = step.nextPosition
            }
        }
        return (cash, position)
    }

    private static func isValidDrawdownDomain(_ dd: DrawdownAccumulator, openingCapital: Double) -> Bool {
        dd.peakCapital.isFinite
            && dd.peakCapital >= openingCapital
            && dd.maxDrawdown.isFinite
            && dd.maxDrawdown >= 0.0
            && dd.maxDrawdown <= dd.peakCapital
    }
}
