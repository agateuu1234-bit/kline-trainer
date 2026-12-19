import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("LedgerKernel C1-C7 & Candle-Free Settlement Verification")
struct LedgerKernelTests {

    private static let zeroFees = FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false)
    private static let standardFees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    private static func makeM1Candles(_ closes: [Double], startDatetime: Int64 = 1_000) -> [Period: [KLineCandle]] {
        let m1 = closes.enumerated().map { idx, close in
            KLineCandle(
                period: .m1,
                datetime: startDatetime + Int64(idx) * 60,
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

    private static func makeBuyOp(
        tick: Int,
        price: Double,
        shares: Int,
        fees: FeeSnapshot,
        period: Period = .m1,
        createdAt: Int64 = 1_000
    ) -> TradeOperation {
        let notional = price * Double(shares)
        let rawCommission = notional * fees.commissionRate
        let commission = (fees.minCommissionEnabled && rawCommission < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount
            : rawCommission
        let totalCost = notional + commission
        return TradeOperation(
            globalTick: tick,
            period: period,
            direction: .buy,
            price: price,
            shares: shares,
            positionTier: .tier5,
            commission: commission,
            stampDuty: 0.0,
            totalCost: totalCost,
            createdAt: createdAt
        )
    }

    private static func makeSellOp(
        tick: Int,
        price: Double,
        shares: Int,
        fees: FeeSnapshot,
        period: Period = .m1,
        createdAt: Int64 = 1_000
    ) -> TradeOperation {
        let notional = price * Double(shares)
        let rawCommission = notional * fees.commissionRate
        let commission = (fees.minCommissionEnabled && rawCommission < TradeCalculator.minCommissionAmount)
            ? TradeCalculator.minCommissionAmount
            : rawCommission
        let stampDuty = notional * TradeCalculator.stampDutyRate
        let proceeds = (notional - commission) - stampDuty
        return TradeOperation(
            globalTick: tick,
            period: period,
            direction: .sell,
            price: price,
            shares: shares,
            positionTier: .tier5,
            commission: commission,
            stampDuty: stampDuty,
            totalCost: proceeds,
            createdAt: createdAt
        )
    }

    private static func makeV1Record(
        openingCapital: Double,
        closingCash: Double,
        maxDrawdownRatio: Double,
        counts: (buy: Int, sell: Int) = (0, 0),
        fees: FeeSnapshot = standardFees,
        finalTick: Int = 1
    ) -> TrainingRecord {
        let normalizedClosing = LedgerNumericBounds.normalizedZero(closingCash)
        let profit = LedgerNumericBounds.normalizedZero(normalizedClosing - openingCapital)
        let returnRate = LedgerNumericBounds.normalizedZero(profit / openingCapital)
        return TrainingRecord(
            id: 1,
            trainingSetFilename: "999003.SZ_1774972800.sqlite",
            trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_000,
            stockCode: "999003",
            stockName: "测试标的",
            startYear: 2026,
            startMonth: 1,
            totalCapital: openingCapital,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: maxDrawdownRatio,
            buyCount: counts.buy,
            sellCount: counts.sell,
            feeSnapshot: fees,
            finalTick: finalTick,
            closingCash: closingCash,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: 1, revision: 1)
    }

    @Test("mode mapping isolates .v2Legacy, .m1HistoricalRead, and .v3Versioned")
    func modeMapping() {
        #expect(LedgerKernel.mode(forSchemaVersion: 2, writerVersion: nil) == .v2Legacy)
        #expect(LedgerKernel.mode(forSchemaVersion: 3, writerVersion: nil) == .m1HistoricalRead)
        #expect(LedgerKernel.mode(forSchemaVersion: 3, writerVersion: 1) == .v3Versioned)
    }

    @Test("C1: 1e20 buy @ 1e14 then sell @ 0.0001 yields 99.95 and @ 0.02 yields 19990.0")
    func c1_largeOpeningExactResidualCash() throws {
        let cases: [(sellPrice: Double, expectedCash: Double)] = [
            (0.0001, 99.95),
            (0.02, 19_990.0)
        ]
        for (sellPrice, expectedCash) in cases {
            let opening = 1e20
            let candles = Self.makeM1Candles([1e14, sellPrice])
            let ops = [
                Self.makeBuyOp(tick: 0, price: 1e14, shares: 1_000_000, fees: Self.zeroFees),
                Self.makeSellOp(tick: 1, price: sellPrice, shares: 1_000_000, fees: Self.zeroFees)
            ]
            let range = LedgerTickRange(startTick: 0, cutoffTick: 1, maxTick: 1)
            let replay = try LedgerKernel.evaluateAtomicTickSchedule(
                openingCapital: opening,
                feeSnapshot: Self.zeroFees,
                ops: ops,
                allCandles: candles,
                tickRange: range,
                mode: .v3Versioned
            ).get()
            #expect(replay.position.shares == 0)
            #expect(replay.cash == expectedCash)
            #expect(replay.buyCount == 1)
            #expect(replay.sellCount == 1)
            #expect(replay.finalEquity == .finite(expectedCash))

            let account = LedgerSettlementAccount(
                openingCapital: opening,
                closingCash: expectedCash,
                feeSnapshot: Self.zeroFees,
                drawdown: replay.drawdown
            )
            let settlement = try LedgerKernel.evaluateSettlement(
                account: account,
                ops: ops,
                allCandles: candles,
                tickRange: range,
                mode: .v3Versioned
            ).get()
            #expect(settlement.profit == expectedCash - opening)

            let record = Self.makeV1Record(
                openingCapital: opening,
                closingCash: expectedCash,
                maxDrawdownRatio: settlement.maxDrawdownRatio,
                counts: (1, 1),
                fees: Self.zeroFees,
                finalTick: 1
            )
            let verified = try LedgerKernel.verifyExactSettlementWithoutCandles(
                record: record,
                ops: ops,
                expectedOpeningCapital: opening
            ).get()
            #expect(verified.closingCash == expectedCash)
            #expect(try record.resolvedClosingCash() == expectedCash)
        }
    }

    @Test("C2: 100 @ 0.01 rejects cash=2.0 and accepts cash=10.0 -> 5.9995")
    func c2_negativeProceedsAndForceCloseCashBoundary() throws {
        let sellOp = Self.makeSellOp(tick: 1, price: 0.01, shares: 100, fees: Self.standardFees)
        let expectedProceeds = (1.0 - 5.0) - (1.0 * 0.0005)
        #expect(sellOp.totalCost == expectedProceeds)
        #expect(sellOp.totalCost < 0.0)

        let heldPos = PositionManager(shares: 100, averageCost: 10.0, totalInvested: 1_000.0)

        let bounds = LedgerTickRange(startTick: 0, cutoffTick: 1)
        let failResult = LedgerKernel.validateOperation(
            sellOp,
            cash: 2.0,
            position: heldPos,
            feeSnapshot: Self.standardFees,
            tickRange: bounds,
            mode: .v3Versioned
        )
        #expect(failResult.failureReason == .negativeCashOnForceClose)

        let successResult = try LedgerKernel.validateOperation(
            sellOp,
            cash: 10.0,
            position: heldPos,
            feeSnapshot: Self.standardFees,
            tickRange: bounds,
            mode: .v3Versioned
        ).get()
        let expectedRemaining = 10.0 + expectedProceeds
        #expect(successResult.nextPosition.shares == 0)
        #expect(successResult.nextCash == expectedRemaining)
        #expect(abs(successResult.nextCash - 5.9995) < 1e-12)
    }

    @Test("C3: rejects 100000.nextDown / 5e-7 opening drift")
    func c3_rejectsExactOpeningDrift() {
        let baseRecord = Self.makeV1Record(
            openingCapital: 100_000.0, closingCash: 100_000.0, maxDrawdownRatio: 0.0, finalTick: 3
        )
        let ulpDriftedRecord = Self.makeV1Record(
            openingCapital: 100_000.0.nextDown, closingCash: 100_000.0, maxDrawdownRatio: 0.0, finalTick: 3
        )
        let smallDriftedRecord = Self.makeV1Record(
            openingCapital: 100_000.0 + 5e-7, closingCash: 100_000.0, maxDrawdownRatio: 0.0, finalTick: 3
        )
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: baseRecord, ops: [], expectedOpeningCapital: 100_000.0.nextDown
        ) == .failure(.dbCorrupted))
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: ulpDriftedRecord, ops: [], expectedOpeningCapital: 100_000.0
        ) == .failure(.dbCorrupted))
        #expect(LedgerKernel.verifyExactSettlementWithoutCandles(
            record: smallDriftedRecord, ops: [], expectedOpeningCapital: 100_000.0
        ) == .failure(.dbCorrupted))
    }

    @Test("C4: preserves 2^40 -> 7*2^35 + 2^-14 and ¥64 small balance with full 53-bit mantissa")
    func c4_exactMantissaAndSmallBalance() throws {
        let openingC4 = Double(1 << 40)
        let targetClosingC4 = 7.0 * Double(1 << 35) + pow(2.0, -14)
        let buyPriceC4 = Double(1 << 33)
        let sellPriceC4 = (pow(2.0, -14) / (1.0 - TradeCalculator.stampDutyRate)) / 100.0
        let opsC4 = [
            Self.makeBuyOp(tick: 0, price: buyPriceC4, shares: 100, fees: Self.zeroFees),
            Self.makeSellOp(tick: 1, price: sellPriceC4, shares: 100, fees: Self.zeroFees)
        ]
        let candlesC4 = Self.makeM1Candles([buyPriceC4, sellPriceC4])
        let rangeC4 = LedgerTickRange(startTick: 0, cutoffTick: 1, maxTick: 1)
        let replayC4 = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: openingC4, feeSnapshot: Self.zeroFees, ops: opsC4,
            allCandles: candlesC4, tickRange: rangeC4, mode: .v3Versioned
        ).get()
        #expect(replayC4.cash == targetClosingC4)
        #expect(openingC4 + LedgerNumericBounds.normalizedZero(targetClosingC4 - openingC4) != targetClosingC4)

        let settlementC4 = try LedgerKernel.evaluateSettlement(
            account: LedgerSettlementAccount(
                openingCapital: openingC4, closingCash: targetClosingC4,
                feeSnapshot: Self.zeroFees, drawdown: replayC4.drawdown
            ),
            ops: opsC4, allCandles: candlesC4, tickRange: rangeC4, mode: .v3Versioned
        ).get()
        let recordC4 = Self.makeV1Record(
            openingCapital: openingC4, closingCash: targetClosingC4,
            maxDrawdownRatio: settlementC4.maxDrawdownRatio, counts: (1, 1), fees: Self.zeroFees
        )
        let verifiedC4 = try LedgerKernel.verifyExactSettlementWithoutCandles(
            record: recordC4, ops: opsC4, expectedOpeningCapital: openingC4
        ).get()
        #expect(verifiedC4.closingCash == targetClosingC4)

        let opening64 = 64.0
        let buy64 = Self.makeBuyOp(tick: 0, price: 0.5, shares: 100, fees: Self.standardFees)
        let sell64 = Self.makeSellOp(tick: 1, price: 0.6, shares: 100, fees: Self.standardFees)
        let expected64 = (64.0 - (50.0 + 5.0)) + ((60.0 - 5.0) - 60.0 * 0.0005)
        let replay64 = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: opening64, feeSnapshot: Self.standardFees, ops: [buy64, sell64],
            allCandles: Self.makeM1Candles([0.5, 0.6]), tickRange: rangeC4, mode: .v3Versioned
        ).get()
        #expect(replay64.cash == expected64)
        let rec64 = Self.makeV1Record(
            openingCapital: opening64, closingCash: expected64,
            maxDrawdownRatio: -(replay64.drawdown.maxDrawdown / replay64.drawdown.peakCapital),
            counts: (1, 1), fees: Self.standardFees
        )
        let verified64 = try LedgerKernel.verifyExactSettlementWithoutCandles(
            record: rec64, ops: [buy64, sell64], expectedOpeningCapital: opening64
        ).get()
        #expect(verified64.closingCash == expected64)
    }

    @Test("C5: penultimate flat into 1e306 terminal bar settles cleanly; 0 ops at terminal tick is valid")
    func c5_penultimateFlatAndZeroOpsValid() throws {
        let candles = Self.makeM1Candles([10.0, 10.0, 1e306])
        let ops = [
            Self.makeBuyOp(tick: 0, price: 10.0, shares: 100, fees: Self.standardFees),
            Self.makeSellOp(tick: 1, price: 10.0, shares: 100, fees: Self.standardFees)
        ]
        let range = LedgerTickRange(startTick: 0, cutoffTick: 2, maxTick: 2)
        let replay = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 10_000.0, feeSnapshot: Self.standardFees, ops: ops,
            allCandles: candles, tickRange: range, mode: .v3Versioned
        ).get()
        #expect(replay.position.shares == 0)
        #expect(replay.finalEquity == .finite(replay.cash))
        let settlement = try LedgerKernel.evaluateSettlement(
            account: LedgerSettlementAccount(
                openingCapital: 10_000.0, closingCash: replay.cash,
                feeSnapshot: Self.standardFees, drawdown: replay.drawdown
            ),
            ops: ops, allCandles: candles, tickRange: range, mode: .v3Versioned
        ).get()
        #expect(settlement.profit.isFinite)

        let zeroReplay = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: 10_000.0, feeSnapshot: Self.standardFees, ops: [],
            allCandles: candles, tickRange: range, mode: .v3Versioned
        ).get()
        #expect(zeroReplay.cash == 10_000.0)
        let zeroSettlement = try LedgerKernel.evaluateSettlement(
            account: LedgerSettlementAccount(
                openingCapital: 10_000.0, closingCash: 10_000.0,
                feeSnapshot: Self.standardFees, drawdown: zeroReplay.drawdown
            ),
            ops: [], allCandles: candles, tickRange: range, mode: .v3Versioned
        ).get()
        #expect(zeroSettlement.profit == 0.0)
        #expect(zeroSettlement.returnRate == 0.0)
        #expect(zeroSettlement.maxDrawdownRatio == 0.0)
        #expect(zeroSettlement.maxDrawdownRatio.bitPattern == 0.0.bitPattern)
    }

    @Test("Finding 3 parity: 1e12 zero-commission 2e9 buy x2 -> 4e9 cumulative accepted, sell x2 settles 999_998_000_000.0, >Int32.max single op rejected")
    func cumulative4e9_crossLanguageParityWithPython() throws {
        let opening = 1e12
        let candles = Self.makeM1Candles([1.0, 1.0, 1.0, 1.0, 1.0])
        let range = LedgerTickRange(startTick: 0, cutoffTick: 3, maxTick: 4)
        let ops: [TradeOperation] = [
            Self.makeBuyOp(tick: 0, price: 1.0, shares: 2_000_000_000, fees: Self.zeroFees),
            Self.makeBuyOp(tick: 1, price: 1.0, shares: 2_000_000_000, fees: Self.zeroFees),
            Self.makeSellOp(tick: 2, price: 1.0, shares: 2_000_000_000, fees: Self.zeroFees),
            Self.makeSellOp(tick: 3, price: 1.0, shares: 2_000_000_000, fees: Self.zeroFees)
        ]

        let replayed = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: opening,
            feeSnapshot: Self.zeroFees,
            ops: ops,
            allCandles: candles,
            tickRange: range,
            mode: .v3Versioned
        ).get()
        #expect(replayed.cash == 999_998_000_000.0)
        #expect(replayed.position.shares == 0)
        #expect(replayed.buyCount == 2)
        #expect(replayed.sellCount == 2)
        let ddRatio = replayed.drawdown.peakCapital > 0
            ? LedgerNumericBounds.normalizedZero(-replayed.drawdown.maxDrawdown / replayed.drawdown.peakCapital)
            : 0.0
        #expect(ddRatio == -2e-6)

        // Verify mid-flight 4e9 cumulative position at tick 1
        let midRange = LedgerTickRange(startTick: 0, cutoffTick: 1, maxTick: 4)
        let midReplayed = try LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: opening,
            feeSnapshot: Self.zeroFees,
            ops: Array(ops.prefix(2)),
            allCandles: candles,
            tickRange: midRange,
            mode: .v3Versioned
        ).get()
        #expect(midReplayed.position.shares == 4_000_000_000)

        let record = Self.makeV1Record(
            openingCapital: opening,
            closingCash: 999_998_000_000.0,
            maxDrawdownRatio: -2e-6,
            counts: (2, 2),
            fees: Self.zeroFees,
            finalTick: 3
        )
        let settlement = try LedgerKernel.verifyExactSettlementWithoutCandles(
            record: record,
            ops: ops,
            expectedOpeningCapital: opening
        ).get()
        #expect(settlement.closingCash == 999_998_000_000.0)
        #expect(settlement.profit == -2_000_000.0)
        #expect(settlement.returnRate == -2e-6)
        #expect(settlement.buyCount == 2)
        #expect(settlement.sellCount == 2)

        // Strict single-operation > Int32.max still rejected
        let oversizedOp = Self.makeBuyOp(tick: 0, price: 1.0, shares: Int(Int32.max) + 100, fees: Self.zeroFees)
        let singleFail = LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: opening,
            feeSnapshot: Self.zeroFees,
            ops: [oversizedOp],
            allCandles: candles,
            tickRange: LedgerTickRange(startTick: 0, cutoffTick: 0, maxTick: 4),
            mode: .v3Versioned
        )
        #expect(singleFail.failureReason == .dbCorrupted)

        // Swift Int.max cumulative overflow guard preserved
        let nearMaxPos = PositionManager(shares: Int.max - 100, averageCost: 1.0, totalInvested: Double(Int.max - 100))
        #expect(LedgerKernel.commitBuyPosition(nearMaxPos, shares: 200, totalCost: 200.0) == nil)
    }
}

private extension Result {
    var failureReason: Failure? {
        if case .failure(let reason) = self { return reason }
        return nil
    }
}
