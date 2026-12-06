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
    public let dashPattern: [CGFloat]?

    public init(label: String, colorRole: IndicatorColorRole, segments: [[CGPoint]], dashPattern: [CGFloat]? = nil) {
        self.label = label
        self.colorRole = colorRole
        self.segments = segments
        self.dashPattern = dashPattern
    }

    public func resolvedColor(for scheme: AppColorScheme) -> AppColorRGBA {
        colorRole.rgba(for: scheme)
    }
}

/// 主图动态叠加渲染数据。区分 `.empty`（裸K模式隐藏叠加）与 `KLineRenderState.indicatorOverlayData == nil`（设置页预览兼容旧字段）。
public struct MainChartOverlayData: Equatable, Sendable {
    public let maPolylines: [MainOverlayPolyline]
    public let emaPolylines: [MainOverlayPolyline]
    public let bollPolylines: [MainOverlayPolyline]
    public let allOverlayFiniteValues: [Double]

    public static let empty = MainChartOverlayData(
        maPolylines: [],
        emaPolylines: [],
        bollPolylines: [],
        allOverlayFiniteValues: []
    )

    public init(
        maPolylines: [MainOverlayPolyline],
        emaPolylines: [MainOverlayPolyline],
        bollPolylines: [MainOverlayPolyline],
        allOverlayFiniteValues: [Double]
    ) {
        self.maPolylines = maPolylines
        self.emaPolylines = emaPolylines
        self.bollPolylines = bollPolylines
        self.allOverlayFiniteValues = allOverlayFiniteValues
    }
}

public struct SubChartBarItem: Equatable, Sendable {
    public let rect: CGRect
    public let colorRole: IndicatorColorRole

    public init(rect: CGRect, colorRole: IndicatorColorRole) {
        self.rect = rect
        self.colorRole = colorRole
    }

    public func resolvedColor(for scheme: AppColorScheme) -> AppColorRGBA {
        colorRole.rgba(for: scheme)
    }
}

public struct SubChartPolyline: Equatable, Sendable {
    public let colorRole: IndicatorColorRole
    public let segments: [[CGPoint]]
    public let lineWidth: CGFloat
    public let dashPattern: [CGFloat]?

    public init(colorRole: IndicatorColorRole, segments: [[CGPoint]], lineWidth: CGFloat = 1.25, dashPattern: [CGFloat]? = nil) {
        self.colorRole = colorRole
        self.segments = segments
        self.lineWidth = lineWidth
        self.dashPattern = dashPattern
    }

    public func resolvedColor(for scheme: AppColorScheme) -> AppColorRGBA {
        colorRole.rgba(for: scheme)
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
        self.valueRange = valueRange
        self.zeroLineY = zeroLineY
        self.referenceLines = referenceLines
        self.bars = bars
        self.polylines = polylines
        self.axisLabels = axisLabels
    }
}

public enum IndicatorRenderDataBuilder {

    /// 提取当前可见窗口内的主图叠加原始数值（供 `PriceRange` 动态扩幅，绝不扫屏外蜡烛）。
    public static func collectVisibleMainOverlayValues(
        snapshot: PanelIndicatorSnapshot,
        config: ChartIndicatorConfig,
        visibleIndices: Range<Int>
    ) -> [Double] {
        guard !config.main.nakedMode, !visibleIndices.isEmpty else { return [] }
        var values: [Double] = []
        for series in snapshot.mainMA + snapshot.mainEMA {
            appendFinite(series.values, in: visibleIndices, to: &values)
        }
        if let boll = snapshot.boll {
            appendFinite(boll.upper, in: visibleIndices, to: &values)
            appendFinite(boll.mid, in: visibleIndices, to: &values)
            appendFinite(boll.lower, in: visibleIndices, to: &values)
        }
        return values
    }

