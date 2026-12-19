// ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveContent.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §4.2
//
// 平台无关资金轮次与战绩存档纯值呈现模型：严格仅 import Foundation，零 `!` 与正负号，
// 绝不读取 pending_training / pending_replay。

import Foundation

public struct EpochSummaryRow: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let epochNumber: Int
    public let titleText: String
    public let subtitleText: String
    public let note: String?
    public let isActive: Bool
    public let sessionCountText: String
    public let sessionCount: Int
    public let initialCapitalText: String
    public let netProfitText: String
    public let returnRateText: String
    public let profitSign: ProfitSign
    public let canDelete: Bool
}

public struct EpochSessionRow: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let stockName: String
    public let stockCode: String
    public let dateTimeText: String
    public let startMonthText: String
    public let settledCapitalText: String
    public let profitAndRateText: String
    public let profitSign: ProfitSign
    public let reviewMarker: ReviewMarker
}

public enum EpochArchiveContent {
    public static func buildSummaries(
        epochs: [TrainingEpoch],
        records: [TrainingRecord],
        activeAuthoritativeBalance: Double? = nil,
        timeZone: TimeZone = .current
    ) -> [EpochSummaryRow] {
        var groupedRecords: [Int64: [TrainingRecord]] = [:]
        for record in records {
            guard record.id != nil, let epochId = record.epochId else { continue }
            groupedRecords[epochId, default: []].append(record)
        }
        let sorted = epochs.sorted { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            return lhs.epochNumber > rhs.epochNumber
        }
        return sorted.map { epoch in
            makeSummaryRow(
                epoch: epoch,
                epochRecords: groupedRecords[epoch.id] ?? [],
                activeAuthoritativeBalance: activeAuthoritativeBalance,
                timeZone: timeZone
            )
        }
    }

    public static func buildSessions(
        records: [TrainingRecord],
        reviewMarkers: [Int64: ReviewMarker] = [:],
        timeZone: TimeZone = .current
    ) -> [EpochSessionRow] {
        let valid: [(id: Int64, record: TrainingRecord)] = records.compactMap { record in
            record.id.map { (id: $0, record: record) }
        }
        let sorted = valid.sorted { lhs, rhs in
            if lhs.record.createdAt != rhs.record.createdAt {
                return lhs.record.createdAt > rhs.record.createdAt
            }
            return lhs.id > rhs.id
        }
        return sorted.map { item in
            makeSessionRow(
                id: item.id,
                record: item.record,
                reviewMarker: reviewMarkers[item.id] ?? .none,
                timeZone: timeZone
            )
        }
    }

    // MARK: - Helpers

    private static func makeSummaryRow(
        epoch: TrainingEpoch,
        epochRecords: [TrainingRecord],
        activeAuthoritativeBalance: Double?,
        timeZone: TimeZone
    ) -> EpochSummaryRow {
        let (netProfit, cumRate, sign) = computeEpochMetrics(
            epoch: epoch,
            epochRecords: epochRecords,
            activeAuthoritativeBalance: activeAuthoritativeBalance
        )
        let startDate = formatDate(epochSeconds: epoch.startedAt, timeZone: timeZone)
        let subtitle: String
        if epoch.isActive {
            subtitle = "进行中 · \(startDate) 起"
        } else {
            let endDate = formatDate(epochSeconds: epoch.endedAt ?? epoch.startedAt, timeZone: timeZone)
            subtitle = "第 \(epoch.epochNumber) 期 · \(startDate) 至 \(endDate)"
        }
        return EpochSummaryRow(
            id: epoch.id,
            epochNumber: epoch.epochNumber,
            titleText: epoch.displayName,
            subtitleText: subtitle,
            note: epoch.note,
            isActive: epoch.isActive,
            sessionCountText: "\(epochRecords.count) 局",
            sessionCount: epochRecords.count,
            initialCapitalText: formatRoundedCurrency(epoch.initialCapital),
            netProfitText: formatRoundedCurrency(netProfit),
            returnRateText: formatUnsignedPercent(cumRate),
            profitSign: sign,
            canDelete: !epoch.isActive
        )
    }

