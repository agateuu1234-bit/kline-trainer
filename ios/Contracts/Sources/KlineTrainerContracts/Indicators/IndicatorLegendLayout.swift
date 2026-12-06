import CoreGraphics
import Foundation

public struct IndicatorLegendItem: Equatable, Sendable {
    public let text: String
    public let colorRole: IndicatorColorRole

    public init(text: String, colorRole: IndicatorColorRole) {
        self.text = text
        self.colorRole = colorRole
    }

    public func resolvedColor(for scheme: AppColorScheme) -> AppColorRGBA {
        colorRole.rgba(for: scheme)
    }
}

public struct IndicatorLegendRow: Equatable, Sendable {
    public let items: [IndicatorLegendItem]
    public let frame: CGRect

    public init(items: [IndicatorLegendItem], frame: CGRect) {
        self.items = items
        self.frame = frame
    }
}

public struct SubChartLegendRow: Equatable, Sendable {
    public let slotIndex: Int
    public let title: String
    public let frame: CGRect
    public let items: [IndicatorLegendItem]

    public init(slotIndex: Int, title: String, frame: CGRect, items: [IndicatorLegendItem]) {
        self.slotIndex = slotIndex
        self.title = title
        self.frame = frame
        self.items = items
    }
}

public struct IndicatorLegendData: Equatable, Sendable {
    public let mainItems: [IndicatorLegendItem]
    public let mainRows: [IndicatorLegendRow]
    public let mainSafeBandHeight: CGFloat
    public let mainHitRect: CGRect
    public let hasMainOverflow: Bool
    public let isMainExpanded: Bool
    public let subChartRows: [SubChartLegendRow]

    public static let empty = IndicatorLegendData(mainItems: [], subChartRows: [])

    public init(
        mainItems: [IndicatorLegendItem],
        subChartRows: [SubChartLegendRow],
        mainRows: [IndicatorLegendRow] = [],
        mainSafeBandHeight: CGFloat = 0,
        mainHitRect: CGRect = .zero,
        hasMainOverflow: Bool = false,
        isMainExpanded: Bool = false
    ) {
        self.mainItems = mainItems
        self.subChartRows = subChartRows
        self.mainRows = mainRows
        self.mainSafeBandHeight = mainSafeBandHeight
        self.mainHitRect = mainHitRect
        self.hasMainOverflow = hasMainOverflow
        self.isMainExpanded = isMainExpanded
    }
}

/// 主/副图左上角指标图例数值行组装器（十字星吸附某根时追踪该根数值，否则追踪最后一根）。
public enum IndicatorLegendLayout {

    /// 副图顶部图例安全带高度：`min(15.0, floor(subFrameHeight * 0.30))`，非正/非有限高度返回 `0`。
    public static func subSafeBandHeight(for subFrameHeight: CGFloat) -> CGFloat {
        guard subFrameHeight.isFinite, subFrameHeight > 0 else { return 0 }
        return min(15.0, floor(subFrameHeight * 0.30))
    }

