import Foundation

/// VR 成交量比率输出序列。
public struct VRIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let maPeriod: Int
    public let vr: [Double?]
    public let ma: [Double?]
    public let vrStyle: IndicatorLineStyle
    public let maStyle: IndicatorLineStyle

    public init(
        period: Int, maPeriod: Int, vr: [Double?], ma: [Double?],
        vrStyle: IndicatorLineStyle, maStyle: IndicatorLineStyle
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.vr = vr; self.ma = ma; self.vrStyle = vrStyle; self.maStyle = maStyle
    }
}

/// MFI 资金流量指标输出序列。
public struct MFIIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let values: [Double?]
    public let lineStyle: IndicatorLineStyle

    public init(period: Int, values: [Double?], lineStyle: IndicatorLineStyle) {
        self.period = period; self.values = values; self.lineStyle = lineStyle
    }
}

/// CMF 蔡金资金流量输出序列。
public struct CMFIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let values: [Double?]
    public let lineStyle: IndicatorLineStyle

    public init(period: Int, values: [Double?], lineStyle: IndicatorLineStyle) {
        self.period = period; self.values = values; self.lineStyle = lineStyle
    }
}

/// PSY 心理线输出序列。
public struct PSYIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let maPeriod: Int
    public let psy: [Double?]
    public let ma: [Double?]
    public let psyStyle: IndicatorLineStyle
    public let maStyle: IndicatorLineStyle

    public init(
        period: Int, maPeriod: Int, psy: [Double?], ma: [Double?],
        psyStyle: IndicatorLineStyle, maStyle: IndicatorLineStyle
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.psy = psy; self.ma = ma; self.psyStyle = psyStyle; self.maStyle = maStyle
    }
}

/// ARBR 人气意愿双线输出序列。
public struct ARBRIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let ar: [Double?]
    public let br: [Double?]
    public let arStyle: IndicatorLineStyle
    public let brStyle: IndicatorLineStyle

    public init(
        period: Int, ar: [Double?], br: [Double?],
        arStyle: IndicatorLineStyle, brStyle: IndicatorLineStyle
    ) {
        self.period = period; self.ar = ar; self.br = br
        self.arStyle = arStyle; self.brStyle = brStyle
    }
}

/// CR 能量指标及三条因果均线输出序列。
public struct CRIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let ma1Period: Int
    public let ma2Period: Int
    public let ma3Period: Int
    public let cr: [Double?]
    public let ma1: [Double?]
    public let ma2: [Double?]
    public let ma3: [Double?]
    public let crStyle: IndicatorLineStyle
    public let ma1Style: IndicatorLineStyle
    public let ma2Style: IndicatorLineStyle
    public let ma3Style: IndicatorLineStyle

    public init(
        period: Int, ma1Period: Int, ma2Period: Int, ma3Period: Int,
        cr: [Double?], ma1: [Double?], ma2: [Double?], ma3: [Double?],
        crStyle: IndicatorLineStyle, ma1Style: IndicatorLineStyle,
        ma2Style: IndicatorLineStyle, ma3Style: IndicatorLineStyle
    ) {
        self.period = period; self.ma1Period = ma1Period; self.ma2Period = ma2Period; self.ma3Period = ma3Period
        self.cr = cr; self.ma1 = ma1; self.ma2 = ma2; self.ma3 = ma3
        self.crStyle = crStyle; self.ma1Style = ma1Style; self.ma2Style = ma2Style; self.ma3Style = ma3Style
    }
}

/// EMV 简易波动指标输出序列。
public struct EMVIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let maPeriod: Int
    public let emv: [Double?]
    public let ma: [Double?]
    public let emvStyle: IndicatorLineStyle
    public let maStyle: IndicatorLineStyle

    public init(
        period: Int, maPeriod: Int, emv: [Double?], ma: [Double?],
        emvStyle: IndicatorLineStyle, maStyle: IndicatorLineStyle
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.emv = emv; self.ma = ma; self.emvStyle = emvStyle; self.maStyle = maStyle
    }
}

extension IndicatorCalculator {

    public static func vr(
        _ candles: ArraySlice<KLineCandle>,
        params: VRParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> VRIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        let vols = vrDirectionalVolumes(window: window)
        var vr = [Double?](repeating: nil, count: n)
        if n > norm.period {
            for i in norm.period..<n {
                guard let aSlice = finiteWindow(vols.avs, end: i, period: norm.period),
                      let bSlice = finiteWindow(vols.bvs, end: i, period: norm.period),
                      let cSlice = finiteWindow(vols.cvs, end: i, period: norm.period) else { continue }
                let a = aSlice.reduce(0, +)
                let b = bSlice.reduce(0, +)
                let c = cSlice.reduce(0, +)
                guard a + b + c > 1e-12 else { continue }
                let denom = b + 0.5 * c
                if denom <= 1e-12 { vr[i] = 400.0; continue }
                let val = (a + 0.5 * c) / denom * 100.0
                if val.isFinite { vr[i] = val }
            }
        }
        let ma = computeSMA(overOptional: vr, period: norm.maPeriod)
        return VRIndicatorSeries(
            period: norm.period, maPeriod: norm.maPeriod,
            vr: vr, ma: ma, vrStyle: norm.vrStyle, maStyle: norm.maStyle
        )
    }

