import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("AnalyticsEpochCareer")
struct AnalyticsEpochCareerTests {

    private let utc = TimeZone(secondsFromGMT: 0) ?? .current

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
        sellCount: Int = 1,
        epochId: Int64? = 1
    ) -> TrainingRecord {
        TrainingRecord(
            id: id,
            trainingSetFilename: "epoch.sqlite",
            createdAt: createdAt,
            stockCode: stockCode,
            stockName: stockName,
            startYear: 2024,
            startMonth: 5,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: maxDrawdown,
            buyCount: buyCount,
            sellCount: sellCount,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 160
        ).withEpoch(id: epochId)
    }

    private func makeOp(
        tick: Int,
        direction: TradeDirection,
        price: Double,
        shares: Int,
        commission: Double
    ) -> TradeOperation {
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

    @Test("单期 .all 模式与首页资产卡 100% 对齐并锚定权威余额（含触底局）")
    func singleEpochAllMatchesHomeAndAnchorsAuthoritativeBalance() {
        let initial = 1_000_000.0
        let authBalance = 1_089_123.45
        let records = [
            makeRecord(id: 1, createdAt: 100, totalCapital: 1_000_000, profit: 50_000, returnRate: 0.05),
            makeRecord(id: 2, createdAt: 200, totalCapital: 1_050_000, profit: 39_123.45, returnRate: 0.03726),
        ]
        let home = HomeContent(
            statistics: (totalCount: 2, winCount: 2, currentCapital: authBalance),
            configuredCapital: authBalance,
            records: records,
            sessionContext: HomeSessionContext(hasPending: false, hasCachedSets: true, replaySlotRecordId: nil, reviewMarkers: [:]),
            options: HomeContentOptions(initialCapital: initial, availableCacheCount: 4, activeEpochTitle: "第 1 期", archivedEpochCount: 0),
            timeZone: utc
        )
        let analytics = AnalyticsContent.build(
            records: records,
            opsByRecordId: [:],
            range: .all,
            reviewMarkers: [:],
            options: AnalyticsBuildOptions(
                equityMode: .capital,
                epochInitialCapital: initial,
                authoritativeBalance: authBalance
            )
        )

        #expect(analytics.overview.cumReturnRateText == home.cumulativeReturnRateText)
        #expect(analytics.overview.cumReturnSign == home.cumulativeReturnSign)
        #expect(analytics.overview.totalProfitText == "¥ 89,123")
        #expect(analytics.overview.totalProfitSign == .positive)
        #expect(analytics.equityPoints.last?.settledCapitalText == "¥ 1,089,123")

        // 触底破产局：账面 rawProfit 为 -120_000 但权威余额停在 0，Hero 与末端点仍以权威余额为准
        let bankruptRecord = makeRecord(id: 10, createdAt: 300, totalCapital: 100_000, profit: -120_000, returnRate: -1.2)
        let bankruptAnalytics = AnalyticsContent.build(
            records: [bankruptRecord],
            opsByRecordId: [:],
            range: .all,
            reviewMarkers: [:],
            options: AnalyticsBuildOptions(
                equityMode: .capital,
                epochInitialCapital: 100_000,
                authoritativeBalance: 0
            )
        )
        #expect(bankruptAnalytics.overview.totalProfitText == "¥ 100,000")
        #expect(bankruptAnalytics.overview.cumReturnRateText == "100.00%")
        #expect(bankruptAnalytics.overview.totalProfitSign == .negative)
        #expect(bankruptAnalytics.equityPoints.last?.settledCapitalText == "¥ 0")
    }

    @Test("同秒结算多局按 id ASC 确定性排序")
    func sameSecondRecordsSortDeterministicallyByIdAsc() {
        let sameTs: Int64 = 1_700_000_999
        let records = [
            makeRecord(id: 2, createdAt: sameTs, stockName: "第二条", profit: 2_000, returnRate: 0.02),
            makeRecord(id: 1, createdAt: sameTs, stockName: "第一条", profit: 1_000, returnRate: 0.01),
        ]
        let content = AnalyticsContent.build(records: records, opsByRecordId: [:], range: .all)
        #expect(content.equityPoints.map(\.id) == [1, 2])
        #expect(content.equityPoints.map(\.sequenceNumber) == [1, 2])
    }

    @Test(".greatestFiniteMagnitude 相加溢出样本安全剔除且不产生 NaN")
    func greatestFiniteMagnitudeOverflowDroppedWithoutNaN() {
        let overflow = makeRecord(
            id: 1,
            createdAt: 100,
            totalCapital: .greatestFiniteMagnitude,
            profit: .greatestFiniteMagnitude,
            returnRate: 0.1
        )
        let valid = makeRecord(id: 2, createdAt: 200, totalCapital: 100_000, profit: 5_000, returnRate: 0.05)

        let content = AnalyticsContent.build(records: [overflow, valid], opsByRecordId: [:], range: .all)
        #expect(content.sessionCount == 1)
        #expect(content.equityPoints.count == 1)
        #expect(content.equityPoints[0].id == 2)
        #expect(content.equityPoints[0].x.isFinite)
        #expect(content.equityPoints[0].y.isFinite)
        #expect(content.overview.baselineNormalizedY.isFinite)
    }

    @Test("全部记录异常被过滤时仍保留权威 Hero 账目保底（hasAuthoritativeHero）")
    func allFilteredEpochWithAuthoritativeInputsPopulatesHero() {
        let corruptOnly = [
            makeRecord(id: 1, createdAt: 100, profit: .nan, returnRate: .nan)
        ]
        let content = AnalyticsContent.build(
            records: corruptOnly,
            opsByRecordId: [:],
            range: .all,
            reviewMarkers: [:],
            options: AnalyticsBuildOptions(
                equityMode: .capital,
                epochInitialCapital: 1_000_000,
                authoritativeBalance: 950_000
            )
        )
        #expect(content.isEmpty == true)
        #expect(content.equityPoints.isEmpty)
        #expect(content.hasAuthoritativeHero == true)
        #expect(content.overview.totalProfitText == "¥ 50,000")
        #expect(content.overview.totalProfitSign == .negative)
        #expect(content.overview.cumReturnRateText == "5.00%")
        #expect(content.overview.cumReturnSign == .negative)
    }

    @Test("全生涯 .normalizedNAV：基准 1.00 复利、极值钳位、收益率盈亏比与局均收益")
    func normalizedNavCareerCompoundingClampingAndKpis() {
        let records = [
            makeRecord(id: 1, createdAt: 100, totalCapital: 100_000, profit: 20_000, returnRate: 0.20, epochId: 1),
            makeRecord(id: 2, createdAt: 200, totalCapital: 200_000, profit: -20_000, returnRate: -0.10, epochId: 2),
        ]
        let content = AnalyticsContent.build(
            records: records,
            opsByRecordId: [:],
            range: .all,
            reviewMarkers: [:],
            options: AnalyticsBuildOptions(equityMode: .normalizedNAV)
        )

        // 1.00 * 1.20 * 0.90 = 1.08 -> 1.08 / 8.00%
        #expect(content.overview.equityMode == .normalizedNAV)
        #expect(content.overview.heroTitleText == "全生涯复利净值 (基准 1.00)")
        #expect(content.overview.heroPrimaryText == "1.08")
        #expect(content.overview.cumReturnRateText == "8.00%")
        #expect(content.overview.cumReturnSign == .positive)
        #expect(content.overview.totalProfitSign == .positive)
        #expect(content.overview.thirdKPILabel == "局均收益")
        // avgWinRate = 0.20, avgLossRate = 0.10 -> payoff = 2.00; avgReturn = 0.05 -> 5.00%
        #expect(content.overview.profitFactorText == "2.00")
        #expect(content.overview.expectancyText == "5.00%")
        #expect(content.overview.expectancySign == .positive)
        #expect(content.distribution.avgWinText == "20.00%")
        #expect(content.distribution.avgLossText == "10.00%")
        #expect(content.equityPoints.map(\.settledCapitalText) == ["净值 1.20", "净值 1.08"])
        #expect(content.equityPoints.map(\.sessionProfitText) == ["20.00%", "10.00%"])
        assertZeroSigns(in: content)

        // 超大收益率钳位在 1e12 且爆仓复利归零不下穿 0
        let huge = makeRecord(id: 10, createdAt: 300, profit: 100, returnRate: 1e20)
        let floored = makeRecord(id: 11, createdAt: 400, profit: -200, returnRate: -2.0)
        let clamped = AnalyticsContent.build(
            records: [huge],
            opsByRecordId: [:],
            range: .all,
            options: AnalyticsBuildOptions(equityMode: .normalizedNAV)
        )
        #expect(clamped.equityPoints.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        #expect(clamped.overview.baselineNormalizedY.isFinite)
        #expect(clamped.overview.cumReturnRateText.hasSuffix("%"))

        let bankruptNav = AnalyticsContent.build(
            records: [floored],
            opsByRecordId: [:],
            range: .all,
            options: AnalyticsBuildOptions(equityMode: .normalizedNAV)
        )
        #expect(bankruptNav.overview.heroPrimaryText == "0.00")
        #expect(bankruptNav.overview.cumReturnRateText == "100.00%")
        #expect(bankruptNav.overview.cumReturnSign == .negative)
    }

    @Test("全生涯 .normalizedNAV：Card 4 越过区间切片与样本过滤提前对全部已完成局算单局 FIFO")
    func careerDiagnosticsRunsPreEarlyReturnAcrossAllCompletedRecords() {
        var ops: [Int64: [TradeOperation]] = [:]
        // 15 局跨切片：前 5 局与后 10 局共同计入 Card 4
        let records = (1...15).map { idx -> TrainingRecord in
            let rid = Int64(idx)
            ops[rid] = [
                makeOp(tick: 10, direction: .buy, price: 10.0, shares: 100, commission: 5.0),
                makeOp(tick: 90, direction: .sell, price: 12.0, shares: 100, commission: 5.0),
            ]
            return makeRecord(id: rid, createdAt: rid * 100, profit: 200, returnRate: 0.02)
        }
        let last10Career = AnalyticsContent.build(
            records: records,
            opsByRecordId: ops,
            range: .last10,
            options: AnalyticsBuildOptions(equityMode: .normalizedNAV)
        )
        #expect(last10Career.sessionCount == 10)
        #expect(abs(last10Career.diagnostics.totalFees - 150.0) < 1e-6)
        #expect(last10Career.diagnostics.hasDiagnosticData == true)

        // 全员 returnRate = .nan 被主曲线过滤，但 id != nil 仍存在 -> Card 4 必须于早退前产出完整 FIFO + 货币毛利
        let corruptMetrics = [
            makeRecord(id: 101, createdAt: 100, profit: 200, returnRate: .nan, maxDrawdown: .nan),
            makeRecord(id: 102, createdAt: 200, profit: 200, returnRate: .nan, maxDrawdown: .nan),
        ]
        let corruptOps: [Int64: [TradeOperation]] = [
            101: [
                makeOp(tick: 10, direction: .buy, price: 10.0, shares: 100, commission: 10.0),
                makeOp(tick: 90, direction: .sell, price: 12.0, shares: 100, commission: 10.0),
            ],
            102: [
                makeOp(tick: 10, direction: .buy, price: 10.0, shares: 100, commission: 10.0),
                makeOp(tick: 170, direction: .sell, price: 12.0, shares: 100, commission: 10.0),
            ],
        ]
        let recovered = AnalyticsContent.build(
            records: corruptMetrics,
            opsByRecordId: corruptOps,
            range: .all,
            options: AnalyticsBuildOptions(equityMode: .normalizedNAV)
        )
        #expect(recovered.isEmpty == true)
        #expect(recovered.hasDiagnosticData == true)
        #expect(abs(recovered.diagnostics.totalFees - 40.0) < 1e-6)
        #expect(recovered.diagnostics.winAvgTicks == 120)
        // grossProfit = (200 + 200) + 40 = 440; fee/gross = 40/440 = 9.09%
        #expect(recovered.diagnostics.feeToGrossProfitText == "9.09%")
    }

    @Test("HomeContent 期次徽章、存档数、耗尽守卫与 0 局破产中性化")
    func homeContentEpochExtensionsAndZeroRecordBankruptcyBoundary() {
        let context = HomeSessionContext(hasPending: false, hasCachedSets: true, replaySlotRecordId: nil, reviewMarkers: [:])

        let bankruptZero = HomeContent(
            statistics: (totalCount: 0, winCount: 0, currentCapital: 0),
            configuredCapital: 0,
            records: [],
            sessionContext: context,
            options: HomeContentOptions(
                initialCapital: 100_000,
                availableCacheCount: 5,
                hasConfigError: false,
                activeEpochTitle: "第 2 期",
                archivedEpochCount: 1
            ),
            timeZone: utc
        )
        #expect(bankruptZero.configuredCapital == 0)
        #expect(bankruptZero.activeEpochBadgeText == "第 2 期")
        #expect(bankruptZero.archivedEpochCount == 1)
        #expect(bankruptZero.hasArchivedEpochs == true)
        #expect(bankruptZero.isCapitalExhausted == true)
        #expect(bankruptZero.totalCapital == "¥ 0.00")
        #expect(bankruptZero.capitalDeltaText == "¥ 0.00")
        #expect(bankruptZero.capitalDeltaSign == .zero)
        #expect(bankruptZero.cumulativeReturnRateText == "0.00%")
        #expect(bankruptZero.cumulativeReturnSign == .zero)

        let configErr = HomeContent(
            statistics: (totalCount: 0, winCount: 0, currentCapital: 0),
            configuredCapital: 0,
            records: [],
            sessionContext: context,
            options: HomeContentOptions(initialCapital: 100_000, hasConfigError: true),
            timeZone: utc
        )
        #expect(configErr.isCapitalExhausted == false)

        let healthy = HomeContent(
            statistics: (totalCount: 0, winCount: 0, currentCapital: 100_000),
            configuredCapital: 100_000,
            records: [],
            sessionContext: context,
            options: HomeContentOptions(initialCapital: 100_000),
            timeZone: utc
        )
        #expect(healthy.isBalanceAvailable == true)
        #expect(healthy.isCapitalExhausted == false)
        #expect(healthy.hasArchivedEpochs == false)

        let unavailable = HomeContent(
            statistics: (totalCount: 0, winCount: 0, currentCapital: 0),
            configuredCapital: 0,
            records: [],
            sessionContext: context,
            options: HomeContentOptions(initialCapital: 100_000, isBalanceAvailable: false),
            timeZone: utc
        )
        #expect(unavailable.isBalanceAvailable == false)
        #expect(unavailable.isCapitalExhausted == false)
        #expect(unavailable.totalCapital == "—")
        #expect(unavailable.capitalDeltaText == "—")
        #expect(unavailable.cumulativeReturnRateText == "—")
    }

    @Test("旧版含重置断点存档识别分段间隙与分段标题，正常连续期次无断点")
    func archivedLegacyResetGapAnnotatesDiscontinuityWhileContinuousEpochStaysSmooth() {
        // 断层夹具：第 1 局 100k -> +20k(120k)，第 2 局 50k -> +10k(60k)
        let gapRecords = [
            makeRecord(id: 1, createdAt: 100, totalCapital: 100_000, profit: 20_000, returnRate: 0.20, epochId: 1),
            makeRecord(id: 2, createdAt: 300, totalCapital: 50_000, profit: 10_000, returnRate: 0.20, epochId: 1),
        ]
        let gapAnalytics = AnalyticsContent.build(
            records: gapRecords,
            opsByRecordId: [:],
            range: .all,
            options: AnalyticsBuildOptions(equityMode: .capital, epochInitialCapital: 100_000)
        )
        #expect(gapAnalytics.overview.hasResetGapInCurve == true)
        #expect(gapAnalytics.overview.heroTitleText == "旧版分段累计盈亏 (CNY)")
        #expect(gapAnalytics.overview.totalProfitText == "¥ 30,000")
        #expect(gapAnalytics.equityPoints.count == 2)
        #expect(gapAnalytics.equityPoints[0].hasDiscontinuityBefore == false)
        #expect(gapAnalytics.equityPoints[1].hasDiscontinuityBefore == true)
        assertZeroSigns(in: gapAnalytics)

        // 连续正常期次无断点
        let continuousRecords = [
            makeRecord(id: 1, createdAt: 100, totalCapital: 100_000, profit: 20_000, returnRate: 0.20, epochId: 2),
            makeRecord(id: 2, createdAt: 300, totalCapital: 120_000, profit: 10_000, returnRate: 0.0833, epochId: 2),
        ]
        let smoothAnalytics = AnalyticsContent.build(
            records: continuousRecords,
            opsByRecordId: [:],
            range: .all,
            options: AnalyticsBuildOptions(equityMode: .capital, epochInitialCapital: 100_000)
        )
        #expect(smoothAnalytics.overview.hasResetGapInCurve == false)
        #expect(smoothAnalytics.overview.heroTitleText == "区间累计净盈亏 (CNY)")
        #expect(smoothAnalytics.equityPoints.allSatisfy { !$0.hasDiscontinuityBefore })

        // 连续期次存在正负 0.75e-6 亚精度抖动（相邻差 1.5e-6）及权威活跃期均不得误判为重置断点
        let jitterRecords = [
            makeRecord(id: 1, createdAt: 100, totalCapital: 100_000, profit: 20_000, returnRate: 0.20, epochId: 3),
            makeRecord(id: 2, createdAt: 200, totalCapital: 120_000 + 0.75e-6, profit: 5_000, returnRate: 0.04, epochId: 3),
            makeRecord(id: 3, createdAt: 300, totalCapital: 125_000 - 0.75e-6, profit: 5_000, returnRate: 0.04, epochId: 3),
        ]
        let archivedJitter = AnalyticsContent.build(
            records: jitterRecords,
            opsByRecordId: [:],
            range: .all,
            options: AnalyticsBuildOptions(equityMode: .capital, epochInitialCapital: 100_000)
        )
        #expect(archivedJitter.overview.hasResetGapInCurve == false)
        #expect(archivedJitter.overview.heroTitleText == "区间累计净盈亏 (CNY)")
        #expect(archivedJitter.equityPoints.allSatisfy { !$0.hasDiscontinuityBefore })

        let authoritativeActive = AnalyticsContent.build(
            records: jitterRecords,
            opsByRecordId: [:],
            range: .all,
            options: AnalyticsBuildOptions(
                equityMode: .capital,
                epochInitialCapital: 100_000,
                authoritativeBalance: 130_000
            )
        )
        #expect(authoritativeActive.overview.hasResetGapInCurve == false)
        #expect(authoritativeActive.overview.heroTitleText == "区间累计净盈亏 (CNY)")
        #expect(authoritativeActive.equityPoints.allSatisfy { !$0.hasDiscontinuityBefore })

        // 5e-6 账本开局断点（超过 1e-6 账本容差）在 .all 与切片后 .last10 均能准确识别断点
        var mismatch5e6Records: [TrainingRecord] = (1...11).map { idx in
            makeRecord(
                id: Int64(idx),
                createdAt: Int64(idx * 100),
                totalCapital: 100_000 + Double(idx - 1) * 1_000,
                profit: 1_000,
                returnRate: 0.01,
                epochId: 4
            )
        }
        mismatch5e6Records.append(
            makeRecord(
                id: 12,
                createdAt: 1_200,
                totalCapital: 111_000 + 5e-6,
                profit: 1_000,
                returnRate: 0.01,
                epochId: 4
            )
        )
        for testRange in [AnalyticsRange.all, AnalyticsRange.last10] {
            let mismatchAnalytics = AnalyticsContent.build(
                records: mismatch5e6Records,
                opsByRecordId: [:],
                range: testRange,
                options: AnalyticsBuildOptions(equityMode: .capital, epochInitialCapital: 100_000)
            )
            #expect(mismatchAnalytics.overview.hasResetGapInCurve == true)
            #expect(mismatchAnalytics.overview.heroTitleText == "旧版分段累计盈亏 (CNY)")
            #expect(mismatchAnalytics.equityPoints.last?.hasDiscontinuityBefore == true)
        }
    }

    private func assertZeroSigns(in content: AnalyticsContent) {
        let texts = [
            content.overview.heroPrimaryText,
            content.overview.totalProfitText,
            content.overview.cumReturnRateText,
            content.overview.profitFactorText,
            content.overview.expectancyText,
            content.distribution.avgWinText,
            content.distribution.avgLossText,
            content.discipline.maxDrawdownText,
            content.discipline.avgDrawdownText,
            content.diagnostics.totalFeesText,
            content.diagnostics.feeToGrossProfitText,
        ] + content.equityPoints.flatMap { [$0.settledCapitalText, $0.sessionProfitText] }
            + content.extremes.bestSessions.flatMap { [$0.profitText, $0.returnRateText, $0.drawdownText] }
            + content.extremes.worstSessions.flatMap { [$0.profitText, $0.returnRateText, $0.drawdownText] }

        for text in texts {
            #expect(!text.contains("+"), "禁止正号: \(text)")
            #expect(!text.contains("-"), "禁止负号: \(text)")
        }
    }
}
