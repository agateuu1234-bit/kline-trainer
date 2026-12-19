// ios/Contracts/Tests/KlineTrainerContractsTests/UI/HomeContentTests.swift
// Spec: kline_trainer_plan_v1.5.md §6.1 L849-899 + docs/superpowers/specs/2026-06-07-wave2-u1-home-view-design.md §五
// 平台无关：只 import Foundation（host swift test 直跑，不需 Catalyst）。

import Testing
import Foundation
@testable import KlineTrainerContracts

@Suite("HomeContent host tests")
struct HomeContentTests {

    // MARK: - Fixtures

    /// 固定偏移时区（无 DST/历史 tz-db 怪异，纯偏移算术，host 测试确定性最强）。
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let plus8 = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeRecord(
        id: Int64? = 1,
        createdAt: Int64 = 1_710_532_800,   // 2024-03-15 20:00:00 UTC
        stockCode: String = "600519",
        stockName: String = "贵州茅台",
        startYear: Int = 2021,
        startMonth: Int = 8,
        totalCapital: Double = 102_345.67,
        profit: Double = 2_345.67,
        returnRate: Double = 0.0234
    ) -> TrainingRecord {
        TrainingRecord(
            id: id, trainingSetFilename: "f.sqlite", createdAt: createdAt,
            stockCode: stockCode, stockName: stockName, startYear: startYear, startMonth: startMonth,
            totalCapital: totalCapital, profit: profit, returnRate: returnRate, maxDrawdown: -0.05,
            buyCount: 1, sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 100)
    }

    private func makeContent(
        totalCount: Int = 3, winCount: Int = 2, currentCapital: Double = 108_900.00,
        configuredCapital: Double = 100_000,
        records: [TrainingRecord] = [], hasPending: Bool = false, hasCachedSets: Bool = true,
        timeZone: TimeZone? = nil
    ) -> HomeContent {
        HomeContent(
            statistics: (totalCount: totalCount, winCount: winCount, currentCapital: currentCapital),
            configuredCapital: configuredCapital, records: records,
            hasPending: hasPending, hasCachedSets: hasCachedSets,
            replaySlotRecordId: nil, reviewMarkers: [:],
            timeZone: timeZone ?? utc)
    }

    // MARK: - 统计栏 §6.1.1

    @Test("总局次取 statistics.totalCount")
    func totalSessionsCount() {
        #expect(makeContent(totalCount: 3).totalSessions == "3 局")
        #expect(makeContent(totalCount: 0).totalSessions == "0 局")
    }

    @Test("胜率正常四舍五入")
    func winRateNormal() {
        #expect(makeContent(totalCount: 3, winCount: 2).winRate == "67%")   // 66.67→67
        #expect(makeContent(totalCount: 2, winCount: 1).winRate == "50%")
    }

    @Test("D7 胜率 .5 边界双判别锚（toNearestOrAwayFromZero，banker's 会 FAIL）")
    func winRateHalfBoundaryDiscriminates() {
        // 1/8=12.5：toNearestOrEven→12 / awayFromZero→13
        #expect(makeContent(totalCount: 8, winCount: 1).winRate == "13%")
        // 5/8=62.5：toNearestOrEven→62 / awayFromZero→63
        #expect(makeContent(totalCount: 8, winCount: 5).winRate == "63%")
    }

    @Test("D2 胜率 totalCount==0 → 破折号（不杜撰 0%）")
    func winRateZeroGames() {
        #expect(makeContent(totalCount: 0, winCount: 0).winRate == "—")
    }

    @Test("胜率全胜 100% / 全败 0%")
    func winRateExtremes() {
        #expect(makeContent(totalCount: 8, winCount: 8).winRate == "100%")
        #expect(makeContent(totalCount: 5, winCount: 0).winRate == "0%")
    }

    @Test("RFC-A D6：totalCount>0 时当前资金用权威 configuredCapital，非派生 currentCapital")
    func capitalUsesAuthoritative() {
        let c = HomeContent(statistics: (totalCount: 3, winCount: 1, currentCapital: 999_999),
                            configuredCapital: 100_000, records: [],
                            hasPending: false, hasCachedSets: false,
                            replaySlotRecordId: nil, reviewMarkers: [:])
        #expect(c.totalCapital == "¥ 100,000.00")   // 权威 settings 值，非派生 999_999
    }

