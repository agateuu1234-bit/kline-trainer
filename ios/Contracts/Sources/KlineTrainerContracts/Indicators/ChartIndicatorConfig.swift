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
    public var customColorHex: String?
    public var lineWidth: IndicatorLineWidth
    public var dashStyle: IndicatorLineDashStyle

    public init(
        slotIndex: Int,
        isEnabled: Bool,
        period: Int,
        colorIndex: Int,
        customColorHex: String? = nil,
        lineWidth: IndicatorLineWidth = .standard,
        dashStyle: IndicatorLineDashStyle = .solid
    ) {
        self.slotIndex = slotIndex
        self.isEnabled = isEnabled
        self.period = period
        self.colorIndex = colorIndex
        self.customColorHex = IndicatorColorPalette.normalizeHex(customColorHex)
        self.lineWidth = lineWidth
        self.dashStyle = dashStyle
    }

    public var lineStyle: IndicatorLineStyle {
        get {
            IndicatorLineStyle(
                colorIndex: colorIndex,
                customColorHex: customColorHex,
                lineWidth: lineWidth,
                dashStyle: dashStyle
            )
        }
        set {
            colorIndex = newValue.colorIndex
            customColorHex = IndicatorColorPalette.normalizeHex(newValue.customColorHex)
            lineWidth = newValue.lineWidth
            dashStyle = newValue.dashStyle
        }
    }
}

public struct MainChartIndicatorConfig: Equatable, Hashable, Codable, Sendable {
    public var nakedMode: Bool
    public var maLines: [MovingAverageLineConfig]
    public var emaLines: [MovingAverageLineConfig]
    public var wmaLines: [MovingAverageLineConfig]
    public var temaLines: [MovingAverageLineConfig]
    public var hmaLines: [MovingAverageLineConfig]
    public var boll: BOLLConfig
    public var bbi: BBIConfig
    public var sar: SARConfig
    public var superTrend: SuperTrendConfig
    public var kc: KCConfig
    public var dc: DCConfig
    public var env: ENVConfig
    public var vwap: VWAPConfig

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