    public static func buildMainOverlay(
        snapshot: PanelIndicatorSnapshot,
        config: ChartIndicatorConfig,
        visibleIndices: Range<Int>,
        mapper: CoordinateMapper,
        displayScale: CGFloat = 2.0
    ) -> MainChartOverlayData {
        let norm = config.normalized()
        guard !norm.main.nakedMode, !visibleIndices.isEmpty else { return .empty }

        let maPolys = snapshot.mainMA.map { series in
            makeMainPolyline(
                label: "MA\(series.config.period)",
                colorRole: .slot(series.config.colorIndex),
                values: series.values,
                indices: visibleIndices,
                mapper: mapper,
                dash: nil
            )
        }
        let emaPolys = snapshot.mainEMA.map { series in
            makeMainPolyline(
                label: "EMA\(series.config.period)",
                colorRole: .slot(series.config.colorIndex),
                values: series.values,
                indices: visibleIndices,
                mapper: mapper,
                dash: nil
            )
        }
        var bollPolys: [MainOverlayPolyline] = []
        if let boll = snapshot.boll {
            let dash = MainChartLayout.dashPattern(displayScale: max(1, displayScale))
            bollPolys = [
                makeMainPolyline(label: "UPPER", colorRole: .bollUpper,
                                 values: boll.upper, indices: visibleIndices, mapper: mapper, dash: dash),
                makeMainPolyline(label: "MID", colorRole: .bollMid,
                                 values: boll.mid, indices: visibleIndices, mapper: mapper, dash: nil),
                makeMainPolyline(label: "LOWER", colorRole: .bollLower,
                                 values: boll.lower, indices: visibleIndices, mapper: mapper, dash: dash)
            ]
        }
        let visibleValues = collectVisibleMainOverlayValues(snapshot: snapshot, config: norm, visibleIndices: visibleIndices)
        return MainChartOverlayData(
            maPolylines: maPolys,
            emaPolylines: emaPolys,
            bollPolylines: bollPolys,
            allOverlayFiniteValues: visibleValues
        )
    }

    public static func buildSubCharts(
        snapshot: PanelIndicatorSnapshot,
        config: ChartIndicatorConfig,
        candles: ArraySlice<KLineCandle>,
        viewport: ChartViewport,
        panelFrames: ChartPanelFrames,
        displayScale: CGFloat
    ) -> [SubChartRenderData] {
        let activeTypes = config.normalized().activeSubCharts
        let pairs = [
            SubChartBuildInput(slot: 0, type: activeTypes.indices.contains(0) ? activeTypes[0] : .none,
                               series: snapshot.subChart1, frame: panelFrames.volumeChart),
            SubChartBuildInput(slot: 1, type: activeTypes.indices.contains(1) ? activeTypes[1] : .none,
                               series: snapshot.subChart2, frame: panelFrames.macdChart)
        ]
        let indices = viewport.startIndex ..< (viewport.startIndex + viewport.visibleCount)
        return pairs.compactMap { input in
            guard input.type != .none, let series = input.series, input.frame.width > 0, input.frame.height > 0 else { return nil }
            return buildOneSubChart(
                input: input,
                series: series,
                candles: candles,
                indices: indices,
                viewport: viewport,
                displayScale: displayScale
            )
        }
    }

    private struct SubChartBuildInput {
        let slot: Int
        let type: SubChartIndicatorType
        let series: SubChartComputedSeries?
        let frame: CGRect
    }

    private static func buildOneSubChart(
        input: SubChartBuildInput,
        series: SubChartComputedSeries,
        candles: ArraySlice<KLineCandle>,
        indices: Range<Int>,
        viewport: ChartViewport,
        displayScale: CGFloat
    ) -> SubChartRenderData {
        let slotIndex = input.slot
        let type = input.type
        let frame = input.frame
        let range = computeRange(series: series, indices: indices)
        let mapper = IndicatorMapper(
            frame: frame,
            valueRange: range,
            geometry: viewport.geometry,
            viewport: viewport,
            displayScale: displayScale
        )
        let (bars, polylines, zeroY) = buildSubChartShapes(
            series: series,
            candles: candles,
            indices: indices,
            mapper: mapper,
            displayScale: displayScale
        )
        let refLines = SubChartAxisLayout.referenceLines(for: type, frame: frame, range: range, displayScale: displayScale)
        let labels = SubChartAxisLayout.axisLabels(for: type, frame: frame, range: range, displayScale: displayScale)
        return SubChartRenderData(
            slotIndex: slotIndex,
            type: type,
            frame: frame,
            valueRange: range,
            zeroLineY: zeroY,
            referenceLines: refLines,
            bars: bars,
            polylines: polylines,
            axisLabels: labels
        )
    }

