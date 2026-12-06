// ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSetPeriodSemanticsTests.swift
import Testing
import Foundation
@testable import KlineTrainerContracts

@Suite("TrainingSetPeriodSemantics")
struct TrainingSetPeriodSemanticsTests {

    private static let tz = TimeZone(identifier: "Asia/Shanghai")!
    private static let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c
    }()

    private static func ts(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0, _ ss: Int = 0) -> Int64 {
        var comps = DateComponents()
        comps.timeZone = tz
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = hh
        comps.minute = mm
        comps.second = ss
        return Int64(cal.date(from: comps)!.timeIntervalSince1970)
    }

    private static func candle(_ p: Period,
                               dt: Int64,
                               gi: Int? = nil,
                               egi: Int,
                               open: Double = 10,
                               high: Double = 12,
                               low: Double = 9,
                               close: Double = 11,
                               volume: Int64 = 100,
                               amount: Double? = nil,
                               ma66: Double? = nil) -> KLineCandle {
        KLineCandle(period: p, datetime: dt,
                    open: open, high: high, low: low, close: close,
                    volume: volume, amount: amount, ma66: ma66,
                    bollUpper: nil, bollMid: nil, bollLower: nil,
                    macdDiff: nil, macdDea: nil, macdBar: nil,
                    globalIndex: gi, endGlobalIndex: egi)
    }

    @Test("closeLabelledPeriods & Asia/Shanghai timezone & startYearMonth")
    func closeLabelledAndTimezone() {
        #expect(TrainingSetPeriodSemantics.closeLabelledPeriods == Set([.m1, .m3, .m5, .m15, .m30, .m60]))
        #expect(TrainingSetPeriodSemantics.isCloseLabelled(.m3))
        #expect(TrainingSetPeriodSemantics.isCloseLabelled(.m15))
        #expect(TrainingSetPeriodSemantics.isCloseLabelled(.m60))
        #expect(!TrainingSetPeriodSemantics.isCloseLabelled(.daily))
        #expect(!TrainingSetPeriodSemantics.isCloseLabelled(.weekly))
        #expect(!TrainingSetPeriodSemantics.isCloseLabelled(.monthly))
        #expect(TrainingSetPeriodSemantics.shanghaiTimeZone.identifier == "Asia/Shanghai")

        // UTC midnight boundary: 2026-03-31 23:59:59 UTC is 2026-04-01 07:59:59 Asia/Shanghai
        let preAprUtc = Self.ts(2026, 4, 1, 0, 30, 0)
        let ym = TrainingSetPeriodSemantics.startYearMonth(from: preAprUtc)
        #expect(ym.year == 2026 && ym.month == 4)

        // Historical DST day in Shanghai (1990-06-01 00:00:00 GMT+9 vs fixed +08:00 edge)
        let dstDay = Self.ts(1990, 6, 1, 0, 30, 0)
        let dstYm = TrainingSetPeriodSemantics.startYearMonth(from: dstDay)
        #expect(dstYm.year == 1990 && dstYm.month == 6)
    }

    @Test("periodEnd calendar semantics including cross-year weekly and leap-month")
    func periodEndCalendarSemantics() {
        let dt = Self.ts(2026, 3, 27, 10, 15, 0)
        #expect(TrainingSetPeriodSemantics.periodEnd(datetime: dt, period: .m3) == dt)
        #expect(TrainingSetPeriodSemantics.periodEnd(datetime: dt, period: .m15) == dt)
        #expect(TrainingSetPeriodSemantics.periodEnd(datetime: dt, period: .m60) == dt)

        #expect(TrainingSetPeriodSemantics.periodEnd(datetime: Self.ts(2026, 3, 27, 0, 0, 0), period: .daily)
                == Self.ts(2026, 3, 27, 23, 59, 59))

        // Cross-year week: Mon 2025-12-29 -> Sun 2026-01-04 23:59:59
        #expect(TrainingSetPeriodSemantics.periodEnd(datetime: Self.ts(2025, 12, 29, 0, 0, 0), period: .weekly)
                == Self.ts(2026, 1, 4, 23, 59, 59))
        // Sunday itself -> same Sunday 23:59:59
        #expect(TrainingSetPeriodSemantics.periodEnd(datetime: Self.ts(2026, 1, 4, 9, 0, 0), period: .weekly)
                == Self.ts(2026, 1, 4, 23, 59, 59))

        // Leap Feb 2024 vs non-leap Feb 2026 + mid-month day still resolves month end
        #expect(TrainingSetPeriodSemantics.periodEnd(datetime: Self.ts(2024, 2, 1, 0, 0, 0), period: .monthly)
                == Self.ts(2024, 2, 29, 23, 59, 59))
        #expect(TrainingSetPeriodSemantics.periodEnd(datetime: Self.ts(2026, 2, 1, 0, 0, 0), period: .monthly)
                == Self.ts(2026, 2, 28, 23, 59, 59))
        #expect(TrainingSetPeriodSemantics.periodEnd(datetime: Self.ts(2026, 1, 15, 0, 0, 0), period: .monthly)
                == Self.ts(2026, 1, 31, 23, 59, 59))
    }

    @Test("derivedEndGlobalIndex bisects upper and clamps to [0, n3 - 1]")
    func derivedEndGlobalIndexClampsAndBisects() {
        let m3Dts = [
            Self.ts(2026, 3, 27, 9, 33),
            Self.ts(2026, 3, 27, 9, 45),
            Self.ts(2026, 3, 27, 10, 0),
            Self.ts(2026, 3, 30, 9, 33),
        ]
        // Pre-axis monthly (Jan 2026 ends Jan 31 < m3[0]) -> clamp to 0
        #expect(TrainingSetPeriodSemantics.derivedEndGlobalIndex(
            datetime: Self.ts(2026, 1, 1), period: .monthly, m3Datetimes: m3Dts) == 0)
        // Exact match m15 at 09:45 -> idx 1
        #expect(TrainingSetPeriodSemantics.derivedEndGlobalIndex(
            datetime: Self.ts(2026, 3, 27, 9, 45), period: .m15, m3Datetimes: m3Dts) == 1)
        // Daily 2026-03-27 ends 23:59:59 -> idx 2 (before 03-30)
        #expect(TrainingSetPeriodSemantics.derivedEndGlobalIndex(
            datetime: Self.ts(2026, 3, 27), period: .daily, m3Datetimes: m3Dts) == 2)
        // Post-axis -> clamp to n3 - 1 (3)
        #expect(TrainingSetPeriodSemantics.derivedEndGlobalIndex(
            datetime: Self.ts(2026, 4, 1), period: .monthly, m3Datetimes: m3Dts) == 3)
    }

    @Test("coverageEnd strictly increases across zero-bucket pre-axis ties and matches axis m3")
    func coverageEndZeroBucketStrictlyIncreasingAndAxisOrder() {
        let m3 = [
            Self.candle(.m3, dt: Self.ts(2026, 3, 27, 9, 33), gi: 0, egi: 0),
            Self.candle(.m3, dt: Self.ts(2026, 3, 30, 15, 0), gi: 1, egi: 1),
        ]
        let jan = Self.candle(.monthly, dt: Self.ts(2026, 1, 1), egi: 0)
        let feb = Self.candle(.monthly, dt: Self.ts(2026, 2, 1), egi: 0)
        let mar = Self.candle(.monthly, dt: Self.ts(2026, 3, 1), egi: 1)

        let covJan = TrainingSetPeriodSemantics.coverageEnd(candle: jan, m3: m3)
        let covFeb = TrainingSetPeriodSemantics.coverageEnd(candle: feb, m3: m3)
        let covMar = TrainingSetPeriodSemantics.coverageEnd(candle: mar, m3: m3)

        #expect(covJan == Self.ts(2026, 1, 31, 23, 59, 59))
        #expect(covFeb == Self.ts(2026, 2, 28, 23, 59, 59))
        #expect(covJan < covFeb)
        #expect(covMar == m3[1].datetime)
    }

    @Test("candleHasStarted & resolveCandidate handle tick==0 zero ties and deleted-week gaps")
    func candleHasStartedAndResolveCandidate() {
        // tick == 0 monthly [0, 0, 17, 23] pattern
        let m3 = [
            Self.candle(.m3, dt: Self.ts(2026, 3, 27, 9, 33), gi: 0, egi: 0),
            Self.candle(.m3, dt: Self.ts(2026, 3, 27, 15, 0), gi: 1, egi: 1),
            Self.candle(.m3, dt: Self.ts(2026, 4, 1, 9, 33), gi: 2, egi: 2),
        ]
        let monthly = [
            Self.candle(.monthly, dt: Self.ts(2026, 1, 1), egi: 0),
            Self.candle(.monthly, dt: Self.ts(2026, 2, 1), egi: 0),
            Self.candle(.monthly, dt: Self.ts(2026, 3, 1), egi: 1),
            Self.candle(.monthly, dt: Self.ts(2026, 4, 1), egi: 2),
        ]
        let cand0 = TrainingSetPeriodSemantics.resolveCandidate(in: monthly, m3: m3, tick: 0)
        #expect(cand0.candidateIdx == 2 && cand0.hasStarted == true)
        #expect(TrainingSetPeriodSemantics.resolveCandidateAndCoverage(in: monthly, m3: m3, tick: 0) == 2)

        // Deleted-week gap: w0=2026-03-09 (ends 03-15), gap week 03-16..03-22 deleted, w1=2026-03-23
        let wM3 = [
            Self.candle(.m3, dt: Self.ts(2026, 3, 13, 15, 0), gi: 0, egi: 0),
            Self.candle(.m3, dt: Self.ts(2026, 3, 18, 10, 0), gi: 1, egi: 1), // inside deleted week
            Self.candle(.m3, dt: Self.ts(2026, 3, 25, 10, 0), gi: 2, egi: 2),
        ]
        let weekly = [
            Self.candle(.weekly, dt: Self.ts(2026, 3, 9), egi: 1),
            Self.candle(.weekly, dt: Self.ts(2026, 3, 23), egi: 2),
        ]
        let gapCand = TrainingSetPeriodSemantics.resolveCandidate(in: weekly, m3: wM3, tick: 1)
        #expect(gapCand.candidateIdx == 1 && gapCand.hasStarted == false)
        #expect(TrainingSetPeriodSemantics.resolveCandidateAndCoverage(in: weekly, m3: wM3, tick: 1) == nil)
    }

    @Test("validateAllCandles accepts pre-axis close-labelled ties and rejects gaps, non-nil globalIndex, duplicate buckets, and numeric violations")
    func validateAllCandlesRulesAndNumericInvariants() throws {
        let m3 = [
            Self.candle(.m3, dt: Self.ts(2026, 3, 27, 9, 33), gi: 0, egi: 0),
            Self.candle(.m3, dt: Self.ts(2026, 3, 27, 9, 36), gi: 1, egi: 1),
            Self.candle(.m3, dt: Self.ts(2026, 3, 27, 9, 45), gi: 2, egi: 2),
        ]
        let valid15 = [
            // Pure pre-axis i == 0 and i == 1 ties at egi 0
            Self.candle(.m15, dt: Self.ts(2026, 3, 26, 14, 45), egi: 0),
            Self.candle(.m15, dt: Self.ts(2026, 3, 26, 15, 0), egi: 0),
            Self.candle(.m15, dt: Self.ts(2026, 3, 27, 9, 45), egi: 2),
        ]
        let validMonthly = [
            Self.candle(.monthly, dt: Self.ts(2026, 1, 1), egi: 0),
            Self.candle(.monthly, dt: Self.ts(2026, 2, 1), egi: 0),
            Self.candle(.monthly, dt: Self.ts(2026, 3, 1), egi: 2),
        ]
        try TrainingSetPeriodSemantics.validateAllCandles([.m3: m3, .m15: valid15, .monthly: validMonthly])

        func expectRejected(_ data: [Period: [KLineCandle]],
                            fileID: String = #fileID,
                            filePath: String = #filePath,
                            line: Int = #line,
                            column: Int = #column) {
            let loc = SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column)
            #expect(throws: AppError.persistence(.dbCorrupted), sourceLocation: loc) {
                try TrainingSetPeriodSemantics.validateAllCandles(data)
            }
        }

        // In-window close-labelled gap: m3 has no bars in (10:15, 10:30] -> s = 3 > egi = 2
        expectRejected([
            .m3: m3,
            .m15: [
                Self.candle(.m15, dt: Self.ts(2026, 3, 27, 10, 15), egi: 2),
                Self.candle(.m15, dt: Self.ts(2026, 3, 27, 10, 30), egi: 2),
            ],
        ])

        // Non-.m3 with non-nil globalIndex
        expectRejected([.m3: m3, .m15: [Self.candle(.m15, dt: Self.ts(2026, 3, 27, 9, 45), gi: 2, egi: 2)]])

        // Duplicate monthly calendar bucket (2 rows in same Jan 2026)
        expectRejected([
            .m3: m3,
            .monthly: [
                Self.candle(.monthly, dt: Self.ts(2026, 1, 1), egi: 0),
                Self.candle(.monthly, dt: Self.ts(2026, 1, 2), egi: 0),
            ],
        ])

        // Non-strict datetime on .daily
        expectRejected([
            .m3: m3,
            .daily: [
                Self.candle(.daily, dt: Self.ts(2026, 3, 26), egi: 0),
                Self.candle(.daily, dt: Self.ts(2026, 3, 26), egi: 0),
            ],
        ])

        // Wrong derived endGlobalIndex
        expectRejected([.m3: m3, .m15: [Self.candle(.m15, dt: Self.ts(2026, 3, 27, 9, 45), egi: 1)]])

        // Period != dictionary key
        expectRejected([.m3: m3, .daily: [Self.candle(.weekly, dt: Self.ts(2026, 3, 27), egi: 2)]])

        // Numeric & OHLC ordering invariants
        expectRejected([.m3: [Self.candle(.m3, dt: 100, gi: 0, egi: 0, open: 10, high: 9.5, low: 9, close: 10)]]) // high < open
        expectRejected([.m3: [Self.candle(.m3, dt: 100, gi: 0, egi: 0, open: 10, high: 12, low: 10.5, close: 10)]]) // low > open
        expectRejected([.m3: [Self.candle(.m3, dt: 100, gi: 0, egi: 0, open: .nan, high: 12, low: 9, close: 10)]])
        expectRejected([.m3: [Self.candle(.m3, dt: 100, gi: 0, egi: 0, volume: -1)]])
        expectRejected([.m3: [Self.candle(.m3, dt: 100, gi: 0, egi: 0, amount: -0.1)]])
        expectRejected([.m3: [Self.candle(.m3, dt: 100, gi: 0, egi: 0, amount: .infinity)]])
        expectRejected([.m3: [Self.candle(.m3, dt: 100, gi: 0, egi: 0, ma66: .nan)]])
    }

    @Test("v3 新增 .m1/.m5/.m30 属于收盘时刻标注周期且 periodEnd == datetime")
    func newIntradayPeriods_closeLabelledSemantics() {
        let dt = Self.ts(2026, 3, 27, 10, 35)
        for p: Period in [.m1, .m5, .m30] {
            #expect(TrainingSetPeriodSemantics.closeLabelledPeriods.contains(p))
            #expect(TrainingSetPeriodSemantics.periodEnd(datetime: dt, period: p) == dt)
        }
    }

    @Test("minutesPerAtomicTick 与 validateAllCandles v2/v3 完整校验及空表分流")
    func multiVersionSemanticsAndStrictValidation() throws {
        #expect(TrainingSetPeriodSemantics.minutesPerAtomicTick(forSchemaVersion: 2) == 3.0)
        #expect(TrainingSetPeriodSemantics.minutesPerAtomicTick(forSchemaVersion: 3) == 1.0)
        #expect(TrainingSetPeriodSemantics.minutesPerAtomicTick(forSchemaVersion: 1) == nil)
        #expect(TrainingSetPeriodSemantics.minutesPerAtomicTick(forSchemaVersion: 99) == nil)

        #expect(throws: AppError.persistence(.dbCorrupted)) {
            try TrainingSetPeriodSemantics.validateAllCandles([:], schemaVersion: 2, requireCompletePeriods: true)
        }
        try TrainingSetPeriodSemantics.validateAllCandles([:], schemaVersion: 2, requireCompletePeriods: false)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            try TrainingSetPeriodSemantics.validateAllCandles([:], schemaVersion: 99, requireCompletePeriods: false)
        }

        let dt0 = Self.ts(2026, 3, 27, 9, 31)
        let dt1 = Self.ts(2026, 3, 27, 9, 32)
        let dt2 = Self.ts(2026, 3, 27, 9, 33)
        let m1 = [
            Self.candle(.m1, dt: dt0, gi: 0, egi: 0),
            Self.candle(.m1, dt: dt1, gi: 1, egi: 1),
            Self.candle(.m1, dt: dt2, gi: 2, egi: 2),
        ]
        var completeV3: [Period: [KLineCandle]] = [
            .m1: m1,
            .m3: [Self.candle(.m3, dt: dt2, gi: nil, egi: 2)],
            .m5: [Self.candle(.m5, dt: dt2, gi: nil, egi: 2)],
            .m15: [Self.candle(.m15, dt: Self.ts(2026, 3, 27, 9, 45), gi: nil, egi: 2)],
            .m30: [Self.candle(.m30, dt: Self.ts(2026, 3, 27, 10, 0), gi: nil, egi: 2)],
            .m60: [Self.candle(.m60, dt: Self.ts(2026, 3, 27, 10, 30), gi: nil, egi: 2)],
            .daily: [Self.candle(.daily, dt: Self.ts(2026, 3, 27), gi: nil, egi: 2)],
            .weekly: [Self.candle(.weekly, dt: Self.ts(2026, 3, 23), gi: nil, egi: 2)],
            .monthly: [Self.candle(.monthly, dt: Self.ts(2026, 3, 1), gi: nil, egi: 2)],
        ]
        try TrainingSetPeriodSemantics.validateAllCandles(completeV3, schemaVersion: 3, requireCompletePeriods: true)

        var badM3 = completeV3
        badM3[.m3] = [Self.candle(.m3, dt: dt2, gi: 2, egi: 2)] // v3 中 .m3 不得带 globalIndex
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            try TrainingSetPeriodSemantics.validateAllCandles(badM3, schemaVersion: 3, requireCompletePeriods: true)
        }

        completeV3.removeValue(forKey: .m5)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            try TrainingSetPeriodSemantics.validateAllCandles(completeV3, schemaVersion: 3, requireCompletePeriods: true)
        }
    }
}
