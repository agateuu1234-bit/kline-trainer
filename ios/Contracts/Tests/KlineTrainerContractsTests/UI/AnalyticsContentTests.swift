import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("AnalyticsContent")
struct AnalyticsContentTests {

    private func makeRecord(
        id: Int64?,
        createdAt: Int64 = 1_700_000_000,
        stockCode: String = "600519",
        stockName: String = "贵州茅台",
        totalCapital: Double = 100_000,
        profit: Double = 0,
        returnRate: Double = 0,
        maxDrawdown: Double = 0,
        buyCount: Int = 1,
        sellCount: Int = 1
    ) -> TrainingRecord {
        TrainingRecord(
            id: id,
            trainingSetFilename: "analytics.sqlite",
            createdAt: createdAt,
            stockCode: stockCode,
            stockName: stockName,
            startYear: 2023,
            startMonth: 6,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: maxDrawdown,
            buyCount: buyCount,
            sellCount: sellCount,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 160
        )
    }

    private func makeOp(tick: Int, direction: TradeDirection, price: Double, shares: Int, commission: Double) -> TradeOperation {
        TradeOperation(
            globalTick: tick,
            period: .m3,
            direction: direction,
            price: price,
            shares: shares,
            positionTier: .tier1,
            commission: commission,
            stampDuty: 0,
            totalCost: Double(shares) * price,
            createdAt: 1_700_000_000
        )
    }

    @Test("空历史返回安全空态")
    func emptyRecordsYieldsEmptyState() {
        let content = AnalyticsContent.build(records: [], opsByRecordId: [:], range: .all)
        #expect(content.isEmpty == true)
        #expect(content.sessionCount == 0)
        #expect(content.equityPoints.isEmpty)
        #expect(content.extremes.bestSessions.isEmpty)
        #expect(content.extremes.worstSessions.isEmpty)
        #expect(content.overview.profitFactorText == "—")
        #expect(content.diagnostics.holdVerdict == .noBilateralSample)
    }

    @Test("单局历史优雅降级：单点居中不崩溃")
    func singleSessionDegradesGracefullyWithoutConnectingLines() {
        let r = makeRecord(id: 1, totalCapital: 100_000, profit: 5_000, returnRate: 0.05, maxDrawdown: -0.02)
        let content = AnalyticsContent.build(records: [r], opsByRecordId: [:], range: .all)

        #expect(content.isEmpty == false)
        #expect(content.sessionCount == 1)
        #expect(content.equityPoints.count == 1)
        #expect(content.equityPoints[0].x == 0.5)
        #expect(content.equityPoints[0].sequenceNumber == 1)
        #expect(content.overview.totalProfitSign == .positive)
        #expect(content.overview.totalProfitText == "¥ 5,000")
        #expect(content.overview.cumReturnRateText == "5.00%")
        #expect(content.overview.profitFactorText == "—")
    }

    @Test("范围切片保留全历史 1-based 序号（.last10 取最新 10 局）")
    func rangeFilteringPreservesFullHistorySequenceNumbers() {
        let records = (1...15).map { idx in
            makeRecord(
                id: Int64(idx),
                createdAt: Int64(idx) * 1_000,
                profit: Double(idx * 100),
                returnRate: 0.01
            )
        }
        let all = AnalyticsContent.build(records: records, opsByRecordId: [:], range: .all)
        let last10 = AnalyticsContent.build(records: records, opsByRecordId: [:], range: .last10)

        #expect(all.sessionCount == 15)
        #expect(all.equityPoints.map(\.sequenceNumber) == Array(1...15))
        #expect(last10.sessionCount == 10)
        #expect(last10.equityPoints.map(\.sequenceNumber) == Array(6...15))
    }

    @Test("5 档收益率直方图精确覆盖边界（-0.05 / -0.0 / 0 / 0.05）")
    func returnBucketsCoverExactBoundaries() {
        let records = [
            makeRecord(id: 1, createdAt: 1, profit: -6_000, returnRate: -0.06), // 大亏 >5%
            makeRecord(id: 2, createdAt: 2, profit: -5_000, returnRate: -0.05), // 小亏 (-0.05 <= r < 0)
            makeRecord(id: 3, createdAt: 3, profit: -0.0, returnRate: -0.0),    // 持平
            makeRecord(id: 4, createdAt: 4, profit: 0.0, returnRate: 0.0),      // 持平
            makeRecord(id: 5, createdAt: 5, profit: 5_000, returnRate: 0.05),   // 小赚 (0 < r <= 0.05)
            makeRecord(id: 6, createdAt: 6, profit: 6_000, returnRate: 0.06),   // 大赚 >5%
        ]
        let content = AnalyticsContent.build(records: records, opsByRecordId: [:], range: .all)
        let counts = content.distribution.buckets.map(\.count)
        #expect(counts == [1, 1, 2, 1, 1])
    }

