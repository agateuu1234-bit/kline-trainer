// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsContent.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.2
//
// 平台无关纯函数战绩分析聚合引擎：严格仅 import Foundation，macOS host swift test 全测。
// 全量格式化自包含，严禁出现 +/- 正负号与 ! 强解包；不接触 pending_training / pending_replay。

import Foundation

public enum AnalyticsRange: String, Equatable, Sendable, CaseIterable {
    case all
    case last10
    case last30

    public var label: String {
        switch self {
        case .all: return "全部"
        case .last10: return "近 10 局"
        case .last30: return "近 30 局"
        }
    }
}

public struct AnalyticsEquityPoint: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let index: Int
    public let sequenceNumber: Int
    public let x: Double
    public let y: Double
    public let stockLabel: String
    public let settledCapitalText: String
    public let sessionProfitText: String
    public let profitSign: ProfitSign
}

public struct AnalyticsDistributionBucket: Identifiable, Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        case bigLoss
        case smallLoss
        case flat
        case smallWin
        case bigWin
    }

    public let id: Int
    public let label: String
    public let count: Int
    public let heightRatio: Double
    public let tone: Tone
}

public struct AnalyticsDistributionSummary: Equatable, Sendable {
    public let buckets: [AnalyticsDistributionBucket]
    public let avgWinText: String
    public let avgLossText: String

    public static let empty = AnalyticsDistributionSummary(
        buckets: [
            AnalyticsDistributionBucket(id: 0, label: "大亏>5%", count: 0, heightRatio: 0, tone: .bigLoss),
            AnalyticsDistributionBucket(id: 1, label: "小亏", count: 0, heightRatio: 0, tone: .smallLoss),
            AnalyticsDistributionBucket(id: 2, label: "持平", count: 0, heightRatio: 0, tone: .flat),
            AnalyticsDistributionBucket(id: 3, label: "小赚", count: 0, heightRatio: 0, tone: .smallWin),
            AnalyticsDistributionBucket(id: 4, label: "大赚>5%", count: 0, heightRatio: 0, tone: .bigWin),
        ],
        avgWinText: "—",
        avgLossText: "—"
    )
}

public struct AnalyticsDisciplineMetrics: Equatable, Sendable {
    public let maxDrawdownText: String
    public let avgDrawdownText: String
    public let drawdownBarRatio: Double
    public let maxWinStreak: Int
    public let maxLossStreak: Int
    public let tradeTempoText: String
    public let flatSessionCount: Int
    public let reviewedCount: Int
    public let reviewCoverageText: String
    public let reviewCoverageRatio: Double

    public static let empty = AnalyticsDisciplineMetrics(
        maxDrawdownText: "0.00%",
        avgDrawdownText: "局均回撤 0.00%",
        drawdownBarRatio: 0,
        maxWinStreak: 0,
        maxLossStreak: 0,
        tradeTempoText: "0.0 / 0.0",
        flatSessionCount: 0,
        reviewedCount: 0,
        reviewCoverageText: "0%",
        reviewCoverageRatio: 0
    )
}

public struct AnalyticsExtremeSessionRow: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let recordId: Int64
    public let badgeLabel: String
    public let isBest: Bool
    public let stockName: String
    public let stockCode: String
    public let startMonthText: String
    public let drawdownText: String
    public let profitText: String
    public let returnRateText: String
    public let profitSign: ProfitSign
    public let isReviewed: Bool
}

public struct AnalyticsExtremesSummary: Equatable, Sendable {
    public let bestSessions: [AnalyticsExtremeSessionRow]
    public let worstSessions: [AnalyticsExtremeSessionRow]
    public let allFlatMessage: String?

    public static let empty = AnalyticsExtremesSummary(
        bestSessions: [],
        worstSessions: [],
        allFlatMessage: nil
    )
}

public struct AnalyticsOverviewSummary: Equatable, Sendable {
    public let range: AnalyticsRange
    public let sessionCount: Int
    public let isEmpty: Bool
    public let totalProfitText: String
    public let totalProfitSign: ProfitSign
    public let cumReturnRateText: String
    public let cumReturnSign: ProfitSign
    public let baselineNormalizedY: Double
    public let winRateText: String
    public let winRateIsPositive: Bool
    public let profitFactorText: String
    public let expectancyText: String
    public let expectancySign: ProfitSign

