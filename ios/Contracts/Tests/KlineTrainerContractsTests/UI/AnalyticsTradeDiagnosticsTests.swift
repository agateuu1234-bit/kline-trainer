import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("AnalyticsTradeDiagnostics")
struct AnalyticsTradeDiagnosticsTests {

    private func makeRecord(id: Int64, profit: Double) -> (id: Int64, record: TrainingRecord) {
        let record = TrainingRecord(
            id: id,
            trainingSetFilename: "diag.sqlite",
            createdAt: id * 1_000,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2023,
            startMonth: 5,
            totalCapital: 100_000,
            profit: profit,
            returnRate: profit / 100_000,
            maxDrawdown: -0.02,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 320
        )
        return (id: id, record: record)
    }

    private func makeOp(
        tick: Int,
        direction: TradeDirection,
        price: Double,
        shares: Int,
        tier: PositionTier = .tier1,
        commission: Double = 5.0,
        stampDuty: Double = 0.0,
        totalCost: Double = 999_999.0
    ) -> TradeOperation {
        TradeOperation(
            globalTick: tick,
            period: .m3,
            direction: direction,
            price: price,
            shares: shares,
            positionTier: tier,
            commission: commission,
            stampDuty: stampDuty,
            totalCost: totalCost,
            createdAt: 1_700_000_000
        )
    }

    @Test("单笔买入卖出：真实手续费仅计 commission+stampDuty（不取 totalCost），精确匹配持仓与盈亏")
    func singleBuySellFeeMatchedDurationAndRealFees() {
        let winSession = makeRecord(id: 1, profit: 1_000)
        // Buy 100 @ 10.0 tick 10, fee 5; Sell 100 @ 12.0 tick 90 (hold 80 ticks = 1.0 天), comm 5 + duty 2
        // netPnL = 200 - 12 = +188 > 0
        let winOps = [
            makeOp(tick: 10, direction: .buy, price: 10.0, shares: 100, commission: 5.0, stampDuty: 0.0, totalCost: 1_005.0),
            makeOp(tick: 90, direction: .sell, price: 12.0, shares: 100, commission: 5.0, stampDuty: 2.0, totalCost: 1_193.0),
        ]
        // Loss session: Buy 100 @ 10.0 tick 10, Sell 100 @ 8.0 tick 170 (hold 160 ticks = 2.0 天), comm 5 + duty 1
        let lossSession = makeRecord(id: 2, profit: -206)
        let lossOps = [
            makeOp(tick: 10, direction: .buy, price: 10.0, shares: 100, commission: 5.0, stampDuty: 0.0, totalCost: 1_005.0),
            makeOp(tick: 170, direction: .sell, price: 8.0, shares: 100, commission: 5.0, stampDuty: 1.0, totalCost: 794.0),
        ]

        let totalProfit = 1_000.0 - 206.0
        let diag = AnalyticsTradeDiagnostics.build(
            records: [winSession, lossSession],
            opsByRecordId: [1: winOps, 2: lossOps],
            totalProfit: totalProfit
        )

        #expect(diag.hasTradeSamples == true)
        #expect(diag.winAvgTicks == 80)
        #expect(diag.lossAvgTicks == 160)
        #expect(diag.winDurationText == "1.0 天")
        #expect(diag.lossDurationText == "2.0 天")
        #expect(diag.holdRatioText == "0.50")
        #expect(diag.holdVerdict == .takeProfitFastHoldLoss)

        // Real fees = (5+5+2) + (5+5+1) = 23.00 (never totalCost)
        #expect(abs(diag.totalCommission - 20.0) < 1e-6)
        #expect(abs(diag.totalStampDuty - 3.0) < 1e-6)
        #expect(abs(diag.totalFees - 23.0) < 1e-6)
        #expect(diag.totalFeesText == "¥ 23.00")
        #expect(diag.avgFeePerSessionText == "¥ 11.50")
    }

