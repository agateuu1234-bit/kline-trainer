import Foundation

extension LedgerKernel {

    static func applyStrictV3Operation(
        _ op: TradeOperation,
        cash: Double,
        position: PositionManager,
        feeSnapshot: FeeSnapshot
    ) -> Result<(nextCash: Double, nextPosition: PositionManager), LedgerFailureReason> {
        switch validateOpQuoteFields(op, feeSnapshot: feeSnapshot, requireExact: true) {
        case .failure(let reason):
            return .failure(reason)
        case .success(let (notional, expectedCommission)):
            switch op.direction {
            case .buy:
                return applyStrictV3Buy(op, cash: cash, position: position, notional: notional, expectedCommission: expectedCommission)
            case .sell:
                return applyStrictV3Sell(op, cash: cash, position: position, notional: notional, expectedCommission: expectedCommission)
            }
        }
    }

    static func applyHistoricalM1Operation(
        _ op: TradeOperation,
        cash: Double,
        position: PositionManager,
        feeSnapshot: FeeSnapshot
    ) -> Result<(nextCash: Double, nextPosition: PositionManager), LedgerFailureReason> {
        switch validateOpQuoteFields(op, feeSnapshot: feeSnapshot, requireExact: false) {
        case .failure(let reason):
            return .failure(reason)
        case .success(let (notional, expectedCommission)):
            switch op.direction {
            case .buy:
                return applyHistoricalM1Buy(op, cash: cash, position: position, notional: notional, expectedCommission: expectedCommission)
            case .sell:
                return applyHistoricalM1Sell(op, cash: cash, position: position, notional: notional, expectedCommission: expectedCommission)
            }
        }
    }

    private static func validateOpQuoteFields(
        _ op: TradeOperation,
        feeSnapshot: FeeSnapshot,
        requireExact: Bool
    ) -> Result<(notional: Double, expectedCommission: Double), LedgerFailureReason> {
        guard op.shares >= 1, op.shares <= Int(Int32.max),
              op.price.isFinite, op.price > 0.0,
              op.commission.isFinite, op.commission >= 0.0,
              op.stampDuty.isFinite, op.stampDuty >= 0.0,
              op.totalCost.isFinite else {
            return .failure(.dbCorrupted)
        }
        let notional = op.price * Double(op.shares)
        guard notional.isFinite, notional > 0.0 else {
            return .failure(.arithmeticOverflow)
        }
        guard let expectedCommission = computeExpectedCommission(notional: notional, feeSnapshot: feeSnapshot) else {
            return .failure(.arithmeticOverflow)
        }
        if requireExact {
            guard LedgerNumericBounds.normalizedZero(op.commission) == LedgerNumericBounds.normalizedZero(expectedCommission) else {
                return .failure(.dbCorrupted)
            }
        } else {
            let minOk = !feeSnapshot.minCommissionEnabled || op.commission >= TradeCalculator.minCommissionAmount - 1e-9
            guard abs(op.commission - expectedCommission) <= quoteTolerance(expectedCommission), minOk else {
                return .failure(.dbCorrupted)
            }
        }
        return .success((notional, expectedCommission))
    }

    private static func applyStrictV3Buy(
        _ op: TradeOperation,
        cash: Double,
        position: PositionManager,
        notional: Double,
        expectedCommission: Double
    ) -> Result<(nextCash: Double, nextPosition: PositionManager), LedgerFailureReason> {
        guard op.shares % TradeCalculator.shareLotSize == 0,
              LedgerNumericBounds.normalizedZero(op.stampDuty) == 0.0 else {
            return .failure(.dbCorrupted)
        }
        let expectedTotal = notional + expectedCommission
        guard expectedTotal.isFinite, expectedTotal > 0.0 else {
            return .failure(.arithmeticOverflow)
        }
        guard LedgerNumericBounds.normalizedZero(op.totalCost) == LedgerNumericBounds.normalizedZero(expectedTotal) else {
            return .failure(.dbCorrupted)
        }
        let newCash = cash - expectedTotal
        guard newCash.isFinite else { return .failure(.arithmeticOverflow) }
        guard newCash >= 0.0 else { return .failure(.insufficientCash) }
        guard let nextPosition = commitBuyPosition(position, shares: op.shares, totalCost: expectedTotal) else {
            return .failure(.arithmeticOverflow)
        }
        return .success((LedgerNumericBounds.normalizedZero(newCash), nextPosition))
    }

    private static func applyStrictV3Sell(
        _ op: TradeOperation,
        cash: Double,
        position: PositionManager,
        notional: Double,
        expectedCommission: Double
    ) -> Result<(nextCash: Double, nextPosition: PositionManager), LedgerFailureReason> {
        guard op.shares <= position.shares else { return .failure(.insufficientHolding) }
        guard op.shares == position.shares || op.shares % TradeCalculator.shareLotSize == 0 else {
            return .failure(.dbCorrupted)
        }
        let expectedStamp = notional * TradeCalculator.stampDutyRate
        guard expectedStamp.isFinite, expectedStamp >= 0.0 else { return .failure(.arithmeticOverflow) }
        guard LedgerNumericBounds.normalizedZero(op.stampDuty) == LedgerNumericBounds.normalizedZero(expectedStamp) else {
            return .failure(.dbCorrupted)
        }
        let expectedProceeds = (notional - expectedCommission) - expectedStamp
        guard expectedProceeds.isFinite else { return .failure(.arithmeticOverflow) }
        guard LedgerNumericBounds.normalizedZero(op.totalCost) == LedgerNumericBounds.normalizedZero(expectedProceeds) else {
            return .failure(.dbCorrupted)
        }
        let newCash = cash + expectedProceeds
        guard newCash.isFinite else { return .failure(.arithmeticOverflow) }
        guard newCash >= 0.0 else { return .failure(.negativeCashOnForceClose) }
        guard let nextPosition = commitSellPosition(position, shares: op.shares) else {
            return .failure(.arithmeticOverflow)
        }
        return .success((LedgerNumericBounds.normalizedZero(newCash), nextPosition))
    }

