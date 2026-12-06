import Foundation

/// 主图叠加技术指标类型（13 种，按均线类 / 通道与趋势 / 量价均线分组）。
public enum MainIndicatorType: String, Equatable, Hashable, Codable, Sendable, CaseIterable, Identifiable {
    case ma, ema, wma, tema, hma
    case boll, bbi, sar, superTrend, kc, dc, env, vwap

    public var id: String { rawValue }
}

public struct MovingAverageLineConfig: Equatable, Hashable, Codable, Sendable, Identifiable {
    public var id: Int { slotIndex }
    public let slotIndex: Int
    public var isEnabled: Bool
    public var period: Int
    public var colorIndex: Int

    public init(slotIndex: Int, isEnabled: Bool, period: Int, colorIndex: Int) {
        self.slotIndex = slotIndex
        self.isEnabled = isEnabled
        self.period = period
        self.colorIndex = colorIndex
    }
}

public struct BOLLConfig: Equatable, Hashable, Codable, Sendable {
    public static let minPeriod = 2
    public static let maxPeriod = 500
    public static let periodRange: ClosedRange<Int> = minPeriod...maxPeriod
    public static let minMultiplier = 0.1
    public static let maxMultiplier = 5.0
    public static let multiplierRange: ClosedRange<Double> = minMultiplier...maxMultiplier

    public var isEnabled: Bool
    public var period: Int
    public var multiplier: Double

    public static let `default` = BOLLConfig(isEnabled: true, period: 20, multiplier: 2.0)

    public init(isEnabled: Bool, period: Int, multiplier: Double) {
        self.isEnabled = isEnabled
        self.period = period
        self.multiplier = multiplier
    }

    public func normalized() -> BOLLConfig {
        let clampedPeriod = min(max(period, 2), 500)
        let rawMultiplier = multiplier.isFinite ? multiplier : Self.default.multiplier
        let clampedMultiplier = min(max(rawMultiplier, 0.1), 5.0)
        let roundedMultiplier = (clampedMultiplier * 100.0).rounded() / 100.0
        return BOLLConfig(
            isEnabled: isEnabled,
            period: clampedPeriod,
            multiplier: roundedMultiplier
        )
    }
}

public struct MainChartIndicatorConfig: Equatable, Hashable, Codable, Sendable {
    public var nakedMode: Bool
    public var maLines: [MovingAverageLineConfig]
    public var emaLines: [MovingAverageLineConfig]
    public var boll: BOLLConfig

    public static let defaultMASlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: false, period: 5, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: false, period: 10, colorIndex: 1),
        MovingAverageLineConfig(slotIndex: 2, isEnabled: false, period: 20, colorIndex: 2),
        MovingAverageLineConfig(slotIndex: 3, isEnabled: false, period: 60, colorIndex: 3),
        MovingAverageLineConfig(slotIndex: 4, isEnabled: true, period: 66, colorIndex: 4),
        MovingAverageLineConfig(slotIndex: 5, isEnabled: false, period: 120, colorIndex: 5)
    ]

    public static let defaultEMASlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: false, period: 12, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: false, period: 26, colorIndex: 1),
        MovingAverageLineConfig(slotIndex: 2, isEnabled: false, period: 50, colorIndex: 2),
        MovingAverageLineConfig(slotIndex: 3, isEnabled: false, period: 100, colorIndex: 3),
        MovingAverageLineConfig(slotIndex: 4, isEnabled: false, period: 144, colorIndex: 4),
        MovingAverageLineConfig(slotIndex: 5, isEnabled: false, period: 200, colorIndex: 5)
    ]

    public static let `default` = MainChartIndicatorConfig(
        nakedMode: false,
        maLines: defaultMASlots,
        emaLines: defaultEMASlots,
        boll: .default
    )

    public init(
        nakedMode: Bool,
        maLines: [MovingAverageLineConfig],
        emaLines: [MovingAverageLineConfig],
        boll: BOLLConfig
    ) {
        self.nakedMode = nakedMode
        self.maLines = maLines
        self.emaLines = emaLines
        self.boll = boll
    }

    public var effectiveMALines: [MovingAverageLineConfig] {
        nakedMode ? [] : maLines.filter(\.isEnabled)
    }

    public var effectiveEMALines: [MovingAverageLineConfig] {
        nakedMode ? [] : emaLines.filter(\.isEnabled)
    }

    public var effectiveBoll: BOLLConfig? {
        guard !nakedMode, boll.isEnabled else { return nil }
        return boll
    }

    public func normalized() -> MainChartIndicatorConfig {
        MainChartIndicatorConfig(
            nakedMode: nakedMode,
            maLines: ChartIndicatorConfig.normalizeSlots(maLines, defaults: Self.defaultMASlots),
            emaLines: ChartIndicatorConfig.normalizeSlots(emaLines, defaults: Self.defaultEMASlots),
            boll: boll.normalized()
        )
    }
}