    @Test("全赢/全亏时盈亏比降级为 —，平局打断连胜与连败")
    func profitFactorDegradesWhenAllWinOrAllLossAndStreaksBreakOnFlat() {
        let allWins = [
            makeRecord(id: 1, createdAt: 1, profit: 1_000, returnRate: 0.01),
            makeRecord(id: 2, createdAt: 2, profit: 2_000, returnRate: 0.02),
        ]
        let winOnly = AnalyticsContent.build(records: allWins, opsByRecordId: [:], range: .all)
        #expect(winOnly.overview.profitFactorText == "—")
        #expect(winOnly.distribution.avgLossText == "—")

        // Win, Win, Flat, Win, Loss, Loss, Loss
        let mixed = [
            makeRecord(id: 1, createdAt: 1, profit: 300, returnRate: 0.01),
            makeRecord(id: 2, createdAt: 2, profit: 300, returnRate: 0.01),
            makeRecord(id: 3, createdAt: 3, profit: 0, returnRate: 0),
            makeRecord(id: 4, createdAt: 4, profit: 600, returnRate: 0.02),
            makeRecord(id: 5, createdAt: 5, profit: -100, returnRate: -0.01),
            makeRecord(id: 6, createdAt: 6, profit: -100, returnRate: -0.01),
            makeRecord(id: 7, createdAt: 7, profit: -200, returnRate: -0.02),
        ]
        let mixContent = AnalyticsContent.build(records: mixed, opsByRecordId: [:], range: .all)
        #expect(mixContent.discipline.maxWinStreak == 2)
        #expect(mixContent.discipline.maxLossStreak == 3)
        // avgWin = (300+300+600)/3 = 400; avgLoss = (100+100+200)/3 = 133.33 -> 3.00
        #expect(mixContent.overview.profitFactorText == "3.00")
    }

    @Test("风控纪律：回撤绝对值无符号、交易节奏 %.1f、空仓局统计与仅 .saved 计入复盘覆盖率")
    func disciplineMetricsTrackAbsMaxDrawdownFlatSessionsAndSavedOnlyReviews() {
        let records = [
            makeRecord(id: 1, createdAt: 1, profit: 1_000, returnRate: 0.01, maxDrawdown: -0.10, buyCount: 2, sellCount: 1),
            makeRecord(id: 2, createdAt: 2, profit: 0, returnRate: 0, maxDrawdown: -0.02, buyCount: 0, sellCount: 0),
            makeRecord(id: 3, createdAt: 3, profit: -500, returnRate: -0.005, maxDrawdown: 0.06, buyCount: 4, sellCount: 2),
        ]
        let markers: [Int64: ReviewMarker] = [
            1: .saved,
            2: .inProgress,
            3: .none,
        ]
        let content = AnalyticsContent.build(records: records, opsByRecordId: [:], range: .all, reviewMarkers: markers)

        #expect(content.discipline.maxDrawdownText == "10.00%")
        #expect(content.discipline.avgDrawdownText == "局均回撤 6.00%")
        #expect(content.discipline.flatSessionCount == 1)
        #expect(content.discipline.tradeTempoText == "2.0 / 1.0")
        #expect(content.discipline.reviewedCount == 1)
        #expect(content.discipline.reviewCoverageText == "33%")
    }