    public static let defaultWMASlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: false, period: 5, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: false, period: 10, colorIndex: 1),
        MovingAverageLineConfig(slotIndex: 2, isEnabled: false, period: 20, colorIndex: 2),
        MovingAverageLineConfig(slotIndex: 3, isEnabled: false, period: 60, colorIndex: 3)
    ]

    public static let defaultTEMASlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: false, period: 12, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: false, period: 26, colorIndex: 1),
        MovingAverageLineConfig(slotIndex: 2, isEnabled: false, period: 50, colorIndex: 2)
    ]

    public static let defaultHMASlots: [MovingAverageLineConfig] = [
        MovingAverageLineConfig(slotIndex: 0, isEnabled: false, period: 9, colorIndex: 0),
        MovingAverageLineConfig(slotIndex: 1, isEnabled: false, period: 21, colorIndex: 1),
        MovingAverageLineConfig(slotIndex: 2, isEnabled: false, period: 55, colorIndex: 2)
    ]

    public static func defaultMainSlotLines(for type: MainIndicatorType) -> [MovingAverageLineConfig] {
        switch type {
        case .ma: return defaultMASlots
        case .ema: return defaultEMASlots
        case .wma: return defaultWMASlots
        case .tema: return defaultTEMASlots
        case .hma: return defaultHMASlots
        default: return []
        }
    }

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
        boll: BOLLConfig,
        wmaLines: [MovingAverageLineConfig] = defaultWMASlots,
        temaLines: [MovingAverageLineConfig] = defaultTEMASlots,
        hmaLines: [MovingAverageLineConfig] = defaultHMASlots,
        bbi: BBIConfig = .default,
        sar: SARConfig = .default,
        superTrend: SuperTrendConfig = .default,
        kc: KCConfig = .default,
        dc: DCConfig = .default,
        env: ENVConfig = .default,
        vwap: VWAPConfig = .default
    ) {
        self.nakedMode = nakedMode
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

    public var effectiveMALines: [MovingAverageLineConfig] { nakedMode ? [] : maLines.filter(\.isEnabled) }
    public var effectiveEMALines: [MovingAverageLineConfig] { nakedMode ? [] : emaLines.filter(\.isEnabled) }
    public var effectiveWMALines: [MovingAverageLineConfig] { nakedMode ? [] : wmaLines.filter(\.isEnabled) }
    public var effectiveTEMALines: [MovingAverageLineConfig] { nakedMode ? [] : temaLines.filter(\.isEnabled) }
    public var effectiveHMALines: [MovingAverageLineConfig] { nakedMode ? [] : hmaLines.filter(\.isEnabled) }
    public var effectiveBoll: BOLLConfig? { !nakedMode && boll.isEnabled ? boll : nil }
    public var effectiveBBI: BBIConfig? { !nakedMode && bbi.isEnabled ? bbi : nil }
    public var effectiveSAR: SARConfig? { !nakedMode && sar.isEnabled ? sar : nil }
    public var effectiveSuperTrend: SuperTrendConfig? { !nakedMode && superTrend.isEnabled ? superTrend : nil }
    public var effectiveKC: KCConfig? { !nakedMode && kc.isEnabled ? kc : nil }
    public var effectiveDC: DCConfig? { !nakedMode && dc.isEnabled ? dc : nil }
    public var effectiveENV: ENVConfig? { !nakedMode && env.isEnabled ? env : nil }
    public var effectiveVWAP: VWAPConfig? { !nakedMode && vwap.isEnabled ? vwap : nil }

    public func isMainEnabled(_ type: MainIndicatorType) -> Bool {
        if let maEnabled = movingAverageGroupEnabled(type) {
            return maEnabled
        }
        return overlayEntityEnabled(type)
    }

    public mutating func setMainEnabled(_ type: MainIndicatorType, _ enabled: Bool) {
        switch type {
        case .ma: Self.toggleGroup(&maLines, defaultPrimarySlot: 4, enabled: enabled)
        case .ema: Self.toggleGroup(&emaLines, defaultPrimarySlot: 0, enabled: enabled)
        case .wma: Self.toggleGroup(&wmaLines, defaultPrimarySlot: 0, enabled: enabled)
        case .tema: Self.toggleGroup(&temaLines, defaultPrimarySlot: 0, enabled: enabled)
        case .hma: Self.toggleGroup(&hmaLines, defaultPrimarySlot: 0, enabled: enabled)
        default: setOverlayEntityEnabled(type, enabled)
        }
    }

    private func movingAverageGroupEnabled(_ type: MainIndicatorType) -> Bool? {
        switch type {
        case .ma: return maLines.contains(where: \.isEnabled)
        case .ema: return emaLines.contains(where: \.isEnabled)
        case .wma: return wmaLines.contains(where: \.isEnabled)
        case .tema: return temaLines.contains(where: \.isEnabled)
        case .hma: return hmaLines.contains(where: \.isEnabled)
        default: return nil
        }
    }

    private func overlayEntityEnabled(_ type: MainIndicatorType) -> Bool {
        switch type {
        case .boll: return boll.isEnabled
        case .bbi: return bbi.isEnabled
        case .sar: return sar.isEnabled
        case .superTrend: return superTrend.isEnabled
        case .kc: return kc.isEnabled
        case .dc: return dc.isEnabled
        case .env: return env.isEnabled
        case .vwap: return vwap.isEnabled
        case .ma, .ema, .wma, .tema, .hma: return false
        }
    }

    private mutating func setOverlayEntityEnabled(_ type: MainIndicatorType, _ enabled: Bool) {
        switch type {
        case .boll: boll.isEnabled = enabled
        case .bbi: bbi.isEnabled = enabled
        case .sar: sar.isEnabled = enabled
        case .superTrend: superTrend.isEnabled = enabled
        case .kc: kc.isEnabled = enabled
        case .dc: dc.isEnabled = enabled
        case .env: env.isEnabled = enabled
        case .vwap: vwap.isEnabled = enabled
        case .ma, .ema, .wma, .tema, .hma: break
        }
    }

    private static func toggleGroup(
        _ lines: inout [MovingAverageLineConfig],
        defaultPrimarySlot: Int,
        enabled: Bool
    ) {
        if !enabled {
            for idx in lines.indices { lines[idx].isEnabled = false }
            return
        }
        guard !lines.contains(where: \.isEnabled), lines.indices.contains(defaultPrimarySlot) else { return }
        lines[defaultPrimarySlot].isEnabled = true
    }

    public func normalized() -> MainChartIndicatorConfig {
        MainChartIndicatorConfig(
            nakedMode: nakedMode,
            maLines: ChartIndicatorConfig.normalizeSlots(maLines, defaults: Self.defaultMASlots),
            emaLines: ChartIndicatorConfig.normalizeSlots(emaLines, defaults: Self.defaultEMASlots),
            boll: boll.normalized(),
            wmaLines: ChartIndicatorConfig.normalizeSlots(wmaLines, defaults: Self.defaultWMASlots),
            temaLines: ChartIndicatorConfig.normalizeSlots(temaLines, defaults: Self.defaultTEMASlots),
            hmaLines: ChartIndicatorConfig.normalizeSlots(hmaLines, defaults: Self.defaultHMASlots),
            bbi: bbi.normalized(),
            sar: sar.normalized(),
            superTrend: superTrend.normalized(),
            kc: kc.normalized(),
            dc: dc.normalized(),
            env: env.normalized(),
            vwap: vwap.normalized()
        )
    }
}

