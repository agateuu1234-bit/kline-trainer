import Foundation

public enum LedgerSemanticMode: Equatable, Sendable {
    case v2Legacy
    case m1HistoricalRead
    case v3Versioned
}

public enum EquityValuation: Equatable, Sendable {
    case finite(Double)
    case unavailable
}

public enum LedgerFailureReason: Error, Equatable, Sendable {
    case dbCorrupted
    case invalidPlayableBounds
    case invalidFeeSnapshot
    case negativeCashOnForceClose
    case insufficientCash
    case insufficientHolding
    case arithmeticOverflow
    case nonFiniteTerminalMetrics
}

public struct LedgerTickRange: Equatable, Sendable {
    public let startTick: Int
    public let cutoffTick: Int
    public let maxTick: Int

    public init(startTick: Int, cutoffTick: Int, maxTick: Int? = nil) {
        self.startTick = startTick
        self.cutoffTick = cutoffTick
        self.maxTick = maxTick ?? cutoffTick
    }
}

public struct LedgerSettlementAccount: Equatable, Sendable {
    public let openingCapital: Double
    public let closingCash: Double
    public let feeSnapshot: FeeSnapshot
    public let drawdown: DrawdownAccumulator

    public init(
        openingCapital: Double,
        closingCash: Double,
        feeSnapshot: FeeSnapshot,
        drawdown: DrawdownAccumulator
    ) {
        self.openingCapital = openingCapital
        self.closingCash = closingCash
        self.feeSnapshot = feeSnapshot
        self.drawdown = drawdown
    }
}

public struct LedgerReplayResult: Equatable, Sendable {
    public let cash: Double
    public let position: PositionManager
    public let drawdown: DrawdownAccumulator
    public let buyCount: Int
    public let sellCount: Int
    public let finalEquity: EquityValuation

    public init(
        cash: Double,
        position: PositionManager,
        drawdown: DrawdownAccumulator,
        buyCount: Int,
        sellCount: Int,
        finalEquity: EquityValuation
    ) {
        self.cash = cash
        self.position = position
        self.drawdown = drawdown
        self.buyCount = buyCount
        self.sellCount = sellCount
        self.finalEquity = finalEquity
    }
}

public struct VerifiedSettlementMetrics: Equatable, Sendable {
    public let openingCapital: Double
    public let closingCash: Double
    public let profit: Double
    public let returnRate: Double
    public let buyCount: Int
    public let sellCount: Int

    public init(
        openingCapital: Double,
        closingCash: Double,
        profit: Double,
        returnRate: Double,
        buyCount: Int,
        sellCount: Int
    ) {
        self.openingCapital = openingCapital
        self.closingCash = closingCash
        self.profit = profit
        self.returnRate = returnRate
        self.buyCount = buyCount
        self.sellCount = sellCount
    }
}

public enum LedgerKernel {

    public static func mode(forSchemaVersion schemaVersion: Int, writerVersion: Int?) -> LedgerSemanticMode {
        if schemaVersion == 3 {
            return writerVersion == LedgerWriterVersion.v1ExactCash ? .v3Versioned : .m1HistoricalRead
        }
        return .v2Legacy
    }

    public static func valuation(cash: Double, shares: Int, markPrice: Double) -> EquityValuation {
        guard cash.isFinite, shares >= 0 else {
            return .unavailable
        }
        if shares == 0 {
            return .finite(LedgerNumericBounds.normalizedZero(cash))
        }
        guard markPrice.isFinite, markPrice >= 0.0 else {
            return .unavailable
        }
        let holdingValue = Double(shares) * markPrice
        let total = cash + holdingValue
        guard holdingValue.isFinite, total.isFinite else {
            return .unavailable
        }
        return .finite(LedgerNumericBounds.normalizedZero(total))
    }

    public static func validateOperation(
        _ op: TradeOperation,
        cash: Double,
        position: PositionManager,
        feeSnapshot: FeeSnapshot,
        tickRange: LedgerTickRange,
        mode: LedgerSemanticMode
    ) -> Result<(nextCash: Double, nextPosition: PositionManager), LedgerFailureReason> {
        guard tickRange.startTick >= 0,
              tickRange.cutoffTick >= tickRange.startTick,
              op.globalTick >= tickRange.startTick,
              op.globalTick <= tickRange.cutoffTick else {
            return .failure(.invalidPlayableBounds)
        }
        guard feeSnapshot.commissionRate.isFinite, feeSnapshot.commissionRate >= 0.0 else {
            return .failure(.invalidFeeSnapshot)
        }
        guard cash.isFinite else {
            return .failure(.dbCorrupted)
        }
        if mode != .v2Legacy, cash < 0.0 {
            return .failure(.dbCorrupted)
        }
        switch mode {
        case .v3Versioned:
            return applyStrictV3Operation(op, cash: cash, position: position, feeSnapshot: feeSnapshot)
        case .m1HistoricalRead:
            return applyHistoricalM1Operation(op, cash: cash, position: position, feeSnapshot: feeSnapshot)
        case .v2Legacy:
            return applyV2Operation(op, cash: cash, position: position)
        }
    }

