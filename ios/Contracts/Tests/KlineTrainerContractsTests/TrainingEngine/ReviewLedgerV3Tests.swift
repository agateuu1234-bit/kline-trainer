import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("ReviewLedger .v3Versioned Full-Sequence Validation & Unavailable MTM")
struct ReviewLedgerV3Tests {

    private static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    private static func makeCandles(_ closes: [Double]) -> [Period: [KLineCandle]] {
        let m1 = closes.enumerated().map { idx, close in
            KLineCandle(
                period: .m1,
                datetime: 1_700_000_000 + Int64(idx) * 60,
                open: close,
                high: close,
                low: close,
                close: close,
                volume: 100,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: idx,
                endGlobalIndex: idx
            )
        }
        return [.m1: m1]
    }

    private static func buyOp(tick: Int, price: Double, shares: Int, fees: FeeSnapshot = fees) -> TradeOperation {
        let notional = price * Double(shares)
        let raw = notional * fees.commissionRate
        let comm = (fees.minCommissionEnabled && raw < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount
            : raw
        return TradeOperation(
            globalTick: tick,
            period: .m1,
            direction: .buy,
            price: price,
            shares: shares,
            positionTier: .tier2,
            commission: comm,
            stampDuty: 0.0,
            totalCost: notional + comm,
            createdAt: Int64(tick)
        )
    }

    private static func sellOp(tick: Int, price: Double, shares: Int, fees: FeeSnapshot = fees) -> TradeOperation {
        let notional = price * Double(shares)
        let raw = notional * fees.commissionRate
        let comm = (fees.minCommissionEnabled && raw < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount
            : raw
        let stamp = notional * TradeCalculator.stampDutyRate
        return TradeOperation(
            globalTick: tick,
            period: .m1,
            direction: .sell,
            price: price,
            shares: shares,
            positionTier: .tier5,
            commission: comm,
            stampDuty: stamp,
            totalCost: (notional - comm) - stamp,
            createdAt: Int64(tick)
        )
    }

    @Test("ReviewLedger .v3Versioned surfaces .unavailable MTM without false .dbCorrupted")
    func reviewLedgerV3_unavailableIntermediateMTM() throws {
        let candles = Self.makeCandles([10.0, 10.0, 1e308, 12.0])
        let buy = Self.buyOp(tick: 1, price: 10.0, shares: 1_000)
        let sell = Self.sellOp(tick: 3, price: 12.0, shares: 1_000)
        let ops = [buy, sell]
        let context = ReviewLedgerContext(
            feeSnapshot: Self.fees, allCandles: candles, startTick: 1, finalTick: 3, mode: .v3Versioned
        )

        let midState = try ReviewLedger.state(atTick: 2, ops: ops, initialCapital: 100_000.0, context: context)
        #expect(midState.equityValuation == .unavailable)
        #expect(midState.availableTotalCapital == nil)
        #expect(midState.availableReturnRate == nil)
        #expect(midState.shares == 1_000)
        #expect(midState.cash == 100_000.0 - buy.totalCost)

        let terminalState = try ReviewLedger.state(atTick: 3, ops: ops, initialCapital: 100_000.0, context: context)
        let expectedTerminalCash = (100_000.0 - buy.totalCost) + sell.totalCost
        #expect(terminalState.shares == 0)
        #expect(terminalState.equityValuation == .finite(expectedTerminalCash))
        #expect(terminalState.availableTotalCapital == expectedTerminalCash)
    }

    @Test("ReviewLedger .v3Versioned validates full ops sequence without pre-filtering or fee sanitization")
    func reviewLedgerV3_fullSequenceAndFeeGuards() {
        let candles = Self.makeCandles([10.0, 10.0, 1e308, 12.0])
        let buy = Self.buyOp(tick: 1, price: 10.0, shares: 1_000)
        let context = ReviewLedgerContext(
            feeSnapshot: Self.fees, allCandles: candles, startTick: 1, finalTick: 3, mode: .v3Versioned
        )

        let futureOutOfBoundsOp = Self.sellOp(tick: 4, price: 12.0, shares: 1_000)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try ReviewLedger.state(atTick: 1, ops: [buy, futureOutOfBoundsOp], initialCapital: 100_000.0, context: context)
        }

        let tamperedSell = TradeOperation(
            globalTick: 3, period: .m1, direction: .sell, price: 12.0, shares: 1_000,
            positionTier: .tier5, commission: 1.2, stampDuty: 12_000.0 * 0.0005,
            totalCost: (12_000.0 - 1.2) - (12_000.0 * 0.0005), createdAt: 3
        )
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try ReviewLedger.state(atTick: 1, ops: [buy, tamperedSell], initialCapital: 100_000.0, context: context)
        }

        let preStartBuy = Self.buyOp(tick: 0, price: 10.0, shares: 100)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try ReviewLedger.state(atTick: 3, ops: [preStartBuy], initialCapital: 100_000.0, context: context)
        }

        let badFeeContext = ReviewLedgerContext(
            feeSnapshot: FeeSnapshot(commissionRate: -0.0001, minCommissionEnabled: false),
            allCandles: candles, startTick: 1, finalTick: 3, mode: .v3Versioned
        )
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try ReviewLedger.state(atTick: 1, ops: [], initialCapital: 100_000.0, context: badFeeContext)
        }
    }
}
