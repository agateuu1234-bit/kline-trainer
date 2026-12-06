// ios/Contracts/Sources/KlineTrainerContracts/Drawing/TimeRulerMetrics.swift
// P2b 时间尺纯计算模块（host 可测，跨平台 CoreGraphics + Foundation）。
// D178：含首尾端点 N = abs(idx2 - idx1) + 1（同根 N < 2 fail-closed）；
//       M 天优先按 Asia/Shanghai 实日历差（日内同天保底 1 天），任一锚越界回退 6 周期换算系数。

import Foundation
import CoreGraphics

public struct TimeRulerGeometry: Equatable, Sendable {
    public let y: CGFloat
    public let clippedMinX: CGFloat
    public let clippedMaxX: CGFloat
    public let startTickX: CGFloat?
    public let endTickX: CGFloat?
    public let barCount: Int

    public init(
        y: CGFloat,
        clippedMinX: CGFloat,
        clippedMaxX: CGFloat,
        startTickX: CGFloat?,
        endTickX: CGFloat?,
        barCount: Int
    ) {
        self.y = y
        self.clippedMinX = clippedMinX
        self.clippedMaxX = clippedMaxX
        self.startTickX = startTickX
        self.endTickX = endTickX
        self.barCount = barCount
    }
}

public enum TimeRulerMetrics {
    private static let labelGap: CGFloat = 2

    /// 含首尾端点 K 线根数（用户拍板 3a-A）。
    nonisolated public static func barCount(anchor0: DrawingAnchor, anchor1: DrawingAnchor) -> Int {
        let diff = Int64(anchor0.candleIndex) - Int64(anchor1.candleIndex)
        let absDiff = diff == Int64.min ? Int64.max : abs(diff)
        return Int(min(Int64(Int.max) - 1, absDiff) + 1)
    }

    /// 估算跨度天数 M：实日历差（Asia/Shanghai）或越界 6 周期固定系数回退；同根退化返回 nil。
    nonisolated public static func estimatedDays(
        drawing: DrawingObject,
        period: Period,
        candles: [KLineCandle]
    ) -> Int? {
        guard drawing.toolType == .timeRuler, drawing.anchors.count >= 2 else { return nil }
        let a0 = drawing.anchors[0]
        let a1 = drawing.anchors[1]
        guard a0.candleIndex != a1.candleIndex else { return nil }

        let n = barCount(anchor0: a0, anchor1: a1)
        if candles.indices.contains(a0.candleIndex), candles.indices.contains(a1.candleIndex) {
            let cal = TrainingSetPeriodSemantics.shanghaiCalendar
            let d0 = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(candles[a0.candleIndex].datetime)))
            let d1 = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(candles[a1.candleIndex].datetime)))
            let dayDiff = cal.dateComponents([.day], from: d0, to: d1).day ?? 0
            return max(1, abs(dayDiff))
        }
        return fallbackDays(bars: n, period: period)
    }

    /// 索引落在可见/载入历史范围外时的 6 周期固定换算系数（保底 >= 1 天）。
    nonisolated public static func fallbackDays(bars n: Int, period: Period) -> Int {
        guard n > 0 else { return 1 }
        let raw: Double
        switch period {
        case .m1:      raw = Double(n) / 240.0 * 1.4
        case .m3:      raw = Double(n) / 80.0 * 1.4
        case .m5:      raw = Double(n) / 48.0 * 1.4
        case .m15:     raw = Double(n) / 16.0 * 1.4
        case .m30:     raw = Double(n) / 8.0 * 1.4
        case .m60:     raw = Double(n) / 4.0 * 1.4
        case .daily:   raw = Double(n) * 1.4
        case .weekly:  raw = Double(n) * 7.0
        case .monthly: raw = Double(n) * 30.0
        }
        return max(1, Int(raw.rounded()))
    }

    nonisolated public static func formattedText(bars: Int, days: Int) -> String {
        "\(bars) 根 ≈ \(days) 天"
    }

    /// 居中置于可见水平测量线正上方（gap = 2pt）；顶边溢出改放下方；极窄或上下皆不可容时 fail-closed 返回 nil。
    nonisolated public static func labelRect(
        geometry: TimeRulerGeometry,
        textSize: CGSize,
        mainChartFrame: CGRect
    ) -> CGRect? {
        guard mainChartFrame.width > 0, mainChartFrame.height > 0,
              textSize.width.isFinite, textSize.height.isFinite,
              textSize.width > 0, textSize.height > 0,
              textSize.width <= mainChartFrame.width
        else { return nil }

        let midX = (geometry.clippedMinX + geometry.clippedMaxX) / 2
        let rawX = midX - textSize.width / 2
        let clampedX = min(max(rawX, mainChartFrame.minX), mainChartFrame.maxX - textSize.width)

        let aboveY = geometry.y - labelGap - textSize.height
        if aboveY >= mainChartFrame.minY {
            return CGRect(x: clampedX, y: aboveY, width: textSize.width, height: textSize.height)
        }
        let belowY = geometry.y + labelGap
        if belowY + textSize.height <= mainChartFrame.maxY {
            return CGRect(x: clampedX, y: belowY, width: textSize.width, height: textSize.height)
        }
        return nil
    }
}