    public static func build(
        config: ChartIndicatorConfig,
        snapshot: PanelIndicatorSnapshot,
        focusIndex: Int,
        panelFrames: ChartPanelFrames,
        mainExpanded: Bool = false,
        expandedMaxHeight: CGFloat? = nil
    ) -> IndicatorLegendData {
        let norm = config.normalized()
        let mainItems = buildMainItems(config: norm, snapshot: snapshot, index: focusIndex)
        let mainBand = resolveMainBand(
            items: mainItems,
            mainFrame: panelFrames.mainChart,
            expanded: mainExpanded,
            hasPeriodLabel: true,
            expandedMaxHeight: expandedMaxHeight
        )
        let activeTypes = norm.activeSubCharts
        let rawSlots = [
            SubChartSlotInput(slot: 0, type: activeTypes.indices.contains(0) ? activeTypes[0] : .none,
                              series: snapshot.subChart1, frame: panelFrames.volumeChart),
            SubChartSlotInput(slot: 1, type: activeTypes.indices.contains(1) ? activeTypes[1] : .none,
                              series: snapshot.subChart2, frame: panelFrames.macdChart)
        ]
        let rows: [SubChartLegendRow] = rawSlots.compactMap { input in
            guard input.type != .none, let series = input.series, input.frame.height > 0 else { return nil }
            return SubChartLegendRow(
                slotIndex: input.slot, title: input.type.shortTitle, frame: input.frame,
                items: buildSubChartItems(series: series, params: norm.subChartParams, index: focusIndex)
            )
        }
        return IndicatorLegendData(
            mainItems: mainItems, subChartRows: rows, mainRows: mainBand.rows,
            mainSafeBandHeight: mainBand.safeBandHeight, mainHitRect: mainBand.hitRect,
            hasMainOverflow: mainBand.hasOverflow, isMainExpanded: mainBand.isExpanded
        )
    }

    private static func buildMainItems(
        config: ChartIndicatorConfig, snapshot: PanelIndicatorSnapshot, index: Int
    ) -> [IndicatorLegendItem] {
        if config.main.nakedMode {
            return [IndicatorLegendItem(text: "裸K", colorRole: .text)]
        }
        var items: [IndicatorLegendItem] = []
        appendMovingAverageItems(prefix: "MA", seriesList: snapshot.mainMA, index: index, to: &items)
        appendMovingAverageItems(prefix: "EMA", seriesList: snapshot.mainEMA, index: index, to: &items)
        appendMovingAverageItems(prefix: "WMA", seriesList: snapshot.mainWMA, index: index, to: &items)
        appendMovingAverageItems(prefix: "TEMA", seriesList: snapshot.mainTEMA, index: index, to: &items)
        appendMovingAverageItems(prefix: "HMA", seriesList: snapshot.mainHMA, index: index, to: &items)
        appendMainOverlayItems(config: config.main, snapshot: snapshot, index: index, to: &items)
        return items
    }

    private static func appendMovingAverageItems(
        prefix: String, seriesList: [MAIndicatorSeries], index: Int, to items: inout [IndicatorLegendItem]
    ) {
        for series in seriesList {
            items.append(IndicatorLegendItem(
                text: "\(prefix)\(series.config.period):\(fmt(valueAt(series.values, index)))",
                colorRole: .slot(series.config.colorIndex)
            ))
        }
    }

    private static func appendMainOverlayItems(
        config: MainChartIndicatorConfig, snapshot: PanelIndicatorSnapshot, index: Int, to items: inout [IndicatorLegendItem]
    ) {
        if let boll = snapshot.boll {
            items.append(IndicatorLegendItem(text: "UPPER:\(fmt(valueAt(boll.upper, index)))",
                                             colorRole: .slot(config.boll.upperStyle.colorIndex)))
            items.append(IndicatorLegendItem(text: "MID:\(fmt(valueAt(boll.mid, index)))",
                                             colorRole: .slot(config.boll.midStyle.colorIndex)))
            items.append(IndicatorLegendItem(text: "LOWER:\(fmt(valueAt(boll.lower, index)))",
                                             colorRole: .slot(config.boll.lowerStyle.colorIndex)))
        }
        if let bbi = snapshot.bbi {
            items.append(IndicatorLegendItem(text: "BBI:\(fmt(valueAt(bbi.values, index)))",
                                             colorRole: .slot(bbi.lineStyle.colorIndex)))
        }
        appendTrendOverlayItems(snapshot: snapshot, index: index, to: &items)
        appendChannelBandItems(prefix: "KC", band: snapshot.kc, index: index, to: &items)
        appendChannelBandItems(prefix: "DC", band: snapshot.dc, index: index, to: &items)
        appendChannelBandItems(prefix: "ENV", band: snapshot.env, index: index, to: &items)
        if let vwap = snapshot.vwap {
            items.append(IndicatorLegendItem(text: "VWAP:\(fmt(valueAt(vwap.values, index)))",
                                             colorRole: .slot(vwap.lineStyle.colorIndex)))
        }
    }