public enum SubChartIndicatorType: String, Equatable, Hashable, Codable, Sendable, CaseIterable, Identifiable {
    case none
    case vol
    case macd
    case kdj
    case rsi
    case wr
    case atr
    case obv

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "无"
        case .vol:  return "VOL 成交量"
        case .macd: return "MACD"
        case .kdj:  return "KDJ"
        case .rsi:  return "RSI"
        case .wr:   return "WR 威廉"
        case .atr:  return "ATR"
        case .obv:  return "OBV"
        }
    }

    public var shortTitle: String {
        switch self {
        case .none: return "无"
        case .vol:  return "VOL"
        case .macd: return "MACD"
        case .kdj:  return "KDJ"
        case .rsi:  return "RSI"
        case .wr:   return "WR"
        case .atr:  return "ATR"
        case .obv:  return "OBV"
        }
    }
}

public struct VOLParams: Equatable, Hashable, Codable, Sendable {
    public var maLines: [MovingAverageLineConfig]

    public static let defaultSlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 5, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: true, period: 10, colorIndex: 4)
    ]

    public static let `default` = VOLParams(maLines: defaultSlots)

    public init(maLines: [MovingAverageLineConfig]) {
        self.maLines = maLines
    }

    public func normalized() -> VOLParams {
        VOLParams(maLines: ChartIndicatorConfig.normalizeSlots(maLines, defaults: Self.defaultSlots))
    }
}

public struct MACDParams: Equatable, Hashable, Codable, Sendable {
    public var fast: Int
    public var slow: Int
    public var signal: Int

    public static let `default` = MACDParams(fast: 12, slow: 26, signal: 9)

    public init(fast: Int, slow: Int, signal: Int) {
        self.fast = fast
        self.slow = slow
        self.signal = signal
    }

    public func normalized() -> MACDParams {
        let clampedFast = min(max(fast, 1), 499)
        let clampedSlow = min(max(slow, clampedFast + 1), 500)
        let clampedSignal = min(max(signal, 1), 500)
        return MACDParams(fast: clampedFast, slow: clampedSlow, signal: clampedSignal)
    }
}

public struct KDJParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var kSmooth: Int
    public var dSmooth: Int

    public static let `default` = KDJParams(period: 9, kSmooth: 3, dSmooth: 3)

    public init(period: Int, kSmooth: Int, dSmooth: Int) {
        self.period = period
        self.kSmooth = kSmooth
        self.dSmooth = dSmooth
    }

    public func normalized() -> KDJParams {
        KDJParams(
            period: min(max(period, 1), 500),
            kSmooth: min(max(kSmooth, 1), 100),
            dSmooth: min(max(dSmooth, 1), 100)
        )
    }
}

public struct RSIParams: Equatable, Hashable, Codable, Sendable {
    public var lines: [MovingAverageLineConfig]

    public static let defaultSlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 6, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: true, period: 12, colorIndex: 1),
        MovingAverageLineConfig(slotIndex: 2, isEnabled: true, period: 24, colorIndex: 4)
    ]

    public static let `default` = RSIParams(lines: defaultSlots)

    public init(lines: [MovingAverageLineConfig]) {
        self.lines = lines
    }

    public func normalized() -> RSIParams {
        RSIParams(lines: ChartIndicatorConfig.normalizeSlots(lines, defaults: Self.defaultSlots))
    }
}

public struct WRParams: Equatable, Hashable, Codable, Sendable {
    public var lines: [MovingAverageLineConfig]

    public static let defaultSlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 6, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: true, period: 10, colorIndex: 1)
    ]

    public static let `default` = WRParams(lines: defaultSlots)

    public init(lines: [MovingAverageLineConfig]) {
        self.lines = lines
    }

    public func normalized() -> WRParams {
        WRParams(lines: ChartIndicatorConfig.normalizeSlots(lines, defaults: Self.defaultSlots))
    }
}

public struct ATRParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int

    public static let `default` = ATRParams(period: 14)

    public init(period: Int) {
        self.period = period
    }

    public func normalized() -> ATRParams {
        ATRParams(period: min(max(period, 1), 500))
    }
}

public struct OBVParams: Equatable, Hashable, Codable, Sendable {
    public var maEnabled: Bool
    public var maPeriod: Int

    public static let `default` = OBVParams(maEnabled: true, maPeriod: 30)

    public init(maEnabled: Bool, maPeriod: Int) {
        self.maEnabled = maEnabled
        self.maPeriod = maPeriod
    }

