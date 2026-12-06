// ios/Contracts/Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnostics.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.2.6
//
// 平台无关纯函数逐笔交易诊断引擎：严格仅 import Foundation，macOS host swift test 全测。
// 覆盖：单局独立 FIFO 持仓时长配对、80 根 3m = 1 交易日折算、真实手续费 (commission + stampDuty) 磨损与防除零。

import Foundation

public enum AnalyticsHoldVerdict: Equatable, Sendable {
    case noBilateralSample
    case takeProfitFastHoldLoss
    case balanced
    case cutLossHoldWin

    public var label: String {
        switch self {
        case .noBilateralSample: return "暂无双边样本"
        case .takeProfitFastHoldLoss: return "偏赚快亏扛"
        case .balanced: return "持仓节奏均衡"
        case .cutLossHoldWin: return "截断亏损 · 拿得住"
        }
    }
}

public struct AnalyticsHoldMetrics: Equatable, Sendable {
    public let hasTradeSamples: Bool
    public let winAvgTicks: Double?
    public let lossAvgTicks: Double?
    public let winAvgMinutes: Double?
    public let lossAvgMinutes: Double?
    public let hasUnsupportedClockRecords: Bool
    public let winDurationText: String
    public let lossDurationText: String
    public let holdRatioText: String
    public let winBarRatio: Double
    public let lossBarRatio: Double
    public let verdict: AnalyticsHoldVerdict

    public init(
        hasTradeSamples: Bool,
        winAvgTicks: Double?,
        lossAvgTicks: Double?,
        winAvgMinutes: Double? = nil,
        lossAvgMinutes: Double? = nil,
        hasUnsupportedClockRecords: Bool = false,
        winDurationText: String,
        lossDurationText: String,
        holdRatioText: String,
        winBarRatio: Double,
        lossBarRatio: Double,
        verdict: AnalyticsHoldVerdict
    ) {
        self.hasTradeSamples = hasTradeSamples
        self.winAvgTicks = winAvgTicks
        self.lossAvgTicks = lossAvgTicks
        self.winAvgMinutes = winAvgMinutes
        self.lossAvgMinutes = lossAvgMinutes
        self.hasUnsupportedClockRecords = hasUnsupportedClockRecords
        self.winDurationText = winDurationText
        self.lossDurationText = lossDurationText
        self.holdRatioText = holdRatioText
        self.winBarRatio = winBarRatio
        self.lossBarRatio = lossBarRatio
        self.verdict = verdict
    }

    public static let empty = AnalyticsHoldMetrics(
        hasTradeSamples: false,
        winAvgTicks: nil,
        lossAvgTicks: nil,
        winAvgMinutes: nil,
        lossAvgMinutes: nil,
        hasUnsupportedClockRecords: false,
        winDurationText: "—",
        lossDurationText: "—",
        holdRatioText: "—",
        winBarRatio: 0,
        lossBarRatio: 0,
        verdict: .noBilateralSample
    )
}

public struct AnalyticsFeeMetrics: Equatable, Sendable {
    public let totalCommission: Double
    public let totalStampDuty: Double
    public let totalFees: Double
    public let totalFeesText: String
    public let avgFeePerSessionText: String
    public let commissionShare: Double
    public let stampDutyShare: Double
    public let commissionPercentText: String
    public let stampDutyPercentText: String
    public let feeToGrossProfitText: String
    public let feeToGrossProfitSubtitle: String
    public let blendedFeeBpText: String

    public static let empty = AnalyticsFeeMetrics(
        totalCommission: 0,
        totalStampDuty: 0,
        totalFees: 0,
        totalFeesText: "¥ 0.00",
        avgFeePerSessionText: "¥ 0.00",
        commissionShare: 0,
        stampDutyShare: 0,
        commissionPercentText: "0%",
        stampDutyPercentText: "0%",
        feeToGrossProfitText: "—",
        feeToGrossProfitSubtitle: "毛利为负",
        blendedFeeBpText: "—"
    )
}

