import Foundation

public struct ReviewLedgerState: Equatable, Sendable {
    public let cash: Double
    public let shares: Int
    public let averageCost: Double
    public let totalCapital: Double
    public let returnRate: Double
    public let positionTier: Int
    public let equityValuation: EquityValuation

    public init(
        cash: Double,
        shares: Int,
        averageCost: Double,
        totalCapital: Double,
        returnRate: Double,
        positionTier: Int,
        equityValuation: EquityValuation? = nil
    ) {
        self.cash = cash
        self.shares = shares
        self.averageCost = averageCost
        self.totalCapital = totalCapital
        self.returnRate = returnRate
        self.positionTier = positionTier
        self.equityValuation = equityValuation ?? (totalCapital.isFinite ? .finite(totalCapital) : .unavailable)
    }

    public var availableTotalCapital: Double? {
        if case .finite(let total) = equityValuation {
            return total
        }
        return nil
    }

    public var availableReturnRate: Double? {
        guard case .finite = equityValuation, returnRate.isFinite else {
            return nil
        }
        return returnRate
    }

    public var availablePositionTier: Int? {
        guard case .finite = equityValuation else {
            return nil
        }
        return positionTier
    }
}

public struct ReviewLedgerContext: Sendable {
    public let feeSnapshot: FeeSnapshot
    public let allCandles: [Period: [KLineCandle]]
    public let startTick: Int
    public let finalTick: Int
    public let maxTick: Int?
    public let mode: LedgerSemanticMode

    public init(
        feeSnapshot: FeeSnapshot,
        allCandles: [Period: [KLineCandle]],
        startTick: Int,
        finalTick: Int,
        maxTick: Int? = nil,
        mode: LedgerSemanticMode
    ) {
        self.feeSnapshot = feeSnapshot
        self.allCandles = allCandles
        self.startTick = startTick
        self.finalTick = finalTick
        self.maxTick = maxTick
        self.mode = mode
    }
}

/// 平台无关纯折叠：给定已记录 ops，重算截至某 global tick 的运行账户。
public enum ReviewLedger {
    /// Legacy `.v2Legacy` 入口（保持既有 4 参签名与 `-1e-6` / 预过滤语义不变）。
    public static func state(
        atTick t: Int,
        ops: [TradeOperation],
        initialCapital: Double,
        markPriceAtTick: (Int) -> Double
    ) throws -> ReviewLedgerState {
        try LedgerKernel.evaluateLegacyReviewState(
            atTick: t,
            ops: ops,
            initialCapital: initialCapital,
            markPriceAtTick: markPriceAtTick
        )
    }

    /// 版本化/历史显式语义入口：在评估步 `t` 前先全序列校验 `[startTick...finalTick]`（禁预过滤），
    /// 校验冻结 `FeeSnapshot` 与 `TradeCalculator` 费率常量，中间持仓市值溢出显式返回 `.unavailable` 而非误报 `.dbCorrupted`。
    public static func state(
        atTick t: Int,
        ops: [TradeOperation],
        initialCapital: Double,
        context: ReviewLedgerContext
    ) throws -> ReviewLedgerState {
        if context.mode == .v2Legacy {
            return try state(
                atTick: t,
                ops: ops,
                initialCapital: initialCapital,
                markPriceAtTick: { tick in
                    let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: context.allCandles)?.candles ?? []
                    guard let last = atomic.last else { return 0 }
                    let idx = atomic.partitioningIndex { $0.endGlobalIndex >= tick }
                    return idx < atomic.count ? atomic[idx].close : last.close
                }
            )
        }
        guard let (_, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: context.allCandles),
              let last = atomic.last else {
            throw AppError.persistence(.dbCorrupted)
        }
        let resolvedMax = context.maxTick ?? last.endGlobalIndex
        guard context.startTick >= 0, context.startTick <= t, t <= context.finalTick, context.finalTick <= resolvedMax else {
            throw AppError.persistence(.dbCorrupted)
        }

        let fullRange = LedgerTickRange(startTick: context.startTick, cutoffTick: context.finalTick, maxTick: resolvedMax)
        guard case .success(let fullReplay) = LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: initialCapital,
            feeSnapshot: context.feeSnapshot,
            ops: ops,
            allCandles: context.allCandles,
            tickRange: fullRange,
            mode: context.mode
        ) else {
            throw AppError.persistence(.dbCorrupted)
        }

        let replayAtT = try resolveStepReplay(
            atTick: t, ops: ops, initialCapital: initialCapital, resolvedMax: resolvedMax,
            fullReplay: fullReplay, context: context
        )
        return makeReviewState(from: replayAtT, initialCapital: initialCapital, markPrice: atomic[t].close)
    }

    private static func resolveStepReplay(
        atTick t: Int,
        ops: [TradeOperation],
        initialCapital: Double,
        resolvedMax: Int,
        fullReplay: LedgerReplayResult,
        context: ReviewLedgerContext
    ) throws -> LedgerReplayResult {
        if t == context.finalTick {
            return fullReplay
        }
        let stepRange = LedgerTickRange(startTick: context.startTick, cutoffTick: t, maxTick: resolvedMax)
        guard case .success(let stepReplay) = LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: initialCapital,
            feeSnapshot: context.feeSnapshot,
            ops: ops.filter { $0.globalTick <= t },
            allCandles: context.allCandles,
            tickRange: stepRange,
            mode: context.mode
        ) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return stepReplay
    }

    private static func makeReviewState(
        from replay: LedgerReplayResult,
        initialCapital: Double,
        markPrice: Double
    ) -> ReviewLedgerState {
        switch replay.finalEquity {
        case .finite(let total):
            let profit = LedgerNumericBounds.normalizedZero(total - initialCapital)
            let rate = initialCapital == 0.0 ? 0.0 : LedgerNumericBounds.normalizedZero(profit / initialCapital)
            let tier = LedgerKernel.computePositionTier(holdingValue: Double(replay.position.shares) * markPrice, total: total)
            return ReviewLedgerState(
                cash: replay.cash, shares: replay.position.shares, averageCost: replay.position.averageCost,
                totalCapital: total, returnRate: rate, positionTier: tier, equityValuation: .finite(total)
            )
        case .unavailable:
            return ReviewLedgerState(
                cash: replay.cash, shares: replay.position.shares, averageCost: replay.position.averageCost,
                totalCapital: .infinity, returnRate: .infinity, positionTier: 0, equityValuation: .unavailable
            )
        }
    }
}