    public func normalized() -> OBVParams {
        OBVParams(
            maEnabled: maEnabled,
            maPeriod: min(max(maPeriod, 1), 500)
        )
    }
}

public struct SubChartIndicatorParams: Equatable, Hashable, Codable, Sendable {
    public var vol: VOLParams
    public var macd: MACDParams
    public var kdj: KDJParams
    public var rsi: RSIParams
    public var wr: WRParams
    public var atr: ATRParams
    public var obv: OBVParams

    public static let `default` = SubChartIndicatorParams(
        vol: .default,
        macd: .default,
        kdj: .default,
        rsi: .default,
        wr: .default,
        atr: .default,
        obv: .default
    )

    public init(
        vol: VOLParams,
        macd: MACDParams,
        kdj: KDJParams,
        rsi: RSIParams,
        wr: WRParams,
        atr: ATRParams,
        obv: OBVParams
    ) {
        self.vol = vol
        self.macd = macd
        self.kdj = kdj
        self.rsi = rsi
        self.wr = wr
        self.atr = atr
        self.obv = obv
    }

    public func normalized() -> SubChartIndicatorParams {
        SubChartIndicatorParams(
            vol: vol.normalized(),
            macd: macd.normalized(),
            kdj: kdj.normalized(),
            rsi: rsi.normalized(),
            wr: wr.normalized(),
            atr: atr.normalized(),
            obv: obv.normalized()
        )
    }
}

public struct ChartIndicatorConfig: Equatable, Hashable, Codable, Sendable {
    public static let minPeriod = 1
    public static let maxPeriod = 500
    public static let periodRange: ClosedRange<Int> = minPeriod...maxPeriod

    public var main: MainChartIndicatorConfig
    public var subChart1: SubChartIndicatorType
    public var subChart2: SubChartIndicatorType
    public var subChartParams: SubChartIndicatorParams

    public static let `default` = ChartIndicatorConfig(
        main: .default,
        subChart1: .vol,
        subChart2: .macd,
        subChartParams: .default
    )

    public init(
        main: MainChartIndicatorConfig,
        subChart1: SubChartIndicatorType,
        subChart2: SubChartIndicatorType,
        subChartParams: SubChartIndicatorParams
    ) {
        self.main = main
        self.subChart1 = subChart1
        self.subChart2 = subChart2
        self.subChartParams = subChartParams
    }

    public var activeSubCharts: [SubChartIndicatorType] {
        [subChart1, subChart2].filter { $0 != .none }
    }

    public var subChartCount: Int {
        activeSubCharts.count
    }

    public func normalized() -> ChartIndicatorConfig {
        ChartIndicatorConfig(
            main: main.normalized(),
            subChart1: subChart1,
            subChart2: subChart2,
            subChartParams: subChartParams.normalized()
        )
    }

    public func layoutRatioSummary() -> String {
        switch subChartCount {
        case 0: return "0副图: 100%主图"
        case 1: return "1副图: 75%主图 + 25%副图"
        default: return "2副图: 60%主图 + 15%副图1 + 25%副图2"
        }
    }

    public func settingsRowSummary() -> String {
        let active = activeSubCharts
        let subText = active.isEmpty ? "0副图" : active.map(\.shortTitle).joined(separator: "+")
        if main.nakedMode {
            return "纯裸K · \(subText)"
        }
        var parts: [String] = []
        let maPeriods = main.effectiveMALines.map { "MA\($0.period)" }
        let emaPeriods = main.effectiveEMALines.map { "EMA\($0.period)" }
        if !maPeriods.isEmpty {
            parts.append(maPeriods.prefix(2).joined(separator: "/"))
        }
        if !emaPeriods.isEmpty {
            parts.append(emaPeriods.prefix(2).joined(separator: "/"))
        }
        if main.effectiveBoll != nil {
            parts.append("BOLL")
        }
        let mainText = parts.isEmpty ? "裸K" : parts.joined(separator: "·")
        return "\(mainText) · \(subText)"
    }

    static func normalizeSlots(
        _ input: [MovingAverageLineConfig],
        defaults: [MovingAverageLineConfig]
    ) -> [MovingAverageLineConfig] {
        var result: [MovingAverageLineConfig] = []
        result.reserveCapacity(defaults.count)
        for index in defaults.indices {
            let def = defaults[index]
            if index < input.count {
                let raw = input[index]
                let clampedPeriod = min(max(raw.period, 1), 500)
                let modColor = ((raw.colorIndex % 6) + 6) % 6
                result.append(MovingAverageLineConfig(
                    slotIndex: def.slotIndex,
                    isEnabled: raw.isEnabled,
                    period: clampedPeriod,
                    colorIndex: modColor
                ))
            } else {
                result.append(def)
            }
        }
        return result
    }
}