    public static let empty = AnalyticsOverviewSummary(
        range: .all,
        sessionCount: 0,
        isEmpty: true,
        totalProfitText: "¥ 0",
        totalProfitSign: .zero,
        cumReturnRateText: "0.00%",
        cumReturnSign: .zero,
        baselineNormalizedY: 0.5,
        winRateText: "0%",
        winRateIsPositive: false,
        profitFactorText: "—",
        expectancyText: "¥ 0",
        expectancySign: .zero
    )
}

public struct AnalyticsContent: Equatable, Sendable {
    public let overview: AnalyticsOverviewSummary
    public let equityPoints: [AnalyticsEquityPoint]
    public let distribution: AnalyticsDistributionSummary
    public let discipline: AnalyticsDisciplineMetrics
    public let diagnostics: AnalyticsTradeDiagnostics
    public let extremes: AnalyticsExtremesSummary

    public init(
        overview: AnalyticsOverviewSummary,
        equityPoints: [AnalyticsEquityPoint],
        distribution: AnalyticsDistributionSummary,
        discipline: AnalyticsDisciplineMetrics,
        diagnostics: AnalyticsTradeDiagnostics,
        extremes: AnalyticsExtremesSummary
    ) {
        self.overview = overview
        self.equityPoints = equityPoints
        self.distribution = distribution
        self.discipline = discipline
        self.diagnostics = diagnostics
        self.extremes = extremes
    }

    public static let empty = AnalyticsContent(
        overview: .empty,
        equityPoints: [],
        distribution: .empty,
        discipline: .empty,
        diagnostics: .empty,
        extremes: .empty
    )

    public var range: AnalyticsRange { overview.range }
    public var sessionCount: Int { overview.sessionCount }
    public var isEmpty: Bool { overview.isEmpty }
    public var buckets: [AnalyticsDistributionBucket] { distribution.buckets }
    public var avgWinText: String { distribution.avgWinText }
    public var avgLossText: String { distribution.avgLossText }
    public var bestSessions: [AnalyticsExtremeSessionRow] { extremes.bestSessions }
    public var worstSessions: [AnalyticsExtremeSessionRow] { extremes.worstSessions }

    public static func build(
        records: [TrainingRecord],
        opsByRecordId: [Int64: [TradeOperation]],
        range: AnalyticsRange,
        reviewMarkers: [Int64: ReviewMarker] = [:]
    ) -> AnalyticsContent {
        let validSorted = validChronologicalRecords(records)
        let indexed = validSorted.enumerated().map { offset, item in
            IndexedRecord(seq: offset + 1, id: item.id, record: item.record)
        }
        let sliced = slice(indexed, range: range)
        guard !sliced.isEmpty else {
            return AnalyticsContent(
                overview: emptyOverview(for: range),
                equityPoints: [],
                distribution: .empty,
                discipline: .empty,
                diagnostics: .empty,
                extremes: .empty
            )
        }

        let (overview, equityPoints) = buildOverviewAndEquity(sliced: sliced, range: range)
        let distribution = buildDistribution(sliced: sliced)
        let discipline = buildDiscipline(sliced: sliced, reviewMarkers: reviewMarkers)
        let recordPairs = sliced.map { (id: $0.id, record: $0.record) }
        let totalProfit = sliced.reduce(0.0) { $0 + $1.record.profit }
        let diagnostics = AnalyticsTradeDiagnostics.build(
            records: recordPairs,
            opsByRecordId: opsByRecordId,
            totalProfit: totalProfit
        )
        let extremes = buildExtremes(sliced: sliced, reviewMarkers: reviewMarkers)

        return AnalyticsContent(
            overview: overview,
            equityPoints: equityPoints,
            distribution: distribution,
            discipline: discipline,
            diagnostics: diagnostics,
            extremes: extremes
        )
    }
}

private struct IndexedRecord {
    let seq: Int
    let id: Int64
    let record: TrainingRecord
}

