import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("WP-A8 VPVR 计算、配置持久化与渲染管线")
struct VpvrCalculatorTests {

    private static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
    private static let defaultBounds = CGRect(x: 0, y: 0, width: 390, height: 320)

    private static func ulpDistance(_ a: Double, _ b: Double) -> UInt64 {
        guard a.isFinite, b.isFinite, a >= 0, b >= 0 else { return .max }
        if a == b { return 0 }
        let ab = a == 0 ? 0 : a.bitPattern
        let bb = b == 0 ? 0 : b.bitPattern
        return ab > bb ? ab - bb : bb - ab
    }

    private static func assertBucketInternalConsistency(_ state: VpvrRenderState) {
        let n = state.buckets.count
        #expect(n >= 1)
        #expect(state.totalVolume.isFinite && state.totalVolume > 0)
        #expect(state.maxBucketVolume.isFinite && state.maxBucketVolume > 0)
        #expect(state.pocIndex >= 0 && state.pocIndex < n)
        #expect(state.maxBucketVolume == state.buckets[state.pocIndex].totalVolume)
        #expect(state.vaLowerIndex >= 0 && state.vaLowerIndex <= state.pocIndex)
        #expect(state.pocIndex <= state.vaUpperIndex && state.vaUpperIndex < n)
        #expect(state.valPrice <= state.pocPrice && state.pocPrice <= state.vahPrice)

        var sumTotal = 0.0
        var sumUp = 0.0
        var sumDown = 0.0
        for bucket in state.buckets {
            #expect(bucket.upVolume.isFinite && bucket.upVolume >= 0)
            #expect(bucket.downVolume.isFinite && bucket.downVolume >= 0)
            #expect(bucket.totalVolume.isFinite && bucket.totalVolume >= 0)
            #expect(abs((bucket.upVolume + bucket.downVolume) - bucket.totalVolume) <= 2.0 * bucket.totalVolume.ulp)
            sumTotal += bucket.totalVolume
            sumUp += bucket.upVolume
            sumDown += bucket.downVolume
        }

        #expect(abs(sumTotal - state.totalVolume) <= Double(n) * state.totalVolume.ulp)
        #expect(abs((sumUp + sumDown) - state.totalVolume) <= Double(2 * n) * state.totalVolume.ulp)
    }

    private static func assertConservation(
        _ state: VpvrRenderState,
        candles: ArraySlice<KLineCandle>
    ) {
        assertBucketInternalConsistency(state)

        var uExact = Decimal.zero
        var dExact = Decimal.zero
        for candle in candles {
            guard candle.volume > 0,
                  candle.open.isFinite,
                  candle.high.isFinite,
                  candle.low.isFinite,
                  candle.close.isFinite else {
                continue
            }
            let vol = Decimal(candle.volume)
            if candle.close >= candle.open {
                uExact += vol
            } else {
                dExact += vol
            }
        }
        let vExact = uExact + dExact
        guard let vExactDouble = Double(vExact.description),
              let uExactDouble = Double(uExact.description),
              let dExactDouble = Double(dExact.description) else {
            Issue.record("Failed to parse exact Decimal volume sums: u=\(uExact.description), d=\(dExact.description)")
            return
        }

        let two53 = Decimal(Int64(1) << 53)
        let two106 = two53 * two53
        if vExact < two106 || state.buckets.count == 1 {
            #expect(state.totalVolume == vExactDouble)
        } else {
            #expect(ulpDistance(state.totalVolume, vExactDouble) <= 1)
        }

        let n = state.buckets.count
        var sumUp = 0.0
        var sumDown = 0.0
        for bucket in state.buckets {
            if uExact == .zero {
                #expect(bucket.upVolume == 0.0)
            }
            if dExact == .zero {
                #expect(bucket.downVolume == 0.0)
            }
            sumUp += bucket.upVolume
            sumDown += bucket.downVolume
        }

        if uExact == .zero {
            #expect(sumUp == 0.0)
        } else {
            #expect(abs(sumUp - uExactDouble) <= Double(n) * uExactDouble.ulp)
        }

        if dExact == .zero {
            #expect(sumDown == 0.0)
        } else {
            #expect(abs(sumDown - dExactDouble) <= Double(n) * dExactDouble.ulp)
        }
    }

    private static func makeCandle(
        period: Period = .m3,
        datetime: Int64 = 1_700_000_000,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Int64,
        globalIndex: Int = 0,
        endGlobalIndex: Int? = nil
    ) -> KLineCandle {
        KLineCandle(
            period: period,
            datetime: datetime,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            amount: nil,
            ma66: nil,
            bollUpper: nil,
            bollMid: nil,
            bollLower: nil,
            macdDiff: nil,
            macdDea: nil,
            macdBar: nil,
            globalIndex: globalIndex,
            endGlobalIndex: endGlobalIndex ?? globalIndex
        )
    }