public enum SubChartIndicatorType: String, Equatable, Hashable, Codable, Sendable, CaseIterable, Identifiable {
    case none
    case vol, obv, vr, mfi, cmf, emv
    case macd, atr, dmi, dma, trix, mtm
    case kdj, rsi, wr, cci, bias, roc, stochRSI
    case psy, arbr, cr

    public var id: String { rawValue }

    private static let titles: [SubChartIndicatorType: (display: String, short: String)] = [
        .none: ("无", "无"),
        .vol: ("VOL 成交量", "VOL"),
        .obv: ("OBV", "OBV"),
        .vr: ("VR 成交量比率", "VR"),
        .mfi: ("MFI 资金流量", "MFI"),
        .cmf: ("CMF 蔡金资金流", "CMF"),
        .emv: ("EMV 简易波动", "EMV"),
        .macd: ("MACD", "MACD"),
        .atr: ("ATR", "ATR"),
        .dmi: ("DMI 趋向指标", "DMI"),
        .dma: ("DMA 平行线差", "DMA"),
        .trix: ("TRIX 三重平滑", "TRIX"),
        .mtm: ("MTM 动量", "MTM"),
        .kdj: ("KDJ", "KDJ"),
        .rsi: ("RSI", "RSI"),
        .wr: ("WR 威廉", "WR"),
        .cci: ("CCI 顺势指标", "CCI"),
        .bias: ("BIAS 乖离率", "BIAS"),
        .roc: ("ROC 变动率", "ROC"),
        .stochRSI: ("StochRSI 随机强弱", "StochRSI"),
        .psy: ("PSY 心理线", "PSY"),
        .arbr: ("ARBR 人气意愿", "ARBR"),
        .cr: ("CR 能量指标", "CR")
    ]

    public var displayName: String { Self.titles[self]?.display ?? rawValue.uppercased() }
    public var shortTitle: String { Self.titles[self]?.short ?? rawValue.uppercased() }
}

public struct SubChartIndicatorParams: Equatable, Hashable, Codable, Sendable {
    public var vol: VOLParams
    public var macd: MACDParams
    public var kdj: KDJParams
    public var rsi: RSIParams
    public var wr: WRParams
    public var atr: ATRParams
    public var obv: OBVParams
    public var cci: CCIParams
    public var dmi: DMIParams
    public var bias: BIASParams
    public var dma: DMAParams
    public var trix: TRIXParams
    public var mtm: MTMParams
    public var roc: ROCParams
    public var stochRSI: StochRSIParams
    public var vr: VRParams
    public var mfi: MFIParams
    public var cmf: CMFParams
    public var psy: PSYParams
    public var arbr: ARBRParams
    public var cr: CRParams
    public var emv: EMVParams

    public static let `default` = SubChartIndicatorParams(
        vol: .default, macd: .default, kdj: .default, rsi: .default, wr: .default, atr: .default, obv: .default
    )

