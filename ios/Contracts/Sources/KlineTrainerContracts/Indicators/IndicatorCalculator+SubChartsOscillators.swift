import Foundation

/// CCI 顺势指标输出序列。
public struct CCIIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let values: [Double?]
    public let lineStyle: IndicatorLineStyle

    public init(period: Int, values: [Double?], lineStyle: IndicatorLineStyle) {
        self.period = period; self.values = values; self.lineStyle = lineStyle
    }
}

/// DMI 趋向指标四线输出序列。
public struct DMIIndicatorSeries: Equatable, Sendable {
    public let diPeriod: Int
    public let adxPeriod: Int
    public let pdi: [Double?]
    public let mdi: [Double?]
    public let adx: [Double?]
    public let adxr: [Double?]
    public let pdiStyle: IndicatorLineStyle
    public let mdiStyle: IndicatorLineStyle
    public let adxStyle: IndicatorLineStyle
    public let adxrStyle: IndicatorLineStyle

    public init(
        diPeriod: Int, adxPeriod: Int,
        pdi: [Double?], mdi: [Double?], adx: [Double?], adxr: [Double?],
        pdiStyle: IndicatorLineStyle, mdiStyle: IndicatorLineStyle,
        adxStyle: IndicatorLineStyle, adxrStyle: IndicatorLineStyle
    ) {
        self.diPeriod = diPeriod; self.adxPeriod = adxPeriod
        self.pdi = pdi; self.mdi = mdi; self.adx = adx; self.adxr = adxr
        self.pdiStyle = pdiStyle; self.mdiStyle = mdiStyle
        self.adxStyle = adxStyle; self.adxrStyle = adxrStyle
    }
}

/// BIAS 乖离率多线输出序列。
public struct BIASIndicatorSeries: Equatable, Sendable {
    public let lines: [MAIndicatorSeries]

    public init(lines: [MAIndicatorSeries]) {
        self.lines = lines
    }
}

/// DMA 平行线差输出序列。
public struct DMAIndicatorSeries: Equatable, Sendable {
    public let shortPeriod: Int
    public let longPeriod: Int
    public let signalPeriod: Int
    public let dif: [Double?]
    public let ama: [Double?]
    public let difStyle: IndicatorLineStyle
    public let amaStyle: IndicatorLineStyle

    public init(
        shortPeriod: Int, longPeriod: Int, signalPeriod: Int,
        dif: [Double?], ama: [Double?],
        difStyle: IndicatorLineStyle, amaStyle: IndicatorLineStyle
    ) {
        self.shortPeriod = shortPeriod; self.longPeriod = longPeriod; self.signalPeriod = signalPeriod
        self.dif = dif; self.ama = ama; self.difStyle = difStyle; self.amaStyle = amaStyle
    }
}

/// TRIX 三重指数平滑移动平均输出序列。
public struct TRIXIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let signalPeriod: Int
    public let trix: [Double?]
    public let trma: [Double?]
    public let trixStyle: IndicatorLineStyle
    public let trmaStyle: IndicatorLineStyle

    public init(
        period: Int, signalPeriod: Int, trix: [Double?], trma: [Double?],
        trixStyle: IndicatorLineStyle, trmaStyle: IndicatorLineStyle
    ) {
        self.period = period; self.signalPeriod = signalPeriod
        self.trix = trix; self.trma = trma; self.trixStyle = trixStyle; self.trmaStyle = trmaStyle
    }
}

/// MTM 动量输出序列。
public struct MTMIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let maPeriod: Int
    public let mtm: [Double?]
    public let ma: [Double?]
    public let mtmStyle: IndicatorLineStyle
    public let maStyle: IndicatorLineStyle

    public init(
        period: Int, maPeriod: Int, mtm: [Double?], ma: [Double?],
        mtmStyle: IndicatorLineStyle, maStyle: IndicatorLineStyle
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.mtm = mtm; self.ma = ma; self.mtmStyle = mtmStyle; self.maStyle = maStyle
    }
}

/// ROC 变动率输出序列。
public struct ROCIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let maPeriod: Int
    public let roc: [Double?]
    public let ma: [Double?]
    public let rocStyle: IndicatorLineStyle
    public let maStyle: IndicatorLineStyle

    public init(
        period: Int, maPeriod: Int, roc: [Double?], ma: [Double?],
        rocStyle: IndicatorLineStyle, maStyle: IndicatorLineStyle
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.roc = roc; self.ma = ma; self.rocStyle = rocStyle; self.maStyle = maStyle
    }
}

