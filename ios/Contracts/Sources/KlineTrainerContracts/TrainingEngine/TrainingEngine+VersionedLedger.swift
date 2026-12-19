import Foundation

extension TrainingEngine {
    struct PreparedVersionedTrade: Sendable {
        let operation: TradeOperation
        let nextCash: Double
        let nextPosition: PositionManager
    }

    static func mapLedgerFailureToTradeReason(_ reason: LedgerFailureReason) -> TradeReason {
        switch reason {
        case .insufficientCash, .negativeCashOnForceClose:
            return .insufficientCash
        case .insufficientHolding:
            return .insufficientHolding
        case .dbCorrupted, .invalidPlayableBounds, .invalidFeeSnapshot,
             .arithmeticOverflow, .nonFiniteTerminalMetrics:
            return .invalidShareCount
        }
    }

    public var currentEquityValuation: EquityValuation {
        LedgerKernel.valuation(cash: cashBalance, shares: position.shares, markPrice: currentPrice)
    }

    var versionedReturnRate: Double {
        guard initialCapital > 0 else { return 0 }
        guard case .finite(let total) = currentEquityValuation else { return .infinity }
        let profit = LedgerNumericBounds.normalizedZero(total - initialCapital)
        return LedgerNumericBounds.normalizedZero(profit / initialCapital)
    }

    static func validatedPlayableStartTick(_ override: Int?, flow: TrainingFlowController, startTick: Int) -> Int {
        let resolved = override ?? (flow.mode == .review ? flow.initialTick : min(startTick, flow.initialTick))
        precondition(resolved >= 0 && resolved <= startTick)
        return resolved
    }

    func nextDrawdownAfterAdvance(fromExclusive prevTick: Int) -> DrawdownAccumulator {
        if ledgerMode == .v3Versioned {
            return LedgerKernel.advanceDrawdownAlongAtomicTicks(
                drawdown: drawdown,
                cash: cashBalance,
                shares: position.shares,
                markPriceAtTick: { markPrice(atTick: $0) },
                fromExclusive: prevTick,
                toInclusive: tick.globalTickIndex
            )
        }
        var copy = drawdown
        copy.update(currentCapital: currentTotalCapital)
        return copy
    }

    func executeV3Buy(panel: PanelId, shares: Int) -> Result<TradeOperation, AppError> {
        let tradePanel = effectiveTradePanel(panel)
        let price = currentPrice
        let entryTick = tick.globalTickIndex
        switch prepareV3Buy(panel: tradePanel, shares: shares, price: price, entryTick: entryTick) {
        case .failure(let error):
            return .failure(error)
        case .success(let prepared):
            return .success(commitVersionedTrade(prepared, price: price, advancePanel: tradePanel))
        }
    }

    func executeV3Sell(panel: PanelId, shares: Int) -> Result<TradeOperation, AppError> {
        let tradePanel = effectiveTradePanel(panel)
        let price = currentPrice
        let entryTick = tick.globalTickIndex
        switch prepareV3Sell(panel: tradePanel, shares: shares, price: price, entryTick: entryTick) {
        case .failure(let error):
            return .failure(error)
        case .success(let prepared):
            return .success(commitVersionedTrade(prepared, price: price, advancePanel: tradePanel))
        }
    }

    func executeV3ForceClose() -> Bool {
        let price = currentPrice
        let tickAtClose = tick.globalTickIndex
        switch prepareV3ForceClose(price: price, tickAtClose: tickAtClose) {
        case .failure(let reason):
            lastForceCloseFailure = reason
            return false
        case .success(let prepared):
            _ = commitVersionedTrade(prepared, price: price, advancePanel: nil)
            return true
        }
    }

    func prepareV3Buy(
        panel: PanelId,
        shares: Int,
        price: Double,
        entryTick: Int
    ) -> Result<PreparedVersionedTrade, AppError> {
        guard shares >= 1, shares <= Int(Int32.max) else {
            return .failure(.trade(.invalidShareCount))
        }
        let cashBefore = cashBalance
        switch TradeCalculator.quoteBuy(cash: cashBefore, shares: shares, price: price, fees: fees) {
        case .failure(let reason):
            return .failure(.trade(reason))
        case .success(let quote):
            let tier = TradeCalculator.tierForFraction(cashBefore > 0 ? quote.totalCost / cashBefore : 1.0)
            let op = TradeOperation(
                globalTick: entryTick,
                period: effectiveStepPeriod(for: panel),
                direction: .buy,
                price: price,
                shares: quote.shares,
                positionTier: tier,
                commission: quote.commission,
                stampDuty: 0.0,
                totalCost: quote.totalCost,
                createdAt: candleDatetimeForVersionedOp(atTick: entryTick)
            )
            return validateCandidateTrade(op, cashBefore: cashBefore)
        }
    }