    private static func appendTrendOverlayItems(
        snapshot: PanelIndicatorSnapshot, index: Int, to items: inout [IndicatorLegendItem]
    ) {
        if let sar = snapshot.sar {
            let point = (index >= 0 && index < sar.points.count) ? sar.points[index] : nil
            let isBullish = point?.isBullish ?? true
            let colorIdx = isBullish ? sar.pointStyle.bullishColorIndex : sar.pointStyle.bearishColorIndex
            items.append(IndicatorLegendItem(text: "SAR:\(fmt(point?.value))", colorRole: .slot(colorIdx)))
        }
        if let st = snapshot.superTrend {
            let isBullish = (index >= 0 && index < st.isBullish.count) ? st.isBullish[index] : true
            let style = isBullish ? st.upStyle : st.downStyle
            items.append(IndicatorLegendItem(text: "SuperTrend:\(fmt(valueAt(st.values, index)))",
                                             colorRole: .slot(style.colorIndex)))
        }
    }

    private static func appendChannelBandItems(
        prefix: String, band: StyledBandSeries?, index: Int, to items: inout [IndicatorLegendItem]
    ) {
        guard let band else { return }
        items.append(IndicatorLegendItem(text: "\(prefix)_U:\(fmt(valueAt(band.upper, index)))",
                                         colorRole: .slot(band.upperStyle.colorIndex)))
        items.append(IndicatorLegendItem(text: "\(prefix)_M:\(fmt(valueAt(band.mid, index)))",
                                         colorRole: .slot(band.midStyle.colorIndex)))
        items.append(IndicatorLegendItem(text: "\(prefix)_L:\(fmt(valueAt(band.lower, index)))",
                                         colorRole: .slot(band.lowerStyle.colorIndex)))
    }

    private static func buildSubChartItems(
        series: SubChartComputedSeries, params: SubChartIndicatorParams, index: Int
    ) -> [IndicatorLegendItem] {
        if let core = buildCoreSubItems(series: series, params: params, index: index) { return core }
        if let osc = buildOscillatorSubItems(series: series, index: index) { return osc }
        return buildEnergySubItems(series: series, index: index)
    }

