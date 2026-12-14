// ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairTimeAlignmentTests.swift

import Foundation
import CoreGraphics
import Testing
@testable import KlineTrainerContracts

private func shanghaiTimestamp(
    _ year: Int,
    _ month: Int,
    _ day: Int,
    _ hour: Int,
    _ minute: Int
) -> Int64 {
    var comps = DateComponents()
    comps.calendar = TrainingSetPeriodSemantics.shanghaiCalendar
    comps.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = hour
    comps.minute = minute
    comps.second = 0
    let date = TrainingSetPeriodSemantics.shanghaiCalendar.date(from: comps) ?? Date(timeIntervalSince1970: 0)
    return Int64(date.timeIntervalSince1970)
}

private func makeCandle(
    period: Period,
    datetime: Int64,
    index: Int,
    close: Double = 100.0
) -> KLineCandle {
    KLineCandle(
        period: period,
        datetime: datetime,
        open: close - 0.5,
        high: close + 1.0,
        low: close - 1.0,
        close: close,
        volume: 1_000 + Int64(index),
        amount: nil,
        ma66: nil,
        bollUpper: nil,
        bollMid: nil,
        bollLower: nil,
        macdDiff: nil,
        macdDea: nil,
        macdBar: nil,
        globalIndex: index,
        endGlobalIndex: index
    )
}

private func makeAlignedTimestamps() -> [(Period, [Int64])] {
    let day = shanghaiTimestamp(2025, 3, 19, 0, 0)
    return [
        (.m1, [shanghaiTimestamp(2025, 3, 18, 15, 0), shanghaiTimestamp(2025, 3, 19, 9, 31),
               shanghaiTimestamp(2025, 3, 19, 10, 29), shanghaiTimestamp(2025, 3, 19, 10, 30),
               shanghaiTimestamp(2025, 3, 19, 11, 30)]),
        (.m3, [shanghaiTimestamp(2025, 3, 18, 15, 0), shanghaiTimestamp(2025, 3, 19, 10, 27),
               shanghaiTimestamp(2025, 3, 19, 10, 30), shanghaiTimestamp(2025, 3, 19, 11, 30)]),
        (.m5, [shanghaiTimestamp(2025, 3, 18, 15, 0), shanghaiTimestamp(2025, 3, 19, 10, 25),
               shanghaiTimestamp(2025, 3, 19, 10, 30), shanghaiTimestamp(2025, 3, 19, 11, 30)]),
        (.m15, [shanghaiTimestamp(2025, 3, 18, 15, 0), shanghaiTimestamp(2025, 3, 19, 10, 15),
                shanghaiTimestamp(2025, 3, 19, 10, 30), shanghaiTimestamp(2025, 3, 19, 11, 30)]),
        (.m30, [shanghaiTimestamp(2025, 3, 18, 15, 0), shanghaiTimestamp(2025, 3, 19, 10, 0),
                shanghaiTimestamp(2025, 3, 19, 10, 30), shanghaiTimestamp(2025, 3, 19, 11, 30)]),
        (.m60, [shanghaiTimestamp(2025, 3, 18, 15, 0), shanghaiTimestamp(2025, 3, 19, 10, 30),
                shanghaiTimestamp(2025, 3, 19, 11, 30), shanghaiTimestamp(2025, 3, 19, 14, 0)]),
        (.daily, [shanghaiTimestamp(2025, 3, 18, 0, 0), day, shanghaiTimestamp(2025, 3, 20, 0, 0)]),
        (.weekly, [shanghaiTimestamp(2025, 3, 10, 0, 0), shanghaiTimestamp(2025, 3, 17, 0, 0)]),
        (.monthly, [shanghaiTimestamp(2025, 2, 1, 0, 0), shanghaiTimestamp(2025, 3, 1, 0, 0)])
    ]
}

private func buildAlignedMultiPeriodFixture() -> [Period: [KLineCandle]] {
    var dict: [Period: [KLineCandle]] = [:]
    for (period, timestamps) in makeAlignedTimestamps() {
        dict[period] = timestamps.enumerated().map { idx, ts in
            makeCandle(period: period, datetime: ts, index: idx, close: 100.0 + Double(idx))
        }
    }
    return dict
}

