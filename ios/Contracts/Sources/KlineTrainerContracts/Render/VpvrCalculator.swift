import Foundation

public struct VpvrBucket: Equatable, Sendable {
    public let index: Int
    public let lowPrice: Double
    public let highPrice: Double
    public let upVolume: Double
    public let downVolume: Double
    public let totalVolume: Double

    public init(
        index: Int,
        lowPrice: Double,
        highPrice: Double,
        upVolume: Double,
        downVolume: Double,
        totalVolume: Double? = nil
    ) {
        self.index = index
        self.lowPrice = lowPrice
        self.highPrice = highPrice
        self.upVolume = upVolume
        self.downVolume = downVolume
        self.totalVolume = totalVolume ?? (upVolume + downVolume)
    }
}

public struct VpvrRenderState: Equatable, Sendable {
    public let minPrice: Double
    public let maxPrice: Double
    public let buckets: [VpvrBucket]
    public let pocIndex: Int
    public let pocPrice: Double
    public let valPrice: Double
    public let vahPrice: Double
    public let vaLowerIndex: Int
    public let vaUpperIndex: Int
    public let maxBucketVolume: Double
    public let totalVolume: Double

    public init(
        minPrice: Double,
        maxPrice: Double,
        buckets: [VpvrBucket],
        pocIndex: Int,
        pocPrice: Double,
        valPrice: Double,
        vahPrice: Double,
        vaLowerIndex: Int,
        vaUpperIndex: Int,
        maxBucketVolume: Double,
        totalVolume: Double
    ) {
        self.minPrice = minPrice
        self.maxPrice = maxPrice
        self.buckets = buckets
        self.pocIndex = pocIndex
        self.pocPrice = pocPrice
        self.valPrice = valPrice
        self.vahPrice = vahPrice
        self.vaLowerIndex = vaLowerIndex
        self.vaUpperIndex = vaUpperIndex
        self.maxBucketVolume = maxBucketVolume
        self.totalVolume = totalVolume
    }
}

/// Volume Profile Visible Range (VPVR) calculator.
///
/// Deterministic Finite-Precision Chart Model:
/// 1. **Domain & Filtering**: Only candles with finite OHLC and `volume > 0` participate.
///    Near-flat ranges (`rawSpan.isFinite && rawSpan <= 1e-9`) take the single-bucket
///    fast path (`DoubleDouble` `Int64` accumulation, safe up to `Double.greatestFiniteMagnitude`).
///    Multi-bucket partitioning (`8...72` buckets) requires a finite span and
///    `max(|minLow|, |maxHigh|) <= 1e300`, returning `nil` outside that domain to avoid
///    overflow/NaN in `72 * price`.
/// 2. **Canonical Order Invariance**: Valid candles are sorted deterministically by
///    `(barLow, barHigh, close, open, volume)` prior to volume distribution.
/// 3. **106-bit `DoubleDouble` Arithmetic & Strict Ranking**: Lossless `Int64` volume
///    conversion, unscaled `n * price` boundaries, direct full-containment assignment,
///    stored authoritative `VpvrBucket.totalVolume`, and strict POC (`>`) and VA neighbor
///    (`>=`) comparisons without heuristic error intervals.
/// 4. **Decimal-Rational VA Target**: `valueAreaRatio` (`!isFinite -> 0.70`, clamped to
///    `[0.1, 1.0]`) is reduced via decimal representation (`gcd` up to 18 fractional digits)
///    and checked strictly via `acc * den < total * num` in 106-bit arithmetic.
public enum VpvrCalculator {
    private static let epsilon = 1e-9
    private static let maxDomainMagnitude = 1e300

    private struct DoubleDouble: Equatable {
        let hi: Double
        let lo: Double

        static let zero = DoubleDouble(hi: 0.0, lo: 0.0)

        var isPositive: Bool {
            hi > 0 || (hi == 0 && lo > 0)
        }

        var toDouble: Double {
            hi + lo
        }