    private static func buildCoreSubItems(
        series: SubChartComputedSeries, params: SubChartIndicatorParams, index: Int
    ) -> [IndicatorLegendItem]? {
        switch series {
        case .vol(let vol):
            var items = [IndicatorLegendItem(text: "VOL:\(fmtCompact(valueAt(vol.volumes, index)))", colorRole: .text)]
            for ma in vol.maLines {
                items.append(IndicatorLegendItem(text: "MA\(ma.config.period):\(fmtCompact(valueAt(ma.values, index)))",
                                                 colorRole: .slot(ma.config.colorIndex)))
            }
            return items
        case .macd(let m):
            let barVal = valueAt(m.bar, index)
            let barRole: IndicatorColorRole = (barVal ?? 0) >= 0 ? .macdBarPositive : .macdBarNegative
            return [
                IndicatorLegendItem(text: "MACD(\(m.fast),\(m.slow),\(m.signal))", colorRole: .text),
                IndicatorLegendItem(text: "DIF:\(fmt(valueAt(m.dif, index)))", colorRole: .slot(params.macd.difStyle.colorIndex)),
                IndicatorLegendItem(text: "DEA:\(fmt(valueAt(m.dea, index)))", colorRole: .slot(params.macd.deaStyle.colorIndex)),
                IndicatorLegendItem(text: "MACD:\(fmt(barVal))", colorRole: barRole)
            ]
        case .kdj(let kdj):
            return [
                IndicatorLegendItem(text: "KDJ(\(kdj.period),\(kdj.kSmooth),\(kdj.dSmooth))", colorRole: .text),
                IndicatorLegendItem(text: "K:\(fmt(valueAt(kdj.k, index)))", colorRole: .slot(params.kdj.kStyle.colorIndex)),
                IndicatorLegendItem(text: "D:\(fmt(valueAt(kdj.d, index)))", colorRole: .slot(params.kdj.dStyle.colorIndex)),
                IndicatorLegendItem(text: "J:\(fmt(valueAt(kdj.j, index)))", colorRole: .slot(params.kdj.jStyle.colorIndex))
            ]
        case .rsi(let lines): return lineGroupSubItems(prefix: "RSI", lines: lines, index: index)
        case .wr(let lines): return lineGroupSubItems(prefix: "WR", lines: lines, index: index)
        case .atr(let atr):
            return singleSubItem(label: "ATR(\(atr.period))", values: atr.values, style: params.atr.lineStyle, index: index)
        case .obv(let obv):
            var items = [IndicatorLegendItem(text: "OBV:\(fmtCompact(valueAt(obv.values, index)))",
                                             colorRole: .slot(params.obv.obvStyle.colorIndex))]
            if let ma = obv.maValues {
                items.append(IndicatorLegendItem(text: "MA\(params.obv.maPeriod):\(fmtCompact(valueAt(ma, index)))",
                                                 colorRole: .slot(params.obv.maStyle.colorIndex)))
            }
            return items
        default: return nil
        }
    }

    private static func buildOscillatorSubItems(series: SubChartComputedSeries, index: Int) -> [IndicatorLegendItem]? {
        switch series {
        case .cci(let s): return singleSubItem(label: "CCI(\(s.period))", values: s.values, style: s.lineStyle, index: index)
        case .dmi(let d):
            return [
                IndicatorLegendItem(text: "DMI(\(d.diPeriod),\(d.adxPeriod))", colorRole: .text),
                IndicatorLegendItem(text: "+DI:\(fmt(valueAt(d.pdi, index)))", colorRole: .slot(d.pdiStyle.colorIndex)),
                IndicatorLegendItem(text: "-DI:\(fmt(valueAt(d.mdi, index)))", colorRole: .slot(d.mdiStyle.colorIndex)),
                IndicatorLegendItem(text: "ADX:\(fmt(valueAt(d.adx, index)))", colorRole: .slot(d.adxStyle.colorIndex)),
                IndicatorLegendItem(text: "ADXR:\(fmt(valueAt(d.adxr, index)))", colorRole: .slot(d.adxrStyle.colorIndex))
            ]
        case .bias(let s): return lineGroupSubItems(prefix: "BIAS", lines: s.lines, index: index)
        case .dma(let d):
            return dualSubItems(header: "DMA(\(d.shortPeriod),\(d.longPeriod),\(d.signalPeriod))",
                                first: ("DIF", d.dif, d.difStyle), second: ("AMA", d.ama, d.amaStyle), index: index)
        case .trix(let t):
            return dualSubItems(header: "TRIX(\(t.period),\(t.signalPeriod))",
                                first: ("TRIX", t.trix, t.trixStyle), second: ("TRMA", t.trma, t.trmaStyle), index: index)
        case .mtm(let m):
            return dualSubItems(header: "MTM(\(m.period),\(m.maPeriod))",
                                first: ("MTM", m.mtm, m.mtmStyle), second: ("MA", m.ma, m.maStyle), index: index)
        case .roc(let r):
            return dualSubItems(header: "ROC(\(r.period),\(r.maPeriod))",
                                first: ("ROC", r.roc, r.rocStyle), second: ("MA", r.ma, r.maStyle), index: index)
        case .stochRSI(let s):
            return dualSubItems(header: "StochRSI(\(s.rsiPeriod),\(s.stochPeriod))",
                                first: ("K", s.k, s.kStyle), second: ("D", s.d, s.dStyle), index: index)
        default: return nil
        }
    }