    private static func shanghaiTimestamp(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Int64 {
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

    private static func buildMultiDay1mDataset(days: [(Int, Int, Int)]) -> [Period: [KLineCandle]] {
        var m1: [KLineCandle] = []
        var m5: [KLineCandle] = []
        var daily: [KLineCandle] = []
        var times: [(Int, Int)] = []
        for offset in 0..<120 {
            let totalMinutes = 9 * 60 + 31 + offset
            times.append((totalMinutes / 60, totalMinutes % 60))
        }
        for offset in 0..<120 {
            let totalMinutes = 13 * 60 + 1 + offset
            times.append((totalMinutes / 60, totalMinutes % 60))
        }

        for (dayIdx, tuple) in days.enumerated() {
            let (year, month, day) = tuple
            let dayStart = m1.count
            for (slotIdx, pair) in times.enumerated() {
                let price = 100.0 + Double(dayIdx) * 2.0 + Double(slotIdx) * 0.02
                let vol = Int64(1_000 + (slotIdx % 17) * 50)
                m1.append(
                    makeCandle(
                        period: .m1,
                        datetime: shanghaiTimestamp(year, month, day, pair.0, pair.1),
                        open: price - 0.05,
                        high: price + 0.10,
                        low: price - 0.10,
                        close: slotIdx.isMultiple(of: 2) ? price + 0.03 : price - 0.08,
                        volume: vol,
                        globalIndex: m1.count
                    )
                )
            }
            let dayEnd = m1.count - 1
            for chunkStart in stride(from: dayStart, to: dayEnd + 1, by: 5) {
                let chunkEnd = min(dayEnd, chunkStart + 4)
                let first = m1[chunkStart]
                let last = m1[chunkEnd]
                m5.append(
                    makeCandle(
                        period: .m5,
                        datetime: last.datetime,
                        open: first.open,
                        high: m1[chunkStart...chunkEnd].map(\.high).max() ?? last.high,
                        low: m1[chunkStart...chunkEnd].map(\.low).min() ?? last.low,
                        close: last.close,
                        volume: m1[chunkStart...chunkEnd].reduce(0) { $0 + $1.volume },
                        globalIndex: first.globalIndex ?? chunkStart,
                        endGlobalIndex: last.globalIndex ?? chunkEnd
                    )
                )
            }
            let dayFirst = m1[dayStart]
            let dayLast = m1[dayEnd]
            daily.append(
                makeCandle(
                    period: .daily,
                    datetime: shanghaiTimestamp(year, month, day, 0, 0),
                    open: dayFirst.open,
                    high: m1[dayStart...dayEnd].map(\.high).max() ?? dayLast.high,
                    low: m1[dayStart...dayEnd].map(\.low).min() ?? dayLast.low,
                    close: dayLast.close,
                    volume: m1[dayStart...dayEnd].reduce(0) { $0 + $1.volume },
                    globalIndex: dayStart,
                    endGlobalIndex: dayEnd
                )
            )
        }
        return [.m1: m1, .m5: m5, .daily: daily]
    }

    // MARK: - Pure Calculation Tests

    @Test("Volume conservation, proportional distribution, and directional up/down split")
    func volumeConservationAndProportionalDistribution() throws {
        // Price range [10.0, 18.0] with 8 buckets => step = 1.0 per bucket.
        let candles = [
            // Bullish bar spanning [10.0, 14.0] => buckets 0, 1, 2, 3 get 1000 each upVolume
            Self.makeCandle(open: 10.5, high: 14.0, low: 10.0, close: 13.5, volume: 4_000, globalIndex: 0),
            // Bearish bar spanning [14.0, 18.0] => buckets 4, 5, 6, 7 get 500 each downVolume
            Self.makeCandle(open: 17.5, high: 18.0, low: 14.0, close: 14.5, volume: 2_000, globalIndex: 1),
            // Flat bullish bar at close=12.5 (inside bucket 2 [12, 13)) => +3000 upVolume in bucket 2
            Self.makeCandle(open: 12.5, high: 12.5, low: 12.5, close: 12.5, volume: 3_000, globalIndex: 2)
        ]

        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 8))
        Self.assertConservation(state, candles: candles[...])
        #expect(state.buckets.count == 8)
        #expect(state.minPrice == 10.0)
        #expect(state.maxPrice == 18.0)

        let totalFromBuckets = state.buckets.reduce(0.0) { $0 + $1.totalVolume }
        #expect(abs(totalFromBuckets - 9_000.0) < 1e-9)
        #expect(abs(state.totalVolume - 9_000.0) < 1e-9)

        for idx in 0..<8 {
            let b = state.buckets[idx]
            #expect(b.index == idx)
            #expect(b.lowPrice < b.highPrice)
            if idx + 1 < 8 {
                #expect(abs(b.highPrice - state.buckets[idx + 1].lowPrice) < 1e-12)
            }
        }

        #expect(abs(state.buckets[0].upVolume - 1_000.0) < 1e-9)
        #expect(state.buckets[0].downVolume == 0.0)
        #expect(abs(state.buckets[2].upVolume - 4_000.0) < 1e-9)
        #expect(state.buckets[2].downVolume == 0.0)
        #expect(state.buckets[4].upVolume == 0.0)
        #expect(abs(state.buckets[4].downVolume - 500.0) < 1e-9)

        #expect(state.pocIndex == 2)
        #expect(abs(state.pocPrice - 12.5) < 1e-9)
        #expect(abs(state.maxBucketVolume - 4_000.0) < 1e-9)

        // Spec §4 dedicated n = 8 mixed-direction split fixture over [0.0, 8.0]
        let mixedCandles = [
            Self.makeCandle(open: 0.5, high: 4.0, low: 0.0, close: 3.5, volume: 400, globalIndex: 0),
            Self.makeCandle(open: 5.5, high: 6.0, low: 2.0, close: 2.5, volume: 800, globalIndex: 1),
            Self.makeCandle(open: 6.25, high: 8.0, low: 6.0, close: 7.75, volume: 60, globalIndex: 2),
            Self.makeCandle(open: 3.75, high: 3.75, low: 3.25, close: 3.25, volume: 50, globalIndex: 3)
        ]
        let mixedState = try #require(VpvrCalculator.compute(visibleCandles: mixedCandles[...], bucketCount: 8))
        Self.assertConservation(mixedState, candles: mixedCandles[...])
        #expect(mixedState.totalVolume == 1_310.0)
        #expect(mixedState.pocIndex == 3)
        let expectedBins: [(Double, Double, Double)] = [
            (100.0, 0.0, 100.0),
            (100.0, 0.0, 100.0),
            (100.0, 200.0, 300.0),
            (100.0, 250.0, 350.0),
            (0.0, 200.0, 200.0),
            (0.0, 200.0, 200.0),
            (30.0, 0.0, 30.0),
            (30.0, 0.0, 30.0)
        ]
        for (idx, exp) in expectedBins.enumerated() {
            #expect(mixedState.buckets[idx].upVolume == exp.0)
            #expect(mixedState.buckets[idx].downVolume == exp.1)
            #expect(mixedState.buckets[idx].totalVolume == exp.2)
        }
    }