/// StochRSI 随机相对强弱输出序列。
public struct StochRSIIndicatorSeries: Equatable, Sendable {
    public let rsiPeriod: Int
    public let stochPeriod: Int
    public let kSmooth: Int
    public let dSmooth: Int
    public let k: [Double?]
    public let d: [Double?]
    public let kStyle: IndicatorLineStyle
    public let dStyle: IndicatorLineStyle

    public init(
        rsiPeriod: Int, stochPeriod: Int, kSmooth: Int, dSmooth: Int,
        k: [Double?], d: [Double?], kStyle: IndicatorLineStyle, dStyle: IndicatorLineStyle
    ) {
        self.rsiPeriod = rsiPeriod; self.stochPeriod = stochPeriod
        self.kSmooth = kSmooth; self.dSmooth = dSmooth
        self.k = k; self.d = d; self.kStyle = kStyle; self.dStyle = dStyle
    }
}

private struct DMISmoother {
    let diPeriod: Int
    let adxPeriod: Int
    var seedPlus: [Double] = []
    var seedMinus: [Double] = []
    var seedTR: [Double] = []
    var smPlus: Double?
    var smMinus: Double?
    var smTR: Double?
    var seedDX: [Double] = []
    var prevADX: Double?

    mutating func step(
        cur: (high: Double, low: Double, close: Double),
        prev: (high: Double, low: Double, close: Double)
    ) -> (pdi: Double, mdi: Double, adx: Double?) {
        let upMove = cur.high - prev.high
        let downMove = prev.low - cur.low
        let plusDM = (upMove > downMove && upMove > 0) ? upMove : 0.0
        let minusDM = (downMove > upMove && downMove > 0) ? downMove : 0.0
        let tr = max(cur.high - cur.low, abs(cur.high - prev.close), abs(cur.low - prev.close))

        let diPair = updateDI(plusDM: plusDM, minusDM: minusDM, tr: tr)
        guard let pdi = diPair.pdi, let mdi = diPair.mdi else {
            return (0, 0, nil)
        }
        let diSum = pdi + mdi
        let dx = diSum <= 1e-12 ? 0.0 : 100.0 * abs(pdi - mdi) / diSum
        let adxVal = updateADX(dx: dx)
        return (pdi, mdi, adxVal)
    }

    private mutating func updateDI(plusDM: Double, minusDM: Double, tr: Double) -> (pdi: Double?, mdi: Double?) {
        if let p = smPlus, let m = smMinus, let t = smTR {
            let weight = Double(diPeriod - 1)
            let invN = 1.0 / Double(diPeriod)
            smPlus = (p * weight + plusDM) * invN
            smMinus = (m * weight + minusDM) * invN
            smTR = (t * weight + tr) * invN
        } else {
            seedPlus.append(plusDM)
            seedMinus.append(minusDM)
            seedTR.append(tr)
            if seedTR.count == diPeriod {
                let invN = 1.0 / Double(diPeriod)
                smPlus = seedPlus.reduce(0, +) * invN
                smMinus = seedMinus.reduce(0, +) * invN
                smTR = seedTR.reduce(0, +) * invN
            }
        }
        guard let curPlus = smPlus, let curMinus = smMinus, let curTR = smTR else { return (nil, nil) }
        let pdi = curTR <= 1e-12 ? 0.0 : 100.0 * curPlus / curTR
        let mdi = curTR <= 1e-12 ? 0.0 : 100.0 * curMinus / curTR
        return (pdi, mdi)
    }

    private mutating func updateADX(dx: Double) -> Double? {
        if let prev = prevADX {
            let next = (prev * Double(adxPeriod - 1) + dx) / Double(adxPeriod)
            prevADX = next
            return next
        }
        seedDX.append(dx)
        if seedDX.count == adxPeriod {
            let mean = seedDX.reduce(0, +) / Double(adxPeriod)
            prevADX = mean
            return mean
        }
        return nil
    }
}

extension IndicatorCalculator {

