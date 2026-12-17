import Foundation
import os.log

extension ChartIndicatorConfig: Codable {
    enum CodingKeys: String, CodingKey {
        case main, subChartSlots, subChart1, subChart2, subChartParams, vpvr
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.main = try c.decode(MainChartIndicatorConfig.self, forKey: .main)
        self.subChartParams = try c.decode(SubChartIndicatorParams.self, forKey: .subChartParams)
        if let slots = try c.decodeIfPresent([SubChartSlotConfig].self, forKey: .subChartSlots) {
            self.subChartSlots = Self.normalizeSubChartSlots(slots)
        } else {
            let s1 = (try c.decodeIfPresent(SubChartIndicatorType.self, forKey: .subChart1)) ?? .vol
            let s2 = (try c.decodeIfPresent(SubChartIndicatorType.self, forKey: .subChart2)) ?? .macd
            self.subChartSlots = Self.legacySubChartSlots(subChart1: s1, subChart2: s2)
        }
        self.vpvrBox = IndicatorCoWBox((try c.decodeIfPresent(VPVRConfig.self, forKey: .vpvr)) ?? .default)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(main, forKey: .main)
        try c.encode(Self.normalizeSubChartSlots(subChartSlots), forKey: .subChartSlots)
        try c.encode(subChart1, forKey: .subChart1)
        try c.encode(subChart2, forKey: .subChart2)
        try c.encode(subChartParams, forKey: .subChartParams)
        try c.encode(vpvr, forKey: .vpvr)
    }
}

public extension ChartIndicatorConfig {
    private static let codingLogger = Logger(subsystem: "kline.trainer", category: "chart-indicators")

    func encodeJSONString() -> String? {
        let normalizedSelf = normalized()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(normalizedSelf) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func decodeTolerant(from raw: String?) -> ChartIndicatorConfig {
        guard let raw else { return .default }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return .default }
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            codingLogger.warning("decodeTolerant: malformed root JSON for chart_indicator_config; using default")
            return .default
        }
        return ChartIndicatorConfig(
            main: decodeMain(root["main"]),
            subChartSlots: decodeSubChartSlots(from: root),
            subChartParams: decodeSubParams(root["subChartParams"]),
            vpvr: decodeVPVR(root["vpvr"])
        ).normalized()
    }
}

private extension ChartIndicatorConfig {
    static func decodeVPVR(_ raw: Any?) -> VPVRConfig {
        let def = VPVRConfig.default
        guard let dict = raw as? [String: Any] else { return def }
        return VPVRConfig(
            isEnabled: decodeStrictBool(dict["isEnabled"]) ?? def.isEnabled,
            bucketCount: decodeStrictInt(dict["bucketCount"]) ?? def.bucketCount
        )
    }

    static func decodeSubParams(_ raw: Any?) -> SubChartIndicatorParams {
        let def = SubChartIndicatorParams.default
        guard let dict = raw as? [String: Any] else { return def }
        let volDict = dict["vol"] as? [String: Any]
        let rsiDict = dict["rsi"] as? [String: Any]
        let wrDict = dict["wr"] as? [String: Any]
        let biasDict = dict["bias"] as? [String: Any]
        return SubChartIndicatorParams(
            vol: VOLParams(maLines: decodeSlots(volDict?["maLines"], defaults: def.vol.maLines)),
            macd: decodeMACD(dict["macd"]),
            kdj: decodeKDJ(dict["kdj"]),
            rsi: RSIParams(lines: decodeSlots(rsiDict?["lines"], defaults: def.rsi.lines)),
            wr: WRParams(lines: decodeSlots(wrDict?["lines"], defaults: def.wr.lines)),
            atr: decodeATR(dict["atr"]),
            obv: decodeOBV(dict["obv"]),
            cci: decodeCCI(dict["cci"]),
            dmi: decodeDMI(dict["dmi"]),
            bias: BIASParams(lines: decodeSlots(biasDict?["lines"], defaults: def.bias.lines)),
            dma: decodeDMA(dict["dma"]),
            trix: decodeTRIX(dict["trix"]),
            mtm: decodeMTM(dict["mtm"]),
            roc: decodeROC(dict["roc"]),
            stochRSI: decodeStochRSI(dict["stochRSI"]),
            vr: decodeVR(dict["vr"]),
            mfi: decodeMFI(dict["mfi"]),
            cmf: decodeCMF(dict["cmf"]),
            psy: decodePSY(dict["psy"]),
            arbr: decodeARBR(dict["arbr"]),
            cr: decodeCR(dict["cr"]),
            emv: decodeEMV(dict["emv"])
        )
    }