    private static func applyHistoricalM1Buy(
        _ op: TradeOperation,
        cash: Double,
        position: PositionManager,
        notional: Double,
        expectedCommission: Double
    ) -> Result<(nextCash: Double, nextPosition: PositionManager), LedgerFailureReason> {
        guard op.shares % TradeCalculator.shareLotSize == 0, op.stampDuty == 0.0, op.totalCost > 0.0 else {
            return .failure(.dbCorrupted)
        }
        let expectedTotal = notional + expectedCommission
        guard expectedTotal.isFinite, expectedTotal > 0.0 else { return .failure(.arithmeticOverflow) }
        let costTol = max(1e-6, 1e-12 * max(abs(notional), abs(expectedCommission), abs(expectedTotal)))
        guard abs(op.totalCost - expectedTotal) <= costTol else { return .failure(.dbCorrupted) }
        let newCash = cash - op.totalCost
        guard newCash.isFinite else { return .failure(.arithmeticOverflow) }
        guard newCash >= -1e-6 else { return .failure(.insufficientCash) }
        guard let nextPosition = commitBuyPosition(position, shares: op.shares, totalCost: op.totalCost) else {
            return .failure(.arithmeticOverflow)
        }
        return .success((newCash, nextPosition))
    }

    private static func applyHistoricalM1Sell(
        _ op: TradeOperation,
        cash: Double,
        position: PositionManager,
        notional: Double,
        expectedCommission: Double
    ) -> Result<(nextCash: Double, nextPosition: PositionManager), LedgerFailureReason> {
        guard op.shares <= position.shares else { return .failure(.insufficientHolding) }
        guard op.shares == position.shares || op.shares % TradeCalculator.shareLotSize == 0 else {
            return .failure(.dbCorrupted)
        }
        let expectedStamp = notional * TradeCalculator.stampDutyRate
        guard expectedStamp.isFinite, abs(op.stampDuty - expectedStamp) <= quoteTolerance(expectedStamp) else {
            return .failure(.dbCorrupted)
        }
        let expectedProceeds = (notional - expectedCommission) - expectedStamp
        guard expectedProceeds.isFinite else { return .failure(.arithmeticOverflow) }
        let procTol = max(1e-6, 1e-12 * max(abs(notional), abs(expectedCommission), abs(expectedStamp), abs(expectedProceeds)))
        guard abs(op.totalCost - expectedProceeds) <= procTol else { return .failure(.dbCorrupted) }
        let actualProceeds = (notional - op.commission) - op.stampDuty
        let newCash = cash + actualProceeds
        guard actualProceeds.isFinite, newCash.isFinite else { return .failure(.arithmeticOverflow) }
        guard newCash >= 0.0 else { return .failure(.negativeCashOnForceClose) }
        guard let nextPosition = commitSellPosition(position, shares: op.shares) else {
            return .failure(.arithmeticOverflow)
        }
        return .success((newCash, nextPosition))
    }

    static func applyV2Operation(
        _ op: TradeOperation,
        cash: Double,
        position: PositionManager
    ) -> Result<(nextCash: Double, nextPosition: PositionManager), LedgerFailureReason> {
        guard op.shares >= 1,
              op.price.isFinite, op.price >= 0.0,
              op.commission.isFinite, op.commission >= 0.0,
              op.stampDuty.isFinite, op.stampDuty >= 0.0 else {
            return .failure(.dbCorrupted)
        }
        switch op.direction {
        case .buy:
            guard op.totalCost.isFinite, op.totalCost > 0.0 else {
                return .failure(.dbCorrupted)
            }
            let newCash = cash - op.totalCost
            guard newCash.isFinite else { return .failure(.arithmeticOverflow) }
            guard newCash >= -1e-6 else { return .failure(.insufficientCash) }
            guard let nextPosition = commitBuyPosition(position, shares: op.shares, totalCost: op.totalCost) else {
                return .failure(.arithmeticOverflow)
            }
            return .success((newCash, nextPosition))
        case .sell:
            guard op.shares <= position.shares else {
                return .failure(.insufficientHolding)
            }
            let notional = op.price * Double(op.shares)
            let proceeds = (notional - op.commission) - op.stampDuty
            let newCash = cash + proceeds
            guard notional.isFinite, proceeds.isFinite, newCash.isFinite else {
                return .failure(.arithmeticOverflow)
            }
            guard let nextPosition = commitSellPosition(position, shares: op.shares) else {
                return .failure(.arithmeticOverflow)
            }
            return .success((newCash, nextPosition))
        }
    }

    private static func quoteTolerance(_ expected: Double) -> Double {
        max(1e-6, 1e-12 * abs(expected))
    }
}