    static func sanitizedSubHLC(_ candle: KLineCandle) -> (high: Double, low: Double, close: Double)? {
        guard candle.high.isFinite, candle.low.isFinite, candle.close.isFinite else { return nil }
        return (max(candle.high, candle.low), min(candle.high, candle.low), candle.close)
    }

    public static func cci(
        _ candles: ArraySlice<KLineCandle>,
        params: CCIParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> CCIIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var out = [Double?](repeating: nil, count: n)
        let tp: [Double?] = (0..<n).map { i in
            guard let bar = sanitizedSubHLC(window[i]) else { return nil }
            let val = (bar.high + bar.low + bar.close) / 3.0
            return val.isFinite ? val : nil
        }
        let ma = computeSMA(overOptional: tp, period: norm.period)
        guard n >= norm.period else {
            return CCIIndicatorSeries(period: norm.period, values: out, lineStyle: norm.lineStyle)
        }
        for i in (norm.period - 1)..<n {
            guard let curTP = tp[i], let curMA = ma[i],
                  let slice = finiteWindow(tp, end: i, period: norm.period) else { continue }
            let md = slice.reduce(0.0) { $0 + abs($1 - curMA) } / Double(norm.period)
            if md <= 1e-12 {
                out[i] = 0.0
                continue
            }
            let val = (curTP - curMA) / (0.015 * md)
            if val.isFinite { out[i] = val }
        }
        return CCIIndicatorSeries(period: norm.period, values: out, lineStyle: norm.lineStyle)
    }

    public static func dmi(
        _ candles: ArraySlice<KLineCandle>,
        params: DMIParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> DMIIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var pdi = [Double?](repeating: nil, count: n)
        var mdi = [Double?](repeating: nil, count: n)
        var adx = [Double?](repeating: nil, count: n)
        var adxr = [Double?](repeating: nil, count: n)
        var smoother = DMISmoother(diPeriod: norm.diPeriod, adxPeriod: norm.adxPeriod)
        var prevBar: (high: Double, low: Double, close: Double)?

        for i in 0..<n {
            guard let bar = sanitizedSubHLC(window[i]) else {
                prevBar = nil
                continue
            }
            guard let prev = prevBar else {
                prevBar = bar
                continue
            }
            prevBar = bar
            let res = smoother.step(cur: bar, prev: prev)
            guard smoother.smTR != nil else { continue }
            if res.pdi.isFinite { pdi[i] = res.pdi }
            if res.mdi.isFinite { mdi[i] = res.mdi }
            guard let curADX = res.adx, curADX.isFinite else { continue }
            adx[i] = curADX
            if i >= norm.adxPeriod, let pastADX = adx[i - norm.adxPeriod], pastADX.isFinite {
                adxr[i] = (curADX + pastADX) * 0.5
            }
        }
        return DMIIndicatorSeries(
            diPeriod: norm.diPeriod, adxPeriod: norm.adxPeriod,
            pdi: pdi, mdi: mdi, adx: adx, adxr: adxr,
            pdiStyle: norm.pdiStyle, mdiStyle: norm.mdiStyle,
            adxStyle: norm.adxStyle, adxrStyle: norm.adxrStyle
        )
    }

    public static func bias(
        _ candles: ArraySlice<KLineCandle>,
        params: BIASParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> BIASIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        let series = norm.lines.filter(\.isEnabled).map { line in
            let sma = computeSMA(overOptional: closes, period: line.period)
            let values: [Double?] = (0..<window.count).map { i in
                guard let c = closes[i], let m = sma[i], c.isFinite, m.isFinite, m > 1e-12 else { return nil }
                let val = (c - m) / m * 100.0
                return val.isFinite ? val : nil
            }
            return MAIndicatorSeries(config: line, values: values)
        }
        return BIASIndicatorSeries(lines: series)
    }

    public static func dma(
        _ candles: ArraySlice<KLineCandle>,
        params: DMAParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> DMAIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        let shortSMA = computeSMA(overOptional: closes, period: norm.shortPeriod)
        let longSMA = computeSMA(overOptional: closes, period: norm.longPeriod)
        let dif: [Double?] = (0..<window.count).map { i in
            guard let s = shortSMA[i], let l = longSMA[i], s.isFinite, l.isFinite else { return nil }
            let diff = s - l
            return diff.isFinite ? diff : nil
        }
        let ama = computeSMA(overOptional: dif, period: norm.signalPeriod)
        return DMAIndicatorSeries(
            shortPeriod: norm.shortPeriod, longPeriod: norm.longPeriod, signalPeriod: norm.signalPeriod,
            dif: dif, ama: ama, difStyle: norm.difStyle, amaStyle: norm.amaStyle
        )
    }