        static func twoSum(_ a: Double, _ b: Double) -> DoubleDouble {
            let s = a + b
            let v = s - a
            let e = (a - (s - v)) + (b - v)
            return DoubleDouble(hi: s, lo: e)
        }

        static func twoProd(_ a: Double, _ b: Double) -> DoubleDouble {
            let p = a * b
            let e = (-p).addingProduct(a, b)
            return DoubleDouble(hi: p, lo: e)
        }

        static func add(_ a: DoubleDouble, _ b: DoubleDouble) -> DoubleDouble {
            let s = twoSum(a.hi, b.hi)
            let t = twoSum(a.lo, b.lo)
            let c = twoSum(s.lo, t.hi)
            let v = twoSum(s.hi, c.hi)
            let w = twoSum(t.lo, v.lo)
            return twoSum(v.hi, w.hi)
        }

        static func sub(_ a: DoubleDouble, _ b: DoubleDouble) -> DoubleDouble {
            add(a, DoubleDouble(hi: -b.hi, lo: -b.lo))
        }

        static func mul(_ a: DoubleDouble, _ b: DoubleDouble) -> DoubleDouble {
            let p = twoProd(a.hi, b.hi)
            return twoSum(p.hi, p.lo + a.hi * b.lo + a.lo * b.hi)
        }

        static func mulDouble(_ a: DoubleDouble, _ s: Double) -> DoubleDouble {
            mul(a, DoubleDouble(hi: s, lo: 0.0))
        }

        static func divide(_ a: DoubleDouble, _ b: DoubleDouble) -> DoubleDouble {
            let q1 = a.hi / b.hi
            let r1 = sub(a, mulDouble(b, q1))
            let q2 = r1.hi / b.hi
            let r2 = sub(r1, mulDouble(b, q2))
            let q3 = (r2.hi + r2.lo) / b.hi
            return add(twoSum(q1, q2), DoubleDouble(hi: q3, lo: 0.0))
        }

        static func fromInt64(_ v: Int64) -> DoubleDouble {
            twoSum(Double(v >> 32) * 4_294_967_296.0, Double(v & 0xFFFF_FFFF))
        }

        static func compare(_ a: DoubleDouble, _ b: DoubleDouble) -> Int {
            let d = sub(a, b)
            if d.hi < 0 || (d.hi == 0 && d.lo < 0) { return -1 }
            if d.hi > 0 || (d.hi == 0 && d.lo > 0) { return 1 }
            return 0
        }
    }

    private struct NormalizedCandle {
        let candle: KLineCandle
        let low: Double
        let high: Double

        var isUp: Bool { candle.close >= candle.open }
    }

    private struct BucketAccumulator {
        let bucketCount: Int
        let minLow: Double
        let maxHigh: Double
        private let scaledBoundaries: [DoubleDouble]
        private var upVolumes: [DoubleDouble]
        private var downVolumes: [DoubleDouble]
        private var totalVolume: DoubleDouble = .zero

        init(bucketCount: Int, minLow: Double, maxHigh: Double) {
            self.bucketCount = bucketCount
            self.minLow = minLow
            self.maxHigh = maxHigh
            self.scaledBoundaries = (0...bucketCount).map { index in
                DoubleDouble.add(
                    .twoProd(Double(bucketCount - index), minLow),
                    .twoProd(Double(index), maxHigh)
                )
            }
            self.upVolumes = [DoubleDouble](repeating: .zero, count: bucketCount)
            self.downVolumes = [DoubleDouble](repeating: .zero, count: bucketCount)
        }

        mutating func add(_ item: NormalizedCandle) {
            let volume = DoubleDouble.fromInt64(item.candle.volume)
            totalVolume = DoubleDouble.add(totalVolume, volume)

            let span = DoubleDouble.mul(.init(hi: Double(bucketCount), lo: 0.0), .twoSum(item.high, -item.low))
            if !span.isPositive {
                assignZeroWidth(item, volume: volume)
                return
            }
            distributeSpanning(item, volume: volume, span: span)
        }

