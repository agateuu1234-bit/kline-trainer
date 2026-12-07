import Foundation

public struct VOLParams: Equatable, Hashable, Codable, Sendable {
    public var maLines: [MovingAverageLineConfig]
    public static let defaultSlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 5, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: true, period: 10, colorIndex: 4)
    ]
    public static let `default` = VOLParams(maLines: defaultSlots)
    public init(maLines: [MovingAverageLineConfig] = defaultSlots) { self.maLines = maLines }
    public func normalized() -> VOLParams {
        VOLParams(maLines: ChartIndicatorConfig.normalizeSlots(maLines, defaults: Self.defaultSlots))
    }
}

public struct MACDParams: Equatable, Hashable, Codable, Sendable {
    public var fast: Int
    public var slow: Int
    public var signal: Int
    public var difStyle: IndicatorLineStyle
    public var deaStyle: IndicatorLineStyle
    public static let `default` = MACDParams(fast: 12, slow: 26, signal: 9)
    public init(
        fast: Int = 12, slow: Int = 26, signal: Int = 9,
        difStyle: IndicatorLineStyle = .default(colorIndex: 6),
        deaStyle: IndicatorLineStyle = .default(colorIndex: 0)
    ) {
        self.fast = fast; self.slow = slow; self.signal = signal
        self.difStyle = difStyle; self.deaStyle = deaStyle
    }
    public func normalized() -> MACDParams {
        let f = ChartIndicatorConfig.clampPeriod(fast, min: 1, max: 499)
        let s = ChartIndicatorConfig.clampPeriod(slow, min: f + 1, max: ChartIndicatorConfig.maxPeriod)
        return MACDParams(
            fast: f, slow: s, signal: ChartIndicatorConfig.clampPeriod(signal),
            difStyle: difStyle.normalized(), deaStyle: deaStyle.normalized()
        )
    }
}

public struct KDJParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var kSmooth: Int
    public var dSmooth: Int
    public var kStyle: IndicatorLineStyle
    public var dStyle: IndicatorLineStyle
    public var jStyle: IndicatorLineStyle
    public static let `default` = KDJParams(period: 9, kSmooth: 3, dSmooth: 3)
    public init(
        period: Int = 9, kSmooth: Int = 3, dSmooth: Int = 3,
        kStyle: IndicatorLineStyle = .default(colorIndex: 0),
        dStyle: IndicatorLineStyle = .default(colorIndex: 1),
        jStyle: IndicatorLineStyle = .default(colorIndex: 2)
    ) {
        self.period = period; self.kSmooth = kSmooth; self.dSmooth = dSmooth
        self.kStyle = kStyle; self.dStyle = dStyle; self.jStyle = jStyle
    }
    public func normalized() -> KDJParams {
        KDJParams(
            period: ChartIndicatorConfig.clampPeriod(period),
            kSmooth: ChartIndicatorConfig.clampPeriod(kSmooth, min: 1, max: 100),
            dSmooth: ChartIndicatorConfig.clampPeriod(dSmooth, min: 1, max: 100),
            kStyle: kStyle.normalized(), dStyle: dStyle.normalized(), jStyle: jStyle.normalized()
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
    public init(lines: [MovingAverageLineConfig] = defaultSlots) { self.lines = lines }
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
    public init(lines: [MovingAverageLineConfig] = defaultSlots) { self.lines = lines }
    public func normalized() -> WRParams {
        WRParams(lines: ChartIndicatorConfig.normalizeSlots(lines, defaults: Self.defaultSlots))
    }
}

public struct ATRParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var lineStyle: IndicatorLineStyle
    public static let `default` = ATRParams(period: 14)
    public init(period: Int = 14, lineStyle: IndicatorLineStyle = .default(colorIndex: 1)) {
        self.period = period; self.lineStyle = lineStyle
    }
    public func normalized() -> ATRParams {
        ATRParams(period: ChartIndicatorConfig.clampPeriod(period), lineStyle: lineStyle.normalized())
    }
}

public struct OBVParams: Equatable, Hashable, Codable, Sendable {
    public var maEnabled: Bool
    public var maPeriod: Int
    public var obvStyle: IndicatorLineStyle
    public var maStyle: IndicatorLineStyle
    public static let `default` = OBVParams(maEnabled: true, maPeriod: 30)
    public init(
        maEnabled: Bool = true, maPeriod: Int = 30,
        obvStyle: IndicatorLineStyle = .default(colorIndex: 0),
        maStyle: IndicatorLineStyle = .default(colorIndex: 2)
    ) {
        self.maEnabled = maEnabled; self.maPeriod = maPeriod
        self.obvStyle = obvStyle; self.maStyle = maStyle
    }
    public func normalized() -> OBVParams {
        OBVParams(
            maEnabled: maEnabled, maPeriod: ChartIndicatorConfig.clampPeriod(maPeriod),
            obvStyle: obvStyle.normalized(), maStyle: maStyle.normalized()
        )
    }
}

public struct CCIParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var lineStyle: IndicatorLineStyle
    public static let `default` = CCIParams()
    public init(period: Int = 14, lineStyle: IndicatorLineStyle = .default(colorIndex: 0)) {
        self.period = period; self.lineStyle = lineStyle
    }
    public func normalized() -> CCIParams {
        CCIParams(period: ChartIndicatorConfig.clampPeriod(period, min: 2), lineStyle: lineStyle.normalized())
    }
}