    private static func buildEnergySubItems(series: SubChartComputedSeries, index: Int) -> [IndicatorLegendItem] {
        switch series {
        case .vr(let v):
            return dualSubItems(header: "VR(\(v.period),\(v.maPeriod))",
                                first: ("VR", v.vr, v.vrStyle), second: ("MA", v.ma, v.maStyle), index: index)
        case .mfi(let m): return singleSubItem(label: "MFI(\(m.period))", values: m.values, style: m.lineStyle, index: index)
        case .cmf(let c): return singleSubItem(label: "CMF(\(c.period))", values: c.values, style: c.lineStyle, index: index)
        case .psy(let p):
            return dualSubItems(header: "PSY(\(p.period),\(p.maPeriod))",
                                first: ("PSY", p.psy, p.psyStyle), second: ("MA", p.ma, p.maStyle), index: index)
        case .arbr(let a):
            return dualSubItems(header: "ARBR(\(a.period))",
                                first: ("AR", a.ar, a.arStyle), second: ("BR", a.br, a.brStyle), index: index)
        case .cr(let c):
            return [
                IndicatorLegendItem(text: "CR(\(c.period)):\(fmt(valueAt(c.cr, index)))", colorRole: .slot(c.crStyle.colorIndex)),
                IndicatorLegendItem(text: "M1:\(fmt(valueAt(c.ma1, index)))", colorRole: .slot(c.ma1Style.colorIndex)),
                IndicatorLegendItem(text: "M2:\(fmt(valueAt(c.ma2, index)))", colorRole: .slot(c.ma2Style.colorIndex)),
                IndicatorLegendItem(text: "M3:\(fmt(valueAt(c.ma3, index)))", colorRole: .slot(c.ma3Style.colorIndex))
            ]
        case .emv(let e):
            return dualSubItems(header: "EMV(\(e.period),\(e.maPeriod))",
                                first: ("EMV", e.emv, e.emvStyle), second: ("MA", e.ma, e.maStyle), index: index)
        default: return []
        }
    }

    private static func lineGroupSubItems(prefix: String, lines: [MAIndicatorSeries], index: Int) -> [IndicatorLegendItem] {
        lines.map { line in
            IndicatorLegendItem(text: "\(prefix)\(line.config.period):\(fmt(valueAt(line.values, index)))",
                                colorRole: .slot(line.config.colorIndex))
        }
    }

    private static func singleSubItem(
        label: String, values: [Double?], style: IndicatorLineStyle, index: Int
    ) -> [IndicatorLegendItem] {
        [IndicatorLegendItem(text: "\(label):\(fmt(valueAt(values, index)))", colorRole: .slot(style.colorIndex))]
    }

    private static func dualSubItems(
        header: String,
        first: (label: String, values: [Double?], style: IndicatorLineStyle),
        second: (label: String, values: [Double?], style: IndicatorLineStyle),
        index: Int
    ) -> [IndicatorLegendItem] {
        [
            IndicatorLegendItem(text: header, colorRole: .text),
            IndicatorLegendItem(text: "\(first.label):\(fmt(valueAt(first.values, index)))", colorRole: .slot(first.style.colorIndex)),
            IndicatorLegendItem(text: "\(second.label):\(fmt(valueAt(second.values, index)))", colorRole: .slot(second.style.colorIndex))
        ]
    }

    private struct SubChartSlotInput {
        let slot: Int
        let type: SubChartIndicatorType
        let series: SubChartComputedSeries?
        let frame: CGRect
    }

    private static func valueAt(_ values: [Double?], _ index: Int) -> Double? {
        guard index >= 0, index < values.count else { return nil }
        return values[index]
    }

    private static func fmt(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.2f", value)
    }

    private static func fmtCompact(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return SubChartAxisLayout.formatCompact(value)
    }
}