public struct AnalyticsTradeDiagnostics: Equatable, Sendable {
    public let hold: AnalyticsHoldMetrics
    public let fees: AnalyticsFeeMetrics

    public init(hold: AnalyticsHoldMetrics, fees: AnalyticsFeeMetrics) {
        self.hold = hold
        self.fees = fees
    }

    public static let empty = AnalyticsTradeDiagnostics(hold: .empty, fees: .empty)

    public var hasTradeSamples: Bool { hold.hasTradeSamples }
    public var hasDiagnosticData: Bool { hold.hasTradeSamples || fees.totalFees > 0 }
    public var winAvgTicks: Double? { hold.winAvgTicks }
    public var lossAvgTicks: Double? { hold.lossAvgTicks }
    public var winAvgMinutes: Double? { hold.winAvgMinutes }
    public var lossAvgMinutes: Double? { hold.lossAvgMinutes }
    public var hasUnsupportedClockRecords: Bool { hold.hasUnsupportedClockRecords }
    public var winDurationText: String { hold.winDurationText }
    public var lossDurationText: String { hold.lossDurationText }
    public var holdRatioText: String { hold.holdRatioText }
    public var winBarRatio: Double { hold.winBarRatio }
    public var lossBarRatio: Double { hold.lossBarRatio }
    public var holdVerdict: AnalyticsHoldVerdict { hold.verdict }

    public var totalCommission: Double { fees.totalCommission }
    public var totalStampDuty: Double { fees.totalStampDuty }
    public var totalFees: Double { fees.totalFees }
    public var totalFeesText: String { fees.totalFeesText }
    public var avgFeePerSessionText: String { fees.avgFeePerSessionText }
    public var commissionShare: Double { fees.commissionShare }
    public var stampDutyShare: Double { fees.stampDutyShare }
    public var commissionPercentText: String { fees.commissionPercentText }
    public var stampDutyPercentText: String { fees.stampDutyPercentText }
    public var feeToGrossProfitText: String { fees.feeToGrossProfitText }
    public var feeToGrossProfitSubtitle: String { fees.feeToGrossProfitSubtitle }
    public var blendedFeeBpText: String { fees.blendedFeeBpText }

    public static func build(
        records: [(id: Int64, record: TrainingRecord)],
        opsByRecordId: [Int64: [TradeOperation]],
        totalProfit: Double
    ) -> AnalyticsTradeDiagnostics {
        guard !records.isEmpty else { return .empty }
        var accumulator = SessionAccumulator()
        for item in records {
            let ops = opsByRecordId[item.id] ?? []
            let minutesPerTick = TrainingSetPeriodSemantics.minutesPerAtomicTick(
                forSchemaVersion: item.record.trainingSetSchemaVersion
            )
            if minutesPerTick == nil {
                accumulator.hasUnsupportedClockRecords = true
            }
            processSession(ops: ops, minutesPerTick: minutesPerTick, into: &accumulator)
        }
        let holdMetrics = buildHoldMetrics(from: accumulator)
        let feeMetrics = buildFeeMetrics(
            from: accumulator,
            sessionCount: records.count,
            totalProfit: totalProfit.isFinite ? totalProfit : 0
        )
        return AnalyticsTradeDiagnostics(hold: holdMetrics, fees: feeMetrics)
    }
}

private struct BuyLot {
    var remainingShares: Int
    let entryTick: Int
    let unitCost: Double
}

private struct SessionAccumulator {
    var winCloseEventMinutes: [Double] = []
    var lossCloseEventMinutes: [Double] = []
    var hasUnsupportedClockRecords: Bool = false
    var totalCommission: Double = 0
    var totalStampDuty: Double = 0
    var totalNotional: Double = 0
    var validOpsCount: Int = 0
}

private extension AnalyticsTradeDiagnostics {
    static let epsilon: Double = 1e-6