    @Test("D6 总资金恒用权威 configuredCapital（非 statistics.currentCapital 派生）")
    func totalCapitalUsesConfigured() {
        // totalCount>0 且 currentCapital≠configuredCapital → 仍显 configuredCapital
        #expect(makeContent(totalCount: 3, currentCapital: 108_900, configuredCapital: 100_000)
            .totalCapital == "¥ 100,000.00")
        // configuredCapital 格式：¥ 带空格 + 千分位 + 2 位小数
        #expect(makeContent(totalCount: 1, currentCapital: 0, configuredCapital: 108_900)
            .totalCapital == "¥ 108,900.00")
    }

    @Test("D6 零局总资金用 configuredCapital（统一路径，无需特判 totalCount==0）")
    func totalCapitalZeroGameFallback() {
        #expect(makeContent(totalCount: 0, currentCapital: 0, configuredCapital: 100_000)
            .totalCapital == "¥ 100,000.00")
    }

    @Test("D6 reset 后 totalCount>0 仍显 configuredCapital（reset 保留记录，不被末条派生值污染）")
    func totalCapitalAfterResetKeepsConfigured() {
        // 模拟 reset 后：有 3 条记录（currentCapital 为末条派生），但 configuredCapital 已重置回 10 万
        #expect(makeContent(totalCount: 3, currentCapital: 150_000, configuredCapital: 100_000)
            .totalCapital == "¥ 100,000.00")
    }

    @Test("超大 configuredCapital 用千分位不科学记数")
    func totalCapitalLarge() {
        #expect(makeContent(totalCount: 1, configuredCapital: 12_345_678.99).totalCapital == "¥ 12,345,678.99")
    }

    // MARK: - 按钮 §6.1.2

    @Test("hasPending → 继续训练 + isResuming")
    func buttonResuming() {
        let c = makeContent(hasPending: true)
        #expect(c.primaryActionLabel == "继续训练")
        #expect(c.isResuming == true)
    }

    @Test("无 pending → 开始训练 + 非 resuming")
    func buttonStart() {
        let c = makeContent(hasPending: false)
        #expect(c.primaryActionLabel == "开始训练")
        #expect(c.isResuming == false)
    }

    @Test("hasCachedSets 透传")
    func hasCachedSetsPassthrough() {
        #expect(makeContent(hasCachedSets: true).hasCachedSets == true)
        #expect(makeContent(hasCachedSets: false).hasCachedSets == false)
    }

    // MARK: - 历史列表 §6.1.3

    @Test("空历史 → isHistoryEmpty + rows 空")
    func emptyHistory() {
        let c = makeContent(records: [])
        #expect(c.isHistoryEmpty == true)
        #expect(c.rows.isEmpty)
    }

    @Test("D10 排序 createdAt 从新到旧；createdAt 相等用 id desc 兜底")
    func historySorted() {
        let r1 = makeRecord(id: 10, createdAt: 100)
        let r2 = makeRecord(id: 20, createdAt: 300)
        let r3 = makeRecord(id: 30, createdAt: 300)   // 与 r2 同 createdAt
        let c = makeContent(records: [r1, r2, r3])
        // 期望：createdAt desc → 300 组在前；同 300 内 id desc → 30 先于 20；最后 100
        #expect(c.rows.map(\.id) == [30, 20, 10])
    }

    @Test("D12 id==nil 记录被 compactMap 跳过，不 trap")
    func nilIdRecordSkipped() {
        let valid = makeRecord(id: 5, createdAt: 200)
        let nilId = makeRecord(id: nil, createdAt: 999)
        let c = makeContent(records: [valid, nilId])
        #expect(c.rows.map(\.id) == [5])         // 只剩合法记录
        #expect(c.rows.count == 1)
    }

    @Test("M2 totalSessions 取 statistics.totalCount，与 rows.count 刻意不等（compactMap 跳 nil）")
    func totalSessionsSourceIsolation() {
        let c = makeContent(totalCount: 3, records: [
            makeRecord(id: 1, createdAt: 100), makeRecord(id: nil, createdAt: 200)])
        #expect(c.totalSessions == "3 局")   // 来自 statistics
        #expect(c.rows.count == 1)            // 2 输入 − 1 nil-id（compactMap 后），证明二者解耦
    }

    @Test("行字段格式（stock 全角括号 / stockName / stockCode / startMonth / totalCapital / settledCapital）")
    func rowFields() {
        let c = makeContent(records: [makeRecord(stockCode: "600519", stockName: "贵州茅台",
                                                 startYear: 2021, startMonth: 8,
                                                 totalCapital: 102_345.67, profit: 2_345.67)])
        let row = c.rows[0]
        #expect(row.stock == "贵州茅台（600519）")
        #expect(row.stockName == "贵州茅台")
        #expect(row.stockCode == "600519")
        #expect(row.startMonth == "2021年08月")
        #expect(row.totalCapital == "¥ 102,345.67")
        #expect(row.settledCapital == "¥ 104,691.34")

        let nonFinite = makeContent(records: [makeRecord(id: 2, totalCapital: .nan, profit: 100),
                                              makeRecord(id: 3, totalCapital: 100, profit: .infinity),
                                              makeRecord(id: 4, totalCapital: 100, profit: -500)])
        #expect(nonFinite.rows.first(where: { $0.id == 2 })?.settledCapital == "—")
        #expect(nonFinite.rows.first(where: { $0.id == 3 })?.settledCapital == "—")
        #expect(nonFinite.rows.first(where: { $0.id == 4 })?.settledCapital == "¥ 0.00")
    }

    @Test("行 dateTime 固定时区格式化（D5 禁默认）")
    func rowDateTimePinnedTZ() {
        // createdAt 1_710_532_800 = 2024-03-15 20:00:00 UTC
        let c = makeContent(records: [makeRecord(createdAt: 1_710_532_800)], timeZone: utc)
        #expect(c.rows[0].dateTime == "2024-03-15 20:00")
    }

    @Test("D5 跨时区：同 createdAt 在 UTC vs +8 落不同日期/小时")
    func rowDateTimeCrossTimezone() {
        let r = [makeRecord(createdAt: 1_710_532_800)]
        let inUTC = makeContent(records: r, timeZone: utc).rows[0].dateTime
        let inPlus8 = makeContent(records: r, timeZone: plus8).rows[0].dateTime
        #expect(inUTC == "2024-03-15 20:00")
        #expect(inPlus8 == "2024-03-16 04:00")   // +8h 跨日
        #expect(inUTC != inPlus8)
    }

    @Test("§4.1.1 盈亏正：无符号 ¥ 金额（rate%）精确串")
    func profitAndRatePositive() {
        let c = makeContent(records: [makeRecord(profit: 2_345.67, returnRate: 0.0234)])
        #expect(c.rows[0].profitAndRate == "¥ 2,345.67（2.34%）")
        #expect(!c.rows[0].profitAndRate.contains("+"))
        #expect(!c.rows[0].profitAndRate.contains("-"))
    }

    @Test("§4.1.1 盈亏负：无符号 ¥ 金额（rate%）精确串")
    func profitAndRateNegative() {
        let c = makeContent(records: [makeRecord(profit: -1_234.56, returnRate: -0.0123)])
        #expect(c.rows[0].profitAndRate == "¥ 1,234.56（1.23%）")
        #expect(!c.rows[0].profitAndRate.contains("+"))
        #expect(!c.rows[0].profitAndRate.contains("-"))
    }

    @Test("§4.1.1 双零：无符号 ¥ 0.00（0.00%）")
    func profitAndRateDoubleZero() {
        let c = makeContent(records: [makeRecord(profit: 0, returnRate: 0)])
        #expect(c.rows[0].profitAndRate == "¥ 0.00（0.00%）")
    }

    @Test("M3 混合零：profit/returnRate 无符号独立归零（含 signed-zero）")
    func profitAndRateMixedZero() {
        let a = makeContent(records: [makeRecord(profit: -0.0, returnRate: 0.0234)])
        #expect(a.rows[0].profitAndRate == "¥ 0.00（2.34%）")
        #expect(a.rows[0].sign == .zero)
        let b = makeContent(records: [makeRecord(profit: 2_345.67, returnRate: -0.0)])
        #expect(b.rows[0].profitAndRate == "¥ 2,345.67（0.00%）")
        #expect(b.rows[0].sign == .positive)
    }

    @Test("D8 ULP：returnRate 0.1 不泄漏 10.000…002")
    func profitAndRateULP() {
        let c = makeContent(records: [makeRecord(profit: 1_000, returnRate: 0.1)])
        #expect(c.rows[0].profitAndRate == "¥ 1,000.00（10.00%）")
    }

    @Test("D9 sign 据 profit：正/负/零（含 -0.0→.zero）")
    func profitSignByProfit() {
        #expect(makeContent(records: [makeRecord(profit: 1)]).rows[0].sign == .positive)
        #expect(makeContent(records: [makeRecord(profit: -1)]).rows[0].sign == .negative)
        #expect(makeContent(records: [makeRecord(profit: 0)]).rows[0].sign == .zero)
        #expect(makeContent(records: [makeRecord(profit: -0.0)]).rows[0].sign == .zero)
    }

    // MARK: - 值语义

    @Test("HomeContent Equatable / Sendable")
    func contentEquatableSendable() {
        let r = [makeRecord()]
        #expect(makeContent(records: r) == makeContent(records: r))
        let _: any Sendable = makeContent()
    }
}

