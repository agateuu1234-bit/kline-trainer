// ios/Contracts/Tests/KlineTrainerContractsTests/UI/HistoryActionContentTests.swift
// Spec: kline_trainer_plan_v1.5.md §6.1.3 L871-895 + plan 2026-05-29-pr-u6-history-action-sheet.md Task 1
// 平台无关：只 import Foundation（host swift test 直跑，不需 Catalyst）。

import Testing
import Foundation
@testable import KlineTrainerContracts

@Suite("HistoryActionContent host tests")
struct HistoryActionContentTests {

    // MARK: - 共享 fixture helper（测试内 private，不污染 prod）

    private func makeRecord(stockName: String, code: String) -> TrainingRecord {
        TrainingRecord(
            id: 1,
            trainingSetFilename: "t.sqlite",
            createdAt: 1_700_000_000,
            stockCode: code,
            stockName: stockName,
            startYear: 2021,
            startMonth: 8,
            totalCapital: 100_000,
            profit: 0,
            returnRate: 0,
            maxDrawdown: 0,
            buyCount: 0,
            sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 1000
        )
    }

    // MARK: - D4/D5 formatStock 基础 + 边界

    @Test("D4/D5 formatStock 基础：name（code）全角括号")
    func formatStockBasic() {
        #expect(HistoryActionContent.formatStock(name: "贵州茅台", code: "600519") == "贵州茅台（600519）")
    }

    @Test("D4/D5 formatStock 另一只股票")
    func formatStockAnotherStock() {
        #expect(HistoryActionContent.formatStock(name: "宁德时代", code: "300750") == "宁德时代（300750）")
    }

    @Test("D5 formatStock 空 name → （code）")
    func formatStockEmptyName() {
        #expect(HistoryActionContent.formatStock(name: "", code: "600519") == "（600519）")
    }

    @Test("D5 formatStock 空 code → name（）")
    func formatStockEmptyCode() {
        #expect(HistoryActionContent.formatStock(name: "贵州茅台", code: "") == "贵州茅台（）")
    }

    // MARK: - D5 全角括号字符精确（防 ASCII 括号回归）

    @Test("D5 title 含全角左右括号 U+FF08 / U+FF09")
    func titleContainsFullWidthParens() {
        let title = HistoryActionContent.formatStock(name: "贵州茅台", code: "600519")
        #expect(title.contains("（"))  // U+FF08
        #expect(title.contains("）"))  // U+FF09
    }

    @Test("D5 title 不含 ASCII 半角括号 ( / )")
    func titleHasNoAsciiParens() {
        let title = HistoryActionContent.formatStock(name: "贵州茅台", code: "600519")
        #expect(!title.contains("("))  // ASCII U+0028
        #expect(!title.contains(")"))  // ASCII U+0029
    }

    // MARK: - D3/D14 Content.init 从 record 连线 title

    @Test("D3 Content.init 用 record.stockName + stockCode 拼 title")
    func contentInitWiresTitleFromRecord() {
        let r = makeRecord(stockName: "贵州茅台", code: "600519")
        let c = HistoryActionContent(record: r)
        #expect(c.title == "贵州茅台（600519）")
        #expect(c.title == HistoryActionContent.formatStock(name: r.stockName, code: r.stockCode))
    }

    // MARK: - Equatable

    @Test("Equatable：同 stockName/stockCode 的 record → Content 相等")
    func equatableSameStockEqual() {
        let c1 = HistoryActionContent(record: makeRecord(stockName: "贵州茅台", code: "600519"))
        let c2 = HistoryActionContent(record: makeRecord(stockName: "贵州茅台", code: "600519"))
        #expect(c1 == c2)
    }

    @Test("Equatable：不同股票 → Content 不相等")
    func equatableDifferentStockNotEqual() {
        let c1 = HistoryActionContent(record: makeRecord(stockName: "贵州茅台", code: "600519"))
        let c2 = HistoryActionContent(record: makeRecord(stockName: "宁德时代", code: "300750"))
        #expect(c1 != c2)
    }

    // MARK: - Sendable

    @Test("Content 是 Sendable（compile-time conformance）")
    func contentIsSendable() {
        let c = HistoryActionContent(record: makeRecord(stockName: "贵州茅台", code: "600519"))
        let _: any Sendable = c
    }

    // MARK: - §4.3 弹窗摘要字段（Task 2）

    private func fixedTimeZone(secondsFromGMT seconds: Int) throws -> TimeZone {
        try #require(TimeZone(secondsFromGMT: seconds))
    }

    private func makeMetricsRecord(
        createdAt: Int64 = 1_710_532_800,
        profit: Double = 0,
        maxDrawdown: Double = 0,
        buyCount: Int = 0,
        sellCount: Int = 0
    ) -> TrainingRecord {
        TrainingRecord(
            id: 1,
            trainingSetFilename: "t.sqlite",
            createdAt: createdAt,
            stockCode: "600519",
            stockName: "贵州茅台",
            startYear: 2021,
            startMonth: 8,
            totalCapital: 100_000,
            profit: profit,
            returnRate: profit / 100_000,
            maxDrawdown: maxDrawdown,
            buyCount: buyCount,
            sellCount: sellCount,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
            finalTick: 1000
        )
    }