    public static func mfi(
        _ candles: ArraySlice<KLineCandle>,
        params: MFIParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> MFIIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        let flows = mfiDirectionalFlows(window: window)
        var out = [Double?](repeating: nil, count: n)
        if n > norm.period {
            for i in norm.period..<n {
                guard let pSlice = finiteWindow(flows.pos, end: i, period: norm.period),
                      let nSlice = finiteWindow(flows.neg, end: i, period: norm.period) else { continue }
                let pos = pSlice.reduce(0, +)
                let neg = nSlice.reduce(0, +)
                if pos + neg <= 1e-12 { out[i] = 50.0; continue }
                if neg <= 1e-12 { out[i] = 100.0; continue }
                let val = 100.0 - 100.0 / (1.0 + pos / neg)
                if val.isFinite { out[i] = min(max(val, 0.0), 100.0) }
            }
        }
        return MFIIndicatorSeries(period: norm.period, values: out, lineStyle: norm.lineStyle)
    }

    public static func cmf(
        _ candles: ArraySlice<KLineCandle>,
        params: CMFParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> CMFIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        let flow = cmfMoneyFlowVolumes(window: window)
        var out = [Double?](repeating: nil, count: n)
        if n >= norm.period {
            for i in (norm.period - 1)..<n {
                guard let mSlice = finiteWindow(flow.mfv, end: i, period: norm.period),
                      let vSlice = finiteWindow(flow.vols, end: i, period: norm.period) else { continue }
                let sumVol = vSlice.reduce(0, +)
                guard sumVol > 1e-12 else { continue }
                let val = mSlice.reduce(0, +) / sumVol
                if val.isFinite { out[i] = min(max(val, -1.0), 1.0) }
            }
        }
        return CMFIndicatorSeries(period: norm.period, values: out, lineStyle: norm.lineStyle)
    }

    private static func vrDirectionalVolumes(window: CandleWindow) -> (avs: [Double?], bvs: [Double?], cvs: [Double?]) {
        let n = window.count
        var avs = [Double?](repeating: nil, count: n)
        var bvs = [Double?](repeating: nil, count: n)
        var cvs = [Double?](repeating: nil, count: n)
        guard n > 1 else { return (avs, bvs, cvs) }
        for i in 1..<n {
            let cur = window[i]
            let prev = window[i - 1]
            guard cur.close.isFinite, prev.close.isFinite, cur.volume >= 0 else { continue }
            let vol = Double(cur.volume)
            avs[i] = cur.close > prev.close ? vol : 0.0
            bvs[i] = cur.close < prev.close ? vol : 0.0
            cvs[i] = cur.close == prev.close ? vol : 0.0
        }
        return (avs, bvs, cvs)
    }

    private static func mfiDirectionalFlows(window: CandleWindow) -> (pos: [Double?], neg: [Double?]) {
        let n = window.count
        var posMF = [Double?](repeating: nil, count: n)
        var negMF = [Double?](repeating: nil, count: n)
        guard n > 1 else { return (posMF, negMF) }
        for i in 1..<n {
            let curCandle = window[i]
            guard curCandle.volume >= 0,
                  let cur = sanitizedSubHLC(curCandle),
                  let prev = sanitizedSubHLC(window[i - 1]) else { continue }
            let curTP = (cur.high + cur.low + cur.close) / 3.0
            let prevTP = (prev.high + prev.low + prev.close) / 3.0
            let mf = curTP * Double(curCandle.volume)
            guard mf.isFinite else { continue }
            posMF[i] = curTP > prevTP ? mf : 0.0
            negMF[i] = curTP < prevTP ? mf : 0.0
        }
        return (posMF, negMF)
    }