    private static func computeRange(series: SubChartComputedSeries, indices: Range<Int>) -> NonDegenerateRange {
        var bucket: [Double] = []
        switch series {
        case .vol(let vol):
            appendFinite(vol.volumes, in: indices, to: &bucket)
            for line in vol.maLines { appendFinite(line.values, in: indices, to: &bucket) }
            let upper = Swift.max(1.0, (bucket.max() ?? 1.0) * 1.05)
            return NonDegenerateRange.make(values: [], fallback: 0.0...upper)
        case .macd(let macd):
            appendFinite(macd.dif, in: indices, to: &bucket)
            appendFinite(macd.dea, in: indices, to: &bucket)
            appendFinite(macd.bar, in: indices, to: &bucket)
            return NonDegenerateRange.make(values: bucket + [0.0], fallback: -1.0...1.0)
        case .kdj(let kdj):
            appendFinite(kdj.k, in: indices, to: &bucket)
            appendFinite(kdj.d, in: indices, to: &bucket)
            appendFinite(kdj.j, in: indices, to: &bucket)
            return NonDegenerateRange.make(values: bucket + [0.0, 100.0], fallback: 0.0...100.0, paddingRatio: 0.04)
        case .rsi:
            return NonDegenerateRange.make(values: [], fallback: 0.0...100.0)
        case .wr:
            return NonDegenerateRange.make(values: [], fallback: -100.0...0.0)
        case .atr(let atr):
            appendFinite(atr.values, in: indices, to: &bucket)
            let upper = Swift.max(1e-4, (bucket.max() ?? 1.0) * 1.05)
            return NonDegenerateRange.make(values: [], fallback: 0.0...upper)
        case .obv(let obv):
            appendFinite(obv.values, in: indices, to: &bucket)
            if let ma = obv.maValues { appendFinite(ma, in: indices, to: &bucket) }
            return NonDegenerateRange.make(values: bucket, fallback: 0.0...1.0)
        }
    }

    private static func buildSubChartShapes(
        series: SubChartComputedSeries,
        candles: ArraySlice<KLineCandle>,
        indices: Range<Int>,
        mapper: IndicatorMapper,
        displayScale: CGFloat
    ) -> ([SubChartBarItem], [SubChartPolyline], CGFloat?) {
        switch series {
        case .vol(let vol):
            let bars = buildVolBars(vol.volumes, candles: candles, indices: indices, mapper: mapper, displayScale: displayScale)
            let lines = vol.maLines.map { line in
                makeSubPolyline(colorRole: .slot(line.config.colorIndex), values: line.values, indices: indices, mapper: mapper)
            }
            return (bars, lines, nil)
        case .macd(let macd):
            let zeroY = mapper.valueToY(0)
            let bars = buildMacdBars(macd.bar, indices: indices, mapper: mapper, zeroY: zeroY, displayScale: displayScale)
            let lines = [
                makeSubPolyline(colorRole: .macdDIF, values: macd.dif, indices: indices, mapper: mapper),
                makeSubPolyline(colorRole: .macdDEA, values: macd.dea, indices: indices, mapper: mapper)
            ]
            return (bars, lines, zeroY)
        case .kdj(let kdj):
            return ([], [
                makeSubPolyline(colorRole: .kdjK, values: kdj.k, indices: indices, mapper: mapper),
                makeSubPolyline(colorRole: .kdjD, values: kdj.d, indices: indices, mapper: mapper),
                makeSubPolyline(colorRole: .kdjJ, values: kdj.j, indices: indices, mapper: mapper)
            ], nil)
        case .rsi(let lines), .wr(let lines):
            return ([], lines.map { line in
                makeSubPolyline(colorRole: .slot(line.config.colorIndex), values: line.values, indices: indices, mapper: mapper)
            }, nil)
        case .atr(let atr):
            return ([], [makeSubPolyline(colorRole: .atr, values: atr.values, indices: indices, mapper: mapper)], nil)
        case .obv(let obv):
            var polys = [makeSubPolyline(colorRole: .obv, values: obv.values, indices: indices, mapper: mapper)]
            if let ma = obv.maValues {
                polys.append(makeSubPolyline(colorRole: .obvMA, values: ma, indices: indices, mapper: mapper))
            }
            return ([], polys, nil)
        }
    }