// MARK: - §4.1 资产卡差额 / 累计收益率 / 缓存 / 匿名续局 / 筛选

extension HomeContentTests {

    private func makeUpgradeContent(
        configuredCapital: Double,
        records: [TrainingRecord] = [],
        hasPending: Bool = false,
        hasCachedSets: Bool = true,
        replaySlotRecordId: Int64? = nil,
        reviewMarkers: [Int64: ReviewMarker] = [:],
        options: HomeContentOptions = HomeContentOptions()
    ) -> HomeContent {
        HomeContent(
            statistics: (totalCount: records.count, winCount: 0, currentCapital: configuredCapital),
            configuredCapital: configuredCapital,
            records: records,
            sessionContext: HomeSessionContext(
                hasPending: hasPending,
                hasCachedSets: hasCachedSets,
                replaySlotRecordId: replaySlotRecordId,
                reviewMarkers: reviewMarkers),
            options: options,
            timeZone: utc)
    }

    @Test("资产卡差额、累计收益率与初始资金万元缩写（正/负/零）")
    func assetCardDeltaAndReturnRate() {
        let pos = makeUpgradeContent(
            configuredCapital: 1_089_000,
            options: HomeContentOptions(initialCapital: 1_000_000, availableCacheCount: 18))
        #expect(pos.initialCapitalShort == "100 万")
        #expect(pos.capitalDeltaText == "¥ 89,000.00")
        #expect(pos.capitalDeltaSign == .positive)
        #expect(pos.cumulativeReturnRateText == "8.90%")
        #expect(pos.cumulativeReturnSign == .positive)
        #expect(!pos.capitalDeltaText.contains("+") && !pos.capitalDeltaText.contains("-"))
        #expect(!pos.cumulativeReturnRateText.contains("+") && !pos.cumulativeReturnRateText.contains("-"))

        let neg = makeUpgradeContent(
            configuredCapital: 950_000,
            options: HomeContentOptions(initialCapital: 1_000_000))
        #expect(neg.capitalDeltaText == "¥ 50,000.00")
        #expect(neg.capitalDeltaSign == .negative)
        #expect(neg.cumulativeReturnRateText == "5.00%")
        #expect(neg.cumulativeReturnSign == .negative)
        #expect(!neg.capitalDeltaText.contains("-"))
        #expect(!neg.cumulativeReturnRateText.contains("-"))

        let zero = makeUpgradeContent(
            configuredCapital: 105_000,
            options: HomeContentOptions(initialCapital: 105_000))
        #expect(zero.initialCapitalShort == "10.5 万")
        #expect(zero.capitalDeltaText == "¥ 0.00")
        #expect(zero.capitalDeltaSign == .zero)
        #expect(zero.cumulativeReturnRateText == "0.00%")
        #expect(zero.cumulativeReturnSign == .zero)
    }

