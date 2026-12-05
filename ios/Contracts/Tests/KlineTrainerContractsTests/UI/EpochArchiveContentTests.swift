import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("EpochArchiveContent")
struct EpochArchiveContentTests {

    private let utc = TimeZone(secondsFromGMT: 0) ?? .current

    private func makeEpoch(
        id: Int64,
        epochNumber: Int,
        initialCapital: Double = 100_000,
        startedAt: Int64 = 1_762_000_000, // 2025-11-01 12:26:40 UTC -> wait let's pick exact dates
        endedAt: Int64? = nil,
        status: TrainingEpochStatus = .active,
        customName: String? = nil,
        note: String? = nil
    ) -> TrainingEpoch {
        TrainingEpoch(
            id: id,
            epochNumber: epochNumber,
            initialCapital: initialCapital,
            startedAt: startedAt,
            status: status,
            details: TrainingEpochDetails(
                customName: customName,
                note: note,
                endedAt: endedAt,
                revision: 1
            )
        )
    }

    private func makeRecord(
        id: Int64?,
        epochId: Int64,
        createdAt: Int64,
        stockCode: String = "600519",
        stockName: String = "贵州茅台",
        totalCapital: Double = 100_000,
        profit: Double = 0,
        returnRate: Double = 0
    ) -> TrainingRecord {
        TrainingRecord(
            id: id,
            trainingSetFilename: "archive.sqlite",
            createdAt: createdAt,
            stockCode: stockCode,
            stockName: stockName,
            startYear: 2024,
            startMonth: 6,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: -0.02,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 160
        ).withEpoch(id: epochId)
    }

    @Test("存档摘要排序、自定义命名与备注、日期副标题与无符号汇总")
    func buildSummariesFormatsTitlesSubtitlesSortingAndUnsignedTotals() {
        // 2026-11-01 00:00:00 UTC = 1793491200; 2026-12-01 00:00:00 UTC = 1796083200; 2026-12-05 00:00:00 UTC = 1796428800
        let epoch1 = makeEpoch(
            id: 1,
            epochNumber: 1,
            initialCapital: 1_000_000,
            startedAt: 1_793_491_200,
            endedAt: 1_796_083_200,
            status: .archived,
            customName: nil,
            note: "早期练手盘感磨合"
        )
        let epoch2 = makeEpoch(
            id: 2,
            epochNumber: 2,
            initialCapital: 500_000,
            startedAt: 1_796_083_200,
            endedAt: 1_796_342_400, // 2026-12-04
            status: .archived,
            customName: "趋势突破专练",
            note: nil
        )
        let epoch3 = makeEpoch(
            id: 3,
            epochNumber: 3,
            initialCapital: 100_000,
            startedAt: 1_796_428_800,
            endedAt: nil,
            status: .active,
            customName: nil,
            note: "严格止损"
        )

        let records = [
            makeRecord(id: 1, epochId: 1, createdAt: 1_794_000_000, totalCapital: 1_000_000, profit: -50_000, returnRate: -0.05),
            makeRecord(id: 2, epochId: 1, createdAt: 1_794_100_000, totalCapital: 950_000, profit: -25_000, returnRate: -0.0263),
            makeRecord(id: 3, epochId: 2, createdAt: 1_796_100_000, totalCapital: 500_000, profit: 50_000, returnRate: 0.10),
            makeRecord(id: 4, epochId: 3, createdAt: 1_796_500_000, totalCapital: 100_000, profit: 12_000, returnRate: 0.12),
        ]

        let summaries = EpochArchiveContent.buildSummaries(
            epochs: [epoch1, epoch3, epoch2],
            records: records,
            activeAuthoritativeBalance: 112_000,
            timeZone: utc
        )

        #expect(summaries.map(\.epochNumber) == [3, 2, 1])

        let activeRow = summaries[0]
        #expect(activeRow.isActive == true)
        #expect(activeRow.canDelete == false)
        #expect(activeRow.titleText == "第 3 期")
        #expect(activeRow.subtitleText == "进行中 · 2026-12-05 起")
        #expect(activeRow.note == "严格止损")
        #expect(activeRow.sessionCount == 1)
        #expect(activeRow.sessionCountText == "1 局")
        #expect(activeRow.initialCapitalText == "¥ 100,000")
        #expect(activeRow.netProfitText == "¥ 12,000")
        #expect(activeRow.returnRateText == "12.00%")
        #expect(activeRow.profitSign == .positive)

        let archived2 = summaries[1]
        #expect(archived2.isActive == false)
        #expect(archived2.canDelete == true)
        #expect(archived2.titleText == "趋势突破专练")
        #expect(archived2.subtitleText == "第 2 期 · 2026-12-01 至 2026-12-04")
        #expect(archived2.netProfitText == "¥ 50,000")
        #expect(archived2.returnRateText == "10.00%")
        #expect(archived2.profitSign == .positive)

        let archived1 = summaries[2]
        #expect(archived1.titleText == "第 1 期")
        #expect(archived1.subtitleText == "第 1 期 · 2026-11-01 至 2026-12-01")
        #expect(archived1.note == "早期练手盘感磨合")
        #expect(archived1.sessionCount == 2)
        #expect(archived1.initialCapitalText == "¥ 1,000,000")
        #expect(archived1.netProfitText == "¥ 75,000")
        #expect(archived1.returnRateText == "7.50%")
        #expect(archived1.profitSign == .negative)

        for row in summaries {
            for txt in [row.initialCapitalText, row.netProfitText, row.returnRateText] {
                #expect(!txt.contains("+") && !txt.contains("-"), "禁止正负号: \(txt)")
            }
        }
    }

