import Foundation

public struct BOLLConfig: Equatable, Hashable, Codable, Sendable {
    public static let minPeriod = 2
    public static let maxPeriod = 500
    public static let periodRange: ClosedRange<Int> = minPeriod...maxPeriod
    public static let minMultiplier = 0.1
    public static let maxMultiplier = 5.0
    public static let multiplierRange: ClosedRange<Double> = minMultiplier...maxMultiplier

    public static let defaultUpperStyle = IndicatorLineStyle.default(colorIndex: 4, lineWidth: .standard, dashStyle: .dashed)
    public static let defaultMidStyle = IndicatorLineStyle.default(colorIndex: 1, lineWidth: .standard, dashStyle: .solid)
    public static let defaultLowerStyle = IndicatorLineStyle.default(colorIndex: 2, lineWidth: .standard, dashStyle: .dashed)

    public var isEnabled: Bool
    public var period: Int
    public var multiplier: Double
    public var upperStyle: IndicatorLineStyle
    public var midStyle: IndicatorLineStyle
    public var lowerStyle: IndicatorLineStyle

    public static let `default` = BOLLConfig(isEnabled: true, period: 20, multiplier: 2.0)

    public init(
        isEnabled: Bool,
        period: Int,
        multiplier: Double,
        upperStyle: IndicatorLineStyle = BOLLConfig.defaultUpperStyle,
        midStyle: IndicatorLineStyle = BOLLConfig.defaultMidStyle,
        lowerStyle: IndicatorLineStyle = BOLLConfig.defaultLowerStyle
    ) {
        self.isEnabled = isEnabled
        self.period = period
        self.multiplier = multiplier
        self.upperStyle = upperStyle
        self.midStyle = midStyle
        self.lowerStyle = lowerStyle
    }

    public func normalized() -> BOLLConfig {
        let clampedPeriod = min(max(period, Self.minPeriod), Self.maxPeriod)
        let roundedMultiplier = ChartIndicatorConfig.clampFinite(
            multiplier,
            min: Self.minMultiplier,
            max: Self.maxMultiplier,
            fallback: Self.default.multiplier,
            scale: 100.0
        )
        return BOLLConfig(
            isEnabled: isEnabled,
            period: clampedPeriod,
            multiplier: roundedMultiplier,
            upperStyle: upperStyle.normalized(),
            midStyle: midStyle.normalized(),
            lowerStyle: lowerStyle.normalized()
        )
    }
}

public struct BBIConfig: Equatable, Hashable, Codable, Sendable {
    public static let minPeriod = 1
    public static let maxPeriod = 500

    public var isEnabled: Bool
    public var p1: Int
    public var p2: Int
    public var p3: Int
    public var p4: Int
    public var lineStyle: IndicatorLineStyle

    public static let `default` = BBIConfig(
        isEnabled: false,
        p1: 3,
        p2: 6,
        p3: 12,
        p4: 24,
        lineStyle: .default(colorIndex: 0)
    )

    public init(
        isEnabled: Bool = false,
        p1: Int = 3,
        p2: Int = 6,
        p3: Int = 12,
        p4: Int = 24,
        lineStyle: IndicatorLineStyle = .default(colorIndex: 0)
    ) {
        self.isEnabled = isEnabled
        self.p1 = p1
        self.p2 = p2
        self.p3 = p3
        self.p4 = p4
        self.lineStyle = lineStyle
    }

    public func normalized() -> BBIConfig {
        BBIConfig(
            isEnabled: isEnabled,
            p1: ChartIndicatorConfig.clampPeriod(p1, min: Self.minPeriod, max: Self.maxPeriod),
            p2: ChartIndicatorConfig.clampPeriod(p2, min: Self.minPeriod, max: Self.maxPeriod),
            p3: ChartIndicatorConfig.clampPeriod(p3, min: Self.minPeriod, max: Self.maxPeriod),
            p4: ChartIndicatorConfig.clampPeriod(p4, min: Self.minPeriod, max: Self.maxPeriod),
            lineStyle: lineStyle.normalized()
        )
    }
}

public struct SARConfig: Equatable, Hashable, Codable, Sendable {
    public static let minAFStep = 0.005
    public static let maxAFStep = 0.1
    public static let minAFMax = 0.05
    public static let maxAFMax = 0.5

