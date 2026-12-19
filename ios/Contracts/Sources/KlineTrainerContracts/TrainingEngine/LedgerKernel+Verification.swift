import Foundation

extension LedgerKernel {

    public static func evaluateSettlement(
        account: LedgerSettlementAccount,
        ops: [TradeOperation],
        allCandles: [Period: [KLineCandle]],
        tickRange: LedgerTickRange,
        mode: LedgerSemanticMode
    ) -> Result<(profit: Double, returnRate: Double, maxDrawdownRatio: Double), LedgerFailureReason> {
        switch mode {
        case .v3Versioned:
            return evaluateV3Settlement(account: account, ops: ops, allCandles: allCandles, tickRange: tickRange)
        case .m1HistoricalRead, .v2Legacy:
            return evaluateLegacyOrHistoricalSettlement(
                account: account, ops: ops, allCandles: allCandles, tickRange: tickRange, mode: mode
            )
        }
    }

    public static func verifyExactSettlementWithoutCandles(
        record: TrainingRecord,
        ops: [TradeOperation],
        expectedOpeningCapital: Double
    ) -> Result<VerifiedSettlementMetrics, LedgerFailureReason> {
        if let preFailure = precheckExactSettlementRecord(
            record, ops: ops, expectedOpeningCapital: expectedOpeningCapital
        ) {
            return .failure(preFailure)
        }
        let openingCapital = LedgerNumericBounds.normalizedZero(expectedOpeningCapital)
        let closingCash = LedgerNumericBounds.normalizedZero(record.closingCash ?? 0.0)
        if ops.isEmpty {
            let noOpOk = closingCash == openingCapital && record.buyCount == 0
                && record.sellCount == 0 && LedgerNumericBounds.normalizedZero(record.maxDrawdown) == 0.0
            if !noOpOk { return .failure(.dbCorrupted) }
        }
        guard let sortedOps = sortedOpsWithinBounds(ops, tickRange: LedgerTickRange(startTick: 0, cutoffTick: record.finalTick)) else {
            return .failure(.invalidPlayableBounds)
        }
        switch replayOpsWithoutCandles(sortedOps, record: record, openingCapital: openingCapital) {
        case .failure(let reason):
            return .failure(reason)
        case .success(let (cash, buyCount, sellCount)):
            return verifyTerminalSettlementFields(
                record: record, openingCapital: openingCapital, closingCash: closingCash,
                replayedCash: cash, buyCount: buyCount, sellCount: sellCount
            )
        }
    }

    private static func precheckExactSettlementRecord(
        _ record: TrainingRecord,
        ops: [TradeOperation],
        expectedOpeningCapital: Double
    ) -> LedgerFailureReason? {
        guard record.writerVersion == LedgerWriterVersion.v1ExactCash,
              record.trainingSetSchemaVersion == 3,
              let epochRevision = record.epochRevision,
              epochRevision >= 1, epochRevision <= Int64(Int32.max),
              LedgerNumericBounds.exactOpeningCapitalMatches(record.totalCapital, expected: expectedOpeningCapital),
              let rawClosing = record.closingCash, rawClosing.isFinite, rawClosing >= 0.0,
              record.buyCount >= 0, record.buyCount <= Int(Int32.max),
              record.sellCount >= 0, record.sellCount <= Int(Int32.max) else {
            return .dbCorrupted
        }
        guard record.finalTick >= 0, record.finalTick <= Int(Int32.max) else {
            return .invalidPlayableBounds
        }
        guard record.feeSnapshot.commissionRate.isFinite, record.feeSnapshot.commissionRate >= 0.0 else {
            return .invalidFeeSnapshot
        }
        for op in ops where op.globalTick < 0 || op.globalTick > record.finalTick {
            return .invalidPlayableBounds
        }
        return nil
    }

    private static func replayOpsWithoutCandles(
        _ sortedOps: [TradeOperation],
        record: TrainingRecord,
        openingCapital: Double
    ) -> Result<(cash: Double, buyCount: Int, sellCount: Int), LedgerFailureReason> {
        var cash = openingCapital
        var position = PositionManager()
        var buyCount = 0
        var sellCount = 0
        let tickRange = LedgerTickRange(startTick: 0, cutoffTick: record.finalTick)
        for op in sortedOps {
            switch validateOperation(
                op, cash: cash, position: position, feeSnapshot: record.feeSnapshot, tickRange: tickRange, mode: .v3Versioned
            ) {
            case .failure(let reason):
                return .failure(reason)
            case .success(let (nextCash, nextPosition)):
                cash = nextCash
                position = nextPosition
                if op.direction == .buy { buyCount += 1 } else { sellCount += 1 }
            }
        }
        guard position.shares == 0 else { return .failure(.dbCorrupted) }
        return .success((cash, buyCount, sellCount))
    }

