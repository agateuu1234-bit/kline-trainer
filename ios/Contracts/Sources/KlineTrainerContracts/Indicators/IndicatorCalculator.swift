import Foundation

/// 单条均线或振荡线（MA / EMA / VOL-MA / RSI / WR）序列输出。
public struct MAIndicatorSeries: Equatable, Sendable {
    public let config: MovingAverageLineConfig
    public let values: [Double?]

    public init(config: MovingAverageLineConfig, values: [Double?]) {
        self.config = config
        self.values = values
    }
}

/// 布林带三轨输出。
public struct BOLLIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let multiplier: Double
    public let upper: [Double?]
    public let mid: [Double?]
    public let lower: [Double?]

    public init(period: Int, multiplier: Double, upper: [Double?], mid: [Double?], lower: [Double?]) {
        self.period = period
        self.multiplier = multiplier
        self.upper = upper
        self.mid = mid
        self.lower = lower
    }
}

/// 带样式单线序列（BBI / VWAP 等主图单曲线输出）。
public struct StyledValueSeries: Equatable, Sendable {
    public let values: [Double?]
    public let lineStyle: IndicatorLineStyle

    public init(values: [Double?], lineStyle: IndicatorLineStyle) {
        self.values = values
        self.lineStyle = lineStyle
    }
}

/// 带样式三轨通道序列（KC / DC / ENV 等主图通道输出）。
public struct StyledBandSeries: Equatable, Sendable {
    public let upper: [Double?]
    public let mid: [Double?]
    public let lower: [Double?]
    public let upperStyle: IndicatorLineStyle
    public let midStyle: IndicatorLineStyle
    public let lowerStyle: IndicatorLineStyle

    public init(
        upper: [Double?], mid: [Double?], lower: [Double?],
        upperStyle: IndicatorLineStyle, midStyle: IndicatorLineStyle, lowerStyle: IndicatorLineStyle
    ) {
        self.upper = upper; self.mid = mid; self.lower = lower
        self.upperStyle = upperStyle; self.midStyle = midStyle; self.lowerStyle = lowerStyle
    }
}

/// SAR 单根离散转向点数据。
public struct SARPoint: Equatable, Sendable {
    public let value: Double?
    public let isBullish: Bool

    public init(value: Double?, isBullish: Bool) {
        self.value = value
        self.isBullish = isBullish
    }
}

/// SAR 抛物线转向输出序列（渲染为离散圆点）。
public struct SARIndicatorSeries: Equatable, Sendable {
    public let afStep: Double
    public let afMax: Double
    public let pointStyle: IndicatorPointStyle
    public let points: [SARPoint]

    public var values: [Double?] { points.map(\.value) }

    public init(afStep: Double, afMax: Double, pointStyle: IndicatorPointStyle, points: [SARPoint]) {
        self.afStep = afStep; self.afMax = afMax; self.pointStyle = pointStyle; self.points = points
    }
}

/// SuperTrend 超级趋势输出序列（按多空方向分段着色）。
public struct SuperTrendIndicatorSeries: Equatable, Sendable {
    public let atrPeriod: Int
    public let multiplier: Double
    public let values: [Double?]
    public let isBullish: [Bool]
    public let upStyle: IndicatorLineStyle
    public let downStyle: IndicatorLineStyle

    public init(
        atrPeriod: Int, multiplier: Double, values: [Double?], isBullish: [Bool],
        upStyle: IndicatorLineStyle, downStyle: IndicatorLineStyle
    ) {
        self.atrPeriod = atrPeriod; self.multiplier = multiplier; self.values = values
        self.isBullish = isBullish; self.upStyle = upStyle; self.downStyle = downStyle
    }
}

/// 成交量与均量线输出。
public struct VOLIndicatorSeries: Equatable, Sendable {
    public let volumes: [Double?]
    public let maLines: [MAIndicatorSeries]

    public init(volumes: [Double?], maLines: [MAIndicatorSeries]) {
        self.volumes = volumes
        self.maLines = maLines
    }
}

/// MACD 三输出序列。
public struct MACDIndicatorSeries: Equatable, Sendable {
    public let fast: Int
    public let slow: Int
    public let signal: Int
    public let dif: [Double?]
    public let dea: [Double?]
    public let bar: [Double?]

    public init(fast: Int, slow: Int, signal: Int, dif: [Double?], dea: [Double?], bar: [Double?]) {
        self.fast = fast
        self.slow = slow
        self.signal = signal
        self.dif = dif
        self.dea = dea
        self.bar = bar
    }
}