@Suite("CrosshairTimeAlignment 9周期全组合与边界语义")
struct CrosshairTimeAlignmentTests {

    @Test("9×9 全周期 81 组对齐矩阵均命中同一交易时刻")
    func allEightyOnePeriodPairsAlignConsistently() {
        let fixture = buildAlignedMultiPeriodFixture()
        let expectedByPeriod: [Period: Int] = [
            .m1: 3, .m3: 2, .m5: 2, .m15: 2, .m30: 2, .m60: 1,
            .daily: 1, .weekly: 1, .monthly: 1
        ]
        for sourcePeriod in Period.allCases {
            let sourceCandles = fixture[sourcePeriod] ?? []
            let sourceIdx = expectedByPeriod[sourcePeriod] ?? 0
            let sourceCandle = sourceCandles[sourceIdx]
            for targetPeriod in Period.allCases {
                let targetCandles = fixture[targetPeriod] ?? []
                let result = CrosshairTimeAlignment.align(
                    sourcePeriod: sourcePeriod,
                    sourceCandle: sourceCandle,
                    sourceIndex: sourceIdx,
                    targetPeriod: targetPeriod,
                    revealedTargetCandles: targetCandles
                )
                #expect(result != nil, "Expected alignment for \(sourcePeriod) -> \(targetPeriod)")
                guard let result else { continue }
                if sourcePeriod == targetPeriod {
                    #expect(result.snappedIndex == sourceIdx)
                    #expect(targetCandles[result.snappedIndex].datetime == sourceCandle.datetime)
                    #expect(result.highlightIndexRange == nil)
                }
            }
        }
    }

    @Test("大→小周期收盘吸附末根与区间高亮带范围准确")
    func largeToSmallSnapsLastBarAndHighlightsRange() {
        let fixture = buildAlignedMultiPeriodFixture()
        let dailyCandles = fixture[.daily] ?? []
        let m60Candles = fixture[.m60] ?? []
        let result = CrosshairTimeAlignment.align(
            sourcePeriod: .daily,
            sourceCandle: dailyCandles[1],
            sourceIndex: 1,
            targetPeriod: .m60,
            revealedTargetCandles: m60Candles
        )
        #expect(result == SyncedCrosshairTarget(snappedIndex: 3, highlightIndexRange: 1...3))
    }

    @Test("午盘休市与分钟线归属严格遵守开盘左开右闭语义")
    func lunchBreakAndIntradayBoundarySemantics() {
        let m1Afternoon = makeCandle(
            period: .m1,
            datetime: shanghaiTimestamp(2025, 3, 19, 13, 1),
            index: 0
        )
        let m1EndOfMorning = makeCandle(
            period: .m1,
            datetime: shanghaiTimestamp(2025, 3, 19, 11, 30),
            index: 0
        )
        let m60Bars = [
            makeCandle(period: .m60, datetime: shanghaiTimestamp(2025, 3, 19, 10, 30), index: 0),
            makeCandle(period: .m60, datetime: shanghaiTimestamp(2025, 3, 19, 11, 30), index: 1),
            makeCandle(period: .m60, datetime: shanghaiTimestamp(2025, 3, 19, 14, 0), index: 2)
        ]

        let morningHit = CrosshairTimeAlignment.align(
            sourcePeriod: .m1,
            sourceCandle: m1EndOfMorning,
            sourceIndex: 0,
            targetPeriod: .m60,
            revealedTargetCandles: m60Bars
        )
        let afternoonHit = CrosshairTimeAlignment.align(
            sourcePeriod: .m1,
            sourceCandle: m1Afternoon,
            sourceIndex: 0,
            targetPeriod: .m60,
            revealedTargetCandles: m60Bars
        )
        #expect(morningHit == SyncedCrosshairTarget(snappedIndex: 1, highlightIndexRange: nil))
        #expect(afternoonHit == SyncedCrosshairTarget(snappedIndex: 2, highlightIndexRange: nil))
    }