    public static func evaluateAtomicTickSchedule(
        openingCapital: Double,
        feeSnapshot: FeeSnapshot,
        ops: [TradeOperation],
        allCandles: [Period: [KLineCandle]],
        tickRange: LedgerTickRange,
        mode: LedgerSemanticMode
    ) -> Result<LedgerReplayResult, LedgerFailureReason> {
        guard let atomic = validatedAtomicCandles(in: allCandles, maxTick: tickRange.maxTick),
              tickRange.startTick >= 0,
              tickRange.startTick <= tickRange.cutoffTick,
              tickRange.cutoffTick <= tickRange.maxTick else {
            return .failure(.invalidPlayableBounds)
        }
        let validOpening = mode == .v2Legacy ? openingCapital >= 0.0 : openingCapital > 0.0
        guard openingCapital.isFinite, validOpening else {
            return .failure(.dbCorrupted)
        }
        guard feeSnapshot.commissionRate.isFinite, feeSnapshot.commissionRate >= 0.0 else {
            return .failure(.invalidFeeSnapshot)
        }
        guard let sortedOps = sortedOpsWithinBounds(ops, tickRange: tickRange) else {
            return .failure(.invalidPlayableBounds)
        }
        return runScheduleLoop(
            openingCapital: openingCapital,
            feeSnapshot: feeSnapshot,
            sortedOps: sortedOps,
            atomic: atomic,
            tickRange: tickRange,
            mode: mode
        )
    }

    private static func runScheduleLoop(
        openingCapital: Double,
        feeSnapshot: FeeSnapshot,
        sortedOps: [TradeOperation],
        atomic: [KLineCandle],
        tickRange: LedgerTickRange,
        mode: LedgerSemanticMode
    ) -> Result<LedgerReplayResult, LedgerFailureReason> {
        var cash = LedgerNumericBounds.normalizedZero(openingCapital)
        var position = PositionManager()
        var drawdown = DrawdownAccumulator(peakCapital: cash, maxDrawdown: 0.0)
        var buyCount = 0
        var sellCount = 0
        var opIndex = 0

        for tau in tickRange.startTick...tickRange.cutoffTick {
            let markPrice = atomic[tau].close
            if tau > tickRange.startTick {
                applyTickValuation(&drawdown, cash: cash, shares: position.shares, markPrice: markPrice, mode: mode)
            }
            while opIndex < sortedOps.count, sortedOps[opIndex].globalTick == tau {
                let op = sortedOps[opIndex]
                opIndex += 1
                switch validateOperation(
                    op, cash: cash, position: position, feeSnapshot: feeSnapshot, tickRange: tickRange, mode: mode
                ) {
                case .failure(let reason):
                    return .failure(reason)
                case .success(let (nextCash, nextPosition)):
                    cash = nextCash
                    position = nextPosition
                    if op.direction == .buy { buyCount += 1 } else { sellCount += 1 }
                }
                applyTickValuation(&drawdown, cash: cash, shares: position.shares, markPrice: markPrice, mode: mode)
            }
        }

        let finalEquity = valuation(cash: cash, shares: position.shares, markPrice: atomic[tickRange.cutoffTick].close)
        return .success(
            LedgerReplayResult(
                cash: cash, position: position, drawdown: drawdown,
                buyCount: buyCount, sellCount: sellCount, finalEquity: finalEquity
            )
        )
    }