    @Test("§4.3 stockName 与 stockCode 拆分暴露（单参 init 兼容）")
    func stockNameAndCodeExposed() {
        let c = HistoryActionContent(record: makeRecord(stockName: "贵州茅台", code: "600519"))
        #expect(c.stockName == "贵州茅台")
        #expect(c.stockCode == "600519")
        #expect(c.title == "贵州茅台（600519）")
        #expect(c.profitText == "¥0")
        #expect(c.profitSign == .zero)
        #expect(c.maxDrawdownText == "0.00%")
        #expect(c.tradesSummaryText == "买0 / 卖0")
        #expect(c.subtitle.hasSuffix(" · 起点 2021年08月"))
    }

    @Test("§4.3 subtitle：固定时区 utc / plus8 格式化 yyyy-MM-dd HH:mm · 起点 YYYY年MM月")
    func subtitleFixedTimeZones() throws {
        let utc = try fixedTimeZone(secondsFromGMT: 0)
        let plus8 = try fixedTimeZone(secondsFromGMT: 8 * 3600)

        // 1_710_532_800 = 2024-03-15 20:00:00 UTC = 2024-03-16 04:00:00 UTC+8
        let rUTC = makeMetricsRecord(createdAt: 1_710_532_800)
        let cUTC = HistoryActionContent(record: rUTC, timeZone: utc)
        #expect(cUTC.subtitle == "2024-03-15 20:00 · 起点 2021年08月")

        let cPlus8SameEpoch = HistoryActionContent(record: rUTC, timeZone: plus8)
        #expect(cPlus8SameEpoch.subtitle == "2024-03-16 04:00 · 起点 2021年08月")

        // 1_710_504_000 = 2024-03-15 12:00:00 UTC = 2024-03-15 20:00:00 UTC+8
        let rPlus8 = makeMetricsRecord(createdAt: 1_710_504_000)
        let cPlus8 = HistoryActionContent(record: rPlus8, timeZone: plus8)
        #expect(cPlus8.subtitle == "2024-03-15 20:00 · 起点 2021年08月")
    }

    @Test("§4.3 profitText 无正负号、保留非整元小数并省略整元 .00，对应 profitSign")
    func profitTextAndSignFormatting() throws {
        let utc = try fixedTimeZone(secondsFromGMT: 0)

        let pos = HistoryActionContent(record: makeMetricsRecord(profit: 48_620.50), timeZone: utc)
        #expect(pos.profitText == "¥48,620.50")
        #expect(pos.profitSign == .positive)
        #expect(!pos.profitText.contains("+"))
        #expect(!pos.profitText.contains("-"))

        let neg = HistoryActionContent(record: makeMetricsRecord(profit: -18_450.00), timeZone: utc)
        #expect(neg.profitText == "¥18,450")
        #expect(neg.profitSign == .negative)
        #expect(!neg.profitText.contains("+"))
        #expect(!neg.profitText.contains("-"))

        let zero = HistoryActionContent(record: makeMetricsRecord(profit: 0), timeZone: utc)
        #expect(zero.profitText == "¥0")
        #expect(zero.profitSign == .zero)

        let negZero = HistoryActionContent(record: makeMetricsRecord(profit: -0.0), timeZone: utc)
        #expect(negZero.profitText == "¥0")
        #expect(negZero.profitSign == .zero)

        let nan = HistoryActionContent(record: makeMetricsRecord(profit: .nan), timeZone: utc)
        #expect(nan.profitText == "¥0")
        #expect(nan.profitSign == .zero)

        let inf = HistoryActionContent(record: makeMetricsRecord(profit: .infinity), timeZone: utc)
        #expect(inf.profitText == "¥0")
        #expect(inf.profitSign == .zero)
    }

    @Test("§4.3 maxDrawdownText 无符号回撤幅度与非有限兜底")
    func maxDrawdownTextFormatting() throws {
        let utc = try fixedTimeZone(secondsFromGMT: 0)

        let negative = HistoryActionContent(record: makeMetricsRecord(maxDrawdown: -0.0285), timeZone: utc)
        #expect(negative.maxDrawdownText == "2.85%")
        #expect(!negative.maxDrawdownText.contains("+"))
        #expect(!negative.maxDrawdownText.contains("-"))

        let positive = HistoryActionContent(record: makeMetricsRecord(maxDrawdown: 0.0285), timeZone: utc)
        #expect(positive.maxDrawdownText == "2.85%")

        let nan = HistoryActionContent(record: makeMetricsRecord(maxDrawdown: .nan), timeZone: utc)
        #expect(nan.maxDrawdownText == "0.00%")

        let inf = HistoryActionContent(record: makeMetricsRecord(maxDrawdown: .infinity), timeZone: utc)
        #expect(inf.maxDrawdownText == "0.00%")
    }

    @Test("§4.3 tradesSummaryText：买X / 卖Y")
    func tradesSummaryTextFormatting() throws {
        let utc = try fixedTimeZone(secondsFromGMT: 0)
        let c = HistoryActionContent(
            record: makeMetricsRecord(buyCount: 4, sellCount: 3),
            timeZone: utc
        )
        #expect(c.tradesSummaryText == "买4 / 卖3")
    }
}