    public init(
        vol: VOLParams,
        macd: MACDParams,
        kdj: KDJParams,
        rsi: RSIParams,
        wr: WRParams,
        atr: ATRParams,
        obv: OBVParams,
        cci: CCIParams = .default,
        dmi: DMIParams = .default,
        bias: BIASParams = .default,
        dma: DMAParams = .default,
        trix: TRIXParams = .default,
        mtm: MTMParams = .default,
        roc: ROCParams = .default,
        stochRSI: StochRSIParams = .default,
        vr: VRParams = .default,
        mfi: MFIParams = .default,
        cmf: CMFParams = .default,
        psy: PSYParams = .default,
        arbr: ARBRParams = .default,
        cr: CRParams = .default,
        emv: EMVParams = .default
    ) {
        self.vol = vol; self.macd = macd; self.kdj = kdj; self.rsi = rsi
        self.wr = wr; self.atr = atr; self.obv = obv; self.cci = cci
        self.dmi = dmi; self.bias = bias; self.dma = dma; self.trix = trix
        self.mtm = mtm; self.roc = roc; self.stochRSI = stochRSI; self.vr = vr
        self.mfi = mfi; self.cmf = cmf; self.psy = psy; self.arbr = arbr
        self.cr = cr; self.emv = emv
    }

    public func normalized() -> SubChartIndicatorParams {
        SubChartIndicatorParams(
            vol: vol.normalized(), macd: macd.normalized(), kdj: kdj.normalized(),
            rsi: rsi.normalized(), wr: wr.normalized(), atr: atr.normalized(), obv: obv.normalized(),
            cci: cci.normalized(), dmi: dmi.normalized(), bias: bias.normalized(), dma: dma.normalized(),
            trix: trix.normalized(), mtm: mtm.normalized(), roc: roc.normalized(), stochRSI: stochRSI.normalized(),
            vr: vr.normalized(), mfi: mfi.normalized(), cmf: cmf.normalized(), psy: psy.normalized(),
            arbr: arbr.normalized(), cr: cr.normalized(), emv: emv.normalized()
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

    public var subChartCount: Int { activeSubCharts.count }

    public static func normalizeColorIndex(_ raw: Int) -> Int {
        IndicatorColorPalette.normalizedIndex(raw)
    }

    static func clampPeriod(_ value: Int, min lower: Int = minPeriod, max upper: Int = maxPeriod) -> Int {
        min(max(value, lower), upper)
    }

    static func clampFinite(
        _ value: Double,
        min lower: Double,
        max upper: Double,
        fallback: Double,
        scale: Double
    ) -> Double {
        let raw = value.isFinite ? value : fallback
        let clamped = min(max(raw, lower), upper)
        return (clamped * scale).rounded() / scale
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
        if !maPeriods.isEmpty { parts.append(maPeriods.prefix(2).joined(separator: "/")) }
        if !emaPeriods.isEmpty { parts.append(emaPeriods.prefix(2).joined(separator: "/")) }
        if !main.effectiveWMALines.isEmpty { parts.append("WMA") }
        if !main.effectiveTEMALines.isEmpty { parts.append("TEMA") }
        if !main.effectiveHMALines.isEmpty { parts.append("HMA") }
        if main.effectiveBoll != nil { parts.append("BOLL") }
        appendExtraOverlaySummaries(to: &parts)
        let mainText = parts.isEmpty ? "裸K" : parts.prefix(3).joined(separator: "·")
        return "\(mainText) · \(subText)"
    }

    private func appendExtraOverlaySummaries(to parts: inout [String]) {
        if main.effectiveBBI != nil { parts.append("BBI") }
        if main.effectiveSAR != nil { parts.append("SAR") }
        if main.effectiveSuperTrend != nil { parts.append("ST") }
        if main.effectiveKC != nil { parts.append("KC") }
        if main.effectiveDC != nil { parts.append("DC") }
        if main.effectiveENV != nil { parts.append("ENV") }
        if main.effectiveVWAP != nil { parts.append("VWAP") }
    }

    static func normalizeSlots(
        _ input: [MovingAverageLineConfig],
        defaults: [MovingAverageLineConfig]
    ) -> [MovingAverageLineConfig] {
        defaults.indices.map { index in
            let def = defaults[index]
            guard index < input.count else { return def }
            let raw = input[index]
            return MovingAverageLineConfig(
                slotIndex: def.slotIndex,
                isEnabled: raw.isEnabled,
                period: clampPeriod(raw.period),
                colorIndex: normalizeColorIndex(raw.colorIndex),
                customColorHex: IndicatorColorPalette.normalizeHex(raw.customColorHex),
                lineWidth: raw.lineWidth,
                dashStyle: raw.dashStyle
            )
        }
    }
}