    func prepareV3Sell(
        panel: PanelId,
        shares: Int,
        price: Double,
        entryTick: Int
    ) -> Result<PreparedVersionedTrade, AppError> {
        guard shares >= 1, shares <= Int(Int32.max) else {
            return .failure(.trade(.invalidShareCount))
        }
        let holdingBefore = position.shares
        switch TradeCalculator.quoteSell(cash: cashBalance, holding: holdingBefore, shares: shares, price: price, fees: fees) {
        case .failure(let reason):
            return .failure(.trade(reason))
        case .success(let quote):
            let tier = TradeCalculator.tierForFraction(holdingBefore > 0 ? Double(quote.shares) / Double(holdingBefore) : 1.0)
            let op = TradeOperation(
                globalTick: entryTick,
                period: effectiveStepPeriod(for: panel),
                direction: .sell,
                price: price,
                shares: quote.shares,
                positionTier: tier,
                commission: quote.commission,
                stampDuty: quote.stampDuty,
                totalCost: quote.proceeds,
                createdAt: candleDatetimeForVersionedOp(atTick: entryTick)
            )
            return validateCandidateTrade(op, cashBefore: cashBalance)
        }
    }

    private func validateCandidateTrade(
        _ op: TradeOperation,
        cashBefore: Double
    ) -> Result<PreparedVersionedTrade, AppError> {
        switch LedgerKernel.validateOperation(
            op,
            cash: cashBefore,
            position: position,
            feeSnapshot: fees,
            tickRange: LedgerTickRange(startTick: playableStartTick, cutoffTick: tick.maxTick),
            mode: .v3Versioned
        ) {
        case .failure(let reason):
            return .failure(.trade(Self.mapLedgerFailureToTradeReason(reason)))
        case .success(let (nextCash, nextPosition)):
            return .success(PreparedVersionedTrade(operation: op, nextCash: nextCash, nextPosition: nextPosition))
        }
    }

    func prepareV3ForceClose(price: Double, tickAtClose: Int) -> Result<PreparedVersionedTrade, LedgerFailureReason> {
        guard position.shares > 0 else {
            return .failure(.insufficientHolding)
        }
        guard position.shares <= Int(Int32.max) else {
            return .failure(.dbCorrupted)
        }
        let quote = TradeCalculator.forceCloseOnEnd(
            holding: position.shares,
            averageCost: position.averageCost,
            price: price,
            fees: fees
        )
        guard quote.shares > 0,
              quote.proceeds.isFinite,
              quote.commission.isFinite,
              quote.stampDuty.isFinite else {
            return .failure(.arithmeticOverflow)
        }
        let atomicPeriod = TrainingSetPeriodSemantics.resolveAtomicPeriod(in: allCandles) ?? .m1
        let op = TradeOperation(
            globalTick: tickAtClose,
            period: atomicPeriod,
            direction: .sell,
            price: price,
            shares: quote.shares,
            positionTier: .tier5,
            commission: quote.commission,
            stampDuty: quote.stampDuty,
            totalCost: quote.proceeds,
            createdAt: candleDatetimeForVersionedOp(atTick: tickAtClose)
        )
        switch LedgerKernel.validateOperation(
            op,
            cash: cashBalance,
            position: position,
            feeSnapshot: fees,
            tickRange: LedgerTickRange(startTick: playableStartTick, cutoffTick: tick.maxTick),
            mode: .v3Versioned
        ) {
        case .failure(let reason):
            return .failure(reason)
        case .success(let (nextCash, nextPosition)):
            return .success(PreparedVersionedTrade(operation: op, nextCash: nextCash, nextPosition: nextPosition))
        }
    }

    var isVersionedSettlementSafe: Bool {
        guard position.shares == 0,
              case .finite(let total) = currentEquityValuation,
              total >= 0.0,
              cashBalance.isFinite, cashBalance >= 0.0,
              initialCapital.isFinite, initialCapital > 0.0 else {
            return false
        }
        let profit = LedgerNumericBounds.normalizedZero(total - initialCapital)
        let rate = LedgerNumericBounds.normalizedZero(profit / initialCapital)
        return profit.isFinite
            && rate.isFinite
            && drawdown.peakCapital.isFinite
            && drawdown.peakCapital >= initialCapital
            && drawdown.maxDrawdown.isFinite
            && drawdown.maxDrawdown >= 0.0
            && drawdown.maxDrawdown <= drawdown.peakCapital
    }

    private func candleDatetimeForVersionedOp(atTick target: Int) -> Int64 {
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles)?.candles ?? []
        guard let last = atomic.last else { return 0 }
        let idx = atomic.partitioningIndex { $0.endGlobalIndex >= target }
        return idx < atomic.count ? atomic[idx].datetime : last.datetime
    }
}