    @Test("FIFO 分批加减仓按股数加权计算持仓时长")
    func fifoMultiBatchAddAndPartialSellWeightedDuration() {
        let session = makeRecord(id: 1, profit: 600)
        // Buy 100 @ 10 (tick 10), Buy 200 @ 10 (tick 30)
        // Sell 200 @ 12 (tick 70) -> 100*60 + 100*40 = 10000 / 200 = 50 ticks
        // Sell 100 @ 12 (tick 130) -> 100*100 / 100 = 100 ticks
        // Event avg across 2 win close events = (50 + 100) / 2 = 75 ticks
        let ops = [
            makeOp(tick: 10, direction: .buy, price: 10.0, shares: 100, commission: 1.0),
            makeOp(tick: 30, direction: .buy, price: 10.0, shares: 200, commission: 2.0),
            makeOp(tick: 70, direction: .sell, price: 12.0, shares: 200, commission: 2.0, stampDuty: 1.0),
            makeOp(tick: 130, direction: .sell, price: 12.0, shares: 100, commission: 1.0, stampDuty: 1.0),
        ]

        let diag = AnalyticsTradeDiagnostics.build(
            records: [session],
            opsByRecordId: [1: ops],
            totalProfit: 600
        )

        #expect(diag.winAvgTicks == 75)
        #expect(diag.lossAvgTicks == nil)
        #expect(diag.winDurationText == "3.8 小时") // 75 * 3 / 60 = 3.75 -> 3.8 小时
        #expect(diag.lossDurationText == "—")
        #expect(diag.holdRatioText == "—")
        #expect(diag.holdVerdict == .noBilateralSample)
    }

    @Test("局终 tier5 强平卖出同样参与 FIFO 配对与手续费统计")
    func forceCloseTier5SellPairsWithPriorBuys() {
        let session = makeRecord(id: 10, profit: -150)
        let ops = [
            makeOp(tick: 20, direction: .buy, price: 15.0, shares: 100, tier: .tier3, commission: 5.0),
            makeOp(tick: 100, direction: .sell, price: 13.5, shares: 100, tier: .tier5, commission: 5.0, stampDuty: 1.35),
        ]

        let diag = AnalyticsTradeDiagnostics.build(
            records: [session],
            opsByRecordId: [10: ops],
            totalProfit: -150
        )

        #expect(diag.winAvgTicks == nil)
        #expect(diag.lossAvgTicks == 80)
        #expect(diag.lossDurationText == "1.0 天")
        #expect(abs(diag.totalFees - 11.35) < 1e-6)
        #expect(diag.feeToGrossProfitText == "—")
        #expect(diag.feeToGrossProfitSubtitle == "毛利为负")
    }

    @Test("严禁跨局 FIFO 配对：第一局未平仓买单绝不与第二局卖单撮合")
    func crossSessionLotsNeverLeak() {
        let s1 = makeRecord(id: 1, profit: 0)
        let s2 = makeRecord(id: 2, profit: 0)
        let ops: [Int64: [TradeOperation]] = [
            1: [makeOp(tick: 5, direction: .buy, price: 10.0, shares: 100, commission: 5.0)],
            2: [makeOp(tick: 25, direction: .sell, price: 12.0, shares: 100, commission: 5.0, stampDuty: 1.0)],
        ]

        let diag = AnalyticsTradeDiagnostics.build(records: [s1, s2], opsByRecordId: ops, totalProfit: 0)
        #expect(diag.winAvgTicks == nil)
        #expect(diag.lossAvgTicks == nil)
        #expect(diag.holdVerdict == .noBilateralSample)
        // Still counts actual fees paid
        #expect(abs(diag.totalFees - 11.0) < 1e-6)
    }

    @Test("异常成交防护：跳过非法价格股数、oversell 截断、负 tick 归零、打平容差 1e-6")
    func malformedOpsOversellNegativeTickUnclosedLots() {
        let s1 = makeRecord(id: 1, profit: 500)
        let ops = [
            // Malformed skipped
            makeOp(tick: 1, direction: .buy, price: .nan, shares: 100, commission: 10.0),
            makeOp(tick: 2, direction: .buy, price: -5.0, shares: 100, commission: 10.0),
            makeOp(tick: 3, direction: .buy, price: 10.0, shares: 0, commission: 10.0),
            // Out-of-order buy tick 50 & sell tick 30 (negative delta clamped to 0, netPnL == 0 flat)
            makeOp(tick: 50, direction: .buy, price: 10.0, shares: 100, commission: 0.0),
            makeOp(tick: 30, direction: .sell, price: 10.0, shares: 150, commission: 0.0), // oversell 50 ignored
            // Unclosed buy left at end of session
            makeOp(tick: 70, direction: .buy, price: 10.0, shares: 100, commission: 2.0),
        ]

        let diag = AnalyticsTradeDiagnostics.build(records: [s1], opsByRecordId: [1: ops], totalProfit: 500)
        #expect(diag.winAvgTicks == nil)
        #expect(diag.lossAvgTicks == nil)
        // Only valid op commissions summed (2.0)
        #expect(abs(diag.totalFees - 2.0) < 1e-6)
    }