    @Test("POC tie-break chooses lower bucket index deterministically")
    func pocTieBreakFavorsLowerIndex() throws {
        // Range [0, 8], 8 buckets (step 1.0): bucket 1 [1, 2] gets 1000, bucket 5 [5, 6] gets 1000.
        let candles = [
            Self.makeCandle(open: 0.0, high: 8.0, low: 0.0, close: 8.0, volume: 800, globalIndex: 0),
            Self.makeCandle(open: 1.5, high: 1.5, low: 1.5, close: 1.5, volume: 1_000, globalIndex: 1),
            Self.makeCandle(open: 5.5, high: 5.5, low: 5.5, close: 5.5, volume: 1_000, globalIndex: 2)
        ]

        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 8))
        Self.assertConservation(state, candles: candles[...])
        #expect(abs(state.buckets[1].totalVolume - state.buckets[5].totalVolume) < 1e-9)
        #expect(state.pocIndex == 1)
    }

    @Test("VA70 greedy expansion covers >= 70% volume, bounds POC, and tie-breaks upward")
    func valueAreaExpansionAndTieBreak() throws {
        // Range [0, 8], 8 buckets (step 1.0). Base 100 in every bucket => total base 800.
        // Add concentrated volume at bucket 3 (POC = 1000) and equal neighbors at bucket 2 (+400) and bucket 4 (+400).
        // Total = 800 + 1000 + 400 + 400 = 2600. 70% target = 1820.
        // Start at bucket 3 (1100). Step 1: tie between upper(4)=500 and lower(2)=500 => picks upper(4) => acc=1600.
        // Step 2: lower(2)=500 > upper(5)=100 => picks lower(2) => acc=2100 >= 1820 => stops with [2...4].
        let candles = [
            Self.makeCandle(open: 0.0, high: 8.0, low: 0.0, close: 8.0, volume: 800, globalIndex: 0),
            Self.makeCandle(open: 3.5, high: 3.5, low: 3.5, close: 3.5, volume: 1_000, globalIndex: 1),
            Self.makeCandle(open: 2.5, high: 2.5, low: 2.5, close: 2.5, volume: 400, globalIndex: 2),
            Self.makeCandle(open: 4.5, high: 4.5, low: 4.5, close: 4.5, volume: 400, globalIndex: 3)
        ]

        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 8, valueAreaRatio: 0.70))
        Self.assertConservation(state, candles: candles[...])
        #expect(state.pocIndex == 3)
        #expect(state.vaLowerIndex == 2)
        #expect(state.vaUpperIndex == 4)
        #expect(state.valPrice <= state.pocPrice)
        #expect(state.pocPrice <= state.vahPrice)

        let vaVolume = (state.vaLowerIndex...state.vaUpperIndex).reduce(0.0) { $0 + state.buckets[$1].totalVolume }
        #expect(vaVolume + 1e-9 >= state.totalVolume * 0.70)

        // Separate check for direct tie-stop when 1 expansion reaches 70%:
        // Bucket 3 = 1000, Bucket 2 = 600, Bucket 4 = 600, total = 2200, 70% = 1540.
        // Tie between 2 and 4 must choose 4 (upper + 1).
        let tieStopCandles = [
            Self.makeCandle(open: 0.5, high: 8.0, low: 0.0, close: 0.5, volume: 8, globalIndex: 0),
            Self.makeCandle(open: 3.5, high: 3.5, low: 3.5, close: 3.5, volume: 1_000, globalIndex: 1),
            Self.makeCandle(open: 2.5, high: 2.5, low: 2.5, close: 2.5, volume: 600, globalIndex: 2),
            Self.makeCandle(open: 4.5, high: 4.5, low: 4.5, close: 4.5, volume: 600, globalIndex: 3)
        ]
        let tieStopState = try #require(VpvrCalculator.compute(visibleCandles: tieStopCandles[...], bucketCount: 8))
        Self.assertConservation(tieStopState, candles: tieStopCandles[...])
        #expect(tieStopState.pocIndex == 3)
        #expect(tieStopState.vaLowerIndex == 3)
        #expect(tieStopState.vaUpperIndex == 4)
    }

    @Test("Edge cases: empty, zero-volume, single bar, flat price, non-finite rejection, bucket clamping")
    func edgeCasesAndClamping() throws {
        // 1. Empty slice
        #expect(VpvrCalculator.compute(visibleCandles: ArraySlice<KLineCandle>()) == nil)

        // 2. Zero-volume / negative-volume bars only
        let zeroVol = [
            Self.makeCandle(open: 10, high: 12, low: 9, close: 11, volume: 0, globalIndex: 0),
            Self.makeCandle(open: 11, high: 13, low: 10, close: 12, volume: -50, globalIndex: 1)
        ]
        #expect(VpvrCalculator.compute(visibleCandles: zeroVol[...]) == nil)

        // 3. Non-finite price rejection (all invalid -> nil)
        let nonFiniteOnly = [
            Self.makeCandle(open: 10, high: .nan, low: 9, close: 11, volume: 100, globalIndex: 0),
            Self.makeCandle(open: 10, high: 12, low: -.infinity, close: 11, volume: 100, globalIndex: 1)
        ]
        #expect(VpvrCalculator.compute(visibleCandles: nonFiniteOnly[...]) == nil)

        // 4. Flat-price bars (high == low across all valid bars) -> single degenerate bucket
        let flatBars = [
            Self.makeCandle(open: 50, high: 50, low: 50, close: 50, volume: 400, globalIndex: 0),
            Self.makeCandle(open: 50, high: 50, low: 50, close: 50, volume: 600, globalIndex: 1),
            Self.makeCandle(open: 50, high: .infinity, low: 50, close: 50, volume: 999, globalIndex: 2)
        ]
        let flatState = try #require(VpvrCalculator.compute(visibleCandles: flatBars[...], bucketCount: 24))
        Self.assertConservation(flatState, candles: flatBars[...])
        #expect(flatState.buckets.count == 1)
        #expect(flatState.pocIndex == 0)
        #expect(flatState.vaLowerIndex == 0)
        #expect(flatState.vaUpperIndex == 0)
        #expect(flatState.pocPrice == 50.0)
        #expect(flatState.valPrice == 50.0)
        #expect(flatState.vahPrice == 50.0)
        #expect(flatState.totalVolume == 1_000.0)
        #expect(flatState.buckets[0].upVolume == 1_000.0)

        // 5. Single ranged bar & bucketCount clamping (below minBuckets & above maxBuckets)
        let singleBar = [
            Self.makeCandle(open: 10, high: 14, low: 10, close: 13, volume: 800, globalIndex: 0)
        ]
        let minClamped = try #require(VpvrCalculator.compute(visibleCandles: singleBar[...], bucketCount: 2))
        Self.assertConservation(minClamped, candles: singleBar[...])
        #expect(minClamped.buckets.count == VPVRConfig.minBuckets)
        #expect(abs(minClamped.buckets.reduce(0.0) { $0 + $1.totalVolume } - 800.0) < 1e-9)

        let maxClamped = try #require(VpvrCalculator.compute(visibleCandles: singleBar[...], bucketCount: 999))
        Self.assertConservation(maxClamped, candles: singleBar[...])
        #expect(maxClamped.buckets.count == VPVRConfig.maxBuckets)
        #expect(abs(maxClamped.buckets.reduce(0.0) { $0 + $1.totalVolume } - 800.0) < 1e-9)

        // 6. VpvrBucket default init compatibility (totalVolume == upVolume + downVolume when omitted)
        let compatBucket = VpvrBucket(index: 2, lowPrice: 10.0, highPrice: 12.0, upVolume: 300.0, downVolume: 150.0)
        #expect(compatBucket.totalVolume == 450.0)
    }

    @Test("Single uniform bar at default 24 buckets distributes volume evenly and selects pocIndex == 0")
    func singleUniformBarTieBreaksPocToZero() throws {
        let uniformBar = [
            Self.makeCandle(open: 10.0, high: 11.0, low: 10.0, close: 11.0, volume: 2_400, globalIndex: 0)
        ]
        let state = try #require(VpvrCalculator.compute(visibleCandles: uniformBar[...], bucketCount: 24))
        Self.assertConservation(state, candles: uniformBar[...])
        #expect(state.buckets.count == 24)
        #expect(state.pocIndex == 0)
        for bucket in state.buckets {
            #expect(abs(bucket.totalVolume - 100.0) < 1e-9)
        }
        #expect(abs(state.buckets.reduce(0.0) { $0 + $1.totalVolume } - 2_400.0) < 1e-9)
    }

    @Test("Boundary-straddling candle with exact equal distance on both sides ties evenly and selects lower POC index")
    func boundaryStraddlingCandleEqualDistanceTieBreaksLowerPoc() throws {
        // Range [3.0, 75.0] @ 24 buckets => step = 3.0, boundary 16 at 51.0.
        // Candle 2 [49.0, 53.0] straddles 51.0 by exact 2.0 on each side (bins 15 and 16).
        let candles = [
            Self.makeCandle(open: 3.0, high: 75.0, low: 3.0, close: 75.0, volume: 24, globalIndex: 0),
            Self.makeCandle(open: 49.0, high: 53.0, low: 49.0, close: 53.0, volume: 300, globalIndex: 1)
        ]
        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 24))
        Self.assertConservation(state, candles: candles[...])
        #expect(state.buckets[15].totalVolume == state.buckets[16].totalVolume)
        #expect(state.pocIndex == 15)
        #expect(abs(state.totalVolume - 324.0) < 1e-6)
        #expect(abs(state.buckets.reduce(0.0) { $0 + $1.totalVolume } - 324.0) < 1e-6)
    }

    @Test("Boundary-aligned binary, decimal, and slight asymmetry cases preserve exact POC tie-breaking and genuine winners")
    func boundaryAlignedAndSlightAsymmetryRegressionCases() throws {
        // 1. Binary boundary-aligned case: bucket 3 starts at exact 10.125
        let binaryAligned = [
            Self.makeCandle(open: 10.0, high: 11.0, low: 10.0, close: 11.0, volume: 24, globalIndex: 0),
            Self.makeCandle(open: 10.125, high: 10.25, low: 10.125, close: 10.25, volume: 300, globalIndex: 1)
        ]
        let binaryState = try #require(VpvrCalculator.compute(visibleCandles: binaryAligned[...], bucketCount: 24))
        Self.assertConservation(binaryState, candles: binaryAligned[...])
        #expect(binaryState.pocIndex == 3)
        #expect(abs(binaryState.totalVolume - 324.0) < 1e-9)
        for idx in 3...5 {
            #expect(abs(binaryState.buckets[idx].totalVolume - 101.0) < 1e-9)
        }

        // 2. Binary-exact decimal-aligned case: [0.0, 0.75] + [0.25, 0.5] @ 24 bins (no dust leak to bin 16)
        let decimalAligned = [
            Self.makeCandle(open: 0.0, high: 0.75, low: 0.0, close: 0.75, volume: 24, globalIndex: 0),
            Self.makeCandle(open: 0.25, high: 0.5, low: 0.25, close: 0.5, volume: 300, globalIndex: 1)
        ]
        let decimalState = try #require(VpvrCalculator.compute(visibleCandles: decimalAligned[...], bucketCount: 24))
        Self.assertConservation(decimalState, candles: decimalAligned[...])
        #expect(decimalState.pocIndex == 8)
        #expect(abs(decimalState.totalVolume - 324.0) < 1e-9)
        for idx in 8...15 {
            #expect(abs(decimalState.buckets[idx].totalVolume - 38.5) < 1e-9)
        }
        #expect(abs(decimalState.buckets[16].totalVolume - 1.0) < 1e-9)

        // 3. Slight genuine asymmetry sanity check: [3.0, 75.0] + [49.0, 53.001] -> bin 16 genuinely larger
        let asymmetric = [
            Self.makeCandle(open: 3.0, high: 75.0, low: 3.0, close: 75.0, volume: 24, globalIndex: 0),
            Self.makeCandle(open: 49.0, high: 53.001, low: 49.0, close: 53.001, volume: 300, globalIndex: 1)
        ]
        let asymmetricState = try #require(VpvrCalculator.compute(visibleCandles: asymmetric[...], bucketCount: 24))
        Self.assertConservation(asymmetricState, candles: asymmetric[...])
        #expect(asymmetricState.pocIndex == 16)
    }

    @Test("IEEE-754 binary64 decimal boundary case [0.0, 0.3] + [0.1, 0.2] @ 24 bins resolves exact mathematical POC == 9")
    func ieee754DecimalBoundaryCaseResolvesExactPocNine() throws {
        let candles = [
            Self.makeCandle(open: 0.0, high: 0.3, low: 0.0, close: 0.3, volume: 24, globalIndex: 0),
            Self.makeCandle(open: 0.1, high: 0.2, low: 0.1, close: 0.2, volume: 300, globalIndex: 1)
        ]
        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 24))
        Self.assertConservation(state, candles: candles[...])
        #expect(state.pocIndex == 9)
        #expect(abs(state.totalVolume - 324.0) < 1e-9)
        #expect(abs(state.buckets.reduce(0.0) { $0 + $1.totalVolume } - 324.0) < 1e-9)
        #expect(state.buckets[8].totalVolume < state.buckets[9].totalVolume)
        #expect(abs(state.buckets[8].totalVolume - 38.49999999999997) < 1e-13)
        for idx in 9...15 {
            #expect(abs(state.buckets[idx].totalVolume - 38.5) < 1e-12)
        }
        #expect(state.buckets[16].totalVolume > 1.0 && abs(state.buckets[16].totalVolume - 1.0) < 1e-12)
    }

    @Test("Large base price 2^52 preserves exact translated partial overlap precision")
    func largeBasePricePreservesPartialOverlapPrecision() throws {
        let base = Double(Int64(1) << 52)
        let candles = [
            Self.makeCandle(open: base, high: base + 12.0, low: base, close: base + 12.0, volume: 8, globalIndex: 0),
            Self.makeCandle(open: base, high: base + 4.0, low: base, close: base + 4.0, volume: 240, globalIndex: 1)
        ]
        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 8))
        Self.assertConservation(state, candles: candles[...])
        #expect(state.pocIndex == 0)
        #expect(abs(state.buckets[0].totalVolume - 91.0) < 1e-9)
        #expect(abs(state.buckets[1].totalVolume - 91.0) < 1e-9)
        #expect(abs(state.buckets[2].totalVolume - 61.0) < 1e-9)
        #expect(abs(state.totalVolume - 248.0) < 1e-9)
    }

    @Test("Exact large integer volumes preserve strict POC and VA70 ordering without tolerance masking")
    func exactLargeVolumesPreserveStrictPocAndVa70Ordering() throws {
        // Subcase A (POC): 1_000_000_000_000 vs 1_000_000_000_001 -> must pick higher-volume bucket
        let pocCandles = [
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: 1_000_000_000_000, globalIndex: 0),
            Self.makeCandle(open: 11.0, high: 11.0, low: 11.0, close: 11.0, volume: 1_000_000_000_001, globalIndex: 1)
        ]
        let pocState = try #require(VpvrCalculator.compute(visibleCandles: pocCandles[...], bucketCount: 8))
        Self.assertConservation(pocState, candles: pocCandles[...])
        #expect(pocState.pocIndex == 7)
        #expect(pocState.buckets[7].totalVolume == 1_000_000_000_001.0)

        // Subcase B (VA70): symmetric adjacent buckets around POC (bucket 3 = 1e12+1), lower (2) > upper (4) by 1
        let vaCandles = [
            Self.makeCandle(open: 10.0, high: 18.0, low: 10.0, close: 18.0, volume: 8, globalIndex: 0),
            Self.makeCandle(open: 12.5, high: 12.5, low: 12.5, close: 12.5, volume: 600_000_000_001, globalIndex: 1),
            Self.makeCandle(open: 13.5, high: 13.5, low: 13.5, close: 13.5, volume: 1_000_000_000_000, globalIndex: 2),
            Self.makeCandle(open: 14.5, high: 14.5, low: 14.5, close: 14.5, volume: 600_000_000_000, globalIndex: 3)
        ]
        let vaState = try #require(VpvrCalculator.compute(visibleCandles: vaCandles[...], bucketCount: 8))
        Self.assertConservation(vaState, candles: vaCandles[...])
        #expect(vaState.pocIndex == 3)
        #expect(vaState.vaLowerIndex == 2)
        #expect(vaState.vaUpperIndex == 3)
    }

    @Test("Sign-mirrored endpoints [-8, 8] + [-0.3, 0.3] preserve exact symmetry and lower POC index")
    func signMirroredEndpointsPreserveLowerPoc() throws {
        let candles = [
            Self.makeCandle(open: -8.0, high: 8.0, low: -8.0, close: 8.0, volume: 8, globalIndex: 0),
            Self.makeCandle(open: -0.3, high: 0.3, low: -0.3, close: 0.3, volume: 100, globalIndex: 1)
        ]
        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 8))
        Self.assertConservation(state, candles: candles[...])
        #expect(state.buckets[3].totalVolume == 51.0)
        #expect(state.buckets[4].totalVolume == 51.0)
        #expect(state.pocIndex == 3)
    }

    @Test("Narrow crossing candle [8193 - 2^-30, 8193 + 2^-30] splits symmetrically across bins 3 and 4")
    func narrowCrossingCandlePreservesBothBins() throws {
        let eps: Double = 0x1p-30
        let candles = [
            Self.makeCandle(open: 1.0, high: 16385.0, low: 1.0, close: 16385.0, volume: 8, globalIndex: 0),
            Self.makeCandle(open: 8193.0 - eps, high: 8193.0 + eps, low: 8193.0 - eps, close: 8193.0 + eps, volume: 100, globalIndex: 1)
        ]
        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 8))
        Self.assertConservation(state, candles: candles[...])
        #expect(state.buckets[3].totalVolume == 51.0)
        #expect(state.buckets[4].totalVolume == 51.0)
        #expect(state.pocIndex == 3)
    }

    @Test("R8.1a exact tiny lead 1/5070602400912913102387185451008 selects pocIndex == 15")
    func r81aExactTinyLeadResolvesPoc15() throws {
        let candles = [
            Self.makeCandle(open: 6.84, high: 8.28, low: 6.84, close: 8.28, volume: 16, globalIndex: 0),
            Self.makeCandle(open: 6.84, high: 6.84, low: 6.84, close: 6.84, volume: 2, globalIndex: 1),
            Self.makeCandle(open: 6.93, high: 7.93, low: 6.93, close: 7.93, volume: 2, globalIndex: 2),
            Self.makeCandle(open: 7.19, high: 8.19, low: 7.19, close: 8.19, volume: 2, globalIndex: 3),
            Self.makeCandle(open: 8.28, high: 8.28, low: 8.28, close: 8.28, volume: 2, globalIndex: 4)
        ]
        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 16))
        Self.assertConservation(state, candles: candles[...])
        #expect(state.pocIndex == 15)
    }

    @Test("R8.1b subnormal attribution (51 vs 61) and origin-shift companion select pocIndex == 4")
    func r81bCorrectedAttributionAndOriginShiftPair() throws {
        let subnormalCandles = [
            Self.makeCandle(open: -1e300, high: 1e300, low: -1e300, close: 1e300, volume: 8, globalIndex: 0),
            Self.makeCandle(
                open: -Double.leastNonzeroMagnitude,
                high: Double.leastNonzeroMagnitude,
                low: -Double.leastNonzeroMagnitude,
                close: Double.leastNonzeroMagnitude,
                volume: 100,
                globalIndex: 1
            ),
            Self.makeCandle(open: 0.0, high: 0.0, low: 0.0, close: 0.0, volume: 10, globalIndex: 2)
        ]
        let subnormalState = try #require(VpvrCalculator.compute(visibleCandles: subnormalCandles[...], bucketCount: 8))
        Self.assertConservation(subnormalState, candles: subnormalCandles[...])
        #expect(subnormalState.buckets[3].totalVolume == 51.0)
        #expect(subnormalState.buckets[4].totalVolume == 61.0)
        #expect(subnormalState.pocIndex == 4)

        let eps: Double = 0x1p-30
        let originShiftCandles = [
            Self.makeCandle(open: 1.0, high: 16_385.0, low: 1.0, close: 16_385.0, volume: 8, globalIndex: 0),
            Self.makeCandle(
                open: 8_193.0 - eps,
                high: 8_193.0 + eps,
                low: 8_193.0 - eps,
                close: 8_193.0 + eps,
                volume: 100,
                globalIndex: 1
            ),
            Self.makeCandle(open: 0.0, high: 0.0, low: 0.0, close: 0.0, volume: 10, globalIndex: 2)
        ]
        let originShiftState = try #require(VpvrCalculator.compute(visibleCandles: originShiftCandles[...], bucketCount: 8))
        Self.assertConservation(originShiftState, candles: originShiftCandles[...])
        #expect(originShiftState.buckets[3].totalVolume == 1.00006103515625)
        #expect(originShiftState.buckets[4].totalVolume == 101.00006103515625)
        #expect(originShiftState.pocIndex == 4)
    }

    @Test("Contract-bounded domain guard rejects multi-bucket spans > 1e300 while preserving flat greatestFiniteMagnitude and 1e300+subnormal crossings")
    func contractBoundedDomainGuardAndSubnormalCrossings() throws {
        // 1. Non-finite span multi-bucket [-greatestFiniteMagnitude, +greatestFiniteMagnitude] -> nil (no crash/NaN)
        let nonFiniteSpanBars = [
            Self.makeCandle(
                open: -Double.greatestFiniteMagnitude,
                high: Double.greatestFiniteMagnitude,
                low: -Double.greatestFiniteMagnitude,
                close: Double.greatestFiniteMagnitude,
                volume: 2_400,
                globalIndex: 0
            )
        ]
        #expect(VpvrCalculator.compute(visibleCandles: nonFiniteSpanBars[...], bucketCount: 24) == nil)

        // 2. Finite span exceeding |price| <= 1e300 contract domain -> nil
        let outOfDomainBars = [
            Self.makeCandle(
                open: 0.0,
                high: Double.greatestFiniteMagnitude,
                low: 0.0,
                close: Double.greatestFiniteMagnitude,
                volume: 2_400,
                globalIndex: 0
            )
        ]
        #expect(VpvrCalculator.compute(visibleCandles: outOfDomainBars[...], bucketCount: 24) == nil)

        // 3. Flat Double.greatestFiniteMagnitude still returns 1 finite bucket safely
        let flatExtremeBars = [
            Self.makeCandle(
                open: Double.greatestFiniteMagnitude,
                high: Double.greatestFiniteMagnitude,
                low: Double.greatestFiniteMagnitude,
                close: Double.greatestFiniteMagnitude,
                volume: 1_500,
                globalIndex: 0
            )
        ]
        let flatExtremeState = try #require(VpvrCalculator.compute(visibleCandles: flatExtremeBars[...], bucketCount: 24))
        Self.assertConservation(flatExtremeState, candles: flatExtremeBars[...])
        #expect(flatExtremeState.buckets.count == 1)
        #expect(flatExtremeState.pocPrice == Double.greatestFiniteMagnitude)
        #expect(flatExtremeState.pocPrice.isFinite)
        #expect(flatExtremeState.valPrice.isFinite)
        #expect(flatExtremeState.vahPrice.isFinite)
        #expect(flatExtremeState.totalVolume == 1_500.0)

        // 4. Bounded huge span [-1e300, +1e300] + subnormal crossing [-leastNonzeroMagnitude, +leastNonzeroMagnitude]
        let hugeAndSubnormalCross = [
            Self.makeCandle(open: -1e300, high: 1e300, low: -1e300, close: 1e300, volume: 8, globalIndex: 0),
            Self.makeCandle(
                open: -Double.leastNonzeroMagnitude,
                high: Double.leastNonzeroMagnitude,
                low: -Double.leastNonzeroMagnitude,
                close: Double.leastNonzeroMagnitude,
                volume: 100,
                globalIndex: 1
            )
        ]
        let crossState = try #require(VpvrCalculator.compute(visibleCandles: hugeAndSubnormalCross[...], bucketCount: 8))
        Self.assertConservation(crossState, candles: hugeAndSubnormalCross[...])
        #expect(crossState.pocIndex == 3)
        #expect(crossState.buckets[3].totalVolume == 51.0)
        #expect(crossState.buckets[4].totalVolume == 51.0)
        #expect(crossState.totalVolume == 108.0)

        // 5. Bounded asymmetric huge span [0.0, 1e300] + subnormal positive range [leastNonzeroMagnitude, 2*leastNonzeroMagnitude]
        let hugeAndSubnormalPos = [
            Self.makeCandle(open: 0.0, high: 1e300, low: 0.0, close: 1e300, volume: 8, globalIndex: 0),
            Self.makeCandle(
                open: Double.leastNonzeroMagnitude,
                high: 2.0 * Double.leastNonzeroMagnitude,
                low: Double.leastNonzeroMagnitude,
                close: 2.0 * Double.leastNonzeroMagnitude,
                volume: 100,
                globalIndex: 1
            )
        ]
        let posState = try #require(VpvrCalculator.compute(visibleCandles: hugeAndSubnormalPos[...], bucketCount: 8))
        Self.assertConservation(posState, candles: hugeAndSubnormalPos[...])
        #expect(posState.pocIndex == 0)
        #expect(posState.buckets[0].totalVolume == 101.0)
        #expect(posState.totalVolume == 108.0)
    }

    @Test("Canonical sort and deterministic 106-bit semantics enforce order invariance across repeating fractions and signed zeros")
    func orderInvarianceAndRepeatingFractionTies() throws {
        // 1/3 repeating fraction: [0, 24] vol 24 + three [0, 3] vol 1 + flat 3.5 vol 1 @ 24 bins
        let thirdForward = [
            Self.makeCandle(open: 0.0, high: 24.0, low: 0.0, close: 24.0, volume: 24, globalIndex: 0),
            Self.makeCandle(open: 0.0, high: 3.0, low: 0.0, close: 3.0, volume: 1, globalIndex: 1),
            Self.makeCandle(open: 0.0, high: 3.0, low: 0.0, close: 3.0, volume: 1, globalIndex: 2),
            Self.makeCandle(open: 0.0, high: 3.0, low: 0.0, close: 3.0, volume: 1, globalIndex: 3),
            Self.makeCandle(open: 3.5, high: 3.5, low: 3.5, close: 3.5, volume: 1, globalIndex: 4)
        ]
        let thirdReversed = Array(thirdForward.reversed())
        let thirdInterleaved = [
            thirdForward[4],
            thirdForward[1],
            thirdForward[0],
            thirdForward[2],
            thirdForward[3]
        ]

        let thirdState = try #require(VpvrCalculator.compute(visibleCandles: thirdForward[...], bucketCount: 24))
        Self.assertConservation(thirdState, candles: thirdForward[...])
        // Buckets 0...2 receive identical [0, 3] allocations so strict `>` ties resolve to lower index 0;
        // flat 3.5 places bucket 3 alongside 0 as the only possible deterministic 106-bit winners (never 1 or 2).
        #expect(thirdState.pocIndex == 0 || thirdState.pocIndex == 3)
        #expect(thirdState.totalVolume == 28.0)
        for idx in 0...3 {
            #expect(thirdState.buckets[idx].totalVolume == 2.0)
        }
        #expect(VpvrCalculator.compute(visibleCandles: thirdReversed[...], bucketCount: 24) == thirdState)
        #expect(VpvrCalculator.compute(visibleCandles: thirdInterleaved[...], bucketCount: 24) == thirdState)

        // 1/7 repeating fraction: [0, 24] vol 24 + seven [0, 7] vol 1 + flat 7.5 vol 1 @ 24 bins
        var seventhForward = [
            Self.makeCandle(open: 0.0, high: 24.0, low: 0.0, close: 24.0, volume: 24, globalIndex: 0)
        ]
        for idx in 1...7 {
            seventhForward.append(Self.makeCandle(open: 0.0, high: 7.0, low: 0.0, close: 7.0, volume: 1, globalIndex: idx))
        }
        seventhForward.append(Self.makeCandle(open: 7.5, high: 7.5, low: 7.5, close: 7.5, volume: 1, globalIndex: 8))

        let seventhReversed = Array(seventhForward.reversed())
        let seventhInterleaved = [
            seventhForward[1],
            seventhForward[8],
            seventhForward[2],
            seventhForward[0],
            seventhForward[3],
            seventhForward[4],
            seventhForward[5],
            seventhForward[6],
            seventhForward[7]
        ]

        let seventhState = try #require(VpvrCalculator.compute(visibleCandles: seventhForward[...], bucketCount: 24))
        Self.assertConservation(seventhState, candles: seventhForward[...])
        #expect(seventhState.pocIndex == 0)
        #expect(seventhState.totalVolume == 32.0)
        for idx in 0...7 {
            #expect(seventhState.buckets[idx].totalVolume == 2.0)
        }
        #expect(VpvrCalculator.compute(visibleCandles: seventhReversed[...], bucketCount: 24) == seventhState)
        #expect(VpvrCalculator.compute(visibleCandles: seventhInterleaved[...], bucketCount: 24) == seventhState)

        // 1/13 repeating fraction: [0, 24] vol 24 + thirteen [0, 13] vol 1 + flat 13.5 vol 1 @ 24 bins
        var thirteenthForward = [
            Self.makeCandle(open: 0.0, high: 24.0, low: 0.0, close: 24.0, volume: 24, globalIndex: 0)
        ]
        for idx in 1...13 {
            thirteenthForward.append(Self.makeCandle(open: 0.0, high: 13.0, low: 0.0, close: 13.0, volume: 1, globalIndex: idx))
        }
        thirteenthForward.append(Self.makeCandle(open: 13.5, high: 13.5, low: 13.5, close: 13.5, volume: 1, globalIndex: 14))

        let thirteenthReversed = Array(thirteenthForward.reversed())
        let thirteenthInterleaved = [
            thirteenthForward[1],
            thirteenthForward[14],
            thirteenthForward[2],
            thirteenthForward[0]
        ] + Array(thirteenthForward[3...13])

        let thirteenthState = try #require(VpvrCalculator.compute(visibleCandles: thirteenthForward[...], bucketCount: 24))
        Self.assertConservation(thirteenthState, candles: thirteenthForward[...])
        #expect(thirteenthState.pocIndex == 0)
        #expect(thirteenthState.totalVolume == 38.0)
        for idx in 0...13 {
            #expect(thirteenthState.buckets[idx].totalVolume == 2.0)
        }
        #expect(VpvrCalculator.compute(visibleCandles: thirteenthReversed[...], bucketCount: 24) == thirteenthState)
        #expect(VpvrCalculator.compute(visibleCandles: thirteenthInterleaved[...], bucketCount: 24) == thirteenthState)

        // Signed-zero (-0.0 vs +0.0) & permutation invariance
        let posZeroCandles = [
            Self.makeCandle(open: 0.0, high: 8.0, low: 0.0, close: 8.0, volume: 800, globalIndex: 0),
            Self.makeCandle(open: 0.0, high: 0.0, low: 0.0, close: 0.0, volume: 500, globalIndex: 1),
            Self.makeCandle(open: 2.0, high: 4.0, low: 0.0, close: 0.0, volume: 200, globalIndex: 2),
            Self.makeCandle(open: 3.5, high: 3.5, low: 3.5, close: 3.5, volume: 300, globalIndex: 3)
        ]
        let negZeroCandles = [
            Self.makeCandle(open: -0.0, high: 8.0, low: -0.0, close: 8.0, volume: 800, globalIndex: 0),
            Self.makeCandle(open: -0.0, high: -0.0, low: -0.0, close: -0.0, volume: 500, globalIndex: 1),
            Self.makeCandle(open: 2.0, high: 4.0, low: -0.0, close: -0.0, volume: 200, globalIndex: 2),
            Self.makeCandle(open: 3.5, high: 3.5, low: 3.5, close: 3.5, volume: 300, globalIndex: 3)
        ]
        let posZeroState = try #require(VpvrCalculator.compute(visibleCandles: posZeroCandles[...], bucketCount: 8))
        let negZeroState = try #require(VpvrCalculator.compute(visibleCandles: negZeroCandles[...], bucketCount: 8))
        Self.assertConservation(posZeroState, candles: posZeroCandles[...])
        Self.assertConservation(negZeroState, candles: negZeroCandles[...])
        #expect(posZeroState == negZeroState)
        let mixedZeroPermuted = [negZeroCandles[2], posZeroCandles[3], negZeroCandles[0], posZeroCandles[1]]
        let mixedZeroReversed = Array(negZeroCandles.reversed())
        #expect(VpvrCalculator.compute(visibleCandles: mixedZeroPermuted[...], bucketCount: 8) == posZeroState)
        #expect(VpvrCalculator.compute(visibleCandles: mixedZeroReversed[...], bucketCount: 8) == posZeroState)

        let flatSignedZero = [
            Self.makeCandle(open: -0.0, high: -0.0, low: -0.0, close: -0.0, volume: 100, globalIndex: 0),
            Self.makeCandle(open: 0.0, high: 0.0, low: 0.0, close: 0.0, volume: 200, globalIndex: 1)
        ]
        let flatZeroState = try #require(VpvrCalculator.compute(visibleCandles: flatSignedZero[...], bucketCount: 8))
        Self.assertConservation(flatZeroState, candles: flatSignedZero[...])
        #expect(flatZeroState.pocPrice == 0.0)
        #expect(VpvrCalculator.compute(visibleCandles: Array(flatSignedZero.reversed())[...], bucketCount: 8) == flatZeroState)
    }

    @Test("Cent-quoted 16-bin profile resolves exact POC == 15 without global tie tolerance masking")
    func centQuoted16BinPocResolvesIndex15() throws {
        let candles = [
            Self.makeCandle(open: 10.01, high: 10.01, low: 10.01, close: 10.01, volume: 960, globalIndex: 0),
            Self.makeCandle(open: 10.02, high: 10.05, low: 10.02, close: 10.05, volume: 960, globalIndex: 1),
            Self.makeCandle(open: 10.13, high: 10.16, low: 10.13, close: 10.16, volume: 960, globalIndex: 2),
            Self.makeCandle(open: 10.17, high: 10.17, low: 10.17, close: 10.17, volume: 960, globalIndex: 3)
        ]
        let state = try #require(VpvrCalculator.compute(visibleCandles: candles[...], bucketCount: 16))
        Self.assertConservation(state, candles: candles[...])
        #expect(state.pocIndex == 15)
        #expect(state.buckets[15].totalVolume == state.maxBucketVolume)
    }

    @Test("Flat profile accumulates Int64 volumes above 2^53 losslessly")
    func flatProfileLosslessInt64Accumulation() throws {
        let bigVol: Int64 = (Int64(1) << 53) + 1
        let expectedTotal = Double((Int64(1) << 53) + 2)

        let upOnlyCandles = [
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: 1, globalIndex: 0),
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: bigVol, globalIndex: 1)
        ]
        let upState = try #require(VpvrCalculator.compute(visibleCandles: upOnlyCandles[...], bucketCount: 24))
        Self.assertConservation(upState, candles: upOnlyCandles[...])
        #expect(upState.buckets.count == 1)
        #expect(upState.totalVolume == expectedTotal)
        #expect(upState.buckets[0].upVolume == upState.totalVolume)

        let splitCandles = [
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: bigVol, globalIndex: 0),
            Self.makeCandle(open: 10.0 + 1e-12, high: 10.0 + 1e-12, low: 10.0, close: 10.0, volume: 1, globalIndex: 1)
        ]
        let splitState = try #require(VpvrCalculator.compute(visibleCandles: splitCandles[...], bucketCount: 24))
        Self.assertConservation(splitState, candles: splitCandles[...])
        #expect(splitState.buckets.count == 1)
        #expect(splitState.buckets[0].totalVolume == expectedTotal)
        #expect(splitState.totalVolume == expectedTotal)
        #expect(splitState.maxBucketVolume == expectedTotal)
        #expect(splitState.buckets[0].downVolume == 1.0)

        // Near Int64.max flat and multi-bucket split sums exceeding UInt64.max
        let nearMaxFlat = [
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: Int64.max, globalIndex: 0),
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: Int64.max - 1, globalIndex: 1),
            Self.makeCandle(open: 10.0 + 1e-12, high: 10.0 + 1e-12, low: 10.0, close: 10.0, volume: Int64.max - 2, globalIndex: 2)
        ]
        let nearMaxFlatState = try #require(VpvrCalculator.compute(visibleCandles: nearMaxFlat[...], bucketCount: 8))
        Self.assertConservation(nearMaxFlatState, candles: nearMaxFlat[...])

        let quarterMax = Int64.max - 3
        let nearMaxSplit = [
            Self.makeCandle(open: 0.5, high: 4.0, low: 0.0, close: 3.5, volume: quarterMax, globalIndex: 0),
            Self.makeCandle(open: 7.5, high: 8.0, low: 4.0, close: 4.5, volume: quarterMax, globalIndex: 1),
            Self.makeCandle(open: 3.5, high: 3.5, low: 3.5, close: 3.5, volume: Int64.max, globalIndex: 2)
        ]
        let nearMaxSplitState = try #require(VpvrCalculator.compute(visibleCandles: nearMaxSplit[...], bucketCount: 8))
        Self.assertConservation(nearMaxSplitState, candles: nearMaxSplit[...])
        #expect(nearMaxSplitState.pocIndex == 3)
    }

    @Test("Exact decimal-rational VA target stops at exact boundary and expands on 1-unit or 1-ULP overshoot")
    func exactDecimalRationalVaTargetStopping() throws {
        let exact80 = [
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: 80, globalIndex: 0),
            Self.makeCandle(open: 11.0, high: 11.0, low: 11.0, close: 11.0, volume: 20, globalIndex: 1)
        ]
        let stopAt80 = try #require(VpvrCalculator.compute(visibleCandles: exact80[...], bucketCount: 8, valueAreaRatio: 0.8))
        Self.assertConservation(stopAt80, candles: exact80[...])
        #expect(stopAt80.pocIndex == 0)
        #expect(stopAt80.vaLowerIndex == 0)
        #expect(stopAt80.vaUpperIndex == 0)

        let justBelow80 = [
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: 79_999_999, globalIndex: 0),
            Self.makeCandle(open: 11.0, high: 11.0, low: 11.0, close: 11.0, volume: 20_000_001, globalIndex: 1)
        ]
        let expandBelow80 = try #require(VpvrCalculator.compute(visibleCandles: justBelow80[...], bucketCount: 8, valueAreaRatio: 0.8))
        Self.assertConservation(expandBelow80, candles: justBelow80[...])
        #expect(expandBelow80.vaLowerIndex == 0)
        #expect(expandBelow80.vaUpperIndex == 7)

        let expandNextUp = try #require(VpvrCalculator.compute(visibleCandles: exact80[...], bucketCount: 8, valueAreaRatio: Double(0.8).nextUp))
        Self.assertConservation(expandNextUp, candles: exact80[...])
        #expect(expandNextUp.vaLowerIndex == 0)
        #expect(expandNextUp.vaUpperIndex == 7)

        let exact68 = [
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: 68, globalIndex: 0),
            Self.makeCandle(open: 11.0, high: 11.0, low: 11.0, close: 11.0, volume: 32, globalIndex: 1)
        ]
        let stopAt68 = try #require(VpvrCalculator.compute(visibleCandles: exact68[...], bucketCount: 8, valueAreaRatio: 0.68))
        Self.assertConservation(stopAt68, candles: exact68[...])
        #expect(stopAt68.vaLowerIndex == 0)
        #expect(stopAt68.vaUpperIndex == 0)

        let exactSevenDigits = [
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: 7_999_999, globalIndex: 0),
            Self.makeCandle(open: 11.0, high: 11.0, low: 11.0, close: 11.0, volume: 2_000_001, globalIndex: 1)
        ]
        let stopAtSevenDigits = try #require(
            VpvrCalculator.compute(visibleCandles: exactSevenDigits[...], bucketCount: 8, valueAreaRatio: 0.7999999)
        )
        Self.assertConservation(stopAtSevenDigits, candles: exactSevenDigits[...])
        #expect(stopAtSevenDigits.vaLowerIndex == 0)
        #expect(stopAtSevenDigits.vaUpperIndex == 0)

        // R8.3: d = 10^16 (d/4 + 1 vs d/4 @ 0.5000000000000001) must expand VA to [0...7]
        let d16: Int64 = 10_000_000_000_000_000
        let r83Candles = [
            Self.makeCandle(open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: d16 / 4 + 1, globalIndex: 0),
            Self.makeCandle(open: 11.0, high: 11.0, low: 11.0, close: 11.0, volume: d16 / 4, globalIndex: 1)
        ]
        let r83State = try #require(
            VpvrCalculator.compute(visibleCandles: r83Candles[...], bucketCount: 8, valueAreaRatio: 0.5000000000000001)
        )
        Self.assertConservation(r83State, candles: r83Candles[...])
        #expect(r83State.pocIndex == 0)
        #expect(r83State.vaLowerIndex == 0)
        #expect(r83State.vaUpperIndex == 7)

        // Non-finite valueAreaRatio falls back to 0.70; finite values clamp to [0.1, 1.0]
        let ratioCandles = [
            Self.makeCandle(open: 0.0, high: 8.0, low: 0.0, close: 8.0, volume: 8, globalIndex: 0),
            Self.makeCandle(open: 3.5, high: 3.5, low: 3.5, close: 3.5, volume: 500, globalIndex: 1),
            Self.makeCandle(open: 4.5, high: 4.5, low: 4.5, close: 4.5, volume: 250, globalIndex: 2),
            Self.makeCandle(open: 2.5, high: 2.5, low: 2.5, close: 2.5, volume: 100, globalIndex: 3),
            Self.makeCandle(open: 5.5, high: 5.5, low: 5.5, close: 5.5, volume: 100, globalIndex: 4),
            Self.makeCandle(open: 1.5, high: 1.5, low: 1.5, close: 1.5, volume: 42, globalIndex: 5)
        ]
        let ref70 = try #require(VpvrCalculator.compute(visibleCandles: ratioCandles[...], bucketCount: 8, valueAreaRatio: 0.70))
        Self.assertConservation(ref70, candles: ratioCandles[...])
        #expect(ref70.pocIndex == 3)
        #expect(ref70.vaLowerIndex == 3)
        #expect(ref70.vaUpperIndex == 4)
        for nonFiniteRatio in [Double.nan, Double.infinity, -Double.infinity] {
            let fallbackState = try #require(
                VpvrCalculator.compute(visibleCandles: ratioCandles[...], bucketCount: 8, valueAreaRatio: nonFiniteRatio)
            )
            Self.assertConservation(fallbackState, candles: ratioCandles[...])
            #expect(fallbackState == ref70)
        }
        let lowClamped = try #require(VpvrCalculator.compute(visibleCandles: ratioCandles[...], bucketCount: 8, valueAreaRatio: -0.5))
        Self.assertConservation(lowClamped, candles: ratioCandles[...])
        #expect(lowClamped.vaLowerIndex == 3)
        #expect(lowClamped.vaUpperIndex == 3)
        let highClamped = try #require(VpvrCalculator.compute(visibleCandles: ratioCandles[...], bucketCount: 8, valueAreaRatio: 2.0))
        Self.assertConservation(highClamped, candles: ratioCandles[...])
        #expect(highClamped.vaLowerIndex == 0)
        #expect(highClamped.vaUpperIndex == 7)
    }

    // MARK: - Config & Persistence Tests

    @Test("VPVRConfig defaults, normalization clamping, tolerant JSON decoding, and round-trip")
    func configDefaultsTolerantDecodingAndRoundTrip() throws {
        let def = ChartIndicatorConfig.default
        #expect(def.vpvr == VPVRConfig(isEnabled: false, bucketCount: 24))
        #expect(VPVRConfig.minBuckets == 8)
        #expect(VPVRConfig.maxBuckets == 72)
        #expect(VPVRConfig.presetBucketCounts == [16, 24, 36, 48])

        // Clamping via normalized()
        var custom = ChartIndicatorConfig.default
        custom.vpvr = VPVRConfig(isEnabled: true, bucketCount: 2)
        #expect(custom.normalized().vpvr.bucketCount == 8)
        custom.vpvr = VPVRConfig(isEnabled: true, bucketCount: 200)
        #expect(custom.normalized().vpvr.bucketCount == 72)

        // CoW isolation & stride guard
        #expect(MemoryLayout<ChartIndicatorConfig>.stride <= 32)
        custom.vpvr = VPVRConfig(isEnabled: true, bucketCount: 36)
        var cowCopy = custom
        cowCopy.vpvr.isEnabled = false
        cowCopy.vpvr.bucketCount = 16
        #expect(custom.vpvr == VPVRConfig(isEnabled: true, bucketCount: 36))
        #expect(cowCopy.vpvr == VPVRConfig(isEnabled: false, bucketCount: 16))

        // Round-trip encodeJSONString -> decodeTolerant
        let json = try #require(custom.encodeJSONString())
        let decoded = ChartIndicatorConfig.decodeTolerant(from: json)
        #expect(decoded.vpvr == VPVRConfig(isEnabled: true, bucketCount: 36))

        // Standard Codable round-trip & missing vpvr backward compatibility
        let codableData = try JSONEncoder().encode(custom)
        let codableDecoded = try JSONDecoder().decode(ChartIndicatorConfig.self, from: codableData)
        #expect(codableDecoded.vpvr == VPVRConfig(isEnabled: true, bucketCount: 36))

        // Legacy JSON missing "vpvr"
        let legacyJSON = """
        {
          "subChart1": "vol",
          "subChart2": "macd",
          "main": { "nakedMode": false }
        }
        """
        let legacyDecoded = ChartIndicatorConfig.decodeTolerant(from: legacyJSON)
        #expect(legacyDecoded.vpvr == .default)

        // Strict Codable missing "vpvr"
        let rootObject = try #require(try JSONSerialization.jsonObject(with: codableData) as? [String: Any])
        var strippedObject = rootObject
        strippedObject.removeValue(forKey: "vpvr")
        let strippedData = try JSONSerialization.data(withJSONObject: strippedObject)
        let strippedDecoded = try JSONDecoder().decode(ChartIndicatorConfig.self, from: strippedData)
        #expect(strippedDecoded.vpvr == .default)

        // Malformed types inside "vpvr" (strict Bool / Int rejection + clamping)
        let corruptVpvrJSON = """
        {
          "vpvr": {
            "isEnabled": 1,
            "bucketCount": true
          }
        }
        """
        let corruptDecoded = ChartIndicatorConfig.decodeTolerant(from: corruptVpvrJSON)
        #expect(corruptDecoded.vpvr == .default)

        let outOfRangeVpvrJSON = """
        {
          "vpvr": {
            "isEnabled": true,
            "bucketCount": 120
          }
        }
        """
        let clampedDecoded = ChartIndicatorConfig.decodeTolerant(from: outOfRangeVpvrJSON)
        #expect(clampedDecoded.vpvr == VPVRConfig(isEnabled: true, bucketCount: 72))
    }

    @Test("effectiveChartIndicatorConfig preserves vpvr across chart tap-to-cycle")
    @MainActor
    func effectiveConfigPreservesVpvrDuringCycle() {
        let engine = TrainingEngine.preview()
        var cfg = ChartIndicatorConfig.default
        cfg.main.setMainEnabled(.ma, true)
        cfg.main.setMainEnabled(.boll, true)
        cfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 48)
        engine.chartIndicatorConfig = cfg

        #expect(engine.effectiveChartIndicatorConfig.vpvr == VPVRConfig(isEnabled: true, bucketCount: 48))

        // Cycle through single(.ma) -> single(.boll) -> naked -> allOverlay
        for _ in 0..<4 {
            engine.cycleMainIndicator()
            #expect(engine.effectiveChartIndicatorConfig.vpvr == VPVRConfig(isEnabled: true, bucketCount: 48))
        }
        #expect(engine.indicatorCycleState.mainMode == .allOverlay)
    }

    // MARK: - End-to-End RenderStateBuilder Tests

    @Test("RenderStateBuilder.make enforces zero future leakage and updates cleanly as tick advances")
    @MainActor
    func renderStateBuilderZeroLeakageAndTickAdvance() throws {
        let cleanCandles = Self.buildMultiDay1mDataset(days: [(2025, 3, 3), (2025, 3, 4)])
        let tick = 252 // Day 2 bar 12 (mid-5m partial bar)
        var poisonedCandles = cleanCandles

        // Poison unrevealed future m1 & m5 bars beyond tick
        var poisonedM1 = try #require(poisonedCandles[.m1])
        for idx in (tick + 1)..<poisonedM1.count {
            poisonedM1[idx] = Self.makeCandle(
                period: .m1,
                datetime: poisonedM1[idx].datetime,
                open: 9_999.0,
                high: 10_000.0,
                low: 1.0,
                close: 9_999.0,
                volume: 999_999_999,
                globalIndex: idx
            )
        }
        poisonedCandles[.m1] = poisonedM1

        var poisonedM5 = try #require(poisonedCandles[.m5])
        for idx in 0..<poisonedM5.count where poisonedM5[idx].endGlobalIndex > tick {
            // Mutate BOTH the active in-progress vendor aggregate (globalIndex <= tick < endGlobalIndex)
            // and all future bars (globalIndex > tick), keeping datetime & globalIndex bounds unchanged.
            poisonedM5[idx] = Self.makeCandle(
                period: .m5,
                datetime: poisonedM5[idx].datetime,
                open: 9_999.0,
                high: 10_000.0,
                low: 1.0,
                close: 9_999.0,
                volume: 999_999_999,
                globalIndex: poisonedM5[idx].globalIndex ?? 0,
                endGlobalIndex: poisonedM5[idx].endGlobalIndex
            )
        }
        poisonedCandles[.m5] = poisonedM5

        let cleanEngine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 479),
            allCandles: cleanCandles,
            initialTick: tick,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m5,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .m5, .daily],
            initialPaneMode: .dual
        )
        let poisonedEngine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 479),
            allCandles: poisonedCandles,
            initialTick: tick,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m5,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .m5, .daily],
            initialPaneMode: .dual
        )

        var cfg = ChartIndicatorConfig.default
        cfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        cleanEngine.chartIndicatorConfig = cfg
        poisonedEngine.chartIndicatorConfig = cfg

        let cleanUpper = RenderStateBuilder.make(engine: cleanEngine, panel: .upper, bounds: Self.defaultBounds)
        let poisonedUpper = RenderStateBuilder.make(engine: poisonedEngine, panel: .upper, bounds: Self.defaultBounds)
        let cleanVpvr = try #require(cleanUpper.vpvrState)
        Self.assertBucketInternalConsistency(cleanVpvr)
        #expect(cleanVpvr == poisonedUpper.vpvrState)

        let cleanLower = RenderStateBuilder.make(engine: cleanEngine, panel: .lower, bounds: Self.defaultBounds)
        let poisonedLower = RenderStateBuilder.make(engine: poisonedEngine, panel: .lower, bounds: Self.defaultBounds)
        #expect(cleanLower.vpvrState != nil)
        let cleanLowerVpvr = try #require(cleanLower.vpvrState)
        Self.assertBucketInternalConsistency(cleanLowerVpvr)
        #expect(cleanLower.vpvrState == poisonedLower.vpvrState)

        // Advance 1 tick on cleanEngine (into the same partial 5m bar & next 1m bar) -> vpvrState updates cleanly
        cleanEngine.holdOrObserve(panel: .lower)
        #expect(cleanEngine.tick.globalTickIndex == tick + 1)
        let advancedUpper = RenderStateBuilder.make(engine: cleanEngine, panel: .upper, bounds: Self.defaultBounds)
        let advancedVpvr = try #require(advancedUpper.vpvrState)
        Self.assertBucketInternalConsistency(advancedVpvr)
        #expect(advancedVpvr.totalVolume > cleanVpvr.totalVolume)
    }

    @Test("RenderStateBuilder.make suppresses vpvrState when disabled or when intradayMode != .off")
    @MainActor
    func renderStateBuilderIntradayAndDisabledGating() throws {
        let allCandles = Self.buildMultiDay1mDataset(days: [(2025, 3, 3), (2025, 3, 4)])
        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 479),
            allCandles: allCandles,
            initialTick: 260,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m5,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .m5, .daily],
            initialPaneMode: .dual
        )

        // Disabled by default -> vpvrState == nil
        let disabledState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(disabledState.vpvrState == nil)

        // Enabled in K-line mode -> vpvrState != nil
        var cfg = ChartIndicatorConfig.default
        cfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        engine.chartIndicatorConfig = cfg
        let enabledState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(enabledState.vpvrState != nil)
        let enabledVpvr = try #require(enabledState.vpvrState)
        Self.assertBucketInternalConsistency(enabledVpvr)

        // Intraday mode active -> vpvrState == nil even when vpvr.isEnabled == true
        engine.setIntradayMode(.oneDay, for: .upper)
        let intradayState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(intradayState.intradayState != nil)
        #expect(intradayState.vpvrState == nil)
    }
}
