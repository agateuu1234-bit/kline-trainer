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
        subChart1: SubChartComputedSeries?,
        subChart2: SubChartComputedSeries?
    ) {
        self.mainMA = mainMA
        self.mainEMA = mainEMA
        self.boll = boll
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