    @Test("时长单位换算（天数/小时/分钟）与持仓比诊断标签阈值")
    func durationUnitFormattingAndHoldVerdictThresholds() {
        // Win = 5 ticks -> 15 分钟; Loss = 30 ticks -> 1.5 小时; holdRatio = 5/30 = 0.17 (< 0.75)
        let sFast = makeRecord(id: 1, profit: 100)
        let opsFast = [
            makeOp(tick: 10, direction: .buy, price: 10.0, shares: 100, commission: 0),
            makeOp(tick: 15, direction: .sell, price: 12.0, shares: 100, commission: 0),
            makeOp(tick: 20, direction: .buy, price: 10.0, shares: 100, commission: 0),
            makeOp(tick: 50, direction: .sell, price: 8.0, shares: 100, commission: 0),
        ]
        let diagFast = AnalyticsTradeDiagnostics.build(records: [sFast], opsByRecordId: [1: opsFast], totalProfit: 100)
        #expect(diagFast.winDurationText == "15 分钟")
        #expect(diagFast.lossDurationText == "1.5 小时")
        #expect(diagFast.holdVerdict == .takeProfitFastHoldLoss)

        // Balanced: 80 vs 80 -> 1.00
        let opsBal = [
            makeOp(tick: 0, direction: .buy, price: 10.0, shares: 100, commission: 0),
            makeOp(tick: 80, direction: .sell, price: 12.0, shares: 100, commission: 0),
            makeOp(tick: 100, direction: .buy, price: 10.0, shares: 100, commission: 0),
            makeOp(tick: 180, direction: .sell, price: 8.0, shares: 100, commission: 0),
        ]
        let diagBal = AnalyticsTradeDiagnostics.build(records: [sFast], opsByRecordId: [1: opsBal], totalProfit: 100)
        #expect(diagBal.holdRatioText == "1.00")
        #expect(diagBal.holdVerdict == .balanced)

        // Cut loss hold win: win 160 vs loss 80 -> 2.00 (> 1.25)
        let opsGood = [
            makeOp(tick: 0, direction: .buy, price: 10.0, shares: 100, commission: 0),
            makeOp(tick: 160, direction: .sell, price: 12.0, shares: 100, commission: 0),
            makeOp(tick: 200, direction: .buy, price: 10.0, shares: 100, commission: 0),
            makeOp(tick: 280, direction: .sell, price: 8.0, shares: 100, commission: 0),
        ]
        let diagGood = AnalyticsTradeDiagnostics.build(records: [sFast], opsByRecordId: [1: opsGood], totalProfit: 100)
        #expect(diagGood.holdRatioText == "2.00")
        #expect(diagGood.holdVerdict == .cutLossHoldWin)
    }

    @Test("手续费磨损：毛利为负防除零降级与万分比综合费率")
    func feeDragGrossProfitZeroOrNegativeGuardAndBlendedBp() {
        let s1 = makeRecord(id: 1, profit: 90) // + 10 fees -> grossProfit = 100, fee ratio = 10.00%
        let opsPositive = [
            makeOp(tick: 10, direction: .buy, price: 10.0, shares: 1_000, commission: 5.0, stampDuty: 0.0), // notional 10,000
            makeOp(tick: 90, direction: .sell, price: 10.0, shares: 1_000, commission: 3.0, stampDuty: 2.0), // notional 10,000
        ]
        let diagPos = AnalyticsTradeDiagnostics.build(records: [s1], opsByRecordId: [1: opsPositive], totalProfit: 90)
        // totalFees = 10, grossProfit = 100 -> 10.00%, totalNotional = 20,000 -> 万 5.00
        #expect(diagPos.feeToGrossProfitText == "10.00%")
        #expect(diagPos.feeToGrossProfitSubtitle == "占毛盈利比")
        #expect(diagPos.blendedFeeBpText == "万 5.00")
        #expect(diagPos.commissionPercentText == "80%")
        #expect(diagPos.stampDutyPercentText == "20%")

        // Gross profit <= 0 -> "—" + "毛利为负"
        let sLoss = makeRecord(id: 2, profit: -50) // grossProfit = -40 <= 0
        let diagNeg = AnalyticsTradeDiagnostics.build(records: [sLoss], opsByRecordId: [2: opsPositive], totalProfit: -50)
        #expect(diagNeg.feeToGrossProfitText == "—")
        #expect(diagNeg.feeToGrossProfitSubtitle == "毛利为负")
        #expect(diagNeg.blendedFeeBpText == "万 5.00")

        // No ops at all -> blendedFeeBpText == "—"
        let diagEmpty = AnalyticsTradeDiagnostics.build(records: [s1], opsByRecordId: [:], totalProfit: 0)
        #expect(diagEmpty.blendedFeeBpText == "—")
        #expect(diagEmpty.feeToGrossProfitText == "—")
        #expect(diagEmpty.feeToGrossProfitSubtitle == "毛利为负")
    }