    private static func cmfMoneyFlowVolumes(window: CandleWindow) -> (mfv: [Double?], vols: [Double?]) {
        let n = window.count
        var mfv = [Double?](repeating: nil, count: n)
        var vols = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            let cur = window[i]
            guard cur.volume >= 0, let bar = sanitizedSubHLC(cur) else { continue }
            let span = bar.high - bar.low
            let mfm = span <= 1e-12 ? 0.0 : ((bar.close - bar.low) - (bar.high - bar.close)) / span
            let vol = Double(cur.volume)
            if mfm.isFinite {
                mfv[i] = mfm * vol
                vols[i] = vol
            }
        }
        return (mfv, vols)
    }

    public static func psy(
        _ candles: ArraySlice<KLineCandle>,
        params: PSYParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> PSYIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let closes = window.closes()
        let n = window.count
        var upFlags = [Double?](repeating: nil, count: n)
        if n > 1 {
            for i in 1..<n {
                guard let cur = closes[i], let prev = closes[i - 1], cur.isFinite, prev.isFinite else { continue }
                upFlags[i] = cur > prev ? 1.0 : 0.0
            }
        }
        var psy = [Double?](repeating: nil, count: n)
        if n > norm.period {
            for i in norm.period..<n {
                guard let slice = finiteWindow(upFlags, end: i, period: norm.period) else { continue }
                let raw = slice.reduce(0, +) / Double(norm.period) * 100.0
                if raw.isFinite { psy[i] = min(max(raw, 0.0), 100.0) }
            }
        }
        let ma = computeSMA(overOptional: psy, period: norm.maPeriod)
        return PSYIndicatorSeries(
            period: norm.period, maPeriod: norm.maPeriod,
            psy: psy, ma: ma, psyStyle: norm.psyStyle, maStyle: norm.maStyle
        )
    }

    public static func arbr(
        _ candles: ArraySlice<KLineCandle>,
        params: ARBRParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> ARBRIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var arNum = [Double?](repeating: nil, count: n)
        var arDen = [Double?](repeating: nil, count: n)
        var brNum = [Double?](repeating: nil, count: n)
        var brDen = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            let cur = window[i]
            if cur.open.isFinite, let bar = sanitizedSubHLC(cur) {
                arNum[i] = bar.high - cur.open
                arDen[i] = cur.open - bar.low
            }
            if i >= 1, let bar = sanitizedSubHLC(cur), window[i - 1].close.isFinite {
                let prevC = window[i - 1].close
                brNum[i] = max(0.0, bar.high - prevC)
                brDen[i] = max(0.0, prevC - bar.low)
            }
        }
        let ar = ratioWindowSeries(num: arNum, den: arDen, period: norm.period, start: norm.period - 1)
        let br = ratioWindowSeries(num: brNum, den: brDen, period: norm.period, start: norm.period)
        return ARBRIndicatorSeries(
            period: norm.period, ar: ar, br: br,
            arStyle: norm.arStyle, brStyle: norm.brStyle
        )
    }

    public static func cr(
        _ candles: ArraySlice<KLineCandle>,
        params: CRParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> CRIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var p1 = [Double?](repeating: nil, count: n)
        var p2 = [Double?](repeating: nil, count: n)
        if n > 1 {
            for i in 1..<n {
                guard let cur = sanitizedSubHLC(window[i]), let prev = sanitizedSubHLC(window[i - 1]) else { continue }
                let midPrev = (prev.high + prev.low) * 0.5
                p1[i] = max(0.0, cur.high - midPrev)
                p2[i] = max(0.0, midPrev - cur.low)
            }
        }
        let cr = ratioWindowSeries(num: p1, den: p2, period: norm.period, start: norm.period)
        return CRIndicatorSeries(
            period: norm.period,
            ma1Period: norm.ma1Period, ma2Period: norm.ma2Period, ma3Period: norm.ma3Period,
            cr: cr,
            ma1: computeSMA(overOptional: cr, period: norm.ma1Period),
            ma2: computeSMA(overOptional: cr, period: norm.ma2Period),
            ma3: computeSMA(overOptional: cr, period: norm.ma3Period),
            crStyle: norm.crStyle,
            ma1Style: norm.ma1Style, ma2Style: norm.ma2Style, ma3Style: norm.ma3Style
        )
    }

    public static func emv(
        _ candles: ArraySlice<KLineCandle>,
        params: EMVParams,
        lastCandleOverride: KLineCandle? = nil
    ) -> EMVIndicatorSeries {
        let norm = params.normalized()
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var rawEMV = [Double?](repeating: nil, count: n)
        if n > 1 {
            for i in 1..<n {
                let curCandle = window[i]
                guard curCandle.volume > 0,
                      let cur = sanitizedSubHLC(curCandle),
                      let prev = sanitizedSubHLC(window[i - 1]) else { continue }
                let span = cur.high - cur.low
                guard span > 1e-12 else { continue }
                let midMove = ((cur.high + cur.low) * 0.5) - ((prev.high + prev.low) * 0.5)
                let boxRatio = (Double(curCandle.volume) / 10_000.0) / max(span, 1e-9)
                guard boxRatio > 0 else { continue }
                let raw = midMove / boxRatio
                if raw.isFinite { rawEMV[i] = raw }
            }
        }
        let emv = computeSMA(overOptional: rawEMV, period: norm.period)
        let ma = computeSMA(overOptional: emv, period: norm.maPeriod)
        return EMVIndicatorSeries(
            period: norm.period, maPeriod: norm.maPeriod,
            emv: emv, ma: ma, emvStyle: norm.emvStyle, maStyle: norm.maStyle
        )
    }

    private static func ratioWindowSeries(num: [Double?], den: [Double?], period: Int, start: Int) -> [Double?] {
        let n = num.count
        var out = [Double?](repeating: nil, count: n)
        guard start >= period - 1, start < n else { return out }
        for i in start..<n {
            guard let nSlice = finiteWindow(num, end: i, period: period),
                  let dSlice = finiteWindow(den, end: i, period: period) else { continue }
            let denSum = dSlice.reduce(0, +)
            guard denSum > 1e-12 else { continue }
            let val = nSlice.reduce(0, +) / denSum * 100.0
            if val.isFinite { out[i] = val }
        }
        return out
    }
}