    static func decodeMACD(_ raw: Any?) -> MACDParams {
        let def = MACDParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return MACDParams(
            fast: decodeStrictInt(dict["fast"]) ?? def.fast,
            slow: decodeStrictInt(dict["slow"]) ?? def.slow,
            signal: decodeStrictInt(dict["signal"]) ?? def.signal,
            difStyle: decodeLineStyle(dict["difStyle"], fallback: def.difStyle),
            deaStyle: decodeLineStyle(dict["deaStyle"], fallback: def.deaStyle)
        )
    }

    static func decodeKDJ(_ raw: Any?) -> KDJParams {
        let def = KDJParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return KDJParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            kSmooth: decodeStrictInt(dict["kSmooth"]) ?? def.kSmooth,
            dSmooth: decodeStrictInt(dict["dSmooth"]) ?? def.dSmooth,
            kStyle: decodeLineStyle(dict["kStyle"], fallback: def.kStyle),
            dStyle: decodeLineStyle(dict["dStyle"], fallback: def.dStyle),
            jStyle: decodeLineStyle(dict["jStyle"], fallback: def.jStyle)
        )
    }

    static func decodeATR(_ raw: Any?) -> ATRParams {
        let def = ATRParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return ATRParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            lineStyle: decodeLineStyle(dict["lineStyle"], fallback: def.lineStyle)
        )
    }

    static func decodeOBV(_ raw: Any?) -> OBVParams {
        let def = OBVParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return OBVParams(
            maEnabled: decodeStrictBool(dict["maEnabled"]) ?? def.maEnabled,
            maPeriod: decodeStrictInt(dict["maPeriod"]) ?? def.maPeriod,
            obvStyle: decodeLineStyle(dict["obvStyle"], fallback: def.obvStyle),
            maStyle: decodeLineStyle(dict["maStyle"], fallback: def.maStyle)
        )
    }

    static func decodeCCI(_ raw: Any?) -> CCIParams {
        let def = CCIParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return CCIParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            lineStyle: decodeLineStyle(dict["lineStyle"], fallback: def.lineStyle)
        )
    }

    static func decodeDMI(_ raw: Any?) -> DMIParams {
        let def = DMIParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return DMIParams(
            diPeriod: decodeStrictInt(dict["diPeriod"]) ?? def.diPeriod,
            adxPeriod: decodeStrictInt(dict["adxPeriod"]) ?? def.adxPeriod,
            pdiStyle: decodeLineStyle(dict["pdiStyle"], fallback: def.pdiStyle),
            mdiStyle: decodeLineStyle(dict["mdiStyle"], fallback: def.mdiStyle),
            adxStyle: decodeLineStyle(dict["adxStyle"], fallback: def.adxStyle),
            adxrStyle: decodeLineStyle(dict["adxrStyle"], fallback: def.adxrStyle)
        )
    }

    static func decodeDMA(_ raw: Any?) -> DMAParams {
        let def = DMAParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return DMAParams(
            shortPeriod: decodeStrictInt(dict["shortPeriod"]) ?? def.shortPeriod,
            longPeriod: decodeStrictInt(dict["longPeriod"]) ?? def.longPeriod,
            signalPeriod: decodeStrictInt(dict["signalPeriod"]) ?? def.signalPeriod,
            difStyle: decodeLineStyle(dict["difStyle"], fallback: def.difStyle),
            amaStyle: decodeLineStyle(dict["amaStyle"], fallback: def.amaStyle)
        )
    }

    static func decodeTRIX(_ raw: Any?) -> TRIXParams {
        let def = TRIXParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return TRIXParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            signalPeriod: decodeStrictInt(dict["signalPeriod"]) ?? def.signalPeriod,
            trixStyle: decodeLineStyle(dict["trixStyle"], fallback: def.trixStyle),
            trmaStyle: decodeLineStyle(dict["trmaStyle"], fallback: def.trmaStyle)
        )
    }

    static func decodeMTM(_ raw: Any?) -> MTMParams {
        let def = MTMParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return MTMParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            maPeriod: decodeStrictInt(dict["maPeriod"]) ?? def.maPeriod,
            mtmStyle: decodeLineStyle(dict["mtmStyle"], fallback: def.mtmStyle),
            maStyle: decodeLineStyle(dict["maStyle"], fallback: def.maStyle)
        )
    }

    static func decodeROC(_ raw: Any?) -> ROCParams {
        let def = ROCParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return ROCParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            maPeriod: decodeStrictInt(dict["maPeriod"]) ?? def.maPeriod,
            rocStyle: decodeLineStyle(dict["rocStyle"], fallback: def.rocStyle),
            maStyle: decodeLineStyle(dict["maStyle"], fallback: def.maStyle)
        )
    }

    static func decodeStochRSI(_ raw: Any?) -> StochRSIParams {
        let def = StochRSIParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return StochRSIParams(
            rsiPeriod: decodeStrictInt(dict["rsiPeriod"]) ?? def.rsiPeriod,
            stochPeriod: decodeStrictInt(dict["stochPeriod"]) ?? def.stochPeriod,
            kSmooth: decodeStrictInt(dict["kSmooth"]) ?? def.kSmooth,
            dSmooth: decodeStrictInt(dict["dSmooth"]) ?? def.dSmooth,
            kStyle: decodeLineStyle(dict["kStyle"], fallback: def.kStyle),
            dStyle: decodeLineStyle(dict["dStyle"], fallback: def.dStyle)
        )
    }

    static func decodeVR(_ raw: Any?) -> VRParams {
        let def = VRParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return VRParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            maPeriod: decodeStrictInt(dict["maPeriod"]) ?? def.maPeriod,
            vrStyle: decodeLineStyle(dict["vrStyle"], fallback: def.vrStyle),
            maStyle: decodeLineStyle(dict["maStyle"], fallback: def.maStyle)
        )
    }

    static func decodeMFI(_ raw: Any?) -> MFIParams {
        let def = MFIParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return MFIParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            lineStyle: decodeLineStyle(dict["lineStyle"], fallback: def.lineStyle)
        )
    }

    static func decodeCMF(_ raw: Any?) -> CMFParams {
        let def = CMFParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return CMFParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            lineStyle: decodeLineStyle(dict["lineStyle"], fallback: def.lineStyle)
        )
    }

    static func decodePSY(_ raw: Any?) -> PSYParams {
        let def = PSYParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return PSYParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            maPeriod: decodeStrictInt(dict["maPeriod"]) ?? def.maPeriod,
            psyStyle: decodeLineStyle(dict["psyStyle"], fallback: def.psyStyle),
            maStyle: decodeLineStyle(dict["maStyle"], fallback: def.maStyle)
        )
    }

    static func decodeARBR(_ raw: Any?) -> ARBRParams {
        let def = ARBRParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return ARBRParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            arStyle: decodeLineStyle(dict["arStyle"], fallback: def.arStyle),
            brStyle: decodeLineStyle(dict["brStyle"], fallback: def.brStyle)
        )
    }

    static func decodeCR(_ raw: Any?) -> CRParams {
        let def = CRParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return CRParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            ma1Period: decodeStrictInt(dict["ma1Period"]) ?? def.ma1Period,
            ma2Period: decodeStrictInt(dict["ma2Period"]) ?? def.ma2Period,
            ma3Period: decodeStrictInt(dict["ma3Period"]) ?? def.ma3Period,
            crStyle: decodeLineStyle(dict["crStyle"], fallback: def.crStyle),
            ma1Style: decodeLineStyle(dict["ma1Style"], fallback: def.ma1Style),
            ma2Style: decodeLineStyle(dict["ma2Style"], fallback: def.ma2Style),
            ma3Style: decodeLineStyle(dict["ma3Style"], fallback: def.ma3Style)
        )
    }

    static func decodeEMV(_ raw: Any?) -> EMVParams {
        let def = EMVParams.default
        guard let dict = raw as? [String: Any] else { return def }
        return EMVParams(
            period: decodeStrictInt(dict["period"]) ?? def.period,
            maPeriod: decodeStrictInt(dict["maPeriod"]) ?? def.maPeriod,
            emvStyle: decodeLineStyle(dict["emvStyle"], fallback: def.emvStyle),
            maStyle: decodeLineStyle(dict["maStyle"], fallback: def.maStyle)
        )
    }
}