    @Test("v3 原子时钟归一化（240 根 1m = 1.0 天）、v2/v3 混算、去缓存重算与未知时钟排除")
    func v3NormalizedDuration_mixedV2AndV3_postEviction_andUnsupportedClock() {
        let recV3 = TrainingRecord(
            id: 11, trainingSetFilename: "evicted_v3.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_000, stockCode: "999003", stockName: "测试V3",
            startYear: 2026, startMonth: 1, totalCapital: 100_000, profit: 200,
            returnRate: 0.002, maxDrawdown: -0.01, buyCount: 1, sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            finalTick: 300
        )
        // v3: 240 ticks of 1m == 240 minutes == 1.0 天
        let opsV3 = [
            makeOp(tick: 10, direction: .buy, price: 10.0, shares: 100, commission: 1.0),
            makeOp(tick: 250, direction: .sell, price: 12.0, shares: 100, commission: 1.0, stampDuty: 1.0),
        ]
        let diagV3 = AnalyticsTradeDiagnostics.build(
            records: [(11, recV3)], opsByRecordId: [11: opsV3], totalProfit: 200
        )
        #expect(diagV3.hasUnsupportedClockRecords == false)
        #expect(diagV3.hold.winAvgMinutes == 240.0)
        #expect(diagV3.winAvgTicks == 80.0)
        #expect(diagV3.winDurationText == "1.0 天")

        // Mixed v2 (80 ticks * 3m = 240m) + v3 (120 ticks * 1m = 120m) -> mean 180m = "3.0 小时"
        let recV2 = makeRecord(id: 12, profit: 200) // default schemaVersion = 2
        let opsV2 = [
            makeOp(tick: 0, direction: .buy, price: 10.0, shares: 100, commission: 1.0),
            makeOp(tick: 80, direction: .sell, price: 12.0, shares: 100, commission: 1.0),
        ]
        let opsV3Short = [
            makeOp(tick: 0, direction: .buy, price: 10.0, shares: 100, commission: 1.0),
            makeOp(tick: 120, direction: .sell, price: 12.0, shares: 100, commission: 1.0),
        ]
        let diagMixed = AnalyticsTradeDiagnostics.build(
            records: [(11, recV3), recV2],
            opsByRecordId: [11: opsV3Short, 12: opsV2],
            totalProfit: 400
        )
        #expect(diagMixed.hasUnsupportedClockRecords == false)
        #expect(diagMixed.hold.winAvgMinutes == 180.0)
        #expect(diagMixed.winDurationText == "3.0 小时")

        // Unsupported schemaVersion 99 -> excluded from duration aggregation + flag true
        let recUnknown = TrainingRecord(
            id: 99, trainingSetFilename: "future.sqlite", trainingSetSchemaVersion: 99,
            createdAt: 2_000, stockCode: "999099", stockName: "未来版",
            startYear: 2027, startMonth: 1, totalCapital: 100_000, profit: 500,
            returnRate: 0.005, maxDrawdown: 0, buyCount: 1, sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            finalTick: 100
        )
        let diagWithUnknown = AnalyticsTradeDiagnostics.build(
            records: [(11, recV3), (99, recUnknown)],
            opsByRecordId: [11: opsV3, 99: opsV2],
            totalProfit: 700
        )
        #expect(diagWithUnknown.hasUnsupportedClockRecords == true)
        #expect(diagWithUnknown.hold.winAvgMinutes == 240.0)
        #expect(diagWithUnknown.winDurationText == "1.0 天")
    }
}