    public var isEnabled: Bool
    public var afStep: Double
    public var afMax: Double
    public var pointStyle: IndicatorPointStyle

    public static let `default` = SARConfig(
        isEnabled: false,
        afStep: 0.02,
        afMax: 0.20,
        pointStyle: .default
    )

    public init(
        isEnabled: Bool = false,
        afStep: Double = 0.02,
        afMax: Double = 0.20,
        pointStyle: IndicatorPointStyle = .default
    ) {
        self.isEnabled = isEnabled
        self.afStep = afStep
        self.afMax = afMax
        self.pointStyle = pointStyle
    }

    public func normalized() -> SARConfig {
        let step = ChartIndicatorConfig.clampFinite(
            afStep,
            min: Self.minAFStep,
            max: Self.maxAFStep,
            fallback: Self.default.afStep,
            scale: 1000.0
        )
        let rawMax = ChartIndicatorConfig.clampFinite(
            afMax,
            min: Self.minAFMax,
            max: Self.maxAFMax,
            fallback: Self.default.afMax,
            scale: 100.0
        )
        return SARConfig(
            isEnabled: isEnabled,
            afStep: step,
            afMax: max(rawMax, step),
            pointStyle: pointStyle.normalized()
        )
    }
}

public struct SuperTrendConfig: Equatable, Hashable, Codable, Sendable {
    public static let minATRPeriod = 2
    public static let maxATRPeriod = 200
    public static let minMultiplier = 0.5
    public static let maxMultiplier = 10.0

    public var isEnabled: Bool
    public var atrPeriod: Int
    public var multiplier: Double
    public var upStyle: IndicatorLineStyle
    public var downStyle: IndicatorLineStyle

    public static let `default` = SuperTrendConfig(
        isEnabled: false,
        atrPeriod: 10,
        multiplier: 3.0,
        upStyle: .default(colorIndex: 7),
        downStyle: .default(colorIndex: 5)
    )

    public init(
        isEnabled: Bool = false,
        atrPeriod: Int = 10,
        multiplier: Double = 3.0,
        upStyle: IndicatorLineStyle = .default(colorIndex: 7),
        downStyle: IndicatorLineStyle = .default(colorIndex: 5)
    ) {
        self.isEnabled = isEnabled
        self.atrPeriod = atrPeriod
        self.multiplier = multiplier
        self.upStyle = upStyle
        self.downStyle = downStyle
    }

    public func normalized() -> SuperTrendConfig {
        SuperTrendConfig(
            isEnabled: isEnabled,
            atrPeriod: ChartIndicatorConfig.clampPeriod(atrPeriod, min: Self.minATRPeriod, max: Self.maxATRPeriod),
            multiplier: ChartIndicatorConfig.clampFinite(
                multiplier,
                min: Self.minMultiplier,
                max: Self.maxMultiplier,
                fallback: Self.default.multiplier,
                scale: 100.0
            ),
            upStyle: upStyle.normalized(),
            downStyle: downStyle.normalized()
        )
    }
}

public struct KCConfig: Equatable, Hashable, Codable, Sendable {
    public static let minPeriod = 2
    public static let maxPeriod = 500
    public static let minMultiplier = 0.5
    public static let maxMultiplier = 6.0

    public var isEnabled: Bool
    public var emaPeriod: Int
    public var atrPeriod: Int
    public var multiplier: Double
    public var upperStyle: IndicatorLineStyle
    public var midStyle: IndicatorLineStyle
    public var lowerStyle: IndicatorLineStyle

    public static let `default` = KCConfig(
        isEnabled: false,
        emaPeriod: 20,
        atrPeriod: 10,
        multiplier: 2.0,
        upperStyle: .default(colorIndex: 8, dashStyle: .dashed),
        midStyle: .default(colorIndex: 1, dashStyle: .solid),
        lowerStyle: .default(colorIndex: 10, dashStyle: .dashed)
    )

