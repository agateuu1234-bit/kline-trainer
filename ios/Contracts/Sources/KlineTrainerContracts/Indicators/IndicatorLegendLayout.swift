import CoreGraphics
import Foundation

public struct IndicatorLegendItem: Equatable, Sendable {
    public let text: String
    public let color: AppColorRGBA

    public init(text: String, color: AppColorRGBA) {
        self.text = text
        self.color = color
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
    public let subChartRows: [SubChartLegendRow]

    public static let empty = IndicatorLegendData(mainItems: [], subChartRows: [])

    public init(mainItems: [IndicatorLegendItem], subChartRows: [SubChartLegendRow]) {
        self.mainItems = mainItems
        self.subChartRows = subChartRows
    }
}

/// 主/副图左上角指标图例数值行组装器（十字星吸附某根时追踪该根数值，否则追踪最后一根）。
public enum IndicatorLegendLayout {

    public static func build(
        config: ChartIndicatorConfig,
        snapshot: PanelIndicatorSnapshot,
        candles: ArraySlice<KLineCandle>,
        focusIndex: Int,
        scheme: AppColorScheme,
        panelFrames: ChartPanelFrames
    ) -> IndicatorLegendData {
        let norm = config.normalized()
        let palette = scheme == .dark ? AppPalette.dark : AppPalette.light
        let mainItems = buildMainItems(config: norm, snapshot: snapshot, index: focusIndex, scheme: scheme, textFallback: palette.text)

        let activeTypes = norm.activeSubCharts
        let rawSlots: [(Int, SubChartIndicatorType, SubChartComputedSeries?, CGRect)] = [
            (0, activeTypes.indices.contains(0) ? activeTypes[0] : .none, snapshot.subChart1, panelFrames.volumeChart),
            (1, activeTypes.indices.contains(1) ? activeTypes[1] : .none, snapshot.subChart2, panelFrames.macdChart)
        ]
        let rows: [SubChartLegendRow] = rawSlots.compactMap { slot, type, series, frame in
            guard type != .none, let series, frame.height > 0 else { return nil }
            return SubChartLegendRow(
                slotIndex: slot,
                title: type.shortTitle,
                frame: frame,
                items: buildSubChartItems(series: series, params: norm.subChartParams, candles: candles, index: focusIndex, scheme: scheme, palette: palette)
            )
        }
        return IndicatorLegendData(mainItems: mainItems, subChartRows: rows)
    }

    private static func buildMainItems(
        config: ChartIndicatorConfig,
        snapshot: PanelIndicatorSnapshot,
        index: Int,
        scheme: AppColorScheme,
        textFallback: AppColorRGBA
    ) -> [IndicatorLegendItem] {
        if config.main.nakedMode {
            return [IndicatorLegendItem(text: "裸K", color: textFallback)]
        }
        var items: [IndicatorLegendItem] = []
        for series in snapshot.mainMA {
            let color = IndicatorColorPalette.slotColor(index: series.config.colorIndex, scheme: scheme)
            items.append(IndicatorLegendItem(text: "MA\(series.config.period):\(fmt(valueAt(series.values, index)))", color: color))
        }
        for series in snapshot.mainEMA {
            let color = IndicatorColorPalette.slotColor(index: series.config.colorIndex, scheme: scheme)
            items.append(IndicatorLegendItem(text: "EMA\(series.config.period):\(fmt(valueAt(series.values, index)))", color: color))
        }
        if let boll = snapshot.boll {
            items.append(IndicatorLegendItem(text: "UPPER:\(fmt(valueAt(boll.upper, index)))", color: IndicatorColorPalette.bollUpper(scheme: scheme)))
            items.append(IndicatorLegendItem(text: "MID:\(fmt(valueAt(boll.mid, index)))", color: IndicatorColorPalette.bollMid(scheme: scheme)))
            items.append(IndicatorLegendItem(text: "LOWER:\(fmt(valueAt(boll.lower, index)))", color: IndicatorColorPalette.bollLower(scheme: scheme)))
        }
        return items
    }