        func buildRenderState(valueAreaRatio: Double) -> VpvrRenderState {
            let totals = (0..<bucketCount).map { DoubleDouble.add(upVolumes[$0], downVolumes[$0]) }
            let nDD = DoubleDouble(hi: Double(bucketCount), lo: 0.0)
            let buckets = (0..<bucketCount).map { index in
                let lowPrice = (index == 0) ? minLow : DoubleDouble.divide(scaledBoundaries[index], nDD).toDouble
                let highPrice = (index == bucketCount - 1)
                    ? maxHigh
                    : DoubleDouble.divide(scaledBoundaries[index + 1], nDD).toDouble
                return VpvrBucket(
                    index: index,
                    lowPrice: lowPrice,
                    highPrice: highPrice,
                    upVolume: upVolumes[index].toDouble,
                    downVolume: downVolumes[index].toDouble,
                    totalVolume: totals[index].toDouble
                )
            }

            let pocIndex = selectPocIndex(totals: totals)
            let pocPrice = midpoint(buckets[pocIndex].lowPrice, buckets[pocIndex].highPrice)
            let (lower, upper) = expandValueArea(totals: totals, pocIndex: pocIndex, valueAreaRatio: valueAreaRatio)

            return VpvrRenderState(
                minPrice: minLow,
                maxPrice: maxHigh,
                buckets: buckets,
                pocIndex: pocIndex,
                pocPrice: pocPrice,
                valPrice: buckets[lower].lowPrice,
                vahPrice: buckets[upper].highPrice,
                vaLowerIndex: lower,
                vaUpperIndex: upper,
                maxBucketVolume: totals[pocIndex].toDouble,
                totalVolume: totalVolume.toDouble
            )
        }

        private mutating func assignZeroWidth(_ item: NormalizedCandle, volume: DoubleDouble) {
            let clampedClose = min(max(item.candle.close, minLow), maxHigh)
            let scaledClose = DoubleDouble.twoProd(Double(bucketCount), clampedClose)
            var index = 0
            while index + 1 < bucketCount
                && DoubleDouble.compare(scaledClose, scaledBoundaries[index + 1]) >= 0 {
                index += 1
            }
            addVolume(volume, isUp: item.isUp, at: index)
        }

        private mutating func distributeSpanning(_ item: NormalizedCandle, volume: DoubleDouble, span: DoubleDouble) {
            let nDouble = Double(bucketCount)
            let scaledLow = DoubleDouble.twoProd(nDouble, item.low)
            let scaledHigh = DoubleDouble.twoProd(nDouble, item.high)

            var index = 0
            while index < bucketCount && DoubleDouble.compare(scaledBoundaries[index + 1], scaledLow) <= 0 {
                index += 1
            }
            while index < bucketCount && DoubleDouble.compare(scaledBoundaries[index], scaledHigh) < 0 {
                let segmentLow = DoubleDouble.compare(scaledLow, scaledBoundaries[index]) >= 0
                    ? scaledLow
                    : scaledBoundaries[index]
                let segmentHigh = DoubleDouble.compare(scaledHigh, scaledBoundaries[index + 1]) <= 0
                    ? scaledHigh
                    : scaledBoundaries[index + 1]
                let overlap = DoubleDouble.sub(segmentHigh, segmentLow)
                if overlap.isPositive {
                    let share = (segmentLow == scaledLow && segmentHigh == scaledHigh)
                        ? volume
                        : DoubleDouble.mul(volume, DoubleDouble.divide(overlap, span))
                    addVolume(share, isUp: item.isUp, at: index)
                }
                index += 1
            }
        }

        private mutating func addVolume(_ share: DoubleDouble, isUp: Bool, at index: Int) {
            if isUp {
                upVolumes[index] = DoubleDouble.add(upVolumes[index], share)
            } else {
                downVolumes[index] = DoubleDouble.add(downVolumes[index], share)
            }
        }