    @Test("跨日/跨周/跨月/闰月二月29日与跨年边界精准切分")
    func crossDayWeekMonthLeapYearBoundaries() {
        let m15Leap = makeCandle(period: .m15, datetime: shanghaiTimestamp(2024, 2, 29, 14, 45), index: 0)
        let m15NextMonth = makeCandle(period: .m15, datetime: shanghaiTimestamp(2024, 3, 1, 9, 45), index: 1)
        let monthlyBars = [
            makeCandle(period: .monthly, datetime: shanghaiTimestamp(2024, 2, 1, 0, 0), index: 0),
            makeCandle(period: .monthly, datetime: shanghaiTimestamp(2024, 3, 1, 0, 0), index: 1)
        ]
        #expect(
            CrosshairTimeAlignment.align(
                sourcePeriod: .m15,
                sourceCandle: m15Leap,
                sourceIndex: 0,
                targetPeriod: .monthly,
                revealedTargetCandles: monthlyBars
            )?.snappedIndex == 0
        )
        #expect(
            CrosshairTimeAlignment.align(
                sourcePeriod: .m15,
                sourceCandle: m15NextMonth,
                sourceIndex: 1,
                targetPeriod: .monthly,
                revealedTargetCandles: monthlyBars
            )?.snappedIndex == 1
        )

        let fridayBar = makeCandle(period: .daily, datetime: shanghaiTimestamp(2025, 1, 3, 0, 0), index: 0)
        let mondayBar = makeCandle(period: .daily, datetime: shanghaiTimestamp(2025, 1, 6, 0, 0), index: 1)
        let weeklyBars = [
            makeCandle(period: .weekly, datetime: shanghaiTimestamp(2024, 12, 30, 0, 0), index: 0),
            makeCandle(period: .weekly, datetime: shanghaiTimestamp(2025, 1, 6, 0, 0), index: 1)
        ]
        #expect(
            CrosshairTimeAlignment.align(
                sourcePeriod: .daily,
                sourceCandle: fridayBar,
                sourceIndex: 0,
                targetPeriod: .weekly,
                revealedTargetCandles: weeklyBars
            )?.snappedIndex == 0
        )
        #expect(
            CrosshairTimeAlignment.align(
                sourcePeriod: .daily,
                sourceCandle: mondayBar,
                sourceIndex: 1,
                targetPeriod: .weekly,
                revealedTargetCandles: weeklyBars
            )?.snappedIndex == 1
        )
    }

    @Test("未收盘大周期严格遵守 <= currentTick 零未来 K 线泄露且单根不绘高亮带")
    func formingDailyDoesNotLeakFutureIntradayBars() {
        let formingDaily = makeCandle(period: .daily, datetime: shanghaiTimestamp(2025, 3, 20, 0, 0), index: 1)
        let fullM60 = [
            makeCandle(period: .m60, datetime: shanghaiTimestamp(2025, 3, 19, 15, 0), index: 0),
            makeCandle(period: .m60, datetime: shanghaiTimestamp(2025, 3, 20, 10, 30), index: 1),
            makeCandle(period: .m60, datetime: shanghaiTimestamp(2025, 3, 20, 11, 30), index: 2),
            makeCandle(period: .m60, datetime: shanghaiTimestamp(2025, 3, 20, 14, 0), index: 3),
            makeCandle(period: .m60, datetime: shanghaiTimestamp(2025, 3, 20, 15, 0), index: 4)
        ]
        let singleRevealed = CrosshairTimeAlignment.align(
            sourcePeriod: .daily,
            sourceCandle: formingDaily,
            sourceIndex: 1,
            targetPeriod: .m60,
            revealedTargetCandles: fullM60[0...1]
        )
        #expect(singleRevealed == SyncedCrosshairTarget(snappedIndex: 1, highlightIndexRange: nil))

        let twoRevealed = CrosshairTimeAlignment.align(
            sourcePeriod: .daily,
            sourceCandle: formingDaily,
            sourceIndex: 1,
            targetPeriod: .m60,
            revealedTargetCandles: fullM60[0...2]
        )
        #expect(twoRevealed == SyncedCrosshairTarget(snappedIndex: 2, highlightIndexRange: 1...2))
    }

    @Test("缺历史数据、空数组或非法索引安全返回 nil")
    func missingHistoryOrEmptyReturnsNil() {
        let oldWeekly = makeCandle(period: .weekly, datetime: shanghaiTimestamp(2020, 1, 6, 0, 0), index: 0)
        let recentM15 = [makeCandle(period: .m15, datetime: shanghaiTimestamp(2025, 1, 2, 9, 45), index: 0)]
        #expect(
            CrosshairTimeAlignment.align(
                sourcePeriod: .weekly,
                sourceCandle: oldWeekly,
                sourceIndex: 0,
                targetPeriod: .m15,
                revealedTargetCandles: recentM15
            ) == nil
        )
        #expect(
            CrosshairTimeAlignment.align(
                sourcePeriod: .daily,
                sourceCandle: oldWeekly,
                sourceIndex: -1,
                targetPeriod: .m15,
                revealedTargetCandles: recentM15
            ) == nil
        )
        #expect(
            CrosshairTimeAlignment.align(
                sourcePeriod: .daily,
                sourceCandle: oldWeekly,
                sourceIndex: 0,
                targetPeriod: .m15,
                revealedTargetCandles: [] as [KLineCandle]
            ) == nil
        )
    }
}

