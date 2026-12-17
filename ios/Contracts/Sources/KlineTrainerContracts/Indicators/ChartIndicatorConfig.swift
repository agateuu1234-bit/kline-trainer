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
    var box: IndicatorCoWBox<MainChartIndicatorStorage>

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

    public static func normalizeMainOrder(_ input: [MainIndicatorType]) -> [MainIndicatorType] {
        var seen: Set<MainIndicatorType> = []
        var result: [MainIndicatorType] = []
        for item in input where seen.insert(item).inserted {
            result.append(item)
        }
        for item in MainIndicatorType.allCases where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    public var enabledMainTypesInOrder: [MainIndicatorType] {
        Self.normalizeMainOrder(mainOrder).filter { isMainEnabled($0) }
    }

    public mutating func toggleMainIndicator(_ type: MainIndicatorType) {
        if isMainEnabled(type) {
            setMainEnabled(type, false)
            return
        }
        setMainEnabled(type, true)
        let normalized = Self.normalizeMainOrder(mainOrder)
        let otherEnabled = normalized.filter { $0 != type && isMainEnabled($0) }
        let disabled = normalized.filter { !isMainEnabled($0) }
        mainOrder = otherEnabled + [type] + disabled
    }

    public mutating func moveEnabledMainIndicators(from source: IndexSet, to destination: Int) {
        let normalized = Self.normalizeMainOrder(mainOrder)
        var enabled = normalized.filter { isMainEnabled($0) }
        let disabled = normalized.filter { !isMainEnabled($0) }
        enabled.move(fromOffsets: source, toOffset: destination)
        mainOrder = enabled + disabled
    }

    public mutating func disableAllMainIndicators() {
        for type in MainIndicatorType.allCases {
            setMainEnabled(type, false)
        }
    }

    public init(
        nakedMode: Bool,
        mainOrder: [MainIndicatorType] = MainIndicatorType.allCases,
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
        self.box = IndicatorCoWBox(
            MainChartIndicatorStorage(
                nakedMode: nakedMode,
                mainOrder: mainOrder,
                maLines: maLines,
                emaLines: emaLines,
                wmaLines: wmaLines,
                temaLines: temaLines,
                hmaLines: hmaLines,
                boll: boll,
                bbi: bbi,
                sar: sar,
                superTrend: superTrend,
                kc: kc,
                dc: dc,
                env: env,
                vwap: vwap
            )
        )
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
            mainOrder: Self.normalizeMainOrder(mainOrder),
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
    var box: IndicatorCoWBox<SubChartIndicatorStorage>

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
        self.box = IndicatorCoWBox(
            SubChartIndicatorStorage(
                vol: vol, macd: macd, kdj: kdj, rsi: rsi,
                wr: wr, atr: atr, obv: obv, cci: cci,
                dmi: dmi, bias: bias, dma: dma, trix: trix,
                mtm: mtm, roc: roc, stochRSI: stochRSI, vr: vr,
                mfi: mfi, cmf: cmf, psy: psy, arbr: arbr,
                cr: cr, emv: emv
            )
        )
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

public struct ChartIndicatorConfig: Equatable, Hashable, Sendable {
    public static let minPeriod = 1
    public static let maxPeriod = 500
    public static let periodRange: ClosedRange<Int> = minPeriod...maxPeriod

    public var main: MainChartIndicatorConfig
    public var subChartSlots: [SubChartSlotConfig] {
        didSet {
            let norm = Self.normalizeSubChartSlots(subChartSlots)
            if subChartSlots != norm {
                subChartSlots = norm
            }
        }
    }
    public var subChartParams: SubChartIndicatorParams
    var vpvrBox: IndicatorCoWBox<VPVRConfig>

    public var vpvr: VPVRConfig {
        get { vpvrBox.value }
        set { vpvrBox.value = newValue }
    }

    public var subChart1: SubChartIndicatorType {
        get { subChartSlots.indices.contains(0) ? subChartSlots[0].activeType : .none }
        set { setLegacySubChartSlot(0, newValue) }
    }

    public var subChart2: SubChartIndicatorType {
        get { subChartSlots.indices.contains(1) ? subChartSlots[1].activeType : .none }
        set { setLegacySubChartSlot(1, newValue) }
    }

    public static let `default` = ChartIndicatorConfig(
        main: .default,
        subChartSlots: defaultSubChartSlots,
        subChartParams: .default,
        vpvr: .default
    )

    public init(
        main: MainChartIndicatorConfig,
        subChart1: SubChartIndicatorType,
        subChart2: SubChartIndicatorType,
        subChartParams: SubChartIndicatorParams,
        vpvr: VPVRConfig = .default
    ) {
        self.main = main
        self.subChartSlots = Self.legacySubChartSlots(subChart1: subChart1, subChart2: subChart2)
        self.subChartParams = subChartParams
        self.vpvrBox = IndicatorCoWBox(vpvr)
    }

    public init(
        main: MainChartIndicatorConfig,
        subChartSlots: [SubChartSlotConfig],
        subChartParams: SubChartIndicatorParams,
        vpvr: VPVRConfig = .default
    ) {
        self.main = main
        self.subChartSlots = Self.normalizeSubChartSlots(subChartSlots)
        self.subChartParams = subChartParams
        self.vpvrBox = IndicatorCoWBox(vpvr)
    }

    public var activeSubCharts: [SubChartIndicatorType] {
        activeSubChartEntries.map(\.type)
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
            subChartSlots: Self.normalizeSubChartSlots(subChartSlots),
            subChartParams: subChartParams.normalized(),
            vpvr: vpvr.normalized()
        )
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