    public init(
        isEnabled: Bool = false,
        emaPeriod: Int = 20,
        atrPeriod: Int = 10,
        multiplier: Double = 2.0,
        upperStyle: IndicatorLineStyle = .default(colorIndex: 8, dashStyle: .dashed),
        midStyle: IndicatorLineStyle = .default(colorIndex: 1, dashStyle: .solid),
        lowerStyle: IndicatorLineStyle = .default(colorIndex: 10, dashStyle: .dashed)
    ) {
        self.isEnabled = isEnabled
        self.emaPeriod = emaPeriod
        self.atrPeriod = atrPeriod
        self.multiplier = multiplier
        self.upperStyle = upperStyle
        self.midStyle = midStyle
        self.lowerStyle = lowerStyle
    }

    public func normalized() -> KCConfig {
        KCConfig(
            isEnabled: isEnabled,
            emaPeriod: ChartIndicatorConfig.clampPeriod(emaPeriod, min: Self.minPeriod, max: Self.maxPeriod),
            atrPeriod: ChartIndicatorConfig.clampPeriod(atrPeriod, min: Self.minPeriod, max: Self.maxPeriod),
            multiplier: ChartIndicatorConfig.clampFinite(
                multiplier,
                min: Self.minMultiplier,
                max: Self.maxMultiplier,
                fallback: Self.default.multiplier,
                scale: 100.0
            ),
            upperStyle: upperStyle.normalized(),
            midStyle: midStyle.normalized(),
            lowerStyle: lowerStyle.normalized()
        )
    }
}

public struct DCConfig: Equatable, Hashable, Codable, Sendable {
    public static let minPeriod = 2
    public static let maxPeriod = 500

    public var isEnabled: Bool
    public var period: Int
    public var upperStyle: IndicatorLineStyle
    public var midStyle: IndicatorLineStyle
    public var lowerStyle: IndicatorLineStyle

    public static let `default` = DCConfig(
        isEnabled: false,
        period: 20,
        upperStyle: .default(colorIndex: 12, dashStyle: .dashed),
        midStyle: .default(colorIndex: 8, dashStyle: .solid),
        lowerStyle: .default(colorIndex: 11, dashStyle: .dashed)
    )

    public init(
        isEnabled: Bool = false,
        period: Int = 20,
        upperStyle: IndicatorLineStyle = .default(colorIndex: 12, dashStyle: .dashed),
        midStyle: IndicatorLineStyle = .default(colorIndex: 8, dashStyle: .solid),
        lowerStyle: IndicatorLineStyle = .default(colorIndex: 11, dashStyle: .dashed)
    ) {
        self.isEnabled = isEnabled
        self.period = period
        self.upperStyle = upperStyle
        self.midStyle = midStyle
        self.lowerStyle = lowerStyle
    }

    public func normalized() -> DCConfig {
        DCConfig(
            isEnabled: isEnabled,
            period: ChartIndicatorConfig.clampPeriod(period, min: Self.minPeriod, max: Self.maxPeriod),
            upperStyle: upperStyle.normalized(),
            midStyle: midStyle.normalized(),
            lowerStyle: lowerStyle.normalized()
        )
    }
}

public struct ENVConfig: Equatable, Hashable, Codable, Sendable {
    public static let minPeriod = 2
    public static let maxPeriod = 500
    public static let minShiftPercent = 0.5
    public static let maxShiftPercent = 30.0

    public var isEnabled: Bool
    public var period: Int
    public var shiftPercent: Double
    public var useEMA: Bool
    public var upperStyle: IndicatorLineStyle
    public var midStyle: IndicatorLineStyle
    public var lowerStyle: IndicatorLineStyle

    public static let `default` = ENVConfig(
        isEnabled: false,
        period: 20,
        shiftPercent: 6.0,
        useEMA: false,
        upperStyle: .default(colorIndex: 3, dashStyle: .dashed),
        midStyle: .default(colorIndex: 0, dashStyle: .solid),
        lowerStyle: .default(colorIndex: 9, dashStyle: .dashed)
    )

    public init(
        isEnabled: Bool = false,
        period: Int = 20,
        shiftPercent: Double = 6.0,
        useEMA: Bool = false,
        upperStyle: IndicatorLineStyle = .default(colorIndex: 3, dashStyle: .dashed),
        midStyle: IndicatorLineStyle = .default(colorIndex: 0, dashStyle: .solid),
        lowerStyle: IndicatorLineStyle = .default(colorIndex: 9, dashStyle: .dashed)
    ) {
        self.isEnabled = isEnabled
        self.period = period
        self.shiftPercent = shiftPercent
        self.useEMA = useEMA
        self.upperStyle = upperStyle
        self.midStyle = midStyle
        self.lowerStyle = lowerStyle
    }