    private static func verifyTerminalSettlementFields(
        record: TrainingRecord,
        openingCapital: Double,
        closingCash: Double,
        replayedCash: Double,
        buyCount: Int,
        sellCount: Int
    ) -> Result<VerifiedSettlementMetrics, LedgerFailureReason> {
        guard buyCount == record.buyCount,
              sellCount == record.sellCount,
              LedgerNumericBounds.normalizedZero(replayedCash) == closingCash else {
            return .failure(.dbCorrupted)
        }
        let expectedProfit = LedgerNumericBounds.normalizedZero(closingCash - openingCapital)
        let expectedReturnRate = LedgerNumericBounds.normalizedZero(expectedProfit / openingCapital)
        guard expectedProfit.isFinite, expectedReturnRate.isFinite else {
            return .failure(.nonFiniteTerminalMetrics)
        }
        guard record.profit.isFinite,
              LedgerNumericBounds.normalizedZero(record.profit) == expectedProfit,
              record.returnRate.isFinite,
              LedgerNumericBounds.normalizedZero(record.returnRate) == expectedReturnRate,
              record.maxDrawdown.isFinite,
              -1.0 <= record.maxDrawdown, record.maxDrawdown <= 0.0,
              (try? record.resolvedClosingCash()) == closingCash else {
            return .failure(.dbCorrupted)
        }
        return .success(VerifiedSettlementMetrics(
            openingCapital: openingCapital, closingCash: closingCash,
            profit: expectedProfit, returnRate: expectedReturnRate,
            buyCount: buyCount, sellCount: sellCount
        ))
    }

