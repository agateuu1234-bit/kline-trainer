// ios/Contracts/Sources/KlineTrainerContracts/Render/CrosshairTimeAlignment.swift
// WP-A4: 纯平台无关多周期时间对齐引擎（仅 import Foundation，不依赖 CoreGraphics / UIKit / SwiftUI）。

import Foundation

/// 联动屏对齐结果：吸附目标索引与可选的大→小周期区间高亮带。
public struct SyncedCrosshairTarget: Equatable, Sendable {
    public let snappedIndex: Int
    public let highlightIndexRange: ClosedRange<Int>?

    public init(snappedIndex: Int, highlightIndexRange: ClosedRange<Int>? = nil) {
        self.snappedIndex = snappedIndex
        self.highlightIndexRange = highlightIndexRange
    }
}

/// 跨屏十字光标广播负载（按泛化 sourcePanel 建模，便于 WP-A5/A6 复用至多宫格）。
public struct CrosshairSyncState: Equatable, Sendable {
    public let sourcePanel: PanelId
    public let sourcePeriod: Period
    public let sourceCandle: KLineCandle
    public let sourceIndex: Int

    public init(
        sourcePanel: PanelId,
        sourcePeriod: Period,
        sourceCandle: KLineCandle,
        sourceIndex: Int
    ) {
        self.sourcePanel = sourcePanel
        self.sourcePeriod = sourcePeriod
        self.sourceCandle = sourceCandle
        self.sourceIndex = sourceIndex
    }
}

public enum CrosshairTimeAlignment: Sendable {
    private struct TimeBounds: Equatable, Sendable {
        let lower: Int64
        let upper: Int64
        let lowerInclusive: Bool

        func contains(_ timestamp: Int64) -> Bool {
            let lowerOk = lowerInclusive ? (timestamp >= lower) : (timestamp > lower)
            return lowerOk && timestamp <= upper
        }
    }

    /// 将主操作屏当前吸附 K 线对齐到目标周期已披露 K 线集合（严格仅含 `<= currentTick` 切片）。
    public static func align<C: RandomAccessCollection>(
        sourcePeriod: Period,
        sourceCandle: KLineCandle,
        sourceIndex: Int,
        targetPeriod: Period,
        revealedTargetCandles: C
    ) -> SyncedCrosshairTarget? where C.Element == KLineCandle, C.Index == Int {
        guard sourceIndex >= 0, !revealedTargetCandles.isEmpty else {
            return nil
        }
        if sourcePeriod == targetPeriod {
            return alignSamePeriod(sourceCandle: sourceCandle, targetCandles: revealedTargetCandles)
        }
        let sourceRank = granularityRank(for: sourcePeriod)
        let targetRank = granularityRank(for: targetPeriod)
        if sourceRank < targetRank {
            return alignSmallToLarge(
                sourceCandle: sourceCandle,
                targetPeriod: targetPeriod,
                targetCandles: revealedTargetCandles
            )
        }
        return alignLargeToSmall(
            sourcePeriod: sourcePeriod,
            sourceCandle: sourceCandle,
            targetCandles: revealedTargetCandles
        )
    }

    private static func alignSamePeriod<C: RandomAccessCollection>(
        sourceCandle: KLineCandle,
        targetCandles: C
    ) -> SyncedCrosshairTarget? where C.Element == KLineCandle, C.Index == Int {
        let targetTime = sourceCandle.datetime
        let idx = targetCandles.partitioningIndex { $0.datetime >= targetTime }
        guard idx < targetCandles.endIndex, targetCandles[idx].datetime == targetTime else {
            return nil
        }
        return SyncedCrosshairTarget(snappedIndex: idx, highlightIndexRange: nil)
    }