private extension AnalyticsContent {
    static func validChronologicalRecords(_ records: [TrainingRecord]) -> [(id: Int64, record: TrainingRecord)] {
        records
            .compactMap { record -> (id: Int64, record: TrainingRecord)? in
                guard let id = record.id,
                      record.totalCapital.isFinite,
                      record.profit.isFinite,
                      record.returnRate.isFinite,
                      record.maxDrawdown.isFinite else {
                    return nil
                }
                return (id: id, record: record)
            }
            .sorted { lhs, rhs in
                if lhs.record.createdAt != rhs.record.createdAt {
                    return lhs.record.createdAt < rhs.record.createdAt
                }
                return lhs.id < rhs.id
            }
    }

    static func slice(_ items: [IndexedRecord], range: AnalyticsRange) -> [IndexedRecord] {
        switch range {
        case .all: return items
        case .last10: return Array(items.suffix(10))
        case .last30: return Array(items.suffix(30))
        }
    }

    static func emptyOverview(for range: AnalyticsRange) -> AnalyticsOverviewSummary {
        AnalyticsOverviewSummary(
            range: range,
            sessionCount: 0,
            isEmpty: true,
            totalProfitText: "¥ 0",
            totalProfitSign: .zero,
            cumReturnRateText: "0.00%",
            cumReturnSign: .zero,
            baselineNormalizedY: 0.5,
            winRateText: "0%",
            winRateIsPositive: false,
            profitFactorText: "—",
            expectancyText: "¥ 0",
            expectancySign: .zero
        )
    }

    static func buildOverviewAndEquity(
        sliced: [IndexedRecord],
        range: AnalyticsRange
    ) -> (AnalyticsOverviewSummary, [AnalyticsEquityPoint]) {
        let count = sliced.count
        let startCapital = max(0, sliced[0].record.totalCapital)
        let totalProfit = sliced.reduce(0.0) { $0 + $1.record.profit }
        let cumRate = startCapital > 0 ? totalProfit / startCapital : 0
        let cumSign: ProfitSign = startCapital > 0 ? profitSign(totalProfit) : .zero

        let wins = sliced.filter { $0.record.profit > 0 }
        let losses = sliced.filter { $0.record.profit < 0 }
        let winRate = Double(wins.count) / Double(count)
        let avgWin = wins.isEmpty ? 0 : wins.reduce(0.0) { $0 + $1.record.profit } / Double(wins.count)
        let avgLoss = losses.isEmpty ? 0 : abs(losses.reduce(0.0) { $0 + $1.record.profit } / Double(losses.count))
        let profitFactorText = (avgWin > 0 && avgLoss > 0) ? String(format: "%.2f", avgWin / avgLoss) : "—"
        let expectancy = totalProfit / Double(count)

        let settledValues = sliced.map { max(0, $0.record.totalCapital + $0.record.profit) }
        let allValues = [startCapital] + settledValues
        let minV = allValues.min() ?? startCapital
        let maxV = allValues.max() ?? startCapital
        let span = maxV - minV
        let isFlat = span <= 1e-9
        let baselineY = isFlat ? 0.5 : (startCapital - minV) / span

        let points = sliced.enumerated().map { idx, item in
            let settled = settledValues[idx]
            let x = count == 1 ? 0.5 : Double(idx) / Double(count - 1)
            let y = isFlat ? 0.5 : (settled - minV) / span
            let r = item.record
            return AnalyticsEquityPoint(
                id: item.id,
                index: idx,
                sequenceNumber: item.seq,
                x: x,
                y: y,
                stockLabel: "第 \(item.seq) 局 · \(r.stockName)（\(r.startYear)/\(String(format: "%02d", r.startMonth))）",
                settledCapitalText: formatUnsignedRoundedCurrency(settled),
                sessionProfitText: r.profit == 0 ? "持平" : formatUnsignedRoundedCurrency(r.profit),
                profitSign: profitSign(r.profit)
            )
        }

        let summary = AnalyticsOverviewSummary(
            range: range,
            sessionCount: count,
            isEmpty: false,
            totalProfitText: formatUnsignedRoundedCurrency(totalProfit),
            totalProfitSign: profitSign(totalProfit),
            cumReturnRateText: formatUnsignedPercent(cumRate),
            cumReturnSign: cumSign,
            baselineNormalizedY: baselineY,
            winRateText: formatUnsignedPercent(winRate),
            winRateIsPositive: winRate >= 0.5,
            profitFactorText: profitFactorText,
            expectancyText: formatUnsignedRoundedCurrency(expectancy),
            expectancySign: profitSign(expectancy)
        )
        return (summary, points)
    }

