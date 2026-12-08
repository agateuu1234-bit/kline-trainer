import Foundation

struct IndicatorCoWBox<Value: Equatable & Hashable & Sendable>: Equatable, Hashable, Sendable {
    private final class Ref: @unchecked Sendable {
        var value: Value

        init(_ value: Value) {
            self.value = value
        }
    }

    private var ref: Ref

    init(_ value: Value) {
        self.ref = Ref(value)
    }

    var value: Value {
        get { ref.value }
        set {
            if !isKnownUniquelyReferenced(&ref) {
                ref = Ref(newValue)
            } else {
                ref.value = newValue
            }
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ref === rhs.ref || lhs.ref.value == rhs.ref.value
    }

    func hash(into hasher: inout Hasher) {
        ref.value.hash(into: &hasher)
    }
}

struct MainChartIndicatorStorage: Equatable, Hashable, Codable, Sendable {
    var nakedMode: Bool
    var mainOrder: [MainIndicatorType]
    var maLines: [MovingAverageLineConfig]
    var emaLines: [MovingAverageLineConfig]
    var wmaLines: [MovingAverageLineConfig]
    var temaLines: [MovingAverageLineConfig]
    var hmaLines: [MovingAverageLineConfig]
    var boll: BOLLConfig
    var bbi: BBIConfig
    var sar: SARConfig
    var superTrend: SuperTrendConfig
    var kc: KCConfig
    var dc: DCConfig
    var env: ENVConfig
    var vwap: VWAPConfig

    enum CodingKeys: String, CodingKey {
        case nakedMode, mainOrder, maLines, emaLines, wmaLines, temaLines, hmaLines
        case boll, bbi, sar, superTrend, kc, dc, env, vwap
    }

    init(
        nakedMode: Bool,
        mainOrder: [MainIndicatorType] = MainIndicatorType.allCases,
        maLines: [MovingAverageLineConfig],
        emaLines: [MovingAverageLineConfig],
        wmaLines: [MovingAverageLineConfig],
        temaLines: [MovingAverageLineConfig],
        hmaLines: [MovingAverageLineConfig],
        boll: BOLLConfig,
        bbi: BBIConfig,
        sar: SARConfig,
        superTrend: SuperTrendConfig,
        kc: KCConfig,
        dc: DCConfig,
        env: ENVConfig,
        vwap: VWAPConfig
    ) {
        self.nakedMode = nakedMode
        self.mainOrder = MainChartIndicatorConfig.normalizeMainOrder(mainOrder)
        self.maLines = maLines
        self.emaLines = emaLines
        self.wmaLines = wmaLines
        self.temaLines = temaLines
        self.hmaLines = hmaLines
        self.boll = boll
        self.bbi = bbi
        self.sar = sar
        self.superTrend = superTrend
        self.kc = kc
        self.dc = dc
        self.env = env
        self.vwap = vwap
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nakedMode = try c.decode(Bool.self, forKey: .nakedMode)
        mainOrder = MainChartIndicatorConfig.normalizeMainOrder(
            (try c.decodeIfPresent([MainIndicatorType].self, forKey: .mainOrder)) ?? MainIndicatorType.allCases
        )
        maLines = try c.decode([MovingAverageLineConfig].self, forKey: .maLines)
        emaLines = try c.decode([MovingAverageLineConfig].self, forKey: .emaLines)
        wmaLines = try c.decode([MovingAverageLineConfig].self, forKey: .wmaLines)
        temaLines = try c.decode([MovingAverageLineConfig].self, forKey: .temaLines)
        hmaLines = try c.decode([MovingAverageLineConfig].self, forKey: .hmaLines)
        boll = try c.decode(BOLLConfig.self, forKey: .boll)
        bbi = try c.decode(BBIConfig.self, forKey: .bbi)
        sar = try c.decode(SARConfig.self, forKey: .sar)
        superTrend = try c.decode(SuperTrendConfig.self, forKey: .superTrend)
        kc = try c.decode(KCConfig.self, forKey: .kc)
        dc = try c.decode(DCConfig.self, forKey: .dc)
        env = try c.decode(ENVConfig.self, forKey: .env)
        vwap = try c.decode(VWAPConfig.self, forKey: .vwap)
    }
}

struct SubChartIndicatorStorage: Equatable, Hashable, Codable, Sendable {
    var vol: VOLParams
    var macd: MACDParams
    var kdj: KDJParams
    var rsi: RSIParams
    var wr: WRParams
    var atr: ATRParams
    var obv: OBVParams
    var cci: CCIParams
    var dmi: DMIParams
    var bias: BIASParams
    var dma: DMAParams
    var trix: TRIXParams
    var mtm: MTMParams
    var roc: ROCParams
    var stochRSI: StochRSIParams
    var vr: VRParams
    var mfi: MFIParams
    var cmf: CMFParams
    var psy: PSYParams
    var arbr: ARBRParams
    var cr: CRParams
    var emv: EMVParams
}

extension MainChartIndicatorConfig {
    public init(from decoder: Decoder) throws {
        self.box = IndicatorCoWBox(try MainChartIndicatorStorage(from: decoder))
    }