/// KDJ 三输出序列。
public struct KDJIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let kSmooth: Int
    public let dSmooth: Int
    public let k: [Double?]
    public let d: [Double?]
    public let j: [Double?]

    public init(period: Int, kSmooth: Int, dSmooth: Int, k: [Double?], d: [Double?], j: [Double?]) {
        self.period = period
        self.kSmooth = kSmooth
        self.dSmooth = dSmooth
        self.k = k
        self.d = d
        self.j = j
    }
}

/// ATR 输出序列。
public struct ATRIndicatorSeries: Equatable, Sendable {
    public let period: Int
    public let values: [Double?]

    public init(period: Int, values: [Double?]) {
        self.period = period
        self.values = values
    }
}

/// OBV 与可选 OBV 均线输出序列。
public struct OBVIndicatorSeries: Equatable, Sendable {
    public let values: [Double?]
    public let maValues: [Double?]?
    public let maPeriod: Int

    public init(values: [Double?], maValues: [Double?]?, maPeriod: Int) {
        self.values = values
        self.maValues = maValues
        self.maPeriod = maPeriod
    }
}

/// 激活副图计算结果统一封装。
public enum SubChartComputedSeries: Equatable, Sendable {
    case vol(VOLIndicatorSeries)
    case macd(MACDIndicatorSeries)
    case kdj(KDJIndicatorSeries)
    case rsi([MAIndicatorSeries])
    case wr([MAIndicatorSeries])
    case atr(ATRIndicatorSeries)
    case obv(OBVIndicatorSeries)
}

/// 单个面板全量激活指标快照（长度与输入序列一致）。
public struct PanelIndicatorSnapshot: Equatable, Sendable {
    public let mainMA: [MAIndicatorSeries]
    public let mainEMA: [MAIndicatorSeries]
    public let boll: BOLLIndicatorSeries?
    public let mainWMA: [MAIndicatorSeries]
    public let mainTEMA: [MAIndicatorSeries]
    public let mainHMA: [MAIndicatorSeries]
    public let bbi: StyledValueSeries?
    public let sar: SARIndicatorSeries?
    public let superTrend: SuperTrendIndicatorSeries?
    public let kc: StyledBandSeries?
    public let dc: StyledBandSeries?
    public let env: StyledBandSeries?
    public let vwap: StyledValueSeries?
    public let subChart1: SubChartComputedSeries?
    public let subChart2: SubChartComputedSeries?

    public static let empty = PanelIndicatorSnapshot(
        mainMA: [],
        mainEMA: [],
        boll: nil,
        subChart1: nil,
        subChart2: nil
    )

    public init(
        mainMA: [MAIndicatorSeries],
        mainEMA: [MAIndicatorSeries],
        boll: BOLLIndicatorSeries?,
        mainWMA: [MAIndicatorSeries] = [],
        mainTEMA: [MAIndicatorSeries] = [],
        mainHMA: [MAIndicatorSeries] = [],
        bbi: StyledValueSeries? = nil,
        sar: SARIndicatorSeries? = nil,
        superTrend: SuperTrendIndicatorSeries? = nil,
        kc: StyledBandSeries? = nil,
        dc: StyledBandSeries? = nil,
        env: StyledBandSeries? = nil,
        vwap: StyledValueSeries? = nil,
        subChart1: SubChartComputedSeries?,
        subChart2: SubChartComputedSeries?
    ) {
        self.mainMA = mainMA
        self.mainEMA = mainEMA
        self.boll = boll
        self.mainWMA = mainWMA
        self.mainTEMA = mainTEMA
        self.mainHMA = mainHMA
        self.bbi = bbi
        self.sar = sar
        self.superTrend = superTrend
        self.kc = kc
        self.dc = dc
        self.env = env
        self.vwap = vwap
        self.subChart1 = subChart1
        self.subChart2 = subChart2
    }
}

/// 纯客户端技术指标数学引擎。全函数因果无未来函数，前置暖机不足或非法数值均返回 `nil`。
public enum IndicatorCalculator {

    /// 零拷贝视图包装：把 `ArraySlice` 与可选末尾动态半根蜡烛合并（若非空且提供 override 则替换最后一根，保 count == base.count）。
    struct CandleWindow {
        let base: ArraySlice<KLineCandle>
        let overrideCandle: KLineCandle?

        var count: Int { base.isEmpty ? (overrideCandle == nil ? 0 : 1) : base.count }

        subscript(index: Int) -> KLineCandle {
            if let overrideCandle, index == count - 1 {
                return overrideCandle
            }
            return base[base.index(base.startIndex, offsetBy: index)]
        }

        func closes() -> [Double?] {
            (0..<count).map { idx in
                let c = self[idx].close
                return c.isFinite ? c : nil
            }
        }
    }