    @Test("资产卡初始资金 <= 0 / NaN / Inf 降级 0.00% + .zero")
    func assetCardInvalidCapitalFallbacks() {
        let zeroInit = makeUpgradeContent(
            configuredCapital: 100_000,
            options: HomeContentOptions(initialCapital: 0))
        #expect(zeroInit.initialCapitalShort == "0 万")
        #expect(zeroInit.cumulativeReturnRateText == "0.00%")
        #expect(zeroInit.cumulativeReturnSign == .zero)

        let nanInit = makeUpgradeContent(
            configuredCapital: 100_000,
            options: HomeContentOptions(initialCapital: .nan))
        #expect(nanInit.initialCapitalShort == "0 万")
        #expect(nanInit.cumulativeReturnRateText == "—")
        #expect(nanInit.cumulativeReturnSign == .zero)
        #expect(nanInit.capitalDeltaSign == .zero)

        let infCap = makeUpgradeContent(
            configuredCapital: .infinity,
            options: HomeContentOptions(initialCapital: 1_000_000))
        #expect(infCap.cumulativeReturnRateText == "—")
        #expect(infCap.cumulativeReturnSign == .zero)
        #expect(infCap.capitalDeltaSign == .zero)
        #expect(HomeContent.formatInitialCapitalWanShort(123_400) == "12.34 万")
        #expect(HomeContent.formatInitialCapitalWanShort(-50_000) == "0 万")
        #expect(HomeContent.formatInitialCapitalWanShort(.infinity) == "0 万")
    }

