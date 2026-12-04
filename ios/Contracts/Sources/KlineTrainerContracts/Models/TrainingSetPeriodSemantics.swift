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
        for (period, candles) in data {
            try validatePeriodCandles(candles, for: period)
        }
        let m3Datetimes = try validatedM3Datetimes(from: data)
        for (period, candles) in data.filter({ $0.key != .m3 }) {
            try validateNonM3Coverage(candles, period: period, m3Datetimes: m3Datetimes)
        }
    }

    private struct PeriodCandleSequenceValidator {
        let period: Period
        private var prevDatetime: Int64?
        private var prevPeriodEnd: Int64?

        init(period: Period) {
            self.period = period
        }

        mutating func validate(_ candle: KLineCandle) throws {
            guard candle.period == period, candle.endGlobalIndex >= 0 else {
                throw AppError.persistence(.dbCorrupted)
            }
            try TrainingSetPeriodSemantics.validateNumericFields(candle)
            try acceptMonotonicTimestamps(candle)
        }

        private mutating func acceptMonotonicTimestamps(_ candle: KLineCandle) throws {
            if let prevDatetime, candle.datetime <= prevDatetime {
                throw AppError.persistence(.dbCorrupted)
            }
            prevDatetime = candle.datetime
            if period == .m3 {
                return
            }
            guard candle.globalIndex == nil else {
                throw AppError.persistence(.dbCorrupted)
            }
            let currentPeriodEnd = TrainingSetPeriodSemantics.periodEnd(
                datetime: candle.datetime, period: candle.period
            )
            if let prevPeriodEnd, currentPeriodEnd <= prevPeriodEnd {
                throw AppError.persistence(.dbCorrupted)
            }
            prevPeriodEnd = currentPeriodEnd
        }
    }

    private static func validateNumericFields(_ candle: KLineCandle) throws {
        try validateOHLCV(candle)
        try validateOptionalIndicators(candle)
    }

    private static func validatePeriodCandles(_ candles: [KLineCandle], for period: Period) throws {
        var validator = PeriodCandleSequenceValidator(period: period)
        for candle in candles {
            try validator.validate(candle)
        }
    }

    private static func isValidPositivePrice(_ value: Double) -> Bool {
        value.isFinite && value > 0
    }

    private static func validateOHLCV(_ candle: KLineCandle) throws {
        guard isValidPositivePrice(candle.open),
              isValidPositivePrice(candle.high),
              isValidPositivePrice(candle.low),
              isValidPositivePrice(candle.close),
              candle.high >= max(candle.open, candle.close, candle.low),
              candle.low <= min(candle.open, candle.close, candle.high),
              candle.volume >= 0 else {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private static func validateOptionalIndicators(_ candle: KLineCandle) throws {
        let optionals = [
            candle.amount, candle.ma66, candle.bollUpper, candle.bollMid,
            candle.bollLower, candle.macdDiff, candle.macdDea, candle.macdBar
        ]
        for value in optionals {
            if let v = value, !v.isFinite {
                throw AppError.persistence(.dbCorrupted)
            }
        }
        if let amount = candle.amount, amount < 0 {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private static func validatedM3Datetimes(from data: [Period: [KLineCandle]]) throws -> [Int64] {
        guard let m3Candles = data[.m3], !m3Candles.isEmpty else {
            throw AppError.persistence(.dbCorrupted)
        }
        for (index, candle) in m3Candles.enumerated() {
            guard let globalIndex = candle.globalIndex,
                  globalIndex == candle.endGlobalIndex,
                  globalIndex == index else {
                throw AppError.persistence(.dbCorrupted)
            }
        }
        return m3Candles.map(\.datetime)
    }

    private static func validateNonM3Coverage(
        _ candles: [KLineCandle],
        period: Period,
        m3Datetimes: [Int64]
    ) throws {
        let m3Max = m3Datetimes.count - 1
        for (index, candle) in candles.enumerated() {
            guard candle.endGlobalIndex <= m3Max else {
                throw AppError.persistence(.dbCorrupted)
            }
            let expectedEnd = derivedEndGlobalIndex(
                datetime: candle.datetime, period: period, m3Datetimes: m3Datetimes
            )
            guard candle.endGlobalIndex == expectedEnd else {
                throw AppError.persistence(.dbCorrupted)
            }
            let lower = coverageLowerBound(
                at: index, in: candles, period: period, m3Datetimes: m3Datetimes
            )
            guard lower <= candle.endGlobalIndex else {
                throw AppError.persistence(.dbCorrupted)
            }
        }
    }

    private static func coverageLowerBound(
        at index: Int,
        in candles: [KLineCandle],
        period: Period,
        m3Datetimes: [Int64]
    ) -> Int {
        if isCloseLabelled(period) {
            return index == 0 ? 0 : m3Datetimes.partitioningIndex { $0 > candles[index - 1].datetime }
        }
        return m3Datetimes.partitioningIndex { $0 >= candles[index].datetime }
    }
}