    static func buildDistribution(sliced: [IndexedRecord]) -> AnalyticsDistributionSummary {
        var counts = [0, 0, 0, 0, 0]
        for item in sliced {
            let r = item.record.returnRate
            if r < -0.05 { counts[0] += 1 }
            else if r < 0 { counts[1] += 1 }
            else if r == 0 { counts[2] += 1 }
            else if r <= 0.05 { counts[3] += 1 }
            else { counts[4] += 1 }
        }
        let maxCount = max(1, counts.max() ?? 1)
        let meta: [(label: String, tone: AnalyticsDistributionBucket.Tone)] = [
            ("大亏>5%", .bigLoss),
            ("小亏", .smallLoss),
            ("持平", .flat),
            ("小赚", .smallWin),
            ("大赚>5%", .bigWin),
        ]
        let buckets = counts.enumerated().map { idx, count in
            AnalyticsDistributionBucket(
                id: idx,
                label: meta[idx].label,
                count: count,
                heightRatio: Double(count) / Double(maxCount),
                tone: meta[idx].tone
            )
        }

        let wins = sliced.filter { $0.record.profit > 0 }
        let losses = sliced.filter { $0.record.profit < 0 }
        let avgWin = wins.isEmpty ? 0 : wins.reduce(0.0) { $0 + $1.record.profit } / Double(wins.count)
        let avgLoss = losses.isEmpty ? 0 : abs(losses.reduce(0.0) { $0 + $1.record.profit } / Double(losses.count))

        return AnalyticsDistributionSummary(
            buckets: buckets,
            avgWinText: avgWin > 0 ? formatUnsignedRoundedCurrency(avgWin) : "—",
            avgLossText: avgLoss > 0 ? formatUnsignedRoundedCurrency(avgLoss) : "—"
        )
    }

    static func buildDiscipline(
        sliced: [IndexedRecord],
        reviewMarkers: [Int64: ReviewMarker]
    ) -> AnalyticsDisciplineMetrics {
        let count = sliced.count
        let drawdowns = sliced.map { abs($0.record.maxDrawdown) }
        let maxDd = drawdowns.max() ?? 0
        let avgDd = drawdowns.reduce(0, +) / Double(count)
        let ddRatio = min(1.0, maxDd / 0.22)

        let (maxWinStreak, maxLossStreak) = computeStreaks(sliced)
        let totalBuy = sliced.reduce(0) { $0 + max(0, $1.record.buyCount) }
        let totalSell = sliced.reduce(0) { $0 + max(0, $1.record.sellCount) }
        let tempoText = String(format: "%.1f / %.1f", Double(totalBuy) / Double(count), Double(totalSell) / Double(count))
        let flatCount = sliced.filter { $0.record.buyCount == 0 && $0.record.sellCount == 0 }.count
        let reviewedCount = sliced.filter { reviewMarkers[$0.id] == .saved }.count
        let coverage = Double(reviewedCount) / Double(count)

        return AnalyticsDisciplineMetrics(
            maxDrawdownText: formatUnsignedPercent(maxDd),
            avgDrawdownText: "局均回撤 \(formatUnsignedPercent(avgDd))",
            drawdownBarRatio: ddRatio,
            maxWinStreak: maxWinStreak,
            maxLossStreak: maxLossStreak,
            tradeTempoText: tempoText,
            flatSessionCount: flatCount,
            reviewedCount: reviewedCount,
            reviewCoverageText: "\(Int((coverage * 100).rounded()))%",
            reviewCoverageRatio: coverage
        )
    }