    @Test("资产卡初始资金：小于 1 万元正数按人民币元精确展示，不失真显示 0 万")
    func smallPositiveInitialCapitalDisplaysYuanPrecision() {
        #expect(HomeContent.formatInitialCapitalWanShort(8) == "¥ 8.00")
        #expect(HomeContent.formatInitialCapitalWanShort(0.01) == "¥ 0.01")
        #expect(HomeContent.formatInitialCapitalWanShort(9_999.99) == "¥ 9,999.99")
        #expect(HomeContent.formatInitialCapitalWanShort(10_000) == "1 万")
        #expect(HomeContent.formatInitialCapitalWanShort(100_000) == "10 万")

        let eightYuan = makeUpgradeContent(
            configuredCapital: 8.0,
            options: HomeContentOptions(initialCapital: 8.0)
        )
        #expect(eightYuan.totalCapital == "¥ 8.00")
        #expect(eightYuan.initialCapitalShort == "¥ 8.00")
        #expect(eightYuan.capitalDeltaText == "¥ 0.00")
    }

    @Test("匿名继续训练副标题、缓存胶囊与空缓存引导")
    func primaryActionSubtitleAndEmptyCacheGuide() {
        let resuming = makeUpgradeContent(
            configuredCapital: 1_010_000,
            records: [makeRecord(stockCode: "600519", stockName: "贵州茅台")],
            hasPending: true,
            hasCachedSets: false,
            options: HomeContentOptions(availableCacheCount: 0, hasConfigError: true))
        #expect(resuming.primaryActionSubtitle == HomeContent.anonymousResumeSubtitle)
        #expect(resuming.primaryActionSubtitle == "有未完成对局 · 点击继续训练")
        #expect(!resuming.primaryActionSubtitle.contains("600519"))
        #expect(!resuming.primaryActionSubtitle.contains("贵州茅台"))
        #expect(resuming.shouldShowEmptyCacheGuide == false)
        #expect(resuming.availableCacheCount == 0)
        #expect(resuming.cachePillText == "无缓存")
        #expect(resuming.hasConfigError == true)

        let ready = makeUpgradeContent(
            configuredCapital: 1_000_000,
            hasPending: false,
            hasCachedSets: true,
            options: HomeContentOptions(availableCacheCount: 12))
        #expect(ready.primaryActionSubtitle == "随机抽取真实 K 线 · 本地库存 12 组")
        #expect(ready.cachePillText == "12 组可用")
        #expect(ready.shouldShowEmptyCacheGuide == false)

        let emptyCache = makeUpgradeContent(
            configuredCapital: 1_000_000,
            hasPending: false,
            hasCachedSets: false,
            options: HomeContentOptions(availableCacheCount: 0))
        #expect(emptyCache.primaryActionSubtitle == "请先从飞牛 NAS 下载离线训练组缓存后开始训练")
        #expect(emptyCache.cachePillText == "无缓存")
        #expect(emptyCache.shouldShowEmptyCacheGuide == true)
    }