    private static func buildSubChartItems(
        series: SubChartComputedSeries,
        params: SubChartIndicatorParams,
        candles: ArraySlice<KLineCandle>,
        index: Int,
        scheme: AppColorScheme,
        palette: AppPalette
    ) -> [IndicatorLegendItem] {
        switch series {
        case .vol(let vol):
            var items = [IndicatorLegendItem(text: "VOL:\(SubChartAxisLayout.formatCompact(valueAt(vol.volumes, index) ?? 0))", color: palette.text)]
            for ma in vol.maLines {
                items.append(IndicatorLegendItem(
                    text: "MA\(ma.config.period):\(SubChartAxisLayout.formatCompact(valueAt(ma.values, index) ?? 0))",
                    color: IndicatorColorPalette.slotColor(index: ma.config.colorIndex, scheme: scheme)
                ))
            }
            return items
        case .macd(let m):
            let barVal = valueAt(m.bar, index)
            let barColor = (barVal ?? 0) >= 0 ? palette.macdBarPositive : palette.macdBarNegative
            return [
                IndicatorLegendItem(text: "MACD(\(m.fast),\(m.slow),\(m.signal))", color: palette.text),
                IndicatorLegendItem(text: "DIF:\(fmt(valueAt(m.dif, index)))", color: IndicatorColorPalette.macdDIF(scheme: scheme)),
                IndicatorLegendItem(text: "DEA:\(fmt(valueAt(m.dea, index)))", color: IndicatorColorPalette.macdDEA(scheme: scheme)),
                IndicatorLegendItem(text: "MACD:\(fmt(barVal))", color: barColor)
            ]
        case .kdj(let kdj):
            return [
                IndicatorLegendItem(text: "KDJ(\(kdj.period),\(kdj.kSmooth),\(kdj.dSmooth))", color: palette.text),
                IndicatorLegendItem(text: "K:\(fmt(valueAt(kdj.k, index)))", color: IndicatorColorPalette.kdjK(scheme: scheme)),
                IndicatorLegendItem(text: "D:\(fmt(valueAt(kdj.d, index)))", color: IndicatorColorPalette.kdjD(scheme: scheme)),
                IndicatorLegendItem(text: "J:\(fmt(valueAt(kdj.j, index)))", color: IndicatorColorPalette.kdjJ(scheme: scheme))
            ]
        case .rsi(let lines):
            return lines.map { line in
                IndicatorLegendItem(
                    text: "RSI\(line.config.period):\(fmt(valueAt(line.values, index)))",
                    color: IndicatorColorPalette.slotColor(index: line.config.colorIndex, scheme: scheme)
                )
            }
        case .wr(let lines):
            return lines.map { line in
                IndicatorLegendItem(
                    text: "WR\(line.config.period):\(fmt(valueAt(line.values, index)))",
                    color: IndicatorColorPalette.slotColor(index: line.config.colorIndex, scheme: scheme)
                )
            }
        case .atr(let atr):
            return [IndicatorLegendItem(text: "ATR(\(atr.period)):\(fmt(valueAt(atr.values, index)))", color: IndicatorColorPalette.atr(scheme: scheme))]
        case .obv(let obv):
            var items = [IndicatorLegendItem(text: "OBV:\(SubChartAxisLayout.formatCompact(valueAt(obv.values, index) ?? 0))", color: IndicatorColorPalette.obv(scheme: scheme))]
            if let ma = obv.maValues {
                items.append(IndicatorLegendItem(text: "MA\(params.obv.maPeriod):\(SubChartAxisLayout.formatCompact(valueAt(ma, index) ?? 0))", color: IndicatorColorPalette.obvMA(scheme: scheme)))
            }
            return items
        }
    }

    private static func valueAt(_ values: [Double?], _ index: Int) -> Double? {
        guard index >= 0, index < values.count else { return nil }
        return values[index]
    }

    private static func fmt(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "--" }
        return String(format: "%.2f", value)
    }
}
