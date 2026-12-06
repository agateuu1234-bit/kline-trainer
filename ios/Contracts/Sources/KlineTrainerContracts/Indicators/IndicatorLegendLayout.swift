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
        focusIndex: Int,
        panelFrames: ChartPanelFrames
    ) -> IndicatorLegendData {
        let norm = config.normalized()
        let mainItems = buildMainItems(config: norm, snapshot: snapshot, index: focusIndex)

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
                items: buildSubChartItems(series: series, params: norm.subChartParams, index: focusIndex)
            )
        }
        return IndicatorLegendData(mainItems: mainItems, subChartRows: rows)
    }

    private static func buildMainItems(
        config: ChartIndicatorConfig,
        snapshot: PanelIndicatorSnapshot,
        index: Int
    ) -> [IndicatorLegendItem] {
        if config.main.nakedMode {
            return [IndicatorLegendItem(text: "裸K", colorRole: .text)]
        }
        var items: [IndicatorLegendItem] = []
        for series in snapshot.mainMA {
            items.append(IndicatorLegendItem(text: "MA\(series.config.period):\(fmt(valueAt(series.values, index)))",
                                             colorRole: .slot(series.config.colorIndex)))
        }
        for series in snapshot.mainEMA {
            items.append(IndicatorLegendItem(text: "EMA\(series.config.period):\(fmt(valueAt(series.values, index)))",
                                             colorRole: .slot(series.config.colorIndex)))
        }
        if let boll = snapshot.boll {
            items.append(IndicatorLegendItem(text: "UPPER:\(fmt(valueAt(boll.upper, index)))", colorRole: .bollUpper))
            items.append(IndicatorLegendItem(text: "MID:\(fmt(valueAt(boll.mid, index)))", colorRole: .bollMid))
            items.append(IndicatorLegendItem(text: "LOWER:\(fmt(valueAt(boll.lower, index)))", colorRole: .bollLower))
        }
        return items
    }

    private static func buildSubChartItems(
        series: SubChartComputedSeries,
        params: SubChartIndicatorParams,
        index: Int
    ) -> [IndicatorLegendItem] {
        switch series {
        case .vol(let vol):
            var items = [IndicatorLegendItem(text: "VOL:\(SubChartAxisLayout.formatCompact(valueAt(vol.volumes, index) ?? 0))", colorRole: .text)]
            for ma in vol.maLines {
                items.append(IndicatorLegendItem(
                    text: "MA\(ma.config.period):\(SubChartAxisLayout.formatCompact(valueAt(ma.values, index) ?? 0))",
                    colorRole: .slot(ma.config.colorIndex)
                ))
            }
            return items
        case .macd(let m):
            let barVal = valueAt(m.bar, index)
            let barRole: IndicatorColorRole = (barVal ?? 0) >= 0 ? .macdBarPositive : .macdBarNegative
            return [
                IndicatorLegendItem(text: "MACD(\(m.fast),\(m.slow),\(m.signal))", colorRole: .text),
                IndicatorLegendItem(text: "DIF:\(fmt(valueAt(m.dif, index)))", colorRole: .macdDIF),
                IndicatorLegendItem(text: "DEA:\(fmt(valueAt(m.dea, index)))", colorRole: .macdDEA),
                IndicatorLegendItem(text: "MACD:\(fmt(barVal))", colorRole: barRole)
            ]
        case .kdj(let kdj):
            return [
                IndicatorLegendItem(text: "KDJ(\(kdj.period),\(kdj.kSmooth),\(kdj.dSmooth))", colorRole: .text),
                IndicatorLegendItem(text: "K:\(fmt(valueAt(kdj.k, index)))", colorRole: .kdjK),
                IndicatorLegendItem(text: "D:\(fmt(valueAt(kdj.d, index)))", colorRole: .kdjD),
                IndicatorLegendItem(text: "J:\(fmt(valueAt(kdj.j, index)))", colorRole: .kdjJ)
            ]
        case .rsi(let lines):
            return lines.map { line in
                IndicatorLegendItem(text: "RSI\(line.config.period):\(fmt(valueAt(line.values, index)))",
                                    colorRole: .slot(line.config.colorIndex))
            }
        case .wr(let lines):
            return lines.map { line in
                IndicatorLegendItem(text: "WR\(line.config.period):\(fmt(valueAt(line.values, index)))",
                                    colorRole: .slot(line.config.colorIndex))
            }
        case .atr(let atr):
            return [IndicatorLegendItem(text: "ATR(\(atr.period)):\(fmt(valueAt(atr.values, index)))", colorRole: .atr)]
        case .obv(let obv):
            var items = [IndicatorLegendItem(text: "OBV:\(SubChartAxisLayout.formatCompact(valueAt(obv.values, index) ?? 0))", colorRole: .obv)]
            if let ma = obv.maValues {
                items.append(IndicatorLegendItem(text: "MA\(params.obv.maPeriod):\(SubChartAxisLayout.formatCompact(valueAt(ma, index) ?? 0))",
                                                 colorRole: .obvMA))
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