    @Test("极值清单：Top 2 最佳与最差严格互斥；全持平展示安全文案")
    func extremesAreDisjointAndAllFlatProducesEmptyLists() {
        let mixed = [
            makeRecord(id: 1, createdAt: 1, stockName: "A", profit: 5_000, returnRate: 0.05),
            makeRecord(id: 2, createdAt: 2, stockName: "B", profit: 2_000, returnRate: 0.02),
            makeRecord(id: 3, createdAt: 3, stockName: "C", profit: 8_000, returnRate: 0.08),
            makeRecord(id: 4, createdAt: 4, stockName: "D", profit: -3_000, returnRate: -0.03),
            makeRecord(id: 5, createdAt: 5, stockName: "E", profit: -9_000, returnRate: -0.09),
            makeRecord(id: 6, createdAt: 6, stockName: "F", profit: 0, returnRate: 0),
        ]
        let content = AnalyticsContent.build(records: mixed, opsByRecordId: [:], range: .all)
        #expect(content.extremes.bestSessions.map(\.recordId) == [3, 1])
        #expect(content.extremes.bestSessions.map(\.badgeLabel) == ["最佳", "次佳"])
        #expect(content.extremes.worstSessions.map(\.recordId) == [5, 4])
        #expect(content.extremes.worstSessions.map(\.badgeLabel) == ["最差", "警示"])
        #expect(Set(content.extremes.bestSessions.map(\.recordId))
            .isDisjoint(with: Set(content.extremes.worstSessions.map(\.recordId))))

        let allFlat = [
            makeRecord(id: 10, createdAt: 1, profit: 0, returnRate: 0),
            makeRecord(id: 11, createdAt: 2, profit: -0.0, returnRate: -0.0),
        ]
        let flatContent = AnalyticsContent.build(records: allFlat, opsByRecordId: [:], range: .all)
        #expect(flatContent.extremes.bestSessions.isEmpty)
        #expect(flatContent.extremes.worstSessions.isEmpty)
        #expect(flatContent.extremes.allFlatMessage == "当前区间全部局次均为持平，暂无盈亏极值记录")
    }

    @Test("非有限值安全剔除，全部格式化输出严禁出现正负号")
    func nonFiniteRecordsDroppedSafelyAndZeroSignedStringsAnywhere() {
        let records = [
            makeRecord(id: nil, createdAt: 1, profit: 100), // dropped
            makeRecord(id: 1, createdAt: 2, profit: .nan),   // dropped
            makeRecord(id: 2, createdAt: 3, profit: .infinity), // dropped
            makeRecord(id: 3, createdAt: 4, profit: -0.0, returnRate: -0.0, maxDrawdown: -0.0),
            makeRecord(id: 4, createdAt: 5, profit: -2_500, returnRate: -0.025, maxDrawdown: -0.042),
        ]
        let content = AnalyticsContent.build(records: records, opsByRecordId: [:], range: .all)

        #expect(content.sessionCount == 2)
        let textsToCheck = [
            content.overview.totalProfitText,
            content.overview.cumReturnRateText,
            content.overview.winRateText,
            content.overview.profitFactorText,
            content.overview.expectancyText,
            content.discipline.maxDrawdownText,
            content.discipline.avgDrawdownText,
            content.distribution.avgWinText,
            content.distribution.avgLossText,
            content.diagnostics.totalFeesText,
            content.diagnostics.feeToGrossProfitText,
        ] + content.extremes.worstSessions.flatMap { [$0.profitText, $0.returnRateText, $0.drawdownText] }

        for text in textsToCheck {
            #expect(!text.contains("+"), "禁止正号: \(text)")
            #expect(!text.contains("-"), "禁止负号: \(text)")
        }
    }

    @Test("诊断模块严格随区间切片（.last10 排除前 5 局逐笔成交）")
    func diagnosticsScopedToSelectedRange() {
        var ops: [Int64: [TradeOperation]] = [:]
        let records = (1...15).map { idx -> TrainingRecord in
            let rid = Int64(idx)
            let isOld = idx <= 5
            ops[rid] = [
                makeOp(tick: 10, direction: .buy, price: 10.0, shares: 100, commission: isOld ? 100.0 : 5.0),
                makeOp(tick: isOld ? 170 : 90, direction: .sell, price: 12.0, shares: 100, commission: isOld ? 100.0 : 5.0),
            ]
            return makeRecord(id: rid, createdAt: rid * 1_000, profit: 200, returnRate: 0.002)
        }

        let last10 = AnalyticsContent.build(records: records, opsByRecordId: ops, range: .last10)
        // Only latest 10 sessions (each 10.0 commission, 80 ticks hold -> 1.0 天)
        #expect(abs(last10.diagnostics.totalFees - 100.0) < 1e-6)
        #expect(last10.diagnostics.winAvgTicks == 80)
        #expect(last10.diagnostics.winDurationText == "1.0 天")
    }
}