    public static func ma(
        _ candles: ArraySlice<KLineCandle>,
        period: Int,
        lastCandleOverride: KLineCandle? = nil
    ) -> [Double?] {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        return smaValues(window.closes(), period: period)
    }

    public static func ema(
        _ candles: ArraySlice<KLineCandle>,
        period: Int,
        lastCandleOverride: KLineCandle? = nil
    ) -> [Double?] {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        return emaValues(window.closes(), period: period)
    }

    public static func boll(
        _ candles: ArraySlice<KLineCandle>,
        period: Int,
        multiplier: Double,
        lastCandleOverride: KLineCandle? = nil
    ) -> BOLLIndicatorSeries {
        let window = CandleWindow(base: candles, overrideCandle: lastCandleOverride)
        let n = window.count
        var upper = [Double?](repeating: nil, count: n)
        var mid = [Double?](repeating: nil, count: n)
        var lower = [Double?](repeating: nil, count: n)
        guard n > 0, period >= 2, n >= period, multiplier.isFinite, multiplier > 0 else {
            return BOLLIndicatorSeries(period: period, multiplier: multiplier, upper: upper, mid: mid, lower: lower)
        }
        let closes = window.closes()
        for i in (period - 1)..<n {
            guard let slice = finiteWindow(closes, end: i, period: period) else { continue }
            let mean = slice.reduce(0, +) / Double(period)
            let variance = slice.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(period)
            let std = max(0, variance).squareRoot()
            guard mean.isFinite, std.isFinite else { continue }
            mid[i] = mean
            upper[i] = mean + multiplier * std
            lower[i] = mean - multiplier * std
        }
        return BOLLIndicatorSeries(period: period, multiplier: multiplier, upper: upper, mid: mid, lower: lower)
    }

    public static func computeAll(
        _ candles: ArraySlice<KLineCandle>,
        config: ChartIndicatorConfig,
        lastCandleOverride: KLineCandle? = nil
    ) -> PanelIndicatorSnapshot {
        let norm = config.normalized()
        let mainMA = norm.main.effectiveMALines.map { line in
            MAIndicatorSeries(config: line, values: ma(candles, period: line.period, lastCandleOverride: lastCandleOverride))
        }
        let mainEMA = norm.main.effectiveEMALines.map { line in
            MAIndicatorSeries(config: line, values: ema(candles, period: line.period, lastCandleOverride: lastCandleOverride))
        }
        let bollSeries = norm.main.effectiveBoll.map { b in
            boll(candles, period: b.period, multiplier: b.multiplier, lastCandleOverride: lastCandleOverride)
        }
        let mainWMA = norm.main.effectiveWMALines.map { line in
            MAIndicatorSeries(config: line, values: wma(candles, period: line.period, lastCandleOverride: lastCandleOverride))
        }
        let mainTEMA = norm.main.effectiveTEMALines.map { line in
            MAIndicatorSeries(config: line, values: tema(candles, period: line.period, lastCandleOverride: lastCandleOverride))
        }
        let mainHMA = norm.main.effectiveHMALines.map { line in
            MAIndicatorSeries(config: line, values: hma(candles, period: line.period, lastCandleOverride: lastCandleOverride))
        }
        let bbiSeries = norm.main.effectiveBBI.map { bbi(candles, params: $0, lastCandleOverride: lastCandleOverride) }
        let sarSeries = norm.main.effectiveSAR.map { sar(candles, params: $0, lastCandleOverride: lastCandleOverride) }
        let stSeries = norm.main.effectiveSuperTrend.map { superTrend(candles, params: $0, lastCandleOverride: lastCandleOverride) }
        let kcSeries = norm.main.effectiveKC.map { kc(candles, params: $0, lastCandleOverride: lastCandleOverride) }
        let dcSeries = norm.main.effectiveDC.map { dc(candles, params: $0, lastCandleOverride: lastCandleOverride) }
        let envSeries = norm.main.effectiveENV.map { env(candles, params: $0, lastCandleOverride: lastCandleOverride) }
        let vwapSeries = norm.main.effectiveVWAP.map { vwap(candles, params: $0, lastCandleOverride: lastCandleOverride) }

        let activeSubs = norm.activeSubCharts
        let sub1 = activeSubs.count >= 1
            ? computeSubChart(activeSubs[0], candles: candles, params: norm.subChartParams, lastCandleOverride: lastCandleOverride)
            : nil
        let sub2 = activeSubs.count >= 2
            ? computeSubChart(activeSubs[1], candles: candles, params: norm.subChartParams, lastCandleOverride: lastCandleOverride)
            : nil

        return PanelIndicatorSnapshot(
            mainMA: mainMA,
            mainEMA: mainEMA,
            boll: bollSeries,
            mainWMA: mainWMA,
            mainTEMA: mainTEMA,
            mainHMA: mainHMA,
            bbi: bbiSeries,
            sar: sarSeries,
            superTrend: stSeries,
            kc: kcSeries,
            dc: dcSeries,
            env: envSeries,
            vwap: vwapSeries,
            subChart1: sub1,
            subChart2: sub2
        )
    }

