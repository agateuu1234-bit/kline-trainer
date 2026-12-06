// ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift
// Single source of truth for Slice 2 period timestamp semantics, Asia/Shanghai calendar
// bounds, endGlobalIndex derivation, coverage resolution, and shared candle validation.

import Foundation

public enum TrainingSetPeriodSemantics: Sendable {

    public static let closeLabelledPeriods: Set<Period> = [.m1, .m3, .m5, .m15, .m30, .m60]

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
        case .m1, .m3, .m5, .m15, .m30, .m60:
            return datetime
        }
        var endComps = shanghaiCalendar.dateComponents([.year, .month, .day], from: lastDate)
        endComps.hour = 23
        endComps.minute = 59
        endComps.second = 59
        return Int64(shanghaiCalendar.date(from: endComps)!.timeIntervalSince1970)
    }

    /// Market-close boundary timestamp (`15:00:00` Asia/Shanghai on the final trading weekday)
    /// for opening-side calendar periods; close-labelled periods return `datetime` verbatim.
    public static func sessionClose(datetime: Int64, period: Period) -> Int64 {
        if isCloseLabelled(period) {
            return datetime
        }
        let date = Date(timeIntervalSince1970: TimeInterval(datetime))
        let dayStart = shanghaiCalendar.startOfDay(for: date)
        let closeDay: Date
        switch period {
        case .daily:
            closeDay = dayStart
        case .weekly:
            let weekday = shanghaiCalendar.component(.weekday, from: dayStart)
            let pyWeekday = (weekday + 5) % 7
            closeDay = shanghaiCalendar.date(byAdding: .day, value: 4 - pyWeekday, to: dayStart)!
        case .monthly:
            let dayCount = shanghaiCalendar.range(of: .day, in: .month, for: dayStart)!.count
            var monthComps = shanghaiCalendar.dateComponents([.year, .month], from: dayStart)
            monthComps.day = dayCount
            let lastCalendarDay = shanghaiCalendar.date(from: monthComps)!
            let lastWeekday = (shanghaiCalendar.component(.weekday, from: lastCalendarDay) + 5) % 7
            let backDays = lastWeekday >= 5 ? -(lastWeekday - 4) : 0
            closeDay = shanghaiCalendar.date(byAdding: .day, value: backDays, to: lastCalendarDay)!
        case .m1, .m3, .m5, .m15, .m30, .m60:
            return datetime
        }
        var closeComps = shanghaiCalendar.dateComponents([.year, .month, .day], from: closeDay)
        closeComps.hour = 15
        closeComps.minute = 0
        closeComps.second = 0
        return Int64(shanghaiCalendar.date(from: closeComps)!.timeIntervalSince1970)
    }

    /// Atomic clock period for a given training set `PRAGMA user_version` (`2 -> .m3`, `3 -> .m1`).
    public static func atomicPeriod(forSchemaVersion version: Int) -> Period? {
        switch version {
        case 2: return .m3
        case 3: return .m1
        default: return nil
        }
    }

    /// Required complete period set for a given training set `PRAGMA user_version`.
    public static func requiredPeriods(forSchemaVersion version: Int) -> Set<Period>? {
        switch version {
        case 2: return [.m3, .m15, .m60, .daily, .weekly, .monthly]
        case 3: return Set(Period.allCases)
        default: return nil
        }
    }

    /// Minutes per atomic tick for a training set schema version (`2 -> 3.0`, `3 -> 1.0`, unsupported `-> nil`).
    public static func minutesPerAtomicTick(forSchemaVersion version: Int) -> Double? {
        switch version {
        case 2: return 3.0
        case 3: return 1.0
        default: return nil
        }
    }

    /// Resolve the active atomic period from a loaded candle dictionary (`.m1` preferred over `.m3`).
    public static func resolveAtomicPeriod(in data: [Period: [KLineCandle]]) -> Period? {
        if let m1 = data[.m1], !m1.isEmpty { return .m1 }
        if let m3 = data[.m3], !m3.isEmpty { return .m3 }
        return nil
    }

    /// Resolve the active atomic `(period, candles)` pair from a loaded candle dictionary.
    public static func resolveAtomicCandles(in data: [Period: [KLineCandle]]) -> (period: Period, candles: [KLineCandle])? {
        guard let period = resolveAtomicPeriod(in: data),
              let candles = data[period], !candles.isEmpty else {
            return nil
        }
        return (period, candles)
    }

    /// Derive expected `endGlobalIndex` from `atomicDatetimes` using `bisect_right(atomic, upper) - 1` clamped to `[0, count - 1]`.
    public static func derivedEndGlobalIndex(datetime: Int64, period: Period, atomicDatetimes: [Int64]) -> Int {
        precondition(!atomicDatetimes.isEmpty, "atomicDatetimes must be non-empty")
        let upper = periodEnd(datetime: datetime, period: period)
        let bisectRight = atomicDatetimes.partitioningIndex { $0 > upper }
        return min(max(bisectRight - 1, 0), atomicDatetimes.count - 1)
    }

    /// Legacy v2 wrapper forwarding to `derivedEndGlobalIndex(datetime:period:atomicDatetimes:)`.
    public static func derivedEndGlobalIndex(datetime: Int64, period: Period, m3Datetimes: [Int64]) -> Int {
        derivedEndGlobalIndex(datetime: datetime, period: period, atomicDatetimes: m3Datetimes)
    }

    /// Strict coverage-end timestamp (`min(atomic[endGlobalIndex].datetime, periodEnd)` when in bounds).
    public static func coverageEnd(candle: KLineCandle, atomic: [KLineCandle]) -> Int64 {
        let pe = periodEnd(datetime: candle.datetime, period: candle.period)
        if atomic.indices.contains(candle.endGlobalIndex) {
            return min(atomic[candle.endGlobalIndex].datetime, pe)
        }
        return pe
    }

    /// Legacy v2 wrapper forwarding to `coverageEnd(candle:atomic:)`.
    public static func coverageEnd(candle: KLineCandle, m3: [KLineCandle]) -> Int64 {
        coverageEnd(candle: candle, atomic: m3)
    }

    /// Check whether `candles[idx]` has started covering `atomic[tick]` per period labelling semantics.
    public static func candleHasStarted<C: RandomAccessCollection>(
        at idx: Int,
        in candles: C,
        atomic: [KLineCandle],
        tick: Int
    ) -> Bool where C.Element == KLineCandle, C.Index == Int {
        guard candles.indices.contains(idx), atomic.indices.contains(tick) else { return false }
        let tickTime = atomic[tick].datetime
        let candle = candles[idx]
        if isCloseLabelled(candle.period) {
            return idx == candles.startIndex || tickTime > candles[idx - 1].datetime
        }
        return candle.datetime <= tickTime
    }

    /// Legacy v2 wrapper forwarding to `candleHasStarted(at:in:atomic:tick:)`.
    public static func candleHasStarted<C: RandomAccessCollection>(
        at idx: Int,
        in candles: C,
        m3: [KLineCandle],
        tick: Int
    ) -> Bool where C.Element == KLineCandle, C.Index == Int {
        candleHasStarted(at: idx, in: candles, atomic: m3, tick: tick)
    }

    /// Find first candidate with `coverageEnd >= atomic[tick].datetime` and whether that candidate covers `tick`.
    public static func resolveCandidate<C: RandomAccessCollection>(
        in candles: C,
        atomic: [KLineCandle],
        tick: Int
    ) -> (candidateIdx: Int, hasStarted: Bool) where C.Element == KLineCandle, C.Index == Int {
        guard !candles.isEmpty, atomic.indices.contains(tick) else {
            return (candles.endIndex, false)
        }
        let tickTime = atomic[tick].datetime
        let idx = candles.partitioningIndex { coverageEnd(candle: $0, atomic: atomic) >= tickTime }
        let started = idx < candles.endIndex && candleHasStarted(at: idx, in: candles, atomic: atomic, tick: tick)
        return (idx, started)
    }

    /// Legacy v2 wrapper forwarding to `resolveCandidate(in:atomic:tick:)`.
    public static func resolveCandidate<C: RandomAccessCollection>(
        in candles: C,
        m3: [KLineCandle],
        tick: Int
    ) -> (candidateIdx: Int, hasStarted: Bool) where C.Element == KLineCandle, C.Index == Int {
        resolveCandidate(in: candles, atomic: m3, tick: tick)
    }

    /// Return the index of the candle actually covering `atomic[tick]`, or `nil` when in a gap or before start.
    public static func resolveCandidateAndCoverage<C: RandomAccessCollection>(
        in candles: C,
        atomic: [KLineCandle],
        tick: Int
    ) -> Int? where C.Element == KLineCandle, C.Index == Int {
        let resolved = resolveCandidate(in: candles, atomic: atomic, tick: tick)
        return resolved.hasStarted ? resolved.candidateIdx : nil
    }

    /// Legacy v2 wrapper forwarding to `resolveCandidateAndCoverage(in:atomic:tick:)`.
    public static func resolveCandidateAndCoverage<C: RandomAccessCollection>(
        in candles: C,
        m3: [KLineCandle],
        tick: Int
    ) -> Int? where C.Element == KLineCandle, C.Index == Int {
        resolveCandidateAndCoverage(in: candles, atomic: m3, tick: tick)
    }

    /// Shared Slice 2 structural and numeric validation parameterized by `schemaVersion`.
    public static func validateAllCandles(
        _ data: [Period: [KLineCandle]],
        schemaVersion: Int,
        requireCompletePeriods: Bool
    ) throws {
        guard let atomicPeriod = atomicPeriod(forSchemaVersion: schemaVersion),
              let required = requiredPeriods(forSchemaVersion: schemaVersion) else {
            throw AppError.persistence(.dbCorrupted)
        }
        if data.values.allSatisfy(\.isEmpty) {
            if requireCompletePeriods {
                throw AppError.persistence(.dbCorrupted)
            }
            return
        }
        if requireCompletePeriods {
            for p in required {
                guard let arr = data[p], !arr.isEmpty else {
                    throw AppError.persistence(.dbCorrupted)
                }
            }
        }
        for (period, candles) in data where !candles.isEmpty {
            guard required.contains(period) else {
                throw AppError.persistence(.dbCorrupted)
            }
            try validatePeriodCandles(candles, for: period, atomicPeriod: atomicPeriod)
        }
        let atomicDatetimes = try validatedAtomicDatetimes(from: data, atomicPeriod: atomicPeriod)
        for (period, candles) in data where period != atomicPeriod && !candles.isEmpty {
            try validateNonAtomicCoverage(candles, period: period, atomicDatetimes: atomicDatetimes)
        }
    }

    /// Legacy single-argument overload inferring v2 vs v3 from keys (`requireCompletePeriods: false`).
    public static func validateAllCandles(_ data: [Period: [KLineCandle]]) throws {
        let hasV3OnlyPeriod = [Period.m1, .m5, .m30].contains { !(data[$0]?.isEmpty ?? true) }
        try validateAllCandles(
            data,
            schemaVersion: hasV3OnlyPeriod ? 3 : 2,
            requireCompletePeriods: false
        )
    }

    private struct PeriodCandleSequenceValidator {
        let period: Period
        let atomicPeriod: Period
        private var prevDatetime: Int64?
        private var prevPeriodEnd: Int64?

        init(period: Period, atomicPeriod: Period) {
            self.period = period
            self.atomicPeriod = atomicPeriod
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
            if period == atomicPeriod {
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

    private static func validatePeriodCandles(_ candles: [KLineCandle], for period: Period, atomicPeriod: Period) throws {
        var validator = PeriodCandleSequenceValidator(period: period, atomicPeriod: atomicPeriod)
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

    private static func validatedAtomicDatetimes(from data: [Period: [KLineCandle]], atomicPeriod: Period) throws -> [Int64] {
        guard let atomicCandles = data[atomicPeriod], !atomicCandles.isEmpty else {
            throw AppError.persistence(.dbCorrupted)
        }
        for (index, candle) in atomicCandles.enumerated() {
            guard let globalIndex = candle.globalIndex,
                  globalIndex == candle.endGlobalIndex,
                  globalIndex == index else {
                throw AppError.persistence(.dbCorrupted)
            }
        }
        return atomicCandles.map(\.datetime)
    }

    private static func validateNonAtomicCoverage(
        _ candles: [KLineCandle],
        period: Period,
        atomicDatetimes: [Int64]
    ) throws {
        let atomicMax = atomicDatetimes.count - 1
        for (index, candle) in candles.enumerated() {
            guard candle.endGlobalIndex <= atomicMax else {
                throw AppError.persistence(.dbCorrupted)
            }
            let expectedEnd = derivedEndGlobalIndex(
                datetime: candle.datetime, period: period, atomicDatetimes: atomicDatetimes
            )
            guard candle.endGlobalIndex == expectedEnd else {
                throw AppError.persistence(.dbCorrupted)
            }
            let lower = coverageLowerBound(
                at: index, in: candles, period: period, atomicDatetimes: atomicDatetimes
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
        atomicDatetimes: [Int64]
    ) -> Int {
        if isCloseLabelled(period) {
            return index == 0 ? 0 : atomicDatetimes.partitioningIndex { $0 > candles[index - 1].datetime }
        }
        return atomicDatetimes.partitioningIndex { $0 >= candles[index].datetime }
    }
}
