// ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementContent.swift
// 平台无关纯值类型：把 TrainingRecord 的既有字段格式化为本局结算页显示用数据。
// 平台守卫：仅 import Foundation，不 import SwiftUI/UIKit/CoreGraphics —— host swift test 全测。

import Foundation

public struct SettlementContent: Equatable, Sendable {

    /// 盈亏语义方向（驱动 A 股红涨绿跌与趋势指示；舍入归零的值归一为 .flat）。
    public enum Direction: Equatable, Sendable {
        case profit
        case loss
        case flat
    }

    /// 最大回撤风险档位（0% 低风险灰 / <10% 常规 / >=10% 琥珀警示）。
    public enum DrawdownRiskLevel: Equatable, Sendable {
        case low
        case normal
        case high
    }

    public let isReplay: Bool
    public let modeBadgeText: String
    public let replayNoticeText: String?

    public let stockName: String
    public let stockCode: String
    /// 源兼容字段：`name（code）` 全角括号格式。
    public let stock: String
    public let startMonth: String

    public let profitDirection: Direction
    public let profitAmount: String
    public let outcomeText: String
    public let returnRate: String
    public let returnRateDirection: Direction
    public let returnRateSubtitle: String
    public let totalCapital: String
    public let capitalLabel: String

    public let maxDrawdown: String
    public let drawdownBarProgress: Double
    public let drawdownRiskLevel: DrawdownRiskLevel

    public let buyCount: String
    public let buyCountSubtitle: String
    public let sellCount: String
    public let sellCountSubtitle: String

    public let progressText: String
    public let commissionRateText: String
    public let minCommissionBadgeText: String
    public let isMinCommissionExempt: Bool

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public init(record: TrainingRecord,
                chartSkin: AppChartSkin = .default,
                copySanitizationMode: CopySanitizationMode = .default) {
        let sanitizer = DisplayTextSanitizer(skin: chartSkin, mode: copySanitizationMode)
        let replay = (record.id == nil)
        let profitResult = Self.formatUnsignedCurrencyWithDirection(record.profit, sanitizer: sanitizer)
        let rateResult = Self.formatUnsignedPercentWithDirection(record.returnRate)
        let drawdownResult = Self.formatDrawdown(record.maxDrawdown)
        let exempt = !record.feeSnapshot.minCommissionEnabled

        self.isReplay = replay
        self.modeBadgeText = replay ? sanitizer.settlementReplayBadgeText : sanitizer.settlementBlindRevealBadgeText
        self.replayNoticeText = replay ? sanitizer.settlementReplayNoticeText : nil

        self.stockName = record.stockName
        self.stockCode = record.stockCode
        self.stock = "\(record.stockName)（\(record.stockCode)）"
        self.startMonth = Self.formatStartMonth(year: record.startYear, month: record.startMonth)

        self.profitDirection = profitResult.direction
        self.profitAmount = profitResult.text
        self.outcomeText = Self.outcomeLabel(for: profitResult.direction, sanitizer: sanitizer)

        self.returnRate = rateResult.text
        self.returnRateDirection = rateResult.direction
        self.returnRateSubtitle = Self.returnRateNote(for: rateResult.direction, sanitizer: sanitizer)

        self.totalCapital = Self.formatUnsignedCurrencyWithDirection(
            Self.resolvedCapitalValue(for: record, isReplay: replay),
            sanitizer: sanitizer
        ).text
        self.capitalLabel = sanitizer.settlementCapitalLabel(isReplay: replay)

        self.maxDrawdown = drawdownResult.text
        self.drawdownBarProgress = drawdownResult.progress
        self.drawdownRiskLevel = drawdownResult.level

        self.buyCount = "\(record.buyCount) 次"
        self.buyCountSubtitle = sanitizer.settlementBuyCountSubtitle
        self.sellCount = "\(record.sellCount) 次"
        self.sellCountSubtitle = sanitizer.settlementSellCountSubtitle

        self.progressText = sanitizer.settlementProgressText(finalTick: record.finalTick)
        self.commissionRateText = Self.formatCommissionRate(record.feeSnapshot)
        self.minCommissionBadgeText = exempt ? sanitizer.settlementMinCommissionExemptBadge : sanitizer.settlementMinCommissionFloorBadge
        self.isMinCommissionExempt = exempt
    }

    // MARK: - 内部纯函数

    static func formatStartMonth(year: Int, month: Int) -> String {
        let padded = String(format: "%02d", locale: posixLocale, month)
        return "\(year)年\(padded)月 起"
    }