    private static func computeSubChart(
        _ type: SubChartIndicatorType,
        candles: ArraySlice<KLineCandle>,
        params: SubChartIndicatorParams,
        lastCandleOverride: KLineCandle?
    ) -> SubChartComputedSeries? {
        switch type {
        case .none: return nil
        case .vol:  return .vol(vol(candles, params: params.vol, lastCandleOverride: lastCandleOverride))
        case .macd: return .macd(macd(candles, params: params.macd, lastCandleOverride: lastCandleOverride))
        case .kdj:  return .kdj(kdj(candles, params: params.kdj, lastCandleOverride: lastCandleOverride))
        case .rsi:  return .rsi(rsi(candles, lines: params.rsi.lines, lastCandleOverride: lastCandleOverride))
        case .wr:   return .wr(wr(candles, lines: params.wr.lines, lastCandleOverride: lastCandleOverride))
        case .atr:  return .atr(atr(candles, params: params.atr, lastCandleOverride: lastCandleOverride))
        case .obv:  return .obv(obv(candles, params: params.obv, lastCandleOverride: lastCandleOverride))
        case .cci, .dmi, .bias, .dma, .trix, .mtm, .roc, .stochRSI,
             .vr, .mfi, .cmf, .psy, .arbr, .cr, .emv:
            return nil
        }
    }

    static func finiteWindow(_ values: [Double?], end: Int, period: Int) -> [Double]? {
        guard period >= 1, end >= period - 1, end < values.count else { return nil }
        var out: [Double] = []
        out.reserveCapacity(period)
        for idx in (end - period + 1)...end {
            guard let v = values[idx], v.isFinite else { return nil }
            out.append(v)
        }
        return out
    }

    static func computeSMA(overOptional values: [Double?], period: Int) -> [Double?] {
        smaValues(values, period: period)
    }

    static func computeEMAFull(_ values: [Double?], period: Int) -> [Double?] {
        emaValues(values, period: period)
    }

    static func computeWMA(_ values: [Double?], period: Int) -> [Double?] {
        let n = values.count
        var out = [Double?](repeating: nil, count: n)
        guard n > 0, period >= 1, period <= n else { return out }
        let denominator = Double(period * (period + 1) / 2)
        for i in (period - 1)..<n {
            guard let slice = finiteWindow(values, end: i, period: period) else { continue }
            var weightedSum = 0.0
            for offset in 0..<period {
                weightedSum += slice[offset] * Double(offset + 1)
            }
            let val = weightedSum / denominator
            if val.isFinite { out[i] = val }
        }
        return out
    }

    static func smaValues(_ values: [Double?], period: Int) -> [Double?] {
        let n = values.count
        var out = [Double?](repeating: nil, count: n)
        guard n > 0, period >= 1, period <= n else { return out }
        for i in (period - 1)..<n {
            guard let slice = finiteWindow(values, end: i, period: period) else { continue }
            let mean = slice.reduce(0, +) / Double(period)
            if mean.isFinite { out[i] = mean }
        }
        return out
    }

    /// 标准 SMA 起步 EMA：在前 `firstValid` 之后对非 nil 连续片段做平滑，首个种子取前 N 个有效均值。
    static func emaValues(_ values: [Double?], period: Int) -> [Double?] {
        let n = values.count
        var out = [Double?](repeating: nil, count: n)
        guard n > 0, period >= 1 else { return out }
        let alpha = 2.0 / Double(period + 1)
        var prevEMA: Double?
        var seedBuffer: [Double] = []

        for i in 0..<n {
            guard let x = values[i], x.isFinite else { continue }
            if let prev = prevEMA {
                let next = alpha * x + (1.0 - alpha) * prev
                if next.isFinite {
                    prevEMA = next
                    out[i] = next
                }
            } else {
                seedBuffer.append(x)
                if seedBuffer.count == period {
                    let seed = seedBuffer.reduce(0, +) / Double(period)
                    if seed.isFinite {
                        prevEMA = seed
                        out[i] = seed
                    }
                }
            }
        }
        return out
    }
}