public struct DMIParams: Equatable, Hashable, Codable, Sendable {
    public var diPeriod: Int
    public var adxPeriod: Int
    public var pdiStyle: IndicatorLineStyle
    public var mdiStyle: IndicatorLineStyle
    public var adxStyle: IndicatorLineStyle
    public var adxrStyle: IndicatorLineStyle
    public static let `default` = DMIParams()
    public init(
        diPeriod: Int = 14, adxPeriod: Int = 6,
        pdiStyle: IndicatorLineStyle = .default(colorIndex: 0),
        mdiStyle: IndicatorLineStyle = .default(colorIndex: 1),
        adxStyle: IndicatorLineStyle = .default(colorIndex: 2),
        adxrStyle: IndicatorLineStyle = .default(colorIndex: 3)
    ) {
        self.diPeriod = diPeriod; self.adxPeriod = adxPeriod
        self.pdiStyle = pdiStyle; self.mdiStyle = mdiStyle
        self.adxStyle = adxStyle; self.adxrStyle = adxrStyle
    }
    public func normalized() -> DMIParams {
        DMIParams(
            diPeriod: ChartIndicatorConfig.clampPeriod(diPeriod, min: 2),
            adxPeriod: ChartIndicatorConfig.clampPeriod(adxPeriod, min: 2),
            pdiStyle: pdiStyle.normalized(), mdiStyle: mdiStyle.normalized(),
            adxStyle: adxStyle.normalized(), adxrStyle: adxrStyle.normalized()
        )
    }
}

public struct BIASParams: Equatable, Hashable, Codable, Sendable {
    public var lines: [MovingAverageLineConfig]
    public static let defaultSlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: true, period: 6, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: true, period: 12, colorIndex: 1),
        MovingAverageLineConfig(slotIndex: 2, isEnabled: true, period: 24, colorIndex: 2)
    ]
    public static let `default` = BIASParams(lines: defaultSlots)
    public init(lines: [MovingAverageLineConfig] = defaultSlots) { self.lines = lines }
    public func normalized() -> BIASParams {
        BIASParams(lines: ChartIndicatorConfig.normalizeSlots(lines, defaults: Self.defaultSlots))
    }
}

public struct DMAParams: Equatable, Hashable, Codable, Sendable {
    public var shortPeriod: Int
    public var longPeriod: Int
    public var signalPeriod: Int
    public var difStyle: IndicatorLineStyle
    public var amaStyle: IndicatorLineStyle
    public static let `default` = DMAParams()
    public init(
        shortPeriod: Int = 10, longPeriod: Int = 50, signalPeriod: Int = 10,
        difStyle: IndicatorLineStyle = .default(colorIndex: 0),
        amaStyle: IndicatorLineStyle = .default(colorIndex: 1)
    ) {
        self.shortPeriod = shortPeriod; self.longPeriod = longPeriod; self.signalPeriod = signalPeriod
        self.difStyle = difStyle; self.amaStyle = amaStyle
    }
    public func normalized() -> DMAParams {
        let s = ChartIndicatorConfig.clampPeriod(shortPeriod, min: 1, max: 499)
        let l = ChartIndicatorConfig.clampPeriod(longPeriod, min: s + 1)
        return DMAParams(
            shortPeriod: s, longPeriod: l, signalPeriod: ChartIndicatorConfig.clampPeriod(signalPeriod),
            difStyle: difStyle.normalized(), amaStyle: amaStyle.normalized()
        )
    }
}

public struct TRIXParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var signalPeriod: Int
    public var trixStyle: IndicatorLineStyle
    public var trmaStyle: IndicatorLineStyle
    public static let `default` = TRIXParams()
    public init(
        period: Int = 12, signalPeriod: Int = 9,
        trixStyle: IndicatorLineStyle = .default(colorIndex: 0),
        trmaStyle: IndicatorLineStyle = .default(colorIndex: 1)
    ) {
        self.period = period; self.signalPeriod = signalPeriod
        self.trixStyle = trixStyle; self.trmaStyle = trmaStyle
    }
    public func normalized() -> TRIXParams {
        TRIXParams(
            period: ChartIndicatorConfig.clampPeriod(period, min: 2),
            signalPeriod: ChartIndicatorConfig.clampPeriod(signalPeriod),
            trixStyle: trixStyle.normalized(), trmaStyle: trmaStyle.normalized()
        )
    }
}

public struct MTMParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var maPeriod: Int
    public var mtmStyle: IndicatorLineStyle
    public var maStyle: IndicatorLineStyle
    public static let `default` = MTMParams()
    public init(
        period: Int = 12, maPeriod: Int = 6,
        mtmStyle: IndicatorLineStyle = .default(colorIndex: 0),
        maStyle: IndicatorLineStyle = .default(colorIndex: 1)
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.mtmStyle = mtmStyle; self.maStyle = maStyle
    }
    public func normalized() -> MTMParams {
        MTMParams(
            period: ChartIndicatorConfig.clampPeriod(period),
            maPeriod: ChartIndicatorConfig.clampPeriod(maPeriod),
            mtmStyle: mtmStyle.normalized(), maStyle: maStyle.normalized()
        )
    }
}

public struct ROCParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var maPeriod: Int
    public var rocStyle: IndicatorLineStyle
    public var maStyle: IndicatorLineStyle
    public static let `default` = ROCParams()
    public init(
        period: Int = 12, maPeriod: Int = 6,
        rocStyle: IndicatorLineStyle = .default(colorIndex: 0),
        maStyle: IndicatorLineStyle = .default(colorIndex: 1)
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.rocStyle = rocStyle; self.maStyle = maStyle
    }
    public func normalized() -> ROCParams {
        ROCParams(
            period: ChartIndicatorConfig.clampPeriod(period),
            maPeriod: ChartIndicatorConfig.clampPeriod(maPeriod),
            rocStyle: rocStyle.normalized(), maStyle: maStyle.normalized()
        )
    }
}