    private static func computeEpochMetrics(
        epoch: TrainingEpoch,
        epochRecords: [TrainingRecord],
        activeAuthoritativeBalance: Double?
    ) -> (netProfit: Double, returnRate: Double, sign: ProfitSign) {
        guard !epochRecords.isEmpty else {
            return (0, 0, .zero)
        }
        let ordered = epochRecords.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
        let netProfit: Double
        if epoch.isActive,
           let bal = activeAuthoritativeBalance,
           bal.isFinite, bal >= 0,
           epoch.initialCapital.isFinite {
            let delta = bal - epoch.initialCapital
            netProfit = delta.isFinite ? delta : .nan
        } else {
            netProfit = AnalyticsCareerEngine.foldSegmentedNetProfit(
                records: ordered,
                initialCapital: epoch.initialCapital
            )
        }
        let rate: Double
        if epoch.initialCapital.isFinite, epoch.initialCapital > 0 {
            let raw = netProfit / epoch.initialCapital
            rate = netProfit.isFinite ? raw : .nan
        } else {
            rate = netProfit.isFinite ? 0 : .nan
        }
        return (netProfit, rate, netProfit.isFinite ? profitSign(netProfit) : .zero)
    }

    private static func makeSessionRow(
        id: Int64,
        record: TrainingRecord,
        reviewMarker: ReviewMarker,
        timeZone: TimeZone
    ) -> EpochSessionRow {
        let settledText: String
        if let closing = try? record.resolvedClosingCash() {
            settledText = "¥ \(groupedDecimal(closing, fractionDigits: 2))"
        } else {
            settledText = "—"
        }

        let profitAndRate: String
        if record.profit.isFinite, record.returnRate.isFinite, (abs(record.returnRate) * 100).isFinite {
            let safeProfit = abs(record.profit)
            let safeRate = abs(record.returnRate) * 100
            profitAndRate = "¥ \(groupedDecimal(safeProfit, fractionDigits: 2))（\(String(format: "%.2f", safeRate))%）"
        } else {
            profitAndRate = "—"
        }

        return EpochSessionRow(
            id: id,
            stockName: record.stockName,
            stockCode: record.stockCode,
            dateTimeText: formatDateTime(epochSeconds: record.createdAt, timeZone: timeZone),
            startMonthText: "\(record.startYear)年\(String(format: "%02d", record.startMonth))月",
            settledCapitalText: settledText,
            profitAndRateText: profitAndRate,
            profitSign: record.profit.isFinite ? profitSign(record.profit) : .zero,
            reviewMarker: reviewMarker
        )
    }

    private static func profitSign(_ value: Double) -> ProfitSign {
        if value > 0 { return .positive }
        if value < 0 { return .negative }
        return .zero
    }

    private static func formatRoundedCurrency(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let safe = abs(value).rounded()
        guard safe.isFinite else { return "—" }
        return "¥ \(groupedDecimal(safe, fractionDigits: 0))"
    }

    private static func formatUnsignedPercent(_ ratio: Double) -> String {
        guard ratio.isFinite, (abs(ratio) * 100).isFinite else { return "—" }
        return String(format: "%.2f%%", abs(ratio) * 100)
    }

    private static func groupedDecimal(_ value: Double, fractionDigits: Int) -> String {
        let fmt = NumberFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.numberStyle = .decimal
        fmt.usesGroupingSeparator = true
        fmt.groupingSeparator = ","
        fmt.decimalSeparator = "."
        fmt.roundingMode = .halfUp
        fmt.minimumFractionDigits = fractionDigits
        fmt.maximumFractionDigits = fractionDigits
        return fmt.string(from: NSNumber(value: value)) ?? String(format: "%.\(fractionDigits)f", value)
    }

    private static func formatDate(epochSeconds: Int64, timeZone: TimeZone) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = timeZone
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
    }

    private static func formatDateTime(epochSeconds: Int64, timeZone: TimeZone) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = timeZone
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
    }
}