    static func sortedValidOps(_ ops: [TradeOperation]) -> [TradeOperation] {
        ops.enumerated()
            .filter { _, op in op.price.isFinite && op.price > 0 && op.shares > 0 }
            .sorted { lhs, rhs in
                if lhs.element.globalTick != rhs.element.globalTick {
                    return lhs.element.globalTick < rhs.element.globalTick
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    static func sanitizedFee(_ value: Double) -> Double {
        value.isFinite ? max(0, value) : 0
    }

    static func processSession(
        ops: [TradeOperation],
        minutesPerTick: Double?,
        into acc: inout SessionAccumulator
    ) {
        let ordered = sortedValidOps(ops)
        var lots: [BuyLot] = []

        for op in ordered {
            let comm = sanitizedFee(op.commission)
            let duty = sanitizedFee(op.stampDuty)
            let notional = Double(op.shares) * op.price
            acc.totalCommission += comm
            acc.totalStampDuty += duty
            acc.totalNotional += notional
            acc.validOpsCount += 1

            switch op.direction {
            case .buy:
                let unitCost = (notional + comm) / Double(op.shares)
                lots.append(BuyLot(remainingShares: op.shares, entryTick: op.globalTick, unitCost: unitCost))
            case .sell:
                let sellUnitNet = (notional - comm - duty) / Double(op.shares)
                consumeSellOp(op, sellUnitNet: sellUnitNet, minutesPerTick: minutesPerTick, lots: &lots, acc: &acc)
            }
        }
    }

    static func consumeSellOp(
        _ op: TradeOperation,
        sellUnitNet: Double,
        minutesPerTick: Double?,
        lots: inout [BuyLot],
        acc: inout SessionAccumulator
    ) {
        var need = op.shares
        var matchedShares = 0
        var weightedTickSum = 0.0
        var netPnL = 0.0

        while need > 0, !lots.isEmpty {
            let take = min(need, lots[0].remainingShares)
            let holdTicks = Double(max(0, op.globalTick - lots[0].entryTick))
            matchedShares += take
            weightedTickSum += Double(take) * holdTicks
            netPnL += Double(take) * (sellUnitNet - lots[0].unitCost)
            lots[0].remainingShares -= take
            need -= take
            if lots[0].remainingShares == 0 {
                lots.removeFirst()
            }
        }

        guard matchedShares > 0, let minutesPerTick else { return }
        let avgMinutes = (weightedTickSum / Double(matchedShares)) * minutesPerTick
        if netPnL > epsilon {
            acc.winCloseEventMinutes.append(avgMinutes)
        } else if netPnL < -epsilon {
            acc.lossCloseEventMinutes.append(avgMinutes)
        }
    }

    static func buildHoldMetrics(from acc: SessionAccumulator) -> AnalyticsHoldMetrics {
        let winAvgMin = average(acc.winCloseEventMinutes)
        let lossAvgMin = average(acc.lossCloseEventMinutes)
        let holdRatio = computeHoldRatio(winAvg: winAvgMin, lossAvg: lossAvgMin)
        let verdict = classifyVerdict(holdRatio: holdRatio)
        let (winBar, lossBar) = computeBarRatios(winAvg: winAvgMin, lossAvg: lossAvgMin)
        let hasSamples = !acc.winCloseEventMinutes.isEmpty || !acc.lossCloseEventMinutes.isEmpty || acc.validOpsCount > 0

        return AnalyticsHoldMetrics(
            hasTradeSamples: hasSamples,
            winAvgTicks: winAvgMin.map { $0 / 3.0 },
            lossAvgTicks: lossAvgMin.map { $0 / 3.0 },
            winAvgMinutes: winAvgMin,
            lossAvgMinutes: lossAvgMin,
            hasUnsupportedClockRecords: acc.hasUnsupportedClockRecords,
            winDurationText: formatDuration(winAvgMin),
            lossDurationText: formatDuration(lossAvgMin),
            holdRatioText: holdRatio.map { String(format: "%.2f", $0) } ?? "—",
            winBarRatio: winBar,
            lossBarRatio: lossBar,
            verdict: verdict
        )
    }

    static func computeHoldRatio(winAvg: Double?, lossAvg: Double?) -> Double? {
        if let w = winAvg, let l = lossAvg, l > epsilon {
            return w / l
        }
        return nil
    }

    static func classifyVerdict(holdRatio: Double?) -> AnalyticsHoldVerdict {
        guard let ratio = holdRatio else { return .noBilateralSample }
        if ratio < 0.75 { return .takeProfitFastHoldLoss }
        if ratio > 1.25 { return .cutLossHoldWin }
        return .balanced
    }

    static func computeBarRatios(winAvg: Double?, lossAvg: Double?) -> (Double, Double) {
        let w = max(0, winAvg ?? 0)
        let l = max(0, lossAvg ?? 0)
        let maxV = max(w, l)
        guard maxV > epsilon else { return (0, 0) }
        return (min(1, w / maxV), min(1, l / maxV))
    }

    static func buildFeeMetrics(
        from acc: SessionAccumulator,
        sessionCount: Int,
        totalProfit: Double
    ) -> AnalyticsFeeMetrics {
        let totalFees = acc.totalCommission + acc.totalStampDuty
        let avgFee = sessionCount > 0 ? totalFees / Double(sessionCount) : 0
        let commShare = totalFees > epsilon ? min(1, max(0, acc.totalCommission / totalFees)) : 0
        let dutyShare = totalFees > epsilon ? max(0, 1 - commShare) : 0
        let commPct = totalFees > epsilon ? Int((commShare * 100).rounded()) : 0
        let dutyPct = totalFees > epsilon ? max(0, 100 - commPct) : 0

        let grossProfit = totalProfit + totalFees
        let feeRatioText: String
        let feeRatioSubtitle: String
        if grossProfit > epsilon {
            feeRatioText = AnalyticsFormatting.formatUnsignedPercent(totalFees / grossProfit)
            feeRatioSubtitle = "占毛盈利比"
        } else {
            feeRatioText = "—"
            feeRatioSubtitle = "毛利为负"
        }

        let bpText = acc.totalNotional > epsilon
            ? String(format: "万 %.2f", (totalFees / acc.totalNotional) * 10_000)
            : "—"

        return AnalyticsFeeMetrics(
            totalCommission: acc.totalCommission,
            totalStampDuty: acc.totalStampDuty,
            totalFees: totalFees,
            totalFeesText: formatUnsignedFeeCurrency(totalFees),
            avgFeePerSessionText: formatUnsignedFeeCurrency(avgFee),
            commissionShare: commShare,
            stampDutyShare: dutyShare,
            commissionPercentText: "\(commPct)%",
            stampDutyPercentText: "\(dutyPct)%",
            feeToGrossProfitText: feeRatioText,
            feeToGrossProfitSubtitle: feeRatioSubtitle,
            blendedFeeBpText: bpText
        )
    }

    static func average(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    static func formatDuration(_ minutes: Double?) -> String {
        guard let minutes, minutes.isFinite else { return "—" }
        let safe = max(0, minutes)
        if safe >= 240 {
            return String(format: "%.1f 天", safe / 240.0)
        }
        if safe >= 60 {
            return String(format: "%.1f 小时", safe / 60.0)
        }
        return "\(Int(safe.rounded())) 分钟"
    }

    static func formatUnsignedFeeCurrency(_ value: Double) -> String {
        let safe = value.isFinite ? abs(value) : 0
        let fmt = NumberFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.numberStyle = .decimal
        fmt.usesGroupingSeparator = true
        fmt.groupingSeparator = ","
        fmt.decimalSeparator = "."
        fmt.minimumFractionDigits = 2
        fmt.maximumFractionDigits = 2
        let formatted = fmt.string(from: NSNumber(value: safe)) ?? String(format: "%.2f", safe)
        return "¥ \(formatted)"
    }
}