        private func selectPocIndex(totals: [DoubleDouble]) -> Int {
            var pocIndex = 0
            for index in 1..<totals.count where DoubleDouble.compare(totals[index], totals[pocIndex]) > 0 {
                pocIndex = index
            }
            return pocIndex
        }

        private func expandValueArea(
            totals: [DoubleDouble],
            pocIndex: Int,
            valueAreaRatio: Double
        ) -> (lower: Int, upper: Int) {
            let effectiveRatio = valueAreaRatio.isFinite ? min(max(valueAreaRatio, 0.1), 1.0) : 0.70
            let (numDD, denDD) = parseDecimalRatio(effectiveRatio)
            let rhs = DoubleDouble.mul(totalVolume, numDD)

            var lower = pocIndex
            var upper = pocIndex
            var accumulatedVolume = totals[pocIndex]

            while lower > 0 || upper < bucketCount - 1 {
                guard DoubleDouble.compare(DoubleDouble.mul(accumulatedVolume, denDD), rhs) < 0 else {
                    break
                }

                let expandUpper: Bool
                if lower > 0 && upper < bucketCount - 1 {
                    expandUpper = DoubleDouble.compare(totals[upper + 1], totals[lower - 1]) >= 0
                } else {
                    expandUpper = upper < bucketCount - 1
                }

                let addedIndex: Int
                if expandUpper {
                    upper += 1
                    addedIndex = upper
                } else {
                    lower -= 1
                    addedIndex = lower
                }
                accumulatedVolume = DoubleDouble.add(accumulatedVolume, totals[addedIndex])
            }

            return (lower, upper)
        }
    }

    public static func compute(
        visibleCandles: ArraySlice<KLineCandle>,
        bucketCount: Int = 24,
        valueAreaRatio: Double = 0.70
    ) -> VpvrRenderState? {
        guard let prepared = prepareCandles(visibleCandles) else {
            return nil
        }

        let clampedBuckets = min(max(bucketCount, VPVRConfig.minBuckets), VPVRConfig.maxBuckets)
        let rawSpan = prepared.maxHigh - prepared.minLow
        if rawSpan.isFinite && rawSpan <= epsilon {
            return computeSingleBucketState(
                candles: prepared.candles,
                minLow: prepared.minLow,
                maxHigh: prepared.maxHigh
            )
        }

        guard rawSpan.isFinite,
              max(abs(prepared.minLow), abs(prepared.maxHigh)) <= maxDomainMagnitude else {
            return nil
        }

        var accumulator = BucketAccumulator(
            bucketCount: clampedBuckets,
            minLow: prepared.minLow,
            maxHigh: prepared.maxHigh
        )
        for item in prepared.candles {
            accumulator.add(item)
        }
        return accumulator.buildRenderState(valueAreaRatio: valueAreaRatio)
    }

    private static func prepareCandles(
        _ visibleCandles: ArraySlice<KLineCandle>
    ) -> (candles: [NormalizedCandle], minLow: Double, maxHigh: Double)? {
        var validCandles: [NormalizedCandle] = []
        validCandles.reserveCapacity(visibleCandles.count)

        var minLow = Double.infinity
        var maxHigh = -Double.infinity

        for candle in visibleCandles {
            guard candle.volume > 0,
                  candle.low.isFinite,
                  candle.high.isFinite,
                  candle.open.isFinite,
                  candle.close.isFinite else {
                continue
            }
            let barLow = min(candle.low, candle.high)
            let barHigh = max(candle.low, candle.high)
            validCandles.append(NormalizedCandle(candle: candle, low: barLow, high: barHigh))
            minLow = min(minLow, barLow)
            maxHigh = max(maxHigh, barHigh)
        }

        guard !validCandles.isEmpty, minLow.isFinite, maxHigh.isFinite else {
            return nil
        }

        validCandles.sort { lhs, rhs in
            if lhs.low != rhs.low { return lhs.low < rhs.low }
            if lhs.high != rhs.high { return lhs.high < rhs.high }
            if lhs.candle.close != rhs.candle.close { return lhs.candle.close < rhs.candle.close }
            if lhs.candle.open != rhs.candle.open { return lhs.candle.open < rhs.candle.open }
            return lhs.candle.volume < rhs.candle.volume
        }
        return (validCandles, minLow, maxHigh)
    }