    public func encode(to encoder: Encoder) throws {
        try box.value.encode(to: encoder)
    }

    public var nakedMode: Bool {
        get { box.value.nakedMode }
        set { box.value.nakedMode = newValue }
    }

    public var mainOrder: [MainIndicatorType] {
        get { box.value.mainOrder }
        set { box.value.mainOrder = MainChartIndicatorConfig.normalizeMainOrder(newValue) }
    }

    public var maLines: [MovingAverageLineConfig] {
        get { box.value.maLines }
        set { box.value.maLines = newValue }
    }

    public var emaLines: [MovingAverageLineConfig] {
        get { box.value.emaLines }
        set { box.value.emaLines = newValue }
    }

    public var wmaLines: [MovingAverageLineConfig] {
        get { box.value.wmaLines }
        set { box.value.wmaLines = newValue }
    }

    public var temaLines: [MovingAverageLineConfig] {
        get { box.value.temaLines }
        set { box.value.temaLines = newValue }
    }

    public var hmaLines: [MovingAverageLineConfig] {
        get { box.value.hmaLines }
        set { box.value.hmaLines = newValue }
    }

    public var boll: BOLLConfig {
        get { box.value.boll }
        set { box.value.boll = newValue }
    }

    public var bbi: BBIConfig {
        get { box.value.bbi }
        set { box.value.bbi = newValue }
    }

    public var sar: SARConfig {
        get { box.value.sar }
        set { box.value.sar = newValue }
    }

    public var superTrend: SuperTrendConfig {
        get { box.value.superTrend }
        set { box.value.superTrend = newValue }
    }

    public var kc: KCConfig {
        get { box.value.kc }
        set { box.value.kc = newValue }
    }

    public var dc: DCConfig {
        get { box.value.dc }
        set { box.value.dc = newValue }
    }

    public var env: ENVConfig {
        get { box.value.env }
        set { box.value.env = newValue }
    }

    public var vwap: VWAPConfig {
        get { box.value.vwap }
        set { box.value.vwap = newValue }
    }
}

extension SubChartIndicatorParams {
    public init(from decoder: Decoder) throws {
        self.box = IndicatorCoWBox(try SubChartIndicatorStorage(from: decoder))
    }

    public func encode(to encoder: Encoder) throws {
        try box.value.encode(to: encoder)
    }

    public var vol: VOLParams {
        get { box.value.vol }
        set { box.value.vol = newValue }
    }

    public var macd: MACDParams {
        get { box.value.macd }
        set { box.value.macd = newValue }
    }

    public var kdj: KDJParams {
        get { box.value.kdj }
        set { box.value.kdj = newValue }
    }

    public var rsi: RSIParams {
        get { box.value.rsi }
        set { box.value.rsi = newValue }
    }

    public var wr: WRParams {
        get { box.value.wr }
        set { box.value.wr = newValue }
    }

    public var atr: ATRParams {
        get { box.value.atr }
        set { box.value.atr = newValue }
    }

    public var obv: OBVParams {
        get { box.value.obv }
        set { box.value.obv = newValue }
    }

    public var cci: CCIParams {
        get { box.value.cci }
        set { box.value.cci = newValue }
    }

    public var dmi: DMIParams {
        get { box.value.dmi }
        set { box.value.dmi = newValue }
    }

    public var bias: BIASParams {
        get { box.value.bias }
        set { box.value.bias = newValue }
    }

    public var dma: DMAParams {
        get { box.value.dma }
        set { box.value.dma = newValue }
    }

    public var trix: TRIXParams {
        get { box.value.trix }
        set { box.value.trix = newValue }
    }

    public var mtm: MTMParams {
        get { box.value.mtm }
        set { box.value.mtm = newValue }
    }

    public var roc: ROCParams {
        get { box.value.roc }
        set { box.value.roc = newValue }
    }

    public var stochRSI: StochRSIParams {
        get { box.value.stochRSI }
        set { box.value.stochRSI = newValue }
    }

    public var vr: VRParams {
        get { box.value.vr }
        set { box.value.vr = newValue }
    }

    public var mfi: MFIParams {
        get { box.value.mfi }
        set { box.value.mfi = newValue }
    }

    public var cmf: CMFParams {
        get { box.value.cmf }
        set { box.value.cmf = newValue }
    }

    public var psy: PSYParams {
        get { box.value.psy }
        set { box.value.psy = newValue }
    }

    public var arbr: ARBRParams {
        get { box.value.arbr }
        set { box.value.arbr = newValue }
    }

    public var cr: CRParams {
        get { box.value.cr }
        set { box.value.cr = newValue }
    }

    public var emv: EMVParams {
        get { box.value.emv }
        set { box.value.emv = newValue }
    }
}
