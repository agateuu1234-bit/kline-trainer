// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsFormatting.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.2
//
// 平台无关战绩分析无符号格式化与分布分桶纯函数：严格仅 import Foundation。

import Foundation

enum AnalyticsFormatting {

    static func profitSign(_ profit: Double) -> ProfitSign {
        if profit > 0 { return .positive }
        if profit < 0 { return .negative }
        return .zero
    }

    static func formatUnsignedPercent(_ ratio: Double) -> String {
        guard ratio.isFinite, (abs(ratio) * 100).isFinite else { return "—" }
        return String(format: "%.2f%%", abs(ratio) * 100)
    }

    static func formatUnsignedRoundedCurrency(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let safe = abs(value).rounded()
        guard safe.isFinite else { return "—" }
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

    static func bucketIndex(forReturnRate rate: Double) -> Int {
        if rate < -0.05 { return 0 }
        if rate < 0 { return 1 }
        if rate == 0 { return 2 }
        if rate <= 0.05 { return 3 }
        return 4
    }

    static func computeStreaks(profits: [Double]) -> (maxWin: Int, maxLoss: Int) {
        var curWin = 0
        var curLoss = 0
        var bestWin = 0
        var bestLoss = 0
        for profit in profits {
            if profit > 0 {
                curWin += 1
                curLoss = 0
                bestWin = max(bestWin, curWin)
            } else if profit < 0 {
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
}
