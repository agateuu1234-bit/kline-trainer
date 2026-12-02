// ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift
// Single source of truth for Slice 2 period timestamp semantics, Asia/Shanghai calendar
// bounds, endGlobalIndex derivation, coverage resolution, and shared candle validation.

import Foundation

public enum TrainingSetPeriodSemantics: Sendable {

    public static let closeLabelledPeriods: Set<Period> = [.m3, .m15, .m60]

    public static func isCloseLabelled(_ period: Period) -> Bool {
        closeLabelledPeriods.contains(period)
    }

    public static let shanghaiTimeZone = TimeZone(identifier: "Asia/Shanghai")!

    public static let shanghaiCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = shanghaiTimeZone
        return cal
    }()

    /// Convert a UTC Unix second timestamp to calendar `(year, month)` in `Asia/Shanghai`.
    public static func startYearMonth(from startDatetime: Int64) -> (year: Int, month: Int) {
        let comps = shanghaiCalendar.dateComponents(
            [.year, .month],
            from: Date(timeIntervalSince1970: TimeInterval(startDatetime))
        )
        return (comps.year ?? 0, comps.month ?? 0)
    }

    /// Inclusive upper timestamp (`23:59:59` Asia/Shanghai) for opening-side periods;
    /// close-labelled periods return `datetime` verbatim.
    public static func periodEnd(datetime: Int64, period: Period) -> Int64 {
        if isCloseLabelled(period) {
            return datetime
        }
        let date = Date(timeIntervalSince1970: TimeInterval(datetime))
        let dayStart = shanghaiCalendar.startOfDay(for: date)
        let lastDate: Date
        switch period {
        case .daily:
            lastDate = dayStart
        case .weekly:
            // Sunday = 1, Monday = 2, ..., Saturday = 7 -> Python weekday (Mon = 0 .. Sun = 6)
            let weekday = shanghaiCalendar.component(.weekday, from: dayStart)
            let pyWeekday = (weekday + 5) % 7
            let daysToSunday = 6 - pyWeekday
            lastDate = shanghaiCalendar.date(byAdding: .day, value: daysToSunday, to: dayStart)!
        case .monthly:
            let dayCount = shanghaiCalendar.range(of: .day, in: .month, for: dayStart)!.count
            var monthComps = shanghaiCalendar.dateComponents([.year, .month], from: dayStart)
            monthComps.day = dayCount
            lastDate = shanghaiCalendar.date(from: monthComps)!
        case .m3, .m15, .m60:
            return datetime
        }
        var endComps = shanghaiCalendar.dateComponents([.year, .month, .day], from: lastDate)
        endComps.hour = 23
        endComps.minute = 59
        endComps.second = 59
        return Int64(shanghaiCalendar.date(from: endComps)!.timeIntervalSince1970)
    }

    /// Derive expected `endGlobalIndex` from `m3Datetimes` using `bisect_right(m3, upper) - 1` clamped to `[0, count - 1]`.
    public static func derivedEndGlobalIndex(datetime: Int64, period: Period, m3Datetimes: [Int64]) -> Int {
        precondition(!m3Datetimes.isEmpty, "m3Datetimes must be non-empty")
        let upper = periodEnd(datetime: datetime, period: period)
        let bisectRight = m3Datetimes.partitioningIndex { $0 > upper }
        return min(max(bisectRight - 1, 0), m3Datetimes.count - 1)
    }

    /// Strict coverage-end timestamp (`min(m3[endGlobalIndex].datetime, periodEnd)` when in bounds).
    public static func coverageEnd(candle: KLineCandle, m3: [KLineCandle]) -> Int64 {
        let pe = periodEnd(datetime: candle.datetime, period: candle.period)
        if m3.indices.contains(candle.endGlobalIndex) {
            return min(m3[candle.endGlobalIndex].datetime, pe)
        }
        return pe
    }

    /// Check whether `candles[idx]` has started covering `m3[tick]` per period labelling semantics.
    public static func candleHasStarted<C: RandomAccessCollection>(
        at idx: Int,
        in candles: C,
        m3: [KLineCandle],
        tick: Int
    ) -> Bool where C.Element == KLineCandle, C.Index == Int {
        guard candles.indices.contains(idx), m3.indices.contains(tick) else { return false }
        let tickTime = m3[tick].datetime
        let candle = candles[idx]
        if isCloseLabelled(candle.period) {
            return idx == candles.startIndex || tickTime > candles[idx - 1].datetime
        }
        return candle.datetime <= tickTime
    }

    /// Find first candidate with `coverageEnd >= m3[tick].datetime` and whether that candidate covers `tick`.
    public static func resolveCandidate<C: RandomAccessCollection>(
        in candles: C,
        m3: [KLineCandle],
        tick: Int
    ) -> (candidateIdx: Int, hasStarted: Bool) where C.Element == KLineCandle, C.Index == Int {
        guard !candles.isEmpty, m3.indices.contains(tick) else {
            return (candles.endIndex, false)
        }
        let tickTime = m3[tick].datetime
        let idx = candles.partitioningIndex { coverageEnd(candle: $0, m3: m3) >= tickTime }
        let started = idx < candles.endIndex && candleHasStarted(at: idx, in: candles, m3: m3, tick: tick)
        return (idx, started)
    }

    /// Return the index of the candle actually covering `m3[tick]`, or `nil` when in a gap or before start.
    public static func resolveCandidateAndCoverage<C: RandomAccessCollection>(
        in candles: C,
        m3: [KLineCandle],
        tick: Int
    ) -> Int? where C.Element == KLineCandle, C.Index == Int {
        let resolved = resolveCandidate(in: candles, m3: m3, tick: tick)
        return resolved.hasStarted ? resolved.candidateIdx : nil
    }

    /// Shared Slice 2 structural and numeric validation enforced by both production and preview readers.
    public static func validateAllCandles(_ data: [Period: [KLineCandle]]) throws {
        if data.values.allSatisfy(\.isEmpty) {
            return
        }

        for (period, list) in data {
            var prevDatetime: Int64?
            var prevPeriodEnd: Int64?
            for c in list {
                guard c.period == period else {
                    throw AppError.persistence(.dbCorrupted)
                }
                guard c.open.isFinite, c.open > 0,
                      c.high.isFinite, c.high > 0,
                      c.low.isFinite, c.low > 0,
                      c.close.isFinite, c.close > 0,
                      c.high >= max(c.open, c.close, c.low),
                      c.low <= min(c.open, c.close, c.high),
                      c.volume >= 0 else {
                    throw AppError.persistence(.dbCorrupted)
                }
                for opt in [c.amount, c.ma66, c.bollUpper, c.bollMid, c.bollLower,
                            c.macdDiff, c.macdDea, c.macdBar] {
                    if let v = opt, !v.isFinite {
                        throw AppError.persistence(.dbCorrupted)
                    }
                }
                if let a = c.amount, a < 0 {
                    throw AppError.persistence(.dbCorrupted)
                }
                if let prevDt = prevDatetime, c.datetime <= prevDt {
                    throw AppError.persistence(.dbCorrupted)
                }
                prevDatetime = c.datetime

                guard c.endGlobalIndex >= 0 else {
                    throw AppError.persistence(.dbCorrupted)
                }
                if period != .m3 {
                    guard c.globalIndex == nil else {
                        throw AppError.persistence(.dbCorrupted)
                    }
                    let pe = periodEnd(datetime: c.datetime, period: period)
                    if let prevPe = prevPeriodEnd, pe <= prevPe {
                        throw AppError.persistence(.dbCorrupted)
                    }
                    prevPeriodEnd = pe
                }
            }
        }

        guard let m3Candles = data[.m3], !m3Candles.isEmpty else {
            throw AppError.persistence(.dbCorrupted)
        }
        for (i, c) in m3Candles.enumerated() {
            guard let g = c.globalIndex, g == c.endGlobalIndex, g == i else {
                throw AppError.persistence(.dbCorrupted)
            }
        }
        let m3Dts = m3Candles.map(\.datetime)
        let m3Max = m3Candles.count - 1

        for (period, candles) in data where period != .m3 {
            for (i, c) in candles.enumerated() {
                guard c.endGlobalIndex <= m3Max else {
                    throw AppError.persistence(.dbCorrupted)
                }
                guard c.endGlobalIndex == derivedEndGlobalIndex(
                    datetime: c.datetime, period: period, m3Datetimes: m3Dts) else {
                    throw AppError.persistence(.dbCorrupted)
                }
                let lower: Int
                if isCloseLabelled(period) {
                    lower = (i == 0) ? 0 : m3Dts.partitioningIndex { $0 > candles[i - 1].datetime }
                } else {
                    lower = m3Dts.partitioningIndex { $0 >= c.datetime }
                }
                guard lower <= c.endGlobalIndex else {
                    throw AppError.persistence(.dbCorrupted)
                }
            }
        }
    }
}