    @Test("HomeHistoryFilter 5 种筛选态与 PrivacyMask 常量")
    func historyFilterAndPrivacyMask() {
        #expect(HomeHistoryFilter.allCases == [.all, .profit, .loss, .active, .reviewed])
        #expect(HomeHistoryFilter.allCases.map(\.label) == ["全部", "盈利", "亏损", "进行中", "已复盘"])

        let rProfit = makeRecord(id: 1, createdAt: 100, profit: 500)
        let rLossReplay = makeRecord(id: 2, createdAt: 200, profit: -300)
        let rFlatReviewInProgress = makeRecord(id: 3, createdAt: 300, profit: 0)
        let rProfitReviewed = makeRecord(id: 4, createdAt: 400, profit: 800)

        let c = makeUpgradeContent(
            configuredCapital: 1_001_000,
            records: [rProfit, rLossReplay, rFlatReviewInProgress, rProfitReviewed],
            replaySlotRecordId: 2,
            reviewMarkers: [3: .inProgress, 4: .saved])

        #expect(c.filteredRows(for: .all).map(\.id) == [4, 3, 2, 1])
        #expect(c.filteredRows(for: .profit).map(\.id) == [4, 1])
        #expect(c.filteredRows(for: .loss).map(\.id) == [2])
        #expect(c.filteredRows(for: .active).map(\.id) == [3, 2])
        #expect(c.filteredRows(for: .reviewed).map(\.id) == [4])

        #expect(HomeContent.PrivacyMask.balance == "¥ ••••••••")
        #expect(HomeContent.PrivacyMask.delta == "••••")
        #expect(HomeContent.PrivacyMask.rate == "•••%")
        #expect(HomeContent.PrivacyMask.rowProfitAndRate == "••••••")
        #expect(HomeContent.PrivacyMask.rowCapital == "¥ ••••••")
    }

    @Test("v1 精确台账半美分与常见小数分展示对齐：资产卡与历史行均走 .halfUp 与底层精确值解耦")
    func v1HalfCentAndFractionalCentReconciliation() {
        let opening = 10_000.0
        let buyNotional = 200.0 * 10.10
        let cashAfterBuy = opening - (buyNotional + 5.0)
        let sellNotional = 200.0 * 10.95
        let sellProceeds = sellNotional - 5.0 - sellNotional * 0.0005
        let closing = cashAfterBuy + sellProceeds
        let profit = closing - opening
        let rate = profit / opening

        let rec = TrainingRecord(
            id: 1,
            trainingSetFilename: "fixture.sqlite",
            trainingSetSchemaVersion: 3,
            createdAt: 1_710_532_800,
            stockCode: "900001",
            stockName: "合成测试标",
            startYear: 2021,
            startMonth: 8,
            totalCapital: opening,
            profit: profit,
            returnRate: rate,
            maxDrawdown: -0.0187,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 120,
            closingCash: closing,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: 1, revision: 1)

        let home = makeUpgradeContent(
            configuredCapital: closing,
            records: [rec],
            options: HomeContentOptions(initialCapital: opening)
        )
        #expect(home.totalCapital == "¥ 10,158.91")
        #expect(home.capitalDeltaText == "¥ 158.91")
        #expect(home.rows[0].totalCapital == "¥ 10,000.00")
        #expect(home.rows[0].settledCapital == "¥ 10,158.91")
        #expect(home.rows[0].profitAndRate == "¥ 158.91（1.59%）")

        // 常见两位小数 + 0.005 半美分边界
        let fractionalOpening = 10_000.25
        let fractionalClosing = 10_125.75
        let fractionalProfit = fractionalClosing - fractionalOpening
        let fractionalRec = TrainingRecord(
            id: 2,
            trainingSetFilename: "fixture.sqlite",
            trainingSetSchemaVersion: 3,
            createdAt: 1_710_532_900,
            stockCode: "900002",
            stockName: "分数测试标",
            startYear: 2021,
            startMonth: 9,
            totalCapital: fractionalOpening,
            profit: fractionalProfit,
            returnRate: fractionalProfit / fractionalOpening,
            maxDrawdown: 0,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 120,
            closingCash: fractionalClosing,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: 1, revision: 1)
        let fractionalHome = makeUpgradeContent(
            configuredCapital: fractionalClosing,
            records: [fractionalRec],
            options: HomeContentOptions(initialCapital: fractionalOpening)
        )
        #expect(fractionalHome.totalCapital == "¥ 10,125.75")
        #expect(fractionalHome.capitalDeltaText == "¥ 125.50")
        #expect(fractionalHome.rows[0].totalCapital == "¥ 10,000.25")
        #expect(fractionalHome.rows[0].settledCapital == "¥ 10,125.75")
        #expect(fractionalHome.rows[0].profitAndRate == "¥ 125.50（1.25%）")
    }
}
