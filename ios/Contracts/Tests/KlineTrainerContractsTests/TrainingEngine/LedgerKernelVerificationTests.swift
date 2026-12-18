import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("LedgerKernel C6-C7 Boundaries & Candle-Free Settlement Verification")
struct LedgerKernelVerificationTests {

    private static let zeroFees = FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false)
    private static let standardFees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    private static func makeM1Candles(_ closes: [Double], startDatetime: Int64 = 1_000) -> [Period: [KLineCandle]] {
        let m1 = closes.enumerated().map { idx, close in
            KLineCandle(
                period: .m1, datetime: startDatetime + Int64(idx) * 60, open: close, high: close, low: close,
                close: close, volume: 100, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: idx, endGlobalIndex: idx
            )
        }
        return [.m1: m1]
    }

    private static func makeBuyOp(
        tick: Int,
        price: Double,
        shares: Int,
        fees: FeeSnapshot,
        createdAt: Int64 = 1_000
    ) -> TradeOperation {
        let notional = price * Double(shares)
        let rawCommission = notional * fees.commissionRate
        let commission = (fees.minCommissionEnabled && rawCommission < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount : rawCommission
        return TradeOperation(
            globalTick: tick, period: .m1, direction: .buy, price: price, shares: shares,
            positionTier: .tier5, commission: commission, stampDuty: 0.0,
            totalCost: notional + commission, createdAt: createdAt
        )
    }

    private static func makeSellOp(
        tick: Int,
        price: Double,
        shares: Int,
        fees: FeeSnapshot,
        createdAt: Int64 = 1_000
    ) -> TradeOperation {
        let notional = price * Double(shares)
        let rawCommission = notional * fees.commissionRate
        let commission = (fees.minCommissionEnabled && rawCommission < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount : rawCommission
        let stampDuty = notional * TradeCalculator.stampDutyRate
        return TradeOperation(
            globalTick: tick, period: .m1, direction: .sell, price: price, shares: shares,
            positionTier: .tier5, commission: commission, stampDuty: stampDuty,
            totalCost: (notional - commission) - stampDuty, createdAt: createdAt
        )
    }

    private static func makeV1Record(
        openingCapital: Double,
        closingCash: Double,
        maxDrawdownRatio: Double,
        counts: (buy: Int, sell: Int) = (0, 0),
        fees: FeeSnapshot = standardFees,
        finalTick: Int = 5,
        schemaVersion: Int = 3,
        writerVersion: Int? = LedgerWriterVersion.v1ExactCash,
        epochRevision: Int64? = 1
    ) -> TrainingRecord {
        let normalizedClosing = LedgerNumericBounds.normalizedZero(closingCash)
        let profit = LedgerNumericBounds.normalizedZero(normalizedClosing - openingCapital)
        return TrainingRecord(
            id: 1, trainingSetFilename: "999003.SZ_1774972800.sqlite", trainingSetSchemaVersion: schemaVersion,
            createdAt: 1_700_000_000, stockCode: "999003", stockName: "测试标的", startYear: 2026, startMonth: 1,
            totalCapital: openingCapital, profit: profit,
            returnRate: LedgerNumericBounds.normalizedZero(profit / openingCapital),
            maxDrawdown: maxDrawdownRatio, buyCount: counts.buy, sellCount: counts.sell,
            feeSnapshot: fees, finalTick: finalTick, closingCash: closingCash, writerVersion: writerVersion
        ).withEpoch(id: 1, revision: epochRevision)
    }

    @Test("C6: multi-step drawdown, same-tick array order, and 1e308 MTM .unavailable skip")
    func c6_atomicTickScheduleAndOverflowValuation() throws {
        let candles = Self.makeM1Candles([10.0, 20.0, 5.0, 12.0, 10.0])
        let buyOp = Self.makeBuyOp(tick: 0, price: 10.0, shares: 1_000, fees: Self.standardFees)
        let sellOp = Self.makeSellOp(tick: 4, price: 10.0, shares: 1_000, fees: Self.standardFees)
        let range = LedgerTickRange(startTick: 0, cutoffTick: 4, maxTick: 4)
        let fullReplay = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 100_000.0, feeSnapshot: Self.standardFees, ops: [buyOp, sellOp],
            allCandles: candles, tickRange: range, mode: .v3Versioned
        ).get()
        #expect(fullReplay.drawdown.peakCapital == 109_995.0)
        #expect(fullReplay.drawdown.maxDrawdown == 15_000.0)

        let sameTickBuy = Self.makeBuyOp(tick: 2, price: 5.0, shares: 100, fees: Self.standardFees, createdAt: 9999)
        let sameTickSell = Self.makeSellOp(tick: 2, price: 5.0, shares: 100, fees: Self.standardFees, createdAt: 1)
        let sameTickReplay = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 10_000.0, feeSnapshot: Self.standardFees, ops: [sameTickBuy, sameTickSell],
            allCandles: candles, tickRange: range, mode: .v3Versioned
        ).get()
        #expect(sameTickReplay.position.shares == 0)
        #expect(LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 10_000.0, feeSnapshot: Self.standardFees, ops: [sameTickSell, sameTickBuy],
            allCandles: candles, tickRange: range, mode: .v3Versioned
        ) == .failure(.insufficientHolding))

        let overflowCandles = Self.makeM1Candles([10.0, 1e308, 10.0])
        #expect(LedgerKernel.valuation(cash: 89_995.0, shares: 1_000, markPrice: 1e308) == .unavailable)
        let overflowMidReplay = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 100_000.0, feeSnapshot: Self.standardFees,
            ops: [Self.makeBuyOp(tick: 0, price: 10.0, shares: 1_000, fees: Self.standardFees)],
            allCandles: overflowCandles, tickRange: LedgerTickRange(startTick: 0, cutoffTick: 1, maxTick: 2), mode: .v3Versioned
        ).get()
        #expect(overflowMidReplay.finalEquity == .unavailable)
        #expect(overflowMidReplay.drawdown.peakCapital == 100_000.0)
        #expect(overflowMidReplay.drawdown.peakCapital.isFinite)

        let overflowFinalOps = [
            Self.makeBuyOp(tick: 0, price: 10.0, shares: 1_000, fees: Self.standardFees),
            Self.makeSellOp(tick: 2, price: 10.0, shares: 1_000, fees: Self.standardFees)
        ]
        let overflowFinalReplay = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 100_000.0, feeSnapshot: Self.standardFees, ops: overflowFinalOps,
            allCandles: overflowCandles, tickRange: LedgerTickRange(startTick: 0, cutoffTick: 2, maxTick: 2), mode: .v3Versioned
        ).get()
        #expect(overflowFinalReplay.position.shares == 0)
        #expect(overflowFinalReplay.finalEquity == .finite(overflowFinalReplay.cash))
    }

    @Test("C6 domains: rejects invalid drawdown domain, 1500 @ greatestFiniteMagnitude, and inf returnRate")
    func c6_arithmeticAndDomainRejection() throws {
        let overflowCandles = Self.makeM1Candles([10.0, 1e308, 10.0])
        let overflowRange = LedgerTickRange(startTick: 0, cutoffTick: 2, maxTick: 2)
        let badDdResult = LedgerKernel.evaluateSettlement(
            account: LedgerSettlementAccount(
                openingCapital: 100_000.0, closingCash: 100_000.0, feeSnapshot: Self.standardFees,
                drawdown: DrawdownAccumulator(peakCapital: 0.5, maxDrawdown: 1e308)
            ),
            ops: [], allCandles: overflowCandles, tickRange: overflowRange, mode: .v3Versioned
        )
        guard case .failure(.dbCorrupted) = badDdResult else {
            Issue.record("expected dbCorrupted on invalid drawdown domain")
            return
        }

        let extremeBuy = TradeOperation(
            globalTick: 0, period: .m1, direction: .buy, price: .greatestFiniteMagnitude, shares: 1500,
            positionTier: .tier5, commission: 0.0, stampDuty: 0.0,
            totalCost: .greatestFiniteMagnitude, createdAt: 0
        )
        let extremeResult = LedgerKernel.validateOperation(
            extremeBuy, cash: 100_000.0, position: PositionManager(),
            feeSnapshot: Self.zeroFees, tickRange: LedgerTickRange(startTick: 0, cutoffTick: 2), mode: .v3Versioned
        )
        guard case .failure(.arithmeticOverflow) = extremeResult else {
            Issue.record("expected arithmeticOverflow on 1500 @ greatestFiniteMagnitude")
            return
        }

        let tinyBuy = Self.makeBuyOp(tick: 0, price: 1e-308, shares: 100, fees: Self.zeroFees)
        let hugeSell = Self.makeSellOp(tick: 1, price: 100.0, shares: 100, fees: Self.zeroFees)
        let twoCandles = Self.makeM1Candles([1e-308, 100.0])
        let tinyRange = LedgerTickRange(startTick: 0, cutoffTick: 1, maxTick: 1)
        let tinyReplay = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 1e-305, feeSnapshot: Self.zeroFees, ops: [tinyBuy, hugeSell],
            allCandles: twoCandles, tickRange: tinyRange, mode: .v3Versioned
        ).get()
        let nonFiniteRetResult = LedgerKernel.evaluateSettlement(
            account: LedgerSettlementAccount(
                openingCapital: 1e-305, closingCash: tinyReplay.cash,
                feeSnapshot: Self.zeroFees, drawdown: tinyReplay.drawdown
            ),
            ops: [tinyBuy, hugeSell], allCandles: twoCandles, tickRange: tinyRange, mode: .v3Versioned
        )
        guard case .failure(.nonFiniteTerminalMetrics) = nonFiniteRetResult else {
            Issue.record("expected nonFiniteTerminalMetrics on overflowing returnRate")
            return
        }
    }

    @Test("C7 & startTick: rejects pre-start/future ops without pre-filtering and raw invalid fees")
    func c7_playableLowerBoundAndNoPreFiltering() {
        let candles = Self.makeM1Candles([10.0, 10.0, 10.0, 10.0, 10.0, 10.0])
        #expect(LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 100_000.0, feeSnapshot: Self.standardFees, ops: [],
            allCandles: candles, tickRange: LedgerTickRange(startTick: 2, cutoffTick: 1, maxTick: 5), mode: .v3Versioned
        ) == .failure(.invalidPlayableBounds))

        let playableRange = LedgerTickRange(startTick: 2, cutoffTick: 4, maxTick: 5)
        let preStartBuy = Self.makeBuyOp(tick: 1, price: 10.0, shares: 100, fees: Self.standardFees)
        #expect(LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 100_000.0, feeSnapshot: Self.standardFees, ops: [preStartBuy],
            allCandles: candles, tickRange: playableRange, mode: .v3Versioned
        ) == .failure(.invalidPlayableBounds))

        let validBuy = Self.makeBuyOp(tick: 2, price: 10.0, shares: 100, fees: Self.standardFees)
        let futureSell = Self.makeSellOp(tick: 5, price: 10.0, shares: 100, fees: Self.standardFees)
        #expect(LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 100_000.0, feeSnapshot: Self.standardFees, ops: [validBuy, futureSell],
            allCandles: candles, tickRange: playableRange, mode: .v3Versioned
        ) == .failure(.invalidPlayableBounds))

        for badFee in [FeeSnapshot(commissionRate: -0.0001, minCommissionEnabled: false),
                       FeeSnapshot(commissionRate: .nan, minCommissionEnabled: false)] {
            let res = LedgerKernel.validateOperation(
                validBuy, cash: 100_000.0, position: PositionManager(),
                feeSnapshot: badFee, tickRange: playableRange, mode: .v3Versioned
            )
            guard case .failure(.invalidFeeSnapshot) = res else {
                Issue.record("expected invalidFeeSnapshot")
                return
            }
        }

        let overInt32Buy = Self.makeBuyOp(tick: 2, price: 0.01, shares: Int(Int32.max) + 1, fees: Self.zeroFees)
        let overInt32Res = LedgerKernel.validateOperation(
            overInt32Buy, cash: 1e20, position: PositionManager(),
            feeSnapshot: Self.zeroFees, tickRange: playableRange, mode: .v3Versioned
        )
        guard case .failure(.dbCorrupted) = overInt32Res else {
            Issue.record("expected dbCorrupted for shares > Int32.max")
            return
        }
    }

    @Test("verifyExactSettlementWithoutCandles accepts valid v1 settlement and rejects forged counts/drift")
    func verifyExactSettlementWithoutCandles_tamperGuards() {
        let opening = 100_000.0
        let buy = Self.makeBuyOp(tick: 1, price: 10.0, shares: 1_000, fees: Self.standardFees)
        let sell = Self.makeSellOp(tick: 5, price: 12.0, shares: 1_000, fees: Self.standardFees)
        let closing = (opening - buy.totalCost) + sell.totalCost
        let validOps = [buy, sell]
        let validRecord = Self.makeV1Record(
            openingCapital: opening, closingCash: closing, maxDrawdownRatio: -0.01, counts: (1, 1)
        )
        guard case .success = LedgerKernel.verifyExactSettlementWithoutCandles(
            record: validRecord, ops: validOps, expectedOpeningCapital: opening
        ) else {
            Issue.record("valid v1 record should pass candle-free verification")
            return
        }

        let swappedCount = Self.makeV1Record(
            openingCapital: opening, closingCash: closing, maxDrawdownRatio: -0.01, counts: (2, 0)
        )
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: swappedCount, ops: validOps, expectedOpeningCapital: opening
        ) == .failure(.dbCorrupted))

        let openShareRec = Self.makeV1Record(
            openingCapital: opening, closingCash: opening - buy.totalCost, maxDrawdownRatio: 0.0, counts: (1, 0)
        )
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: openShareRec, ops: [buy], expectedOpeningCapital: opening
        ) == .failure(.dbCorrupted))

        let driftedClosing = Self.makeV1Record(
            openingCapital: opening, closingCash: closing.nextUp, maxDrawdownRatio: -0.01, counts: (1, 1)
        )
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: driftedClosing, ops: validOps, expectedOpeningCapital: opening
        ) == .failure(.dbCorrupted))

        let zeroForgedCash = Self.makeV1Record(openingCapital: opening, closingCash: 0.0, maxDrawdownRatio: 0.0)
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: zeroForgedCash, ops: [], expectedOpeningCapital: opening
        ) == .failure(.dbCorrupted))

        let zeroForgedDrawdown = Self.makeV1Record(openingCapital: opening, closingCash: opening, maxDrawdownRatio: -0.1)
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: zeroForgedDrawdown, ops: [], expectedOpeningCapital: opening
        ) == .failure(.dbCorrupted))
    }

    @Test("verifyExactSettlementWithoutCandles enforces bounds, raw fees, metadata, and finite metrics")
    func verifyExactSettlementWithoutCandles_boundsAndMetadataGuards() {
        let opening = 100_000.0
        let buy = Self.makeBuyOp(tick: 1, price: 10.0, shares: 1_000, fees: Self.standardFees)
        let sell = Self.makeSellOp(tick: 5, price: 12.0, shares: 1_000, fees: Self.standardFees)
        let validRecord = Self.makeV1Record(
            openingCapital: opening, closingCash: (opening - buy.totalCost) + sell.totalCost,
            maxDrawdownRatio: -0.01, counts: (1, 1)
        )

        let outOfRangeOp = Self.makeSellOp(tick: 6, price: 12.0, shares: 1_000, fees: Self.standardFees)
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: validRecord, ops: [buy, outOfRangeOp], expectedOpeningCapital: opening
        ) == .failure(.invalidPlayableBounds))

        let rawNegFeeRec = Self.makeV1Record(
            openingCapital: opening, closingCash: opening, maxDrawdownRatio: 0.0,
            fees: FeeSnapshot(commissionRate: -0.001, minCommissionEnabled: false)
        )
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: rawNegFeeRec, ops: [], expectedOpeningCapital: opening
        ) == .failure(.invalidFeeSnapshot))

        let wrongSchema = Self.makeV1Record(
            openingCapital: opening, closingCash: opening, maxDrawdownRatio: 0.0, schemaVersion: 2
        )
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: wrongSchema, ops: [], expectedOpeningCapital: opening
        ) == .failure(.dbCorrupted))

        let missingRevision = Self.makeV1Record(
            openingCapital: opening, closingCash: opening, maxDrawdownRatio: 0.0, epochRevision: nil
        )
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: missingRevision, ops: [], expectedOpeningCapital: opening
        ) == .failure(.dbCorrupted))

        let tinyBuyOp = Self.makeBuyOp(tick: 0, price: 1e-308, shares: 100, fees: Self.zeroFees)
        let hugeSellOp = Self.makeSellOp(tick: 1, price: 100.0, shares: 100, fees: Self.zeroFees)
        let openingTiny = 1e-305
        let closingHuge = (openingTiny - tinyBuyOp.totalCost) + hugeSellOp.totalCost
        let nonFiniteRetRecord = Self.makeV1Record(
            openingCapital: openingTiny, closingCash: closingHuge, maxDrawdownRatio: 0.0,
            counts: (1, 1), fees: Self.zeroFees, finalTick: 1
        )
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: nonFiniteRetRecord, ops: [tinyBuyOp, hugeSellOp], expectedOpeningCapital: openingTiny
        ) == .failure(.nonFiniteTerminalMetrics))
    }
}
