import Foundation

public struct StochRSIParams: Equatable, Hashable, Codable, Sendable {
    public var rsiPeriod: Int
    public var stochPeriod: Int
    public var kSmooth: Int
    public var dSmooth: Int
    public var kStyle: IndicatorLineStyle
    public var dStyle: IndicatorLineStyle
    public static let `default` = StochRSIParams()
    public init(
        rsiPeriod: Int = 14, stochPeriod: Int = 14, kSmooth: Int = 3, dSmooth: Int = 3,
        kStyle: IndicatorLineStyle = .default(colorIndex: 0),
        dStyle: IndicatorLineStyle = .default(colorIndex: 1)
    ) {
        self.rsiPeriod = rsiPeriod; self.stochPeriod = stochPeriod
        self.kSmooth = kSmooth; self.dSmooth = dSmooth
        self.kStyle = kStyle; self.dStyle = dStyle
    }
    public func normalized() -> StochRSIParams {
        StochRSIParams(
            rsiPeriod: ChartIndicatorConfig.clampPeriod(rsiPeriod, min: 2),
            stochPeriod: ChartIndicatorConfig.clampPeriod(stochPeriod, min: 2),
            kSmooth: ChartIndicatorConfig.clampPeriod(kSmooth, min: 1, max: 100),
            dSmooth: ChartIndicatorConfig.clampPeriod(dSmooth, min: 1, max: 100),
            kStyle: kStyle.normalized(), dStyle: dStyle.normalized()
        )
    }
}

public struct VRParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var maPeriod: Int
    public var vrStyle: IndicatorLineStyle
    public var maStyle: IndicatorLineStyle
    public static let `default` = VRParams()
    public init(
        period: Int = 26, maPeriod: Int = 6,
        vrStyle: IndicatorLineStyle = .default(colorIndex: 0),
        maStyle: IndicatorLineStyle = .default(colorIndex: 1)
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.vrStyle = vrStyle; self.maStyle = maStyle
    }
    public func normalized() -> VRParams {
        VRParams(
            period: ChartIndicatorConfig.clampPeriod(period, min: 2),
            maPeriod: ChartIndicatorConfig.clampPeriod(maPeriod),
            vrStyle: vrStyle.normalized(), maStyle: maStyle.normalized()
        )
    }
}

public struct MFIParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var lineStyle: IndicatorLineStyle
    public static let `default` = MFIParams()
    public init(period: Int = 14, lineStyle: IndicatorLineStyle = .default(colorIndex: 1)) {
        self.period = period; self.lineStyle = lineStyle
    }
    public func normalized() -> MFIParams {
        MFIParams(period: ChartIndicatorConfig.clampPeriod(period, min: 2), lineStyle: lineStyle.normalized())
    }
}

public struct CMFParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var lineStyle: IndicatorLineStyle
    public static let `default` = CMFParams()
    public init(period: Int = 20, lineStyle: IndicatorLineStyle = .default(colorIndex: 8)) {
        self.period = period; self.lineStyle = lineStyle
    }
    public func normalized() -> CMFParams {
        CMFParams(period: ChartIndicatorConfig.clampPeriod(period, min: 2), lineStyle: lineStyle.normalized())
    }
}

public struct PSYParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var maPeriod: Int
    public var psyStyle: IndicatorLineStyle
    public var maStyle: IndicatorLineStyle
    public static let `default` = PSYParams()
    public init(
        period: Int = 12, maPeriod: Int = 6,
        psyStyle: IndicatorLineStyle = .default(colorIndex: 0),
        maStyle: IndicatorLineStyle = .default(colorIndex: 1)
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.psyStyle = psyStyle; self.maStyle = maStyle
    }
    public func normalized() -> PSYParams {
        PSYParams(
            period: ChartIndicatorConfig.clampPeriod(period, min: 2),
            maPeriod: ChartIndicatorConfig.clampPeriod(maPeriod),
            psyStyle: psyStyle.normalized(), maStyle: maStyle.normalized()
        )
    }
}

public struct ARBRParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var arStyle: IndicatorLineStyle
    public var brStyle: IndicatorLineStyle
    public static let `default` = ARBRParams()
    public init(
        period: Int = 26,
        arStyle: IndicatorLineStyle = .default(colorIndex: 0),
        brStyle: IndicatorLineStyle = .default(colorIndex: 1)
    ) {
        self.period = period; self.arStyle = arStyle; self.brStyle = brStyle
    }
    public func normalized() -> ARBRParams {
        ARBRParams(
            period: ChartIndicatorConfig.clampPeriod(period, min: 2),
            arStyle: arStyle.normalized(), brStyle: brStyle.normalized()
        )
    }
}