    static func evaluateLegacyReviewState(
        atTick t: Int,
        ops: [TradeOperation],
        initialCapital: Double,
        markPriceAtTick: (Int) -> Double
    ) throws -> ReviewLedgerState {
        var position = PositionManager()
        var cash = initialCapital
        let applicable = ops.enumerated()
            .filter { $0.element.globalTick <= t }
            .sorted { lhs, rhs in
                if lhs.element.globalTick != rhs.element.globalTick {
                    return lhs.element.globalTick < rhs.element.globalTick
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        let dummyFees = FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false)
        for op in applicable {
            let bounds = LedgerTickRange(startTick: 0, cutoffTick: max(0, t))
            switch validateOperation(
                op,
                cash: cash,
                position: position,
                feeSnapshot: dummyFees,
                tickRange: bounds,
                mode: .v2Legacy
            ) {
            case .failure:
                throw AppError.persistence(.dbCorrupted)
            case .success(let (nextCash, nextPosition)):
                cash = nextCash
                position = nextPosition
            }
        }
        let price = markPriceAtTick(t)
        let holdingValue = Double(position.shares) * price
        let total = cash + holdingValue
        guard holdingValue.isFinite, total.isFinite else {
            throw AppError.persistence(.dbCorrupted)
        }
        let rate = initialCapital == 0 ? 0 : (total - initialCapital) / initialCapital
        let tier = computePositionTier(holdingValue: holdingValue, total: total)
        return ReviewLedgerState(
            cash: cash,
            shares: position.shares,
            averageCost: position.averageCost,
            totalCapital: total,
            returnRate: rate,
            positionTier: tier,
            equityValuation: .finite(total)
        )
    }

    static func computePositionTier(holdingValue: Double, total: Double) -> Int {
        guard total > 0, total.isFinite, holdingValue.isFinite else { return 0 }
        let ratio = holdingValue / total
        let clamped = ratio.isFinite ? max(0.0, min(1.0, ratio)) : (holdingValue > 0 ? 1.0 : 0.0)
        let raw = (clamped * 5.0).rounded(.toNearestOrAwayFromZero)
        return min(max(Int(raw), 0), 5)
    }

    private static func evaluateV3Settlement(
        account: LedgerSettlementAccount,
        ops: [TradeOperation],
        allCandles: [Period: [KLineCandle]],
        tickRange: LedgerTickRange
    ) -> Result<(profit: Double, returnRate: Double, maxDrawdownRatio: Double), LedgerFailureReason> {
        let openingCapital = account.openingCapital
        let closingCash = account.closingCash
        let drawdown = account.drawdown
        guard openingCapital.isFinite, openingCapital > 0.0,
              closingCash.isFinite, closingCash >= 0.0,
              drawdown.peakCapital.isFinite, drawdown.peakCapital >= openingCapital,
              drawdown.maxDrawdown.isFinite, drawdown.maxDrawdown >= 0.0, drawdown.maxDrawdown <= drawdown.peakCapital else {
            return .failure(.dbCorrupted)
        }
        switch evaluateAtomicTickSchedule(
            openingCapital: openingCapital, feeSnapshot: account.feeSnapshot,
            ops: ops, allCandles: allCandles, tickRange: tickRange, mode: .v3Versioned
        ) {
        case .failure(let reason):
            return .failure(reason)
        case .success(let replay):
            let normalizedClosing = LedgerNumericBounds.normalizedZero(closingCash)
            let normalizedOpening = LedgerNumericBounds.normalizedZero(openingCapital)
            let ddPeak = LedgerNumericBounds.normalizedZero(drawdown.peakCapital)
            let ddMax = LedgerNumericBounds.normalizedZero(drawdown.maxDrawdown)
            guard replay.position.shares == 0,
                  LedgerNumericBounds.normalizedZero(replay.cash) == normalizedClosing,
                  ddPeak == LedgerNumericBounds.normalizedZero(replay.drawdown.peakCapital),
                  ddMax == LedgerNumericBounds.normalizedZero(replay.drawdown.maxDrawdown) else {
                return .failure(.dbCorrupted)
            }
            if ops.isEmpty {
                guard normalizedClosing == normalizedOpening,
                      LedgerNumericBounds.normalizedZero(drawdown.maxDrawdown) == 0.0 else {
                    return .failure(.dbCorrupted)
                }
            }
            let profit = LedgerNumericBounds.normalizedZero(normalizedClosing - normalizedOpening)
            let returnRate = LedgerNumericBounds.normalizedZero(profit / normalizedOpening)
            let maxDrawdownRatio = LedgerNumericBounds.normalizedZero(
                replay.drawdown.peakCapital > 0.0 ? -(replay.drawdown.maxDrawdown / replay.drawdown.peakCapital) : 0.0
            )
            guard profit.isFinite, returnRate.isFinite, maxDrawdownRatio.isFinite,
                  -1.0 <= maxDrawdownRatio, maxDrawdownRatio <= 0.0 else {
                return .failure(.nonFiniteTerminalMetrics)
            }
            return .success((profit: profit, returnRate: returnRate, maxDrawdownRatio: maxDrawdownRatio))
        }
    }

    private static func evaluateLegacyOrHistoricalSettlement(
        account: LedgerSettlementAccount,
        ops: [TradeOperation],
        allCandles: [Period: [KLineCandle]],
        tickRange: LedgerTickRange,
        mode: LedgerSemanticMode
    ) -> Result<(profit: Double, returnRate: Double, maxDrawdownRatio: Double), LedgerFailureReason> {
        let openingCapital = account.openingCapital
        let closingCash = account.closingCash
        let drawdown = account.drawdown
        let minOpen = mode == .v2Legacy ? openingCapital >= 0.0 : openingCapital > 0.0
        guard openingCapital.isFinite, minOpen,
              closingCash.isFinite, closingCash >= 0.0,
              drawdown.peakCapital.isFinite, drawdown.peakCapital >= 0.0,
              drawdown.maxDrawdown.isFinite, drawdown.maxDrawdown >= 0.0 else {
            return .failure(.dbCorrupted)
        }
        if mode == .m1HistoricalRead {
            guard drawdown.peakCapital >= openingCapital, drawdown.maxDrawdown <= drawdown.peakCapital else {
                return .failure(.dbCorrupted)
            }
        }
        switch evaluateAtomicTickSchedule(
            openingCapital: openingCapital, feeSnapshot: account.feeSnapshot,
            ops: ops, allCandles: allCandles, tickRange: tickRange, mode: mode
        ) {
        case .failure(let reason):
            return .failure(reason)
        case .success(let replay):
            guard replay.position.shares == 0 else { return .failure(.dbCorrupted) }
            let cashTol = max(1e-6, 1e-12 * max(abs(openingCapital), abs(closingCash)))
            guard abs(replay.cash - closingCash) <= cashTol else { return .failure(.dbCorrupted) }
            let profit = LedgerNumericBounds.normalizedZero(closingCash - openingCapital)
            let returnRate = openingCapital == 0.0 ? 0.0 : LedgerNumericBounds.normalizedZero(profit / openingCapital)
            let maxDrawdownRatio = drawdown.peakCapital > 0.0
                ? LedgerNumericBounds.normalizedZero(-(drawdown.maxDrawdown / drawdown.peakCapital))
                : 0.0
            let minRatio = mode == .m1HistoricalRead ? -1.0 : (-1.0 - 1e-6)
            guard profit.isFinite, returnRate.isFinite, maxDrawdownRatio.isFinite,
                  minRatio <= maxDrawdownRatio, maxDrawdownRatio <= 0.0 else {
                return .failure(.nonFiniteTerminalMetrics)
            }
            return .success((profit: profit, returnRate: returnRate, maxDrawdownRatio: maxDrawdownRatio))
        }
    }
}