    public func normalized() -> ENVConfig {
        ENVConfig(
            isEnabled: isEnabled,
            period: ChartIndicatorConfig.clampPeriod(period, min: Self.minPeriod, max: Self.maxPeriod),
            shiftPercent: ChartIndicatorConfig.clampFinite(
                shiftPercent,
                min: Self.minShiftPercent,
                max: Self.maxShiftPercent,
                fallback: Self.default.shiftPercent,
                scale: 100.0
            ),
            useEMA: useEMA,
            upperStyle: upperStyle.normalized(),
            midStyle: midStyle.normalized(),
            lowerStyle: lowerStyle.normalized()
        )
    }
}

public enum VWAPMode: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case sessionDaily
    case rolling

    public var displayTitle: String {
        switch self {
        case .sessionDaily: return "日内会话"
        case .rolling: return "滚动窗口"
        }
    }
}

public struct VWAPConfig: Equatable, Hashable, Codable, Sendable {
    public static let minPeriod = 2
    public static let maxPeriod = 500

    public var isEnabled: Bool
    public var mode: VWAPMode
    public var rollingPeriod: Int
    public var lineStyle: IndicatorLineStyle

    public static let `default` = VWAPConfig(
        isEnabled: false,
        mode: .sessionDaily,
        rollingPeriod: 20,
        lineStyle: .default(colorIndex: 6)
    )

    public init(
        isEnabled: Bool = false,
        mode: VWAPMode = .sessionDaily,
        rollingPeriod: Int = 20,
        lineStyle: IndicatorLineStyle = .default(colorIndex: 6)
    ) {
        self.isEnabled = isEnabled
        self.mode = mode
        self.rollingPeriod = rollingPeriod
        self.lineStyle = lineStyle
    }

    public func normalized() -> VWAPConfig {
        VWAPConfig(
            isEnabled: isEnabled,
            mode: mode,
            rollingPeriod: ChartIndicatorConfig.clampPeriod(rollingPeriod, min: Self.minPeriod, max: Self.maxPeriod),
            lineStyle: lineStyle.normalized()
        )
    }
}

public struct VPVRConfig: Equatable, Hashable, Codable, Sendable {
    public static let minBuckets = 8
    public static let maxBuckets = 72
    public static let presetBucketCounts: [Int] = [16, 24, 36, 48]

    public var isEnabled: Bool
    public var bucketCount: Int

    public static let `default` = VPVRConfig(isEnabled: false, bucketCount: 24)

    public init(isEnabled: Bool = false, bucketCount: Int = 24) {
        self.isEnabled = isEnabled
        self.bucketCount = bucketCount
    }

    public func normalized() -> VPVRConfig {
        VPVRConfig(
            isEnabled: isEnabled,
            bucketCount: min(max(bucketCount, Self.minBuckets), Self.maxBuckets)
        )
    }
}

public extension ChartIndicatorConfig {
    mutating func resetMainIndicator(_ type: MainIndicatorType) {
        switch type {
        case .ma: main.maLines = MainChartIndicatorConfig.defaultMASlots
        case .ema: main.emaLines = MainChartIndicatorConfig.defaultEMASlots
        case .wma: main.wmaLines = MainChartIndicatorConfig.defaultWMASlots
        case .tema: main.temaLines = MainChartIndicatorConfig.defaultTEMASlots
        case .hma: main.hmaLines = MainChartIndicatorConfig.defaultHMASlots
        case .boll, .bbi, .sar, .superTrend, .kc, .dc, .env, .vwap:
            resetOverlayMainIndicator(type)
        }
    }

    private mutating func resetOverlayMainIndicator(_ type: MainIndicatorType) {
        switch type {
        case .boll: main.boll = .default
        case .bbi: main.bbi = .default
        case .sar: main.sar = .default
        case .superTrend: main.superTrend = .default
        case .kc: main.kc = .default
        case .dc: main.dc = .default
        case .env: main.env = .default
        case .vwap: main.vwap = .default
        case .ma, .ema, .wma, .tema, .hma: break
        }
    }
}
