import CoreGraphics
import Foundation

/// 统一折线分段构建器：按 `nil` 或非有限值断开线段，避免重复循环逻辑。
public enum IndicatorPolylineBuilder {

    public static func segments(
        indices: Range<Int>,
        valueAt: (Int) -> Double?,
        xAt: (Int) -> CGFloat,
        yAt: (Double) -> CGFloat
    ) -> [[CGPoint]] {
        var result: [[CGPoint]] = []
        var current: [CGPoint] = []
        for idx in indices {
            if let value = valueAt(idx), value.isFinite {
                let pt = CGPoint(x: xAt(idx), y: yAt(value))
                if pt.x.isFinite && pt.y.isFinite {
                    current.append(pt)
                } else if !current.isEmpty {
                    result.append(current)
                    current = []
                }
            } else if !current.isEmpty {
                result.append(current)
                current = []
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

public struct MainOverlayPolyline: Equatable, Sendable {
    public let label: String
    public let colorRole: IndicatorColorRole
    public let segments: [[CGPoint]]
    public let lineWidthPt: CGFloat
    public let dashPattern: [CGFloat]?

    public init(
        label: String,
        colorRole: IndicatorColorRole,
        segments: [[CGPoint]],
        lineWidthPt: CGFloat = 1.5,
        dashPattern: [CGFloat]? = nil
    ) {
        self.label = label
        self.colorRole = colorRole
        self.segments = segments
        self.lineWidthPt = lineWidthPt
        self.dashPattern = dashPattern
    }

    public func resolvedColor(for scheme: AppColorScheme) -> AppColorRGBA {
        colorRole.rgba(for: scheme)
    }

    public func resolvedColor(for scheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        colorRole.rgba(for: scheme, skin: skin)
    }
}

/// 主图离散点（用于 SAR 抛物线转向圆点）。
public struct MainOverlayScatterPoint: Equatable, Sendable {
    public let center: CGPoint
    public let colorRole: IndicatorColorRole

    public init(center: CGPoint, colorRole: IndicatorColorRole) {
        self.center = center
        self.colorRole = colorRole
    }

    public func resolvedColor(for scheme: AppColorScheme) -> AppColorRGBA {
        colorRole.rgba(for: scheme)
    }

    public func resolvedColor(for scheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        colorRole.rgba(for: scheme, skin: skin)
    }
}

/// 主图离散点分组（承载点径与点列表）。
public struct MainOverlayScatterGroup: Equatable, Sendable {
    public let label: String
    public let points: [MainOverlayScatterPoint]
    public let radiusPt: CGFloat

    public init(label: String = "SAR", points: [MainOverlayScatterPoint], radiusPt: CGFloat) {
        self.label = label
        self.points = points
        self.radiusPt = radiusPt
    }
}

/// 主图动态叠加渲染数据。区分 `.empty`（裸K模式隐藏叠加）与 `KLineRenderState.indicatorOverlayData == nil`（设置页预览兼容旧字段）。
public struct MainChartOverlayData: Equatable, Sendable {
    public let maPolylines: [MainOverlayPolyline]
    public let emaPolylines: [MainOverlayPolyline]
    public let bollPolylines: [MainOverlayPolyline]
    public let extraPolylines: [MainOverlayPolyline]
    public let scatterGroups: [MainOverlayScatterGroup]
    public let allOverlayFiniteValues: [Double]

    public static let empty = MainChartOverlayData(
        maPolylines: [],
        emaPolylines: [],
        bollPolylines: [],
        extraPolylines: [],
        scatterGroups: [],
        allOverlayFiniteValues: []
    )

    public init(
        maPolylines: [MainOverlayPolyline],
        emaPolylines: [MainOverlayPolyline],
        bollPolylines: [MainOverlayPolyline],
        extraPolylines: [MainOverlayPolyline] = [],
        scatterGroups: [MainOverlayScatterGroup] = [],
        allOverlayFiniteValues: [Double]
    ) {
        self.maPolylines = maPolylines
        self.emaPolylines = emaPolylines
        self.bollPolylines = bollPolylines
        self.extraPolylines = extraPolylines
        self.scatterGroups = scatterGroups
        self.allOverlayFiniteValues = allOverlayFiniteValues
    }
}

public struct SubChartBarItem: Equatable, Sendable {
    public let rect: CGRect
    public let colorRole: IndicatorColorRole
    public let slotMinX: CGFloat?
    public let slotMaxX: CGFloat?
    public let numericValue: Double?
    public let barIndex: Int?

    public init(
        rect: CGRect,
        colorRole: IndicatorColorRole,
        slotMinX: CGFloat? = nil,
        slotMaxX: CGFloat? = nil,
        numericValue: Double? = nil,
        barIndex: Int? = nil
    ) {
        self.rect = rect
        self.colorRole = colorRole
        self.slotMinX = slotMinX
        self.slotMaxX = slotMaxX
        self.numericValue = numericValue
        self.barIndex = barIndex
    }

    public func resolvedColor(for scheme: AppColorScheme) -> AppColorRGBA {
        colorRole.rgba(for: scheme)
    }

    public func resolvedColor(for scheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        colorRole.rgba(for: scheme, skin: skin)
    }
}

public struct SubChartPolyline: Equatable, Sendable {
    public let colorRole: IndicatorColorRole
    public let segments: [[CGPoint]]
    public let lineWidth: CGFloat
    public let dashPattern: [CGFloat]?

    public init(
        colorRole: IndicatorColorRole,
        segments: [[CGPoint]],
        lineWidth: CGFloat = 1.25,
        dashPattern: [CGFloat]? = nil
    ) {
        self.colorRole = colorRole
        self.segments = segments
        self.lineWidth = lineWidth
        self.dashPattern = dashPattern
    }

    public func resolvedColor(for scheme: AppColorScheme) -> AppColorRGBA {
        colorRole.rgba(for: scheme)
    }

    public func resolvedColor(for scheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        colorRole.rgba(for: scheme, skin: skin)
    }
}

public struct SubChartReferenceLine: Equatable, Sendable {
    public let y: CGFloat
    public let label: String

    public init(y: CGFloat, label: String) {
        self.y = y
        self.label = label
    }
}

public struct SubChartAxisLabel: Equatable, Sendable {
    public let text: String
    public let position: CGPoint

    public init(text: String, position: CGPoint) {
        self.text = text
        self.position = position
    }
}

public struct SubChartRenderData: Equatable, Sendable {
    public let slotIndex: Int
    public let type: SubChartIndicatorType
    public let frame: CGRect
    public let plotFrame: CGRect
    public let valueRange: NonDegenerateRange
    public let zeroLineY: CGFloat?
    public let referenceLines: [SubChartReferenceLine]
    public let bars: [SubChartBarItem]
    public let polylines: [SubChartPolyline]
    public let axisLabels: [SubChartAxisLabel]

    public init(
        slotIndex: Int,
        type: SubChartIndicatorType,
        frame: CGRect,
        plotFrame: CGRect? = nil,
        valueRange: NonDegenerateRange,
        zeroLineY: CGFloat?,
        referenceLines: [SubChartReferenceLine],
        bars: [SubChartBarItem],
        polylines: [SubChartPolyline],
        axisLabels: [SubChartAxisLabel]
    ) {
        self.slotIndex = slotIndex
        self.type = type
        self.frame = frame
        self.plotFrame = plotFrame ?? frame
        self.valueRange = valueRange
        self.zeroLineY = zeroLineY
        self.referenceLines = referenceLines
        self.bars = bars
        self.polylines = polylines
        self.axisLabels = axisLabels
    }
}

public enum IndicatorRenderDataBuilder {
    /// B2.6 §1.2: 所有柱状副图最小柱高统一 1.0pt。
    public static let subChartMinBarHeightPt: CGFloat = 1.0

    public static func buildSubCharts(
        snapshot: PanelIndicatorSnapshot,
        config: ChartIndicatorConfig,
        candles: ArraySlice<KLineCandle>,
        viewport: ChartViewport,
        panelFrames: ChartPanelFrames,
        displayScale: CGFloat,
        maxVisibleSubCharts: Int = SubChartCapacityPolicy.fullCapacityMax
    ) -> [SubChartRenderData] {
        let norm = config.normalized()
        let activeEntries = Array(norm.activeSubChartEntries.prefix(max(0, maxVisibleSubCharts)))
        let visibleCount = min(activeEntries.count, snapshot.subCharts.count, panelFrames.subCharts.count)
        let indices = viewport.startIndex ..< (viewport.startIndex + viewport.visibleCount)
        return (0..<visibleCount).compactMap { renderedIdx in
            let entry = activeEntries[renderedIdx]
            let series = snapshot.subCharts[renderedIdx]
            let frame = panelFrames.subCharts[renderedIdx]
            guard entry.type != .none, frame.width > 0, frame.height > 0 else { return nil }
            let input = SubChartBuildInput(
                slot: entry.slotIndex,
                type: entry.type,
                series: series,
                frame: frame,
                params: norm.subChartParams
            )
            return buildOneSubChart(
                input: input, series: series, candles: candles,
                indices: indices, viewport: viewport, displayScale: displayScale
            )
        }
    }

    private struct SubChartBuildInput {
        let slot: Int
        let type: SubChartIndicatorType
        let series: SubChartComputedSeries?
        let frame: CGRect
        let params: SubChartIndicatorParams
    }

    private static func buildOneSubChart(
        input: SubChartBuildInput,
        series: SubChartComputedSeries,
        candles: ArraySlice<KLineCandle>,
        indices: Range<Int>,
        viewport: ChartViewport,
        displayScale: CGFloat
    ) -> SubChartRenderData {
        let frame = input.frame
        let bandHeight = IndicatorLegendLayout.subSafeBandHeight(for: frame.height)
        let plotFrame = CGRect(
            x: frame.minX,
            y: frame.minY + bandHeight,
            width: frame.width,
            height: max(0, frame.height - bandHeight)
        )
        let range = computeSubChartRange(series: series, indices: indices)
        let mapper = IndicatorMapper(
            frame: plotFrame,
            valueRange: range,
            geometry: viewport.geometry,
            viewport: viewport,
            displayScale: displayScale
        )
        let (bars, polylines, zeroY) = buildSubChartShapes(
            series: series, params: input.params, candles: candles,
            indices: indices, mapper: mapper, displayScale: max(1, displayScale)
        )
        let refLines = SubChartAxisLayout.referenceLines(
            for: input.type, frame: plotFrame, range: range, displayScale: displayScale
        )
        let labels = SubChartAxisLayout.axisLabels(
            for: input.type, frame: plotFrame, range: range, displayScale: displayScale
        )
        return SubChartRenderData(
            slotIndex: input.slot,
            type: input.type,
            frame: frame,
            plotFrame: plotFrame,
            valueRange: range,
            zeroLineY: zeroY,
            referenceLines: refLines,
            bars: bars,
            polylines: polylines,
            axisLabels: labels
        )
    }

    static func makeMainPolyline(
        label: String,
        style: IndicatorLineStyle,
        values: [Double?],
        indices: Range<Int>,
        mapper: CoordinateMapper,
        displayScale: CGFloat
    ) -> MainOverlayPolyline {
        let segments = IndicatorPolylineBuilder.segments(
            indices: indices,
            valueAt: { idx in (idx >= 0 && idx < values.count) ? values[idx] : nil },
            xAt: { mapper.indexToX($0) },
            yAt: { mapper.priceToY($0) }
        )
        return MainOverlayPolyline(
            label: label,
            colorRole: style.resolvedColorRole,
            segments: segments,
            lineWidthPt: style.lineWidth.lineWidthPt,
            dashPattern: style.dashStyle.dashPattern(displayScale: displayScale, lineWidthPt: style.lineWidth.lineWidthPt)
        )
    }

    static func makeSubPolyline(
        style: IndicatorLineStyle,
        values: [Double?],
        indices: Range<Int>,
        mapper: IndicatorMapper,
        displayScale: CGFloat
    ) -> SubChartPolyline {
        let segments = IndicatorPolylineBuilder.segments(
            indices: indices,
            valueAt: { idx in (idx >= 0 && idx < values.count) ? values[idx] : nil },
            xAt: { mapper.indexToX($0) },
            yAt: { mapper.valueToY($0) }
        )
        return SubChartPolyline(
            colorRole: style.resolvedColorRole,
            segments: segments,
            lineWidth: style.lineWidth.lineWidthPt,
            dashPattern: style.dashStyle.dashPattern(displayScale: displayScale, lineWidthPt: style.lineWidth.lineWidthPt)
        )
    }

    static func appendFinite(_ values: [Double?], in indices: Range<Int>, to bucket: inout [Double]) {
        for idx in indices where idx >= 0 && idx < values.count {
            if let v = values[idx], v.isFinite {
                bucket.append(v)
            }
        }
    }
}
