import Foundation

extension IndicatorCalculator {

    public static func vol(
        _ candles: ArraySlice<KLineCandle>,
        params: VOLParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> VOLIndicatorSeries {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let volumes: [Double?] = (0..<window.count).map { idx in
            let v = window[idx].volume
            return v >= 0 ? Double(v) : nil
        }
        let maLines = params.normalized().maLines.filter(\.isEnabled).map { line in
            MAIndicatorSeries(config: line, values: smaValues(volumes, period: line.period))
        }
        return VOLIndicatorSeries(volumes: volumes, maLines: maLines)
    }

    public static func macd(
        _ candles: ArraySlice<KLineCandle>,
        params: MACDParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> MACDIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        let emaFast = emaValues(closes, period: norm.fast)
        let emaSlow = emaValues(closes, period: norm.slow)

        let n = window.count
        var dif = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            if let f = emaFast[i], let s = emaSlow[i], f.isFinite, s.isFinite {
                let d = f - s
                if d.isFinite { dif[i] = d }
            }
        }
        let dea = emaValues(dif, period: norm.signal)
        var bar = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            if let d = dif[i], let e = dea[i], d.isFinite, e.isFinite {
                let b = (d - e) * 2.0
                if b.isFinite { bar[i] = b }
            }
        }
        return MACDIndicatorSeries(
            fast: norm.fast,
            slow: norm.slow,
            signal: norm.signal,
            dif: dif,
            dea: dea,
            bar: bar
        )
    }

    public static func kdj(
        _ candles: ArraySlice<KLineCandle>,
        params: KDJParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> KDJIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var kOut = [Double?](repeating: nil, count: n)
        var dOut = [Double?](repeating: nil, count: n)
        var jOut = [Double?](repeating: nil, count: n)
        guard n > 0, n >= norm.period else {
            return KDJIndicatorSeries(period: norm.period, kSmooth: norm.kSmooth, dSmooth: norm.dSmooth, k: kOut, d: dOut, j: jOut)
        }

        var prevK = 50.0
        var prevD = 50.0
        let kAlpha = 1.0 / Double(norm.kSmooth)
        let dAlpha = 1.0 / Double(norm.dSmooth)

        for i in (norm.period - 1)..<n {
            guard let rsv = computeRSV(window: window, end: i, period: norm.period) else { continue }
            let nextK = (1.0 - kAlpha) * prevK + kAlpha * rsv
            let nextD = (1.0 - dAlpha) * prevD + dAlpha * nextK
            let nextJ = 3.0 * nextK - 2.0 * nextD
            guard nextK.isFinite, nextD.isFinite, nextJ.isFinite else { continue }
            prevK = nextK
            prevD = nextD
            kOut[i] = nextK
            dOut[i] = nextD
            jOut[i] = nextJ
        }
        return KDJIndicatorSeries(period: norm.period, kSmooth: norm.kSmooth, dSmooth: norm.dSmooth, k: kOut, d: dOut, j: jOut)
    }

    public static func rsi(
        _ candles: ArraySlice<KLineCandle>,
        lines: [MovingAverageLineConfig],
        lastCandleOverride: KLineCandle? = nil
    ) -> [MAIndicatorSeries] {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        return lines.filter(\.isEnabled).map { line in
            let period = min(max(line.period, 1), 500)
            return MAIndicatorSeries(config: line, values: computeWilderRSIValues(closes, period: period))
        }
    }

    public static func wr(
        _ candles: ArraySlice<KLineCandle>,
        lines: [MovingAverageLineConfig],
        lastCandleOverride: KLineCandle? = nil
    ) -> [MAIndicatorSeries] {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        return lines.filter(\.isEnabled).map { line in
            let period = min(max(line.period, 1), 500)
            var values = [Double?](repeating: nil, count: n)
            if n >= period {
                for i in (period - 1)..<n {
                    guard let range = extremeRange(window: window, end: i, period: period) else { continue }
                    let span = range.high - range.low
                    let raw = span <= 1e-12 ? 50.0 : (range.high - range.close) / span * 100.0
                    if raw.isFinite {
                        values[i] = min(max(raw, 0.0), 100.0)
                    }
                }
            }
            return MAIndicatorSeries(config: line, values: values)
        }
    }

    public static func atr(
        _ candles: ArraySlice<KLineCandle>,
        params: ATRParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> ATRIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let values = computeWilderATRValues(window: window, period: norm.period)
        return ATRIndicatorSeries(period: norm.period, values: values)
    }

    static func computeWilderATRValues(
        _ candles: ArraySlice<KLineCandle>,
        period: Int,
        lastCandleOverride: KLineCandle? = nil
    ) -> [Double?] {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        return computeWilderATRValues(window: window, period: period)
    }

    static func computeWilderATRValues(window: CandleWindow, period: Int) -> [Double?] {
        let n = window.count
        var out = [Double?](repeating: nil, count: n)
        guard n > 0, period >= 1, n >= period else { return out }
        let trs = trueRanges(window: window)
        var prevATR: Double?
        var seed: [Double] = []
        for i in 0..<n {
            guard let tr = trs[i], tr.isFinite else { continue }
            if let prev = prevATR {
                let next = (prev * Double(period - 1) + tr) / Double(period)
                if next.isFinite {
                    prevATR = next
                    out[i] = max(0, next)
                }
            } else {
                seed.append(tr)
                if seed.count == period {
                    let mean = seed.reduce(0, +) / Double(period)
                    if mean.isFinite {
                        prevATR = mean
                        out[i] = max(0, mean)
                    }
                }
            }
        }
        return out
    }

    public static func obv(
        _ candles: ArraySlice<KLineCandle>,
        params: OBVParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> OBVIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var values = [Double?](repeating: nil, count: n)
        if n > 0 {
            var running = 0.0
            var prevClose: Double?
            for i in 0..<n {
                let c = window[i]
                guard c.close.isFinite, c.volume >= 0 else { continue }
                let vol = Double(c.volume)
                if let prev = prevClose {
                    if c.close > prev {
                        running += vol
                    } else if c.close < prev {
                        running -= vol
                    }
                } else {
                    running = vol
                }
                prevClose = c.close
                if running.isFinite { values[i] = running }
            }
        }
        let maValues = norm.maEnabled ? smaValues(values, period: norm.maPeriod) : nil
        return OBVIndicatorSeries(values: values, maValues: maValues, maPeriod: norm.maPeriod)
    }

    private static func extremeRange(
        window: CandleWindow,
        end: Int,
        period: Int
    ) -> (high: Double, low: Double, close: Double)? {
        let current = window[end]
        guard current.close.isFinite else { return nil }
        var high = -Double.infinity
        var low = Double.infinity
        for idx in (end - period + 1)...end {
            let item = window[idx]
            guard item.high.isFinite, item.low.isFinite else { return nil }
            high = max(high, item.high)
            low = min(low, item.low)
        }
        return high.isFinite && low.isFinite ? (high, low, current.close) : nil
    }

    private static func computeRSV(window: CandleWindow, end: Int, period: Int) -> Double? {
        guard let range = extremeRange(window: window, end: end, period: period) else { return nil }
        let span = range.high - range.low
        if span <= 1e-12 { return 50.0 }
        let raw = (range.close - range.low) / span * 100.0
        guard raw.isFinite else { return nil }
        return min(max(raw, 0.0), 100.0)
    }

    static func computeWilderRSIValues(_ closes: [Double?], period: Int) -> [Double?] {
        let n = closes.count
        var out = [Double?](repeating: nil, count: n)
        guard period >= 1, n > period else { return out }
        var avgGain: Double?
        var avgLoss: Double?
        var seedGains: [Double] = []
        var seedLosses: [Double] = []
        var prevValidClose = closes[0]

        for i in 1..<n {
            guard let cur = closes[i], cur.isFinite else { continue }
            guard let prev = prevValidClose, prev.isFinite else {
                prevValidClose = cur
                continue
            }
            let diff = cur - prev
            prevValidClose = cur
            let gain = max(0, diff)
            let loss = max(0, -diff)

            if let g = avgGain, let l = avgLoss {
                let nextG = (g * Double(period - 1) + gain) / Double(period)
                let nextL = (l * Double(period - 1) + loss) / Double(period)
                avgGain = nextG
                avgLoss = nextL
                out[i] = rsiFrom(avgGain: nextG, avgLoss: nextL)
            } else {
                seedGains.append(gain)
                seedLosses.append(loss)
                if seedGains.count == period {
                    let g = seedGains.reduce(0, +) / Double(period)
                    let l = seedLosses.reduce(0, +) / Double(period)
                    avgGain = g
                    avgLoss = l
                    out[i] = rsiFrom(avgGain: g, avgLoss: l)
                }
            }
        }
        return out
    }

    private static func rsiFrom(avgGain: Double, avgLoss: Double) -> Double {
        if avgGain <= 1e-12 && avgLoss <= 1e-12 { return 50.0 }
        if avgLoss <= 1e-12 { return 100.0 }
        let rs = avgGain / avgLoss
        return 100.0 - (100.0 / (1.0 + rs))
    }

    static func trueRanges(window: CandleWindow) -> [Double?] {
        let n = window.count
        var result = [Double?](repeating: nil, count: n)
        var prevClose: Double?
        for i in 0..<n {
            let c = window[i]
            guard c.high.isFinite, c.low.isFinite, c.close.isFinite else { continue }
            let hl = max(0, c.high - c.low)
            let tr: Double
            if let prev = prevClose {
                tr = max(hl, abs(c.high - prev), abs(c.low - prev))
            } else {
                tr = hl
            }
            prevClose = c.close
            if tr.isFinite { result[i] = tr }
        }
        return result
    }

    static func computeSubChart(
        _ type: SubChartIndicatorType,
        candles: ArraySlice<KLineCandle>,
        params: SubChartIndicatorParams,
        lastCandleOverride: KLineCandle?
    ) -> SubChartComputedSeries? {
        if let core = computeCoreSubChart(type, candles: candles, params: params, lastCandleOverride: lastCandleOverride) {
            return core
        }
        if let osc = computeOscillatorSubChart(type, candles: candles, params: params, lastCandleOverride: lastCandleOverride) {
            return osc
        }
        return computeEnergySubChart(type, candles: candles, params: params, lastCandleOverride: lastCandleOverride)
    }

    private static func computeCoreSubChart(
        _ type: SubChartIndicatorType,
        candles: ArraySlice<KLineCandle>,
        params: SubChartIndicatorParams,
        lastCandleOverride: KLineCandle?
    ) -> SubChartComputedSeries? {
        switch type {
        case .vol:  return .vol(vol(candles, params: params.vol, lastCandleOverride: lastCandleOverride))
        case .macd: return .macd(macd(candles, params: params.macd, lastCandleOverride: lastCandleOverride))
        case .kdj:  return .kdj(kdj(candles, params: params.kdj, lastCandleOverride: lastCandleOverride))
        case .rsi:  return .rsi(rsi(candles, lines: params.rsi.lines, lastCandleOverride: lastCandleOverride))
        case .wr:   return .wr(wr(candles, lines: params.wr.lines, lastCandleOverride: lastCandleOverride))
        case .atr:  return .atr(atr(candles, params: params.atr, lastCandleOverride: lastCandleOverride))
        case .obv:  return .obv(obv(candles, params: params.obv, lastCandleOverride: lastCandleOverride))
        default:    return nil
        }
    }

    private static func computeOscillatorSubChart(
        _ type: SubChartIndicatorType,
        candles: ArraySlice<KLineCandle>,
        params: SubChartIndicatorParams,
        lastCandleOverride: KLineCandle?
    ) -> SubChartComputedSeries? {
        switch type {
        case .cci:      return .cci(cci(candles, params: params.cci, lastCandleOverride: lastCandleOverride))
        case .dmi:      return .dmi(dmi(candles, params: params.dmi, lastCandleOverride: lastCandleOverride))
        case .bias:     return .bias(bias(candles, params: params.bias, lastCandleOverride: lastCandleOverride))
        case .dma:      return .dma(dma(candles, params: params.dma, lastCandleOverride: lastCandleOverride))
        case .trix:     return .trix(trix(candles, params: params.trix, lastCandleOverride: lastCandleOverride))
        case .mtm:      return .mtm(mtm(candles, params: params.mtm, lastCandleOverride: lastCandleOverride))
        case .roc:      return .roc(roc(candles, params: params.roc, lastCandleOverride: lastCandleOverride))
        case .stochRSI: return .stochRSI(stochRSI(candles, params: params.stochRSI, lastCandleOverride: lastCandleOverride))
        default:        return nil
        }
    }

    private static func computeEnergySubChart(
        _ type: SubChartIndicatorType,
        candles: ArraySlice<KLineCandle>,
        params: SubChartIndicatorParams,
        lastCandleOverride: KLineCandle?
    ) -> SubChartComputedSeries? {
        switch type {
        case .vr:   return .vr(vr(candles, params: params.vr, lastCandleOverride: lastCandleOverride))
        case .mfi:  return .mfi(mfi(candles, params: params.mfi, lastCandleOverride: lastCandleOverride))
        case .cmf:  return .cmf(cmf(candles, params: params.cmf, lastCandleOverride: lastCandleOverride))
        case .psy:  return .psy(psy(candles, params: params.psy, lastCandleOverride: lastCandleOverride))
        case .arbr: return .arbr(arbr(candles, params: params.arbr, lastCandleOverride: lastCandleOverride))
        case .cr:   return .cr(cr(candles, params: params.cr, lastCandleOverride: lastCandleOverride))
        case .emv:  return .emv(emv(candles, params: params.emv, lastCandleOverride: lastCandleOverride))
        default:    return nil
        }
    }
}