    /// 格式化无符号金额并判定方向；非有限值或四舍五入后为 0.00 一律归一为 `.flat`。
    static func formatUnsignedCurrencyWithDirection(
        _ value: Double,
        sanitizer: DisplayTextSanitizer = DisplayTextSanitizer()
    ) -> (text: String, direction: Direction) {
        guard value.isFinite else { return (sanitizer.settlementUnsignedCurrency("0.00"), .flat) }
        let body = formatDecimalTwoPlaces(abs(value))
        if body == "0.00" {
            return (sanitizer.settlementUnsignedCurrency("0.00"), .flat)
        }
        return (sanitizer.settlementUnsignedCurrency(body), value > 0 ? .profit : .loss)
    }

    /// 格式化无符号百分比并判定方向；非有限值或四舍五入后为 0.00 一律归一为 `.flat`。
    static func formatUnsignedPercentWithDirection(_ value: Double) -> (text: String, direction: Direction) {
        let scaled = abs(value) * 100
        guard value.isFinite, scaled.isFinite else { return ("0.00%", .flat) }
        let body = String(format: "%.2f", locale: posixLocale, scaled)
        if body == "0.00" {
            return ("0.00%", .flat)
        }
        return ("\(body)%", value > 0 ? .profit : .loss)
    }

    /// Normal 模式 `TrainingRecord.totalCapital` 存的是本局起始资金，结算后资金 = `max(0, totalCapital + profit)`；
    /// Replay 模式直接返回起始资金 `record.totalCapital`。
    static func resolvedCapitalValue(for record: TrainingRecord, isReplay: Bool) -> Double {
        if isReplay { return record.totalCapital }
        guard record.totalCapital.isFinite, record.profit.isFinite else { return .nan }
        return max(0, record.totalCapital + record.profit)
    }

    /// 格式化最大回撤绝对百分比，并派生 [0, 1] 风险进度比例与风险档位（档位与显示百分比口径一致）。
    static func formatDrawdown(_ value: Double) -> (text: String, progress: Double, level: DrawdownRiskLevel) {
        let absRate = abs(value)
        let scaled = absRate * 100
        guard value.isFinite, scaled.isFinite else { return ("0.00%", 0.0, .low) }
        let body = String(format: "%.2f", locale: posixLocale, scaled)
        if body == "0.00" {
            return ("0.00%", 0.0, .low)
        }
        let progress = min(1.0, max(0.0, absRate * 4.5))
        let displayedPct = Double(body) ?? scaled
        let level: DrawdownRiskLevel = displayedPct >= 10.0 ? .high : .normal
        return ("\(body)%", progress, level)
    }

    static func formatProgress(
        finalTick: Int,
        sanitizer: DisplayTextSanitizer = DisplayTextSanitizer()
    ) -> String {
        sanitizer.settlementProgressText(finalTick: finalTick)
    }

    /// 清洗损坏费率并按"万 X"格式化，消除 IEEE-754 浮点尾差（如万 1.5）。
    static func formatCommissionRate(_ feeSnapshot: FeeSnapshot) -> String {
        let sanitized = feeSnapshot.sanitizedForLegacyCorruption()
        let wan = sanitized.commissionRate * 10_000
        guard wan.isFinite else { return "万 1" }
        let normalized = (wan == 0) ? 0.0 : wan
        var formatted = String(format: "%.2f", locale: posixLocale, normalized)
        while formatted.contains("."), formatted.last == "0" {
            formatted.removeLast()
        }
        if formatted.last == "." {
            formatted.removeLast()
        }
        return "万 \(formatted)"
    }

    private static func formatDecimalTwoPlaces(_ absValue: Double) -> String {
        let fmt = NumberFormatter()
        fmt.locale = posixLocale
        fmt.numberStyle = .decimal
        fmt.usesGroupingSeparator = true
        fmt.groupingSeparator = ","
        fmt.decimalSeparator = "."
        fmt.minimumFractionDigits = 2
        fmt.maximumFractionDigits = 2
        return fmt.string(from: NSNumber(value: absValue)) ?? String(format: "%.2f", locale: posixLocale, absValue)
    }

    private static func outcomeLabel(
        for direction: Direction,
        sanitizer: DisplayTextSanitizer = DisplayTextSanitizer()
    ) -> String {
        switch direction {
        case .profit: return sanitizer.settlementOutcomeLabel(isProfit: true, isFlat: false)
        case .loss:   return sanitizer.settlementOutcomeLabel(isProfit: false, isFlat: false)
        case .flat:   return sanitizer.settlementOutcomeLabel(isProfit: nil, isFlat: true)
        }
    }

    private static func returnRateNote(
        for direction: Direction,
        sanitizer: DisplayTextSanitizer = DisplayTextSanitizer()
    ) -> String {
        switch direction {
        case .profit: return sanitizer.settlementReturnRateSubtitle(isProfit: true, isFlat: false)
        case .loss:   return sanitizer.settlementReturnRateSubtitle(isProfit: false, isFlat: false)
        case .flat:   return sanitizer.settlementReturnRateSubtitle(isProfit: nil, isFlat: true)
        }
    }
}