    static func computeStreaks(_ sliced: [IndexedRecord]) -> (Int, Int) {
        var curWin = 0
        var curLoss = 0
        var bestWin = 0
        var bestLoss = 0
        for item in sliced {
            if item.record.profit > 0 {
                curWin += 1
                curLoss = 0
                bestWin = max(bestWin, curWin)
            } else if item.record.profit < 0 {
                curLoss += 1
                curWin = 0
                bestLoss = max(bestLoss, curLoss)
            } else {
                curWin = 0
                curLoss = 0
            }
        }
        return (bestWin, bestLoss)
    }

    static func buildExtremes(
        sliced: [IndexedRecord],
        reviewMarkers: [Int64: ReviewMarker]
    ) -> AnalyticsExtremesSummary {
        let bestCandidates = sliced.filter { $0.record.profit > 0 }.sorted { lhs, rhs in
            if lhs.record.profit != rhs.record.profit { return lhs.record.profit > rhs.record.profit }
            if lhs.record.createdAt != rhs.record.createdAt { return lhs.record.createdAt > rhs.record.createdAt }
            return lhs.id > rhs.id
        }
        let worstCandidates = sliced.filter { $0.record.profit < 0 }.sorted { lhs, rhs in
            if lhs.record.profit != rhs.record.profit { return lhs.record.profit < rhs.record.profit }
            if lhs.record.createdAt != rhs.record.createdAt { return lhs.record.createdAt > rhs.record.createdAt }
            return lhs.id > rhs.id
        }

        let bestLabels = ["最佳", "次佳"]
        let worstLabels = ["最差", "警示"]
        let bestRows = bestCandidates.prefix(2).enumerated().map { idx, item in
            makeExtremeRow(item: item, badge: bestLabels[idx], isBest: true, isReviewed: reviewMarkers[item.id] == .saved)
        }
        let worstRows = worstCandidates.prefix(2).enumerated().map { idx, item in
            makeExtremeRow(item: item, badge: worstLabels[idx], isBest: false, isReviewed: reviewMarkers[item.id] == .saved)
        }
        let flatMsg = (bestRows.isEmpty && worstRows.isEmpty) ? "当前区间全部局次均为持平，暂无盈亏极值记录" : nil
        return AnalyticsExtremesSummary(bestSessions: bestRows, worstSessions: worstRows, allFlatMessage: flatMsg)
    }

    static func makeExtremeRow(
        item: IndexedRecord,
        badge: String,
        isBest: Bool,
        isReviewed: Bool
    ) -> AnalyticsExtremeSessionRow {
        let r = item.record
        return AnalyticsExtremeSessionRow(
            id: item.id,
            recordId: item.id,
            badgeLabel: badge,
            isBest: isBest,
            stockName: r.stockName,
            stockCode: r.stockCode,
            startMonthText: "\(r.startYear)年\(String(format: "%02d", r.startMonth))月",
            drawdownText: formatUnsignedPercent(abs(r.maxDrawdown)),
            profitText: formatUnsignedRoundedCurrency(r.profit),
            returnRateText: formatUnsignedPercent(r.returnRate),
            profitSign: profitSign(r.profit),
            isReviewed: isReviewed
        )
    }

    static func profitSign(_ profit: Double) -> ProfitSign {
        if profit > 0 { return .positive }
        if profit < 0 { return .negative }
        return .zero
    }

    static func formatUnsignedPercent(_ ratio: Double) -> String {
        guard ratio.isFinite else { return "0.00%" }
        return String(format: "%.2f%%", abs(ratio) * 100)
    }

    static func formatUnsignedRoundedCurrency(_ value: Double) -> String {
        let safe = value.isFinite ? abs(value).rounded() : 0
        let fmt = NumberFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.numberStyle = .decimal
        fmt.usesGroupingSeparator = true
        fmt.groupingSeparator = ","
        fmt.minimumFractionDigits = 0
        fmt.maximumFractionDigits = 0
        let formatted = fmt.string(from: NSNumber(value: safe)) ?? String(format: "%.0f", safe)
        return "¥ \(formatted)"
    }
}