public struct CRParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var ma1Period: Int
    public var ma2Period: Int
    public var ma3Period: Int
    public var crStyle: IndicatorLineStyle
    public var ma1Style: IndicatorLineStyle
    public var ma2Style: IndicatorLineStyle
    public var ma3Style: IndicatorLineStyle
    public static let `default` = CRParams()
    public init(
        period: Int = 26, ma1Period: Int = 10, ma2Period: Int = 20, ma3Period: Int = 40,
        crStyle: IndicatorLineStyle = .default(colorIndex: 6),
        ma1Style: IndicatorLineStyle = .default(colorIndex: 0),
        ma2Style: IndicatorLineStyle = .default(colorIndex: 1),
        ma3Style: IndicatorLineStyle = .default(colorIndex: 2)
    ) {
        self.period = period; self.ma1Period = ma1Period
        self.ma2Period = ma2Period; self.ma3Period = ma3Period
        self.crStyle = crStyle; self.ma1Style = ma1Style
        self.ma2Style = ma2Style; self.ma3Style = ma3Style
    }
    public func normalized() -> CRParams {
        CRParams(
            period: ChartIndicatorConfig.clampPeriod(period, min: 2),
            ma1Period: ChartIndicatorConfig.clampPeriod(ma1Period),
            ma2Period: ChartIndicatorConfig.clampPeriod(ma2Period),
            ma3Period: ChartIndicatorConfig.clampPeriod(ma3Period),
            crStyle: crStyle.normalized(), ma1Style: ma1Style.normalized(),
            ma2Style: ma2Style.normalized(), ma3Style: ma3Style.normalized()
        )
    }
}

public struct EMVParams: Equatable, Hashable, Codable, Sendable {
    public var period: Int
    public var maPeriod: Int
    public var emvStyle: IndicatorLineStyle
    public var maStyle: IndicatorLineStyle
    public static let `default` = EMVParams()
    public init(
        period: Int = 14, maPeriod: Int = 9,
        emvStyle: IndicatorLineStyle = .default(colorIndex: 0),
        maStyle: IndicatorLineStyle = .default(colorIndex: 1)
    ) {
        self.period = period; self.maPeriod = maPeriod
        self.emvStyle = emvStyle; self.maStyle = maStyle
    }
    public func normalized() -> EMVParams {
        EMVParams(
            period: ChartIndicatorConfig.clampPeriod(period, min: 2),
            maPeriod: ChartIndicatorConfig.clampPeriod(maPeriod),
            emvStyle: emvStyle.normalized(), maStyle: maStyle.normalized()
        )
    }
}

public extension ChartIndicatorConfig {
    mutating func resetSubChartIndicator(_ type: SubChartIndicatorType) {
        switch type {
        case .none:
            break
        case .vol, .obv, .vr, .mfi, .cmf, .emv:
            resetVolumeSubIndicator(type)
        case .macd, .atr, .dmi, .dma, .trix, .mtm:
            resetTrendSubIndicator(type)
        case .kdj, .rsi, .wr, .cci, .bias, .roc, .stochRSI:
            resetOscillatorSubIndicator(type)
        case .psy, .arbr, .cr:
            resetSentimentSubIndicator(type)
        }
    }

    private mutating func resetVolumeSubIndicator(_ type: SubChartIndicatorType) {
        switch type {
        case .vol: subChartParams.vol = .default
        case .obv: subChartParams.obv = .default
        case .vr: subChartParams.vr = .default
        case .mfi: subChartParams.mfi = .default
        case .cmf: subChartParams.cmf = .default
        case .emv: subChartParams.emv = .default
        default: break
        }
    }

    private mutating func resetTrendSubIndicator(_ type: SubChartIndicatorType) {
        switch type {
        case .macd: subChartParams.macd = .default
        case .atr: subChartParams.atr = .default
        case .dmi: subChartParams.dmi = .default
        case .dma: subChartParams.dma = .default
        case .trix: subChartParams.trix = .default
        case .mtm: subChartParams.mtm = .default
        default: break
        }
    }

    private mutating func resetOscillatorSubIndicator(_ type: SubChartIndicatorType) {
        switch type {
        case .kdj: subChartParams.kdj = .default
        case .rsi: subChartParams.rsi = .default
        case .wr: subChartParams.wr = .default
        case .cci: subChartParams.cci = .default
        case .bias: subChartParams.bias = .default
        case .roc: subChartParams.roc = .default
        case .stochRSI: subChartParams.stochRSI = .default
        default: break
        }
    }

    private mutating func resetSentimentSubIndicator(_ type: SubChartIndicatorType) {
        switch type {
        case .psy: subChartParams.psy = .default
        case .arbr: subChartParams.arbr = .default
        case .cr: subChartParams.cr = .default
        default: break
        }
    }
}