    private static func buildVolBars(
        _ volumes: [Double?],
        candles: ArraySlice<KLineCandle>,
        indices: Range<Int>,
        mapper: IndicatorMapper,
        displayScale: CGFloat
    ) -> [SubChartBarItem] {
        let width = mapper.geometry.candleWidth
        let minBar = 1 / max(1, displayScale)
        let baseline = mapper.frame.maxY
        var bars: [SubChartBarItem] = []
        for idx in indices where candles.indices.contains(idx) {
            guard idx >= 0, idx < volumes.count, let v = volumes[idx], v.isFinite else { continue }
            let cx = mapper.indexToX(idx)
            let top = mapper.valueToY(v)
            let height = max(baseline - top, minBar)
            let role: IndicatorColorRole = candles[idx].close >= candles[idx].open ? .candleUp : .candleDown
            let rect = CGRect(x: cx - width / 2, y: baseline - height, width: width, height: height)
            bars.append(SubChartBarItem(rect: rect, colorRole: role))
        }
        return bars
    }

    private static func buildMacdBars(
        _ barValues: [Double?],
        indices: Range<Int>,
        mapper: IndicatorMapper,
        zeroY: CGFloat,
        displayScale: CGFloat
    ) -> [SubChartBarItem] {
        let width = max(1, mapper.geometry.candleWidth * 0.6)
        let minBar = 1 / max(1, displayScale)
        var bars: [SubChartBarItem] = []
        for idx in indices {
            guard idx >= 0, idx < barValues.count, let v = barValues[idx], v.isFinite else { continue }
            let cx = mapper.indexToX(idx)
            let yVal = mapper.valueToY(v)
            let rawTop = v >= 0 ? yVal : zeroY
            let height = max(abs(yVal - zeroY), minBar)
            let y = v >= 0 ? min(rawTop, zeroY - height) : zeroY
            let role: IndicatorColorRole = v >= 0 ? .macdBarPositive : .macdBarNegative
            bars.append(SubChartBarItem(rect: CGRect(x: cx - width / 2, y: y, width: width, height: height), colorRole: role))
        }
        return bars
    }

    private static func makeMainPolyline(
        label: String,
        colorRole: IndicatorColorRole,
        values: [Double?],
        indices: Range<Int>,
        mapper: CoordinateMapper,
        dash: [CGFloat]?
    ) -> MainOverlayPolyline {
        let segments = IndicatorPolylineBuilder.segments(
            indices: indices,
            valueAt: { idx in (idx >= 0 && idx < values.count) ? values[idx] : nil },
            xAt: { mapper.indexToX($0) },
            yAt: { mapper.priceToY($0) }
        )
        return MainOverlayPolyline(label: label, colorRole: colorRole, segments: segments, dashPattern: dash)
    }

    private static func makeSubPolyline(
        colorRole: IndicatorColorRole,
        values: [Double?],
        indices: Range<Int>,
        mapper: IndicatorMapper
    ) -> SubChartPolyline {
        let segments = IndicatorPolylineBuilder.segments(
            indices: indices,
            valueAt: { idx in (idx >= 0 && idx < values.count) ? values[idx] : nil },
            xAt: { mapper.indexToX($0) },
            yAt: { mapper.valueToY($0) }
        )
        return SubChartPolyline(colorRole: colorRole, segments: segments)
    }

    private static func appendFinite(_ values: [Double?], in indices: Range<Int>, to bucket: inout [Double]) {
        for idx in indices where idx >= 0 && idx < values.count {
            if let v = values[idx], v.isFinite {
                bucket.append(v)
            }
        }
    }
}