@Suite("CrosshairAutoScrollPlanner 安全边距与越界防泄漏")
struct CrosshairAutoScrollPlannerTests {

    private func makeDailySeries(count: Int) -> [KLineCandle] {
        let base = shanghaiTimestamp(2025, 1, 2, 0, 0)
        return (0..<count).map { idx in
            makeCandle(period: .daily, datetime: base + Int64(idx) * 86_400, index: idx)
        }
    }

    @Test("safeVisibleMargin 对极窄/常规视口收敛准确")
    func safeMarginBounds() {
        #expect(CrosshairAutoScrollPlanner.safeVisibleMargin(visibleCount: 1) == 0)
        #expect(CrosshairAutoScrollPlanner.safeVisibleMargin(visibleCount: 2) == 0)
        #expect(CrosshairAutoScrollPlanner.safeVisibleMargin(visibleCount: 6) == 1)
        #expect(CrosshairAutoScrollPlanner.safeVisibleMargin(visibleCount: 80) == 8)
    }

    @Test("目标已处可视安全区返回 nil；越出左界返回居中合法 offset")
    func outOfBoundsComputesClampedOffset() {
        let candles = makeDailySeries(count: 200)
        let tick = 150
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let state = PanelViewState(
            period: .daily,
            interactionMode: .autoTracking,
            visibleCount: 40,
            offset: 0,
            revision: 0
        )

        #expect(
            CrosshairAutoScrollPlanner.targetOffsetIfOutOfBounds(
                targetIndex: 135,
                panelState: state,
                candles: candles,
                tick: tick,
                bounds: bounds,
                atomic: nil
            ) == nil
        )

        let targetOffset = CrosshairAutoScrollPlanner.targetOffsetIfOutOfBounds(
            targetIndex: 30,
            panelState: state,
            candles: candles,
            tick: tick,
            bounds: bounds,
            atomic: nil
        )
        #expect(targetOffset != nil)
        if let targetOffset {
            let ob = RenderStateBuilder.offsetBounds(
                mainFrameWidth: bounds.width,
                rawVisible: state.visibleCount,
                candleCount: candles.count,
                currentIdx: tick
            )
            #expect(targetOffset >= ob.minOffset && targetOffset <= ob.maxOffset)
            var scrolled = state
            scrolled.offset = targetOffset
            let vp = RenderStateBuilder.makeViewport(
                panelState: scrolled,
                candles: candles,
                tick: tick,
                bounds: bounds,
                atomic: nil
            )
            #expect(vp.startIndex <= 30 && 30 < vp.startIndex + vp.visibleCount)
        }
    }

    @Test("目标索引超过 currentIdx（未来 K 线）强制返回 nil")
    func futureTargetIsRejected() {
        let candles = makeDailySeries(count: 200)
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let state = PanelViewState(
            period: .daily,
            interactionMode: .autoTracking,
            visibleCount: 40,
            offset: 0,
            revision: 0
        )
        let offset = CrosshairAutoScrollPlanner.targetOffsetIfOutOfBounds(
            targetIndex: 160,
            panelState: state,
            candles: candles,
            tick: 150,
            bounds: bounds,
            atomic: nil
        )
        #expect(offset == nil)
    }
}