    @Test("0 局破产活跃期存档摘要保持中性 0 盈亏（不误报负初始本金）")
    func zeroRecordBankruptActiveEpochStaysNeutral() {
        let active = makeEpoch(
            id: 2,
            epochNumber: 2,
            initialCapital: 100_000,
            startedAt: 1_796_428_800,
            status: .active
        )
        let summaries = EpochArchiveContent.buildSummaries(
            epochs: [active],
            records: [],
            activeAuthoritativeBalance: 0,
            timeZone: utc
        )
        #expect(summaries.count == 1)
        #expect(summaries[0].netProfitText == "¥ 0")
        #expect(summaries[0].returnRateText == "0.00%")
        #expect(summaries[0].profitSign == .zero)
    }

    @Test("存档单局清单倒序排列、丢弃 id==nil 并带复盘标记")
    func buildSessionsSortsDescendingDropsNilIdAndFormatsUnsigned() {
        let records = [
            makeRecord(id: nil, epochId: 1, createdAt: 1_796_428_800, profit: 100),
            makeRecord(id: 1, epochId: 1, createdAt: 1_796_428_800, stockCode: "000001", stockName: "平安银行", totalCapital: 100_000, profit: -3_500, returnRate: -0.035),
            makeRecord(id: 2, epochId: 1, createdAt: 1_796_428_800, stockCode: "600519", stockName: "贵州茅台", totalCapital: 96_500, profit: 4_500, returnRate: 0.0466),
        ]
        let rows = EpochArchiveContent.buildSessions(
            records: records,
            reviewMarkers: [2: .saved, 1: .inProgress],
            timeZone: utc
        )

        #expect(rows.map(\.id) == [2, 1])
        #expect(rows[0].stockName == "贵州茅台")
        #expect(rows[0].settledCapitalText == "¥ 101,000.00")
        #expect(rows[0].profitAndRateText == "¥ 4,500.00（4.66%）")
        #expect(rows[0].profitSign == .positive)
        #expect(rows[0].reviewMarker == .saved)
        #expect(rows[1].settledCapitalText == "¥ 96,500.00")
        #expect(rows[1].profitAndRateText == "¥ 3,500.00（3.50%）")
        #expect(rows[1].profitSign == .negative)
        #expect(rows[1].reviewMarker == .inProgress)
    }
}