    private static func computeSingleBucketState(
        candles: [NormalizedCandle],
        minLow: Double,
        maxHigh: Double
    ) -> VpvrRenderState {
        var upDD = DoubleDouble.zero
        var downDD = DoubleDouble.zero
        for item in candles {
            let volDD = DoubleDouble.fromInt64(item.candle.volume)
            if item.isUp {
                upDD = DoubleDouble.add(upDD, volDD)
            } else {
                downDD = DoubleDouble.add(downDD, volDD)
            }
        }
        let totalDouble = DoubleDouble.add(upDD, downDD).toDouble
        let bucket = VpvrBucket(
            index: 0,
            lowPrice: minLow,
            highPrice: maxHigh,
            upVolume: upDD.toDouble,
            downVolume: downDD.toDouble,
            totalVolume: totalDouble
        )
        return VpvrRenderState(
            minPrice: minLow,
            maxPrice: maxHigh,
            buckets: [bucket],
            pocIndex: 0,
            pocPrice: midpoint(minLow, maxHigh),
            valPrice: minLow,
            vahPrice: maxHigh,
            vaLowerIndex: 0,
            vaUpperIndex: 0,
            maxBucketVolume: totalDouble,
            totalVolume: totalDouble
        )
    }

    private static func parseDecimalRatio(_ ratio: Double) -> (numDD: DoubleDouble, denDD: DoubleDouble) {
        let text = String(ratio)
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, !parts.isEmpty else {
            return (DoubleDouble(hi: ratio, lo: 0.0), DoubleDouble.fromInt64(1))
        }
        let intPart = parts[0]
        var trimmedFrac = parts.count == 2 ? String(parts[1]) : ""
        while trimmedFrac.last == "0" {
            trimmedFrac.removeLast()
        }
        guard !intPart.isEmpty,
              trimmedFrac.count <= 18,
              intPart.allSatisfy({ $0.isASCII && $0.isNumber }),
              trimmedFrac.allSatisfy({ $0.isASCII && $0.isNumber }),
              let intVal = Int64(intPart) else {
            return (DoubleDouble(hi: ratio, lo: 0.0), DoubleDouble.fromInt64(1))
        }
        var den: Int64 = 1
        for _ in 0..<trimmedFrac.count {
            den *= 10
        }
        let fracVal: Int64
        if trimmedFrac.isEmpty {
            fracVal = 0
        } else if let parsedFrac = Int64(trimmedFrac) {
            fracVal = parsedFrac
        } else {
            return (DoubleDouble(hi: ratio, lo: 0.0), DoubleDouble.fromInt64(1))
        }
        let (prod, overflow1) = intVal.multipliedReportingOverflow(by: den)
        let (num, overflow2) = prod.addingReportingOverflow(fracVal)
        guard !overflow1, !overflow2, num > 0 else {
            return (DoubleDouble(hi: ratio, lo: 0.0), DoubleDouble.fromInt64(1))
        }
        let divisor = gcd(num, den)
        return (
            DoubleDouble.fromInt64(num / divisor),
            DoubleDouble.fromInt64(den / divisor)
        )
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var x = a >= 0 ? a : -a
        var y = b >= 0 ? b : -b
        while y != 0 {
            let r = x % y
            x = y
            y = r
        }
        return x == 0 ? 1 : x
    }

    private static func midpoint(_ a: Double, _ b: Double) -> Double {
        let sum = a + b
        if sum.isFinite {
            return sum * 0.5
        }
        return a * 0.5 + b * 0.5
    }
}