    static func sortedOpsWithinBounds(_ ops: [TradeOperation], tickRange: LedgerTickRange) -> [TradeOperation]? {
        for op in ops where op.globalTick < tickRange.startTick || op.globalTick > tickRange.cutoffTick {
            return nil
        }
        return ops.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.globalTick != rhs.element.globalTick {
                    return lhs.element.globalTick < rhs.element.globalTick
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    // MARK: - Shared Engine Helpers

    static func updateDrawdownIfAvailable(
        _ drawdown: inout DrawdownAccumulator,
        cash: Double,
        shares: Int,
        markPrice: Double,
        mode: LedgerSemanticMode
    ) {
        applyTickValuation(&drawdown, cash: cash, shares: shares, markPrice: markPrice, mode: mode)
    }

    static func seededDrawdown(
        initialCapital: Double,
        initialCashBalance: Double,
        initialPosition: PositionManager,
        markPrice: Double,
        initialDrawdown: DrawdownAccumulator,
        mode: LedgerSemanticMode
    ) -> DrawdownAccumulator {
        if mode == .v3Versioned {
            switch valuation(cash: initialCashBalance, shares: initialPosition.shares, markPrice: markPrice) {
            case .finite(let startTotal):
                var seeded = DrawdownAccumulator(
                    peakCapital: max(initialDrawdown.peakCapital, initialCapital, startTotal),
                    maxDrawdown: initialDrawdown.maxDrawdown
                )
                seeded.update(currentCapital: startTotal)
                return seeded
            case .unavailable:
                return DrawdownAccumulator(
                    peakCapital: max(initialDrawdown.peakCapital, initialCapital),
                    maxDrawdown: initialDrawdown.maxDrawdown
                )
            }
        }
        let startTotal = initialCashBalance + Double(initialPosition.shares) * markPrice
        var seeded = DrawdownAccumulator(
            peakCapital: max(initialDrawdown.peakCapital, initialCapital, startTotal),
            maxDrawdown: initialDrawdown.maxDrawdown
        )
        seeded.update(currentCapital: startTotal)
        return seeded
    }

    static func advanceDrawdownAlongAtomicTicks(
        drawdown: DrawdownAccumulator,
        cash: Double,
        shares: Int,
        markPriceAtTick: (Int) -> Double,
        fromExclusive prevTick: Int,
        toInclusive newTick: Int
    ) -> DrawdownAccumulator {
        guard newTick > prevTick else { return drawdown }
        var updated = drawdown
        for tau in (prevTick + 1)...newTick {
            applyTickValuation(&updated, cash: cash, shares: shares, markPrice: markPriceAtTick(tau), mode: .v3Versioned)
        }
        return updated
    }

    // MARK: - Internal Helpers

    static func validatedAtomicCandles(in allCandles: [Period: [KLineCandle]], maxTick: Int) -> [KLineCandle]? {
        guard maxTick >= 0,
              let (atomicPeriod, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
              !atomic.isEmpty,
              let last = atomic.last,
              last.endGlobalIndex >= maxTick else {
            return nil
        }
        for (idx, candle) in atomic.enumerated() {
            guard candle.period == atomicPeriod, candle.globalIndex == idx, candle.endGlobalIndex == idx else {
                return nil
            }
        }
        return atomic
    }

    static func computeExpectedCommission(notional: Double, feeSnapshot: FeeSnapshot) -> Double? {
        let raw = notional * feeSnapshot.commissionRate
        guard raw.isFinite, raw >= 0.0 else { return nil }
        let expected = (feeSnapshot.minCommissionEnabled && raw < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount
            : raw
        guard expected.isFinite, expected >= 0.0 else { return nil }
        return expected
    }

    static func commitBuyPosition(
        _ position: PositionManager,
        shares: Int,
        totalCost: Double
    ) -> PositionManager? {
        let (combinedShares, sharesOverflow) = position.shares.addingReportingOverflow(shares)
        guard !sharesOverflow else { return nil }
        let newTotalInvested = position.totalInvested + totalCost
        guard newTotalInvested.isFinite, newTotalInvested > 0.0 else { return nil }
        let newAverage = newTotalInvested / Double(combinedShares)
        guard newAverage.isFinite,
              newAverage > 0.0,
              (newAverage * Double(combinedShares)).isFinite,
              PositionManager.invariantsHold(
                  shares: combinedShares,
                  averageCost: newAverage,
                  totalInvested: newTotalInvested
              ) else {
            return nil
        }
        var next = position
        next.buy(shares: shares, totalCost: totalCost)
        return next
    }

    static func commitSellPosition(_ position: PositionManager, shares: Int) -> PositionManager? {
        let remaining = position.shares - shares
        guard remaining >= 0 else { return nil }
        if remaining > 0 {
            let nextInvested = position.averageCost * Double(remaining)
            guard nextInvested.isFinite,
                  PositionManager.invariantsHold(
                      shares: remaining,
                      averageCost: position.averageCost,
                      totalInvested: nextInvested
                  ) else {
                return nil
            }
        }
        var next = position
        next.sell(shares: shares)
        return next
    }

    private static func applyTickValuation(
        _ drawdown: inout DrawdownAccumulator,
        cash: Double,
        shares: Int,
        markPrice: Double,
        mode: LedgerSemanticMode
    ) {
        switch valuation(cash: cash, shares: shares, markPrice: markPrice) {
        case .finite(let equity):
            drawdown.update(currentCapital: equity)
        case .unavailable:
            if mode == .v2Legacy {
                drawdown.update(currentCapital: cash + Double(shares) * markPrice)
            }
        }
    }
}