    public static func trix(
        _ candles: ArraySlice<KLineCandle>,
        params: TRIXParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> TRIXIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        let ema1 = computeEMAFull(closes, period: norm.period)
        let ema2 = computeEMAFull(ema1, period: norm.period)
        let tr = computeEMAFull(ema2, period: norm.period)
        var trix = [Double?](repeating: nil, count: window.count)
        if window.count > 1 {
            for i in 1..<window.count {
                guard let prev = tr[i - 1], let cur = tr[i],
                      prev.isFinite, cur.isFinite, abs(prev) > 1e-12 else { continue }
                let val = (cur - prev) / prev * 100.0
                if val.isFinite { trix[i] = val }
            }
        }
        let trma = computeSMA(overOptional: trix, period: norm.signalPeriod)
        return TRIXIndicatorSeries(
            period: norm.period, signalPeriod: norm.signalPeriod,
            trix: trix, trma: trma, trixStyle: norm.trixStyle, trmaStyle: norm.trmaStyle
        )
    }

    public static func mtm(
        _ candles: ArraySlice<KLineCandle>,
        params: MTMParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> MTMIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        var mtm = [Double?](repeating: nil, count: window.count)
        if window.count > norm.period {
            for i in norm.period..<window.count {
                guard let cur = closes[i], let prev = closes[i - norm.period],
                      cur.isFinite, prev.isFinite else { continue }
                let val = cur - prev
                if val.isFinite { mtm[i] = val }
            }
        }
        let ma = computeSMA(overOptional: mtm, period: norm.maPeriod)
        return MTMIndicatorSeries(
            period: norm.period, maPeriod: norm.maPeriod,
            mtm: mtm, ma: ma, mtmStyle: norm.mtmStyle, maStyle: norm.maStyle
        )
    }

    public static func roc(
        _ candles: ArraySlice<KLineCandle>,
        params: ROCParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> ROCIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        var roc = [Double?](repeating: nil, count: window.count)
        if window.count > norm.period {
            for i in norm.period..<window.count {
                guard let cur = closes[i], let prev = closes[i - norm.period],
                      cur.isFinite, prev.isFinite, abs(prev) > 1e-12 else { continue }
                let val = (cur - prev) / prev * 100.0
                if val.isFinite { roc[i] = val }
            }
        }
        let ma = computeSMA(overOptional: roc, period: norm.maPeriod)
        return ROCIndicatorSeries(
            period: norm.period, maPeriod: norm.maPeriod,
            roc: roc, ma: ma, rocStyle: norm.rocStyle, maStyle: norm.maStyle
        )
    }

    public static func stochRSI(
        _ candles: ArraySlice<KLineCandle>,
        params: StochRSIParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> StochRSIIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let rsiVals = computeWilderRSIValues(window.closes(), period: norm.rsiPeriod)
        let rawK: [Double?] = (0..<window.count).map { i in
            guard let cur = rsiVals[i], cur.isFinite,
                  let slice = finiteWindow(rsiVals, end: i, period: norm.stochPeriod),
                  let minRSI = slice.min(), let maxRSI = slice.max() else { return nil }
            let span = maxRSI - minRSI
            if span <= 1e-12 { return 50.0 }
            let raw = (cur - minRSI) / span * 100.0
            return raw.isFinite ? min(max(raw, 0.0), 100.0) : nil
        }
        let k = computeSMA(overOptional: rawK, period: norm.kSmooth)
        let d = computeSMA(overOptional: k, period: norm.dSmooth)
        return StochRSIIndicatorSeries(
            rsiPeriod: norm.rsiPeriod, stochPeriod: norm.stochPeriod,
            kSmooth: norm.kSmooth, dSmooth: norm.dSmooth,
            k: k, d: d, kStyle: norm.kStyle, dStyle: norm.dStyle
        )
    }
}