    private static func alignSmallToLarge<C: RandomAccessCollection>(
        sourceCandle: KLineCandle,
        targetPeriod: Period,
        targetCandles: C
    ) -> SyncedCrosshairTarget? where C.Element == KLineCandle, C.Index == Int {
        let sourceTime = sourceCandle.datetime
        let idx = targetCandles.partitioningIndex {
            TrainingSetPeriodSemantics.periodEnd(datetime: $0.datetime, period: targetPeriod) >= sourceTime
        }
        guard idx < targetCandles.endIndex else {
            return nil
        }
        let candidate = targetCandles[idx]
        guard let bounds = timeBounds(datetime: candidate.datetime, period: targetPeriod),
              bounds.contains(sourceTime) else {
            return nil
        }
        if TrainingSetPeriodSemantics.isCloseLabelled(targetPeriod), idx > targetCandles.startIndex {
            guard sourceTime > targetCandles[idx - 1].datetime else {
                return nil
            }
        }
        return SyncedCrosshairTarget(snappedIndex: idx, highlightIndexRange: nil)
    }

    private static func alignLargeToSmall<C: RandomAccessCollection>(
        sourcePeriod: Period,
        sourceCandle: KLineCandle,
        targetCandles: C
    ) -> SyncedCrosshairTarget? where C.Element == KLineCandle, C.Index == Int {
        guard let bounds = timeBounds(datetime: sourceCandle.datetime, period: sourcePeriod) else {
            return nil
        }
        let firstIdx: Int
        if bounds.lowerInclusive {
            firstIdx = targetCandles.partitioningIndex { $0.datetime >= bounds.lower }
        } else {
            firstIdx = targetCandles.partitioningIndex { $0.datetime > bounds.lower }
        }
        let afterLastIdx = targetCandles.partitioningIndex { $0.datetime > bounds.upper }
        guard firstIdx < afterLastIdx else {
            return nil
        }
        let lastIdx = afterLastIdx - 1
        let highlight: ClosedRange<Int>? = (lastIdx > firstIdx) ? (firstIdx...lastIdx) : nil
        return SyncedCrosshairTarget(snappedIndex: lastIdx, highlightIndexRange: highlight)
    }

    private static func granularityRank(for period: Period) -> Int {
        switch period {
        case .m1: return 1
        case .m3: return 2
        case .m5: return 3
        case .m15: return 4
        case .m30: return 5
        case .m60: return 6
        case .daily: return 7
        case .weekly: return 8
        case .monthly: return 9
        }
    }

    private static func intradayDurationSeconds(for period: Period) -> Int64? {
        switch period {
        case .m1: return 60
        case .m3: return 180
        case .m5: return 300
        case .m15: return 900
        case .m30: return 1800
        case .m60: return 3600
        case .daily, .weekly, .monthly: return nil
        }
    }

    private static func timeBounds(datetime: Int64, period: Period) -> TimeBounds? {
        if let duration = intradayDurationSeconds(for: period) {
            return TimeBounds(
                lower: datetime - duration,
                upper: TrainingSetPeriodSemantics.periodEnd(datetime: datetime, period: period),
                lowerInclusive: false
            )
        }
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        let date = Date(timeIntervalSince1970: TimeInterval(datetime))
        let dayStart = cal.startOfDay(for: date)
        let lowerDate: Date?
        switch period {
        case .daily:
            lowerDate = dayStart
        case .weekly:
            // 与 TrainingSetPeriodSemantics.periodEnd 对齐：显式 Python weekday (Mon=0..Sun=6)，不用 .weekOfYear。
            let weekday = cal.component(.weekday, from: dayStart)
            let pyWeekday = (weekday + 5) % 7
            lowerDate = cal.date(byAdding: .day, value: -pyWeekday, to: dayStart)
        case .monthly:
            var comps = cal.dateComponents([.year, .month], from: dayStart)
            comps.day = 1
            lowerDate = cal.date(from: comps)
        case .m1, .m3, .m5, .m15, .m30, .m60:
            return nil
        }
        guard let resolvedLowerDate = lowerDate else {
            return nil
        }
        let lower = Int64(resolvedLowerDate.timeIntervalSince1970)
        let upper = TrainingSetPeriodSemantics.periodEnd(datetime: datetime, period: period)
        return TimeBounds(lower: lower, upper: upper, lowerInclusive: true)
    }
}
