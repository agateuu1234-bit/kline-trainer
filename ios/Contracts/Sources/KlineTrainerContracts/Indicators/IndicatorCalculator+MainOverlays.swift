import Foundation

private struct SanitizedHLC {
    let high: Double
    let low: Double
    let close: Double
}

private struct SARState {
    var isBullish: Bool
    var sar: Double
    var ep: Double
    var af: Double
}

private struct SuperTrendState {
    var finalUpper: Double
    var finalLower: Double
    var prevClose: Double
    var isBullish: Bool
}

extension IndicatorCalculator {

    public static func wma(_ candles: ArraySlice<KLineCandle>, period: Int, lastCandleOverride: KLineCandle? = nil) -> [Double?] {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        return computeWMA(window.closes(), period: period)
    }

    public static func tema(_ candles: ArraySlice<KLineCandle>, period: Int, lastCandleOverride: KLineCandle? = nil) -> [Double?] {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        let ema1 = computeEMAFull(closes, period: period)
        let ema2 = computeEMAFull(ema1, period: period)
        let ema3 = computeEMAFull(ema2, period: period)
        let n = window.count
        var out = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            guard let v1 = ema1[i], let v2 = ema2[i], let v3 = ema3[i],
                  v1.isFinite, v2.isFinite, v3.isFinite else { continue }
            let val = 3.0 * v1 - 3.0 * v2 + v3
            if val.isFinite { out[i] = val }
        }
        return out
    }

    public static func hma(_ candles: ArraySlice<KLineCandle>, period: Int, lastCandleOverride: KLineCandle? = nil) -> [Double?] {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        guard period >= 1 else { return [Double?](repeating: nil, count: window.count) }
        if period == 1 { return closes }
        let half = max(1, period / 2)
        let sqrtPeriod = max(1, Int(Double(period).squareRoot().rounded()))
        let wmaHalf = computeWMA(closes, period: half)
        let wmaFull = computeWMA(closes, period: period)
        let raw: [Double?] = (0..<window.count).map { i in
            guard let h = wmaHalf[i], let f = wmaFull[i], h.isFinite, f.isFinite else { return nil }
            let diff = 2.0 * h - f
            return diff.isFinite ? diff : nil
        }
        return computeWMA(raw, period: sqrtPeriod)
    }

    public static func bbi(
        _ candles: ArraySlice<KLineCandle>, params: BBIConfig, lastCandleOverride: KLineCandle? = nil
    ) -> StyledValueSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        let s1 = computeSMA(overOptional: closes, period: norm.p1)
        let s2 = computeSMA(overOptional: closes, period: norm.p2)
        let s3 = computeSMA(overOptional: closes, period: norm.p3)
        let s4 = computeSMA(overOptional: closes, period: norm.p4)
        let out: [Double?] = (0..<window.count).map { i in
            guard let v1 = s1[i], let v2 = s2[i], let v3 = s3[i], let v4 = s4[i],
                  v1.isFinite, v2.isFinite, v3.isFinite, v4.isFinite else { return nil }
            let avg = (v1 + v2 + v3 + v4) * 0.25
            return avg.isFinite ? avg : nil
        }
        return StyledValueSeries(values: out, lineStyle: norm.lineStyle)
    }

    public static func sar(
        _ candles: ArraySlice<KLineCandle>, params: SARConfig, lastCandleOverride: KLineCandle? = nil
    ) -> SARIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var points = [SARPoint](repeating: SARPoint(value: nil, isBullish: true), count: n)
        var prevBar: SanitizedHLC?
        var prevPrevBar: SanitizedHLC?
        var state: SARState?

        for i in 0..<n {
            guard let bar = sanitizedHLC(window[i]) else {
                prevBar = nil
                prevPrevBar = nil
                state = nil
                points[i] = SARPoint(value: nil, isBullish: true)
                continue
            }
            if let st = state, let prev = prevBar {
                let next = advanceSAR(
                    state: st, bar: bar, prev: prev, prevPrev: prevPrevBar,
                    afStep: norm.afStep, afMax: norm.afMax
                )
                state = next
                points[i] = SARPoint(value: next.sar.isFinite ? next.sar : nil, isBullish: next.isBullish)
            } else if let prev = prevBar {
                let seeded = seedSAR(bar: bar, prev: prev, afStep: norm.afStep)
                state = seeded
                points[i] = SARPoint(value: seeded.sar.isFinite ? seeded.sar : nil, isBullish: seeded.isBullish)
            } else {
                points[i] = SARPoint(value: nil, isBullish: true)
            }
            prevPrevBar = prevBar
            prevBar = bar
        }
        return SARIndicatorSeries(afStep: norm.afStep, afMax: norm.afMax, pointStyle: norm.pointStyle, points: points)
    }

    public static func superTrend(
        _ candles: ArraySlice<KLineCandle>, params: SuperTrendConfig, lastCandleOverride: KLineCandle? = nil
    ) -> SuperTrendIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var values = [Double?](repeating: nil, count: n)
        var isBullish = [Bool](repeating: true, count: n)
        let atrValues = computeWilderATRValues(window: window, period: norm.atrPeriod)
        var state: SuperTrendState?

        for i in 0..<n {
            guard let bar = sanitizedHLC(window[i]), let atr = atrValues[i], atr.isFinite else {
                state = nil
                continue
            }
            let hl2 = (bar.high + bar.low) * 0.5
            let basicUpper = hl2 + norm.multiplier * atr
            let basicLower = hl2 - norm.multiplier * atr
            let next = nextSuperTrendState(prev: state, bar: bar, hl2: hl2, basicUpper: basicUpper, basicLower: basicLower)
            state = next
            let outVal = next.isBullish ? next.finalLower : next.finalUpper
            if outVal.isFinite {
                values[i] = outVal
                isBullish[i] = next.isBullish
            }
        }
        return SuperTrendIndicatorSeries(
            atrPeriod: norm.atrPeriod, multiplier: norm.multiplier,
            values: values, isBullish: isBullish,
            upStyle: norm.upStyle, downStyle: norm.downStyle
        )
    }

    public static func kc(
        _ candles: ArraySlice<KLineCandle>, params: KCConfig, lastCandleOverride: KLineCandle? = nil
    ) -> StyledBandSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        let emaMid = computeEMAFull(window.closes(), period: norm.emaPeriod)
        let atrVals = computeWilderATRValues(window: window, period: norm.atrPeriod)
        var upper = [Double?](repeating: nil, count: n)
        var mid = [Double?](repeating: nil, count: n)
        var lower = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            guard let m = emaMid[i], m.isFinite else { continue }
            mid[i] = m
            guard let a = atrVals[i], a.isFinite else { continue }
            let offset = norm.multiplier * a
            if (m + offset).isFinite { upper[i] = m + offset }
            if (m - offset).isFinite { lower[i] = m - offset }
        }
        return StyledBandSeries(
            upper: upper, mid: mid, lower: lower,
            upperStyle: norm.upperStyle, midStyle: norm.midStyle, lowerStyle: norm.lowerStyle
        )
    }

    public static func dc(
        _ candles: ArraySlice<KLineCandle>, params: DCConfig, lastCandleOverride: KLineCandle? = nil
    ) -> StyledBandSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var upper = [Double?](repeating: nil, count: n)
        var mid = [Double?](repeating: nil, count: n)
        var lower = [Double?](repeating: nil, count: n)
        if n >= norm.period {
            for i in (norm.period - 1)..<n {
                guard let bounds = dcWindowBounds(window: window, end: i, period: norm.period) else { continue }
                upper[i] = bounds.high
                lower[i] = bounds.low
                mid[i] = (bounds.high + bounds.low) * 0.5
            }
        }
        return StyledBandSeries(
            upper: upper, mid: mid, lower: lower,
            upperStyle: norm.upperStyle, midStyle: norm.midStyle, lowerStyle: norm.lowerStyle
        )
    }

    public static func env(
        _ candles: ArraySlice<KLineCandle>, params: ENVConfig, lastCandleOverride: KLineCandle? = nil
    ) -> StyledBandSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        let mid = norm.useEMA ? computeEMAFull(closes, period: norm.period) : computeSMA(overOptional: closes, period: norm.period)
        let ratio = norm.shiftPercent / 100.0
        var upper = [Double?](repeating: nil, count: window.count)
        var lower = [Double?](repeating: nil, count: window.count)
        for i in 0..<window.count {
            guard let m = mid[i], m.isFinite else { continue }
            let up = m * (1.0 + ratio)
            let lo = m * (1.0 - ratio)
            if up.isFinite { upper[i] = up }
            if lo.isFinite { lower[i] = lo }
        }
        return StyledBandSeries(
            upper: upper, mid: mid, lower: lower,
            upperStyle: norm.upperStyle, midStyle: norm.midStyle, lowerStyle: norm.lowerStyle
        )
    }

    public static func vwap(
        _ candles: ArraySlice<KLineCandle>, params: VWAPConfig, lastCandleOverride: KLineCandle? = nil
    ) -> StyledValueSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        guard window.count > 0 else {
            return StyledValueSeries(values: [], lineStyle: norm.lineStyle)
        }
        let isIntradaySession = norm.mode == .sessionDaily && TrainingSetPeriodSemantics.isCloseLabelled(window[0].period)
        let values = isIntradaySession ? vwapSessionDaily(window: window) : vwapRolling(window: window, period: norm.rollingPeriod)
        return StyledValueSeries(values: values, lineStyle: norm.lineStyle)
    }

    // MARK: - Private Helpers

    private static func sanitizedHLC(_ candle: KLineCandle) -> SanitizedHLC? {
        guard candle.high.isFinite, candle.low.isFinite, candle.close.isFinite else { return nil }
        return SanitizedHLC(high: max(candle.high, candle.low), low: min(candle.high, candle.low), close: candle.close)
    }

    private static func seedSAR(bar: SanitizedHLC, prev: SanitizedHLC, afStep: Double) -> SARState {
        if bar.close >= prev.close {
            let clamped = min(prev.low + afStep * (bar.high - prev.low), prev.low)
            if bar.low <= clamped {
                return SARState(isBullish: false, sar: bar.high, ep: bar.low, af: afStep)
            }
            return SARState(isBullish: true, sar: clamped, ep: bar.high, af: afStep)
        }
        let clamped = max(prev.high + afStep * (bar.low - prev.high), prev.high)
        if bar.high >= clamped {
            return SARState(isBullish: true, sar: bar.low, ep: bar.high, af: afStep)
        }
        return SARState(isBullish: false, sar: clamped, ep: bar.low, af: afStep)
    }

    private static func advanceSAR(
        state: SARState, bar: SanitizedHLC, prev: SanitizedHLC, prevPrev: SanitizedHLC?,
        afStep: Double, afMax: Double
    ) -> SARState {
        let raw = state.sar + state.af * (state.ep - state.sar)
        if state.isBullish {
            let clamped = prevPrev.map { min(raw, prev.low, $0.low) } ?? min(raw, prev.low)
            if bar.low <= clamped {
                let revSAR = prevPrev != nil ? max(state.ep, bar.high, prev.high) : max(state.ep, bar.high)
                return SARState(isBullish: false, sar: revSAR, ep: bar.low, af: afStep)
            }
            let grewEP = bar.high > state.ep
            return SARState(
                isBullish: true, sar: clamped,
                ep: grewEP ? bar.high : state.ep,
                af: grewEP ? min(afMax, state.af + afStep) : state.af
            )
        }
        let clamped = prevPrev.map { max(raw, prev.high, $0.high) } ?? max(raw, prev.high)
        if bar.high >= clamped {
            let revSAR = prevPrev != nil ? min(state.ep, bar.low, prev.low) : min(state.ep, bar.low)
            return SARState(isBullish: true, sar: revSAR, ep: bar.high, af: afStep)
        }
        let droppedEP = bar.low < state.ep
        return SARState(
            isBullish: false, sar: clamped,
            ep: droppedEP ? bar.low : state.ep,
            af: droppedEP ? min(afMax, state.af + afStep) : state.af
        )
    }

    private static func nextSuperTrendState(
        prev: SuperTrendState?, bar: SanitizedHLC, hl2: Double, basicUpper: Double, basicLower: Double
    ) -> SuperTrendState {
        guard let prev else {
            return SuperTrendState(finalUpper: basicUpper, finalLower: basicLower, prevClose: bar.close, isBullish: bar.close >= hl2)
        }
        let finalUpper = (basicUpper < prev.finalUpper || prev.prevClose > prev.finalUpper) ? basicUpper : prev.finalUpper
        let finalLower = (basicLower > prev.finalLower || prev.prevClose < prev.finalLower) ? basicLower : prev.finalLower
        let nextBullish = prev.isBullish ? (bar.close >= finalLower) : (bar.close > finalUpper)
        return SuperTrendState(finalUpper: finalUpper, finalLower: finalLower, prevClose: bar.close, isBullish: nextBullish)
    }

    private static func dcWindowBounds(window: CandleWindow, end: Int, period: Int) -> (high: Double, low: Double)? {
        var high = -Double.infinity
        var low = Double.infinity
        for idx in (end - period + 1)...end {
            guard let bar = sanitizedHLC(window[idx]) else { return nil }
            high = max(high, bar.high)
            low = min(low, bar.low)
        }
        return high.isFinite && low.isFinite ? (high, low) : nil
    }

    private static func accumulateVWAP(_ candle: KLineCandle, sumTPV: inout Double, sumVol: inout Double) -> Bool {
        guard let bar = sanitizedHLC(candle), candle.volume >= 0 else { return false }
        let tp = (bar.high + bar.low + bar.close) / 3.0
        let vol = Double(candle.volume)
        let contribution = tp * vol
        let nextTPV = sumTPV + contribution
        let nextVol = sumVol + vol
        guard tp.isFinite, vol.isFinite, contribution.isFinite, nextTPV.isFinite, nextVol.isFinite else {
            return false
        }
        sumTPV = nextTPV
        sumVol = nextVol
        return true
    }

    private static func vwapSessionDaily(window: CandleWindow) -> [Double?] {
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        var out = [Double?](repeating: nil, count: window.count)
        var currentDay: Date?
        var cumTPV = 0.0
        var cumVol = 0.0
        for i in 0..<window.count {
            let c = window[i]
            let dayStart = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(c.datetime)))
            if currentDay != dayStart {
                currentDay = dayStart
                cumTPV = 0.0
                cumVol = 0.0
            }
            guard accumulateVWAP(c, sumTPV: &cumTPV, sumVol: &cumVol) else { continue }
            guard cumVol > 1e-12 else { continue }
            let val = cumTPV / cumVol
            if val.isFinite { out[i] = val }
        }
        return out
    }

    private static func vwapRolling(window: CandleWindow, period: Int) -> [Double?] {
        let n = window.count
        var out = [Double?](repeating: nil, count: n)
        guard n > 0, period >= 1, period <= n else { return out }
        for i in (period - 1)..<n {
            let cur = window[i]
            guard sanitizedHLC(cur) != nil, cur.volume >= 0 else { continue }
            var sumTPV = 0.0
            var sumVol = 0.0
            var currentFailed = false
            for idx in (i - period + 1)...i {
                let ok = accumulateVWAP(window[idx], sumTPV: &sumTPV, sumVol: &sumVol)
                if !ok && idx == i {
                    currentFailed = true
                    break
                }
            }
            guard !currentFailed, sumVol > 1e-12 else { continue }
            let val = sumTPV / sumVol
            if val.isFinite { out[i] = val }
        }
        return out
    }
}
