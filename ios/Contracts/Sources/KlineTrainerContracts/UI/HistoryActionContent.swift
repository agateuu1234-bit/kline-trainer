// ios/Contracts/Sources/KlineTrainerContracts/UI/HistoryActionContent.swift
// Spec: kline_trainer_plan_v1.5.md §6.1.3 L871-895 + docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.3
//
// 平台无关纯值类型：把 TrainingRecord 翻译成历史弹窗展示用的标题、副标题与 3 列紧凑摘要指标。
// 平台守卫：仅 import Foundation，不 import SwiftUI/UIKit/CoreGraphics —— host swift test 全测。
//
// 决议（U6 D4/D5/D14 + §4.3）：
// - 自包含格式化函数，不复用 sibling UI content（避免耦合）
// - title 保留全角括号 （ U+FF08 / ） U+FF09
// - profitText / maxDrawdownText 无 + / - 符号；profitText 整元省去 .00（¥48,620.50 / ¥18,450 / ¥0）
// - 单参兼容性：init(record:timeZone: = .current)

import Foundation

public enum HistoryReplayActionState: Equatable, Sendable {
    case cleanRestart
    case resumable
    case corrupt(reason: String, casToken: PendingSlotCASToken)
}

public struct HistoryReplaySheetPresentation: Equatable, Sendable {
    public let reviewTitle: String
    public let showsDiagnosticCard: Bool
    public let diagnosticTitle: String?
    public let diagnosticReason: String?
    public let casPrefix: String?
    public let allowsResumeReplay: Bool
    public let allowsCleanReplay: Bool
    public let allowsRestartReplay: Bool
    public let allowsDiscardCorruptReplay: Bool
}

public struct HistoryActionContent: Equatable, Sendable {
    public let title: String             // "贵州茅台（600519）"
    public let stockName: String         // "贵州茅台"
    public let stockCode: String         // "600519"
    public let subtitle: String          // "2024-03-15 20:00 · 起点 2021年08月"
    public let profitText: String        // "¥48,620.50" / "¥18,450" / "¥0"（无正负号）
    public let profitSign: ProfitSign
    public let maxDrawdownText: String   // "2.85%" / "0.00%"（无正负号）
    public let tradesSummaryText: String // "买4 / 卖3"

    public init(record: TrainingRecord, timeZone: TimeZone = .current) {
        self.title = Self.formatStock(name: record.stockName, code: record.stockCode)
        self.stockName = record.stockName
        self.stockCode = record.stockCode
        self.subtitle = Self.formatSubtitle(
            createdAt: record.createdAt,
            startYear: record.startYear,
            startMonth: record.startMonth,
            timeZone: timeZone
        )
        self.profitText = Self.formatCompactUnsignedProfit(record.profit)
        self.profitSign = Self.resolveProfitSign(record.profit)
        self.maxDrawdownText = Self.formatUnsignedMaxDrawdown(record.maxDrawdown)
        self.tradesSummaryText = "买\(record.buyCount) / 卖\(record.sellCount)"
    }

    /// D4/D5：name（code），全角括号。
    static func formatStock(name: String, code: String) -> String {
        "\(name)（\(code)）"
    }

    /// §4.3："yyyy-MM-dd HH:mm · 起点 YYYY年MM月"（POSIX locale + 注入 timeZone）。
    static func formatSubtitle(
        createdAt: Int64,
        startYear: Int,
        startMonth: Int,
        timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let dateTime = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(createdAt)))
        let startMonthText = "\(startYear)年\(String(format: "%02d", startMonth))月"
        return "\(dateTime) · 起点 \(startMonthText)"
    }

    /// §4.3：无正负号、POSIX 千分位、保留 2 位小数并省略整元 `.00`；非有限值返回 `"—"`。
    static func formatCompactUnsignedProfit(_ profit: Double) -> String {
        guard profit.isFinite else { return "—" }
        let magnitude = abs(profit)
        guard magnitude > 0 else { return "¥0" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.decimalSeparator = "."
        formatter.roundingMode = .halfUp
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        let raw = formatter.string(from: NSNumber(value: magnitude)) ?? String(format: "%.2f", magnitude)
        let compact = raw.hasSuffix(".00") ? String(raw.dropLast(3)) : raw
        return "¥\(compact)"
    }

    /// §4.3：色语义依据 profit（> 0 正、< 0 负、其余包括 -0.0 / 非有限归零）。
    static func resolveProfitSign(_ profit: Double) -> ProfitSign {
        guard profit.isFinite else { return .zero }
        if profit > 0 { return .positive }
        if profit < 0 { return .negative }
        return .zero
    }

    /// §4.3：无符号最大回撤百分比，非有限值或溢出返回 `"—"`。
    static func formatUnsignedMaxDrawdown(_ maxDrawdown: Double) -> String {
        guard maxDrawdown.isFinite else { return "—" }
        let percent = abs(maxDrawdown) * 100
        guard percent.isFinite else { return "—" }
        return String(format: "%.2f%%", percent)
    }
}
