import CoreGraphics

extension RenderStateBuilder {

    struct IndicatorStageInput {
        let engine: TrainingEngine
        let panel: PanelId
        let panelState: PanelViewState
        let candles: [KLineCandle]
        let tick: Int
        let atomic: [KLineCandle]?
        let currentIdx: Int
        let bounds: CGRect
        let config: ChartIndicatorConfig
        let frames: ChartPanelFrames
        let crosshair: CGPoint?
        let isMainLegendExpanded: Bool
        let topBarStyle: MainLegendTopBarStyle
        let maxVisibleSubCharts: Int
    }

    struct IndicatorStageOutput {
        let slice: ArraySlice<KLineCandle>
        let renderViewport: ChartViewport
        let mainOverlay: MainChartOverlayData
        let subCharts: [SubChartRenderData]
        let legend: IndicatorLegendData
    }

    /// 4 步无循环依赖管线（Spec §6.1）：
    /// 1) 面板外框 `frames`；2) 水平几何 `baseViewport` + `focusIndex`；
    /// 3) 图例安全带与折行 `legend`；4) 有效绘图区 `mainPlotFrame` -> `renderViewport` 与主副图渲染数据。
    @MainActor
    static func resolveIndicatorStage(_ input: IndicatorStageInput) -> IndicatorStageOutput? {
        let baseViewport = makeViewport(
            panelState: input.panelState, candles: input.candles, tick: input.tick,
            bounds: input.bounds, atomic: input.atomic, mainChartFrame: input.frames.mainChart
        )
        guard let (slice, synthesizedPartial) = resolveVisibleSliceAndPartial(
            candles: input.candles, baseViewport: baseViewport,
            currentIdx: input.currentIdx, tick: input.tick, atomic: input.atomic
        ) else {
            return nil
        }

        let visibleRange = baseViewport.startIndex ..< (baseViewport.startIndex + baseViewport.visibleCount)
        let snapshot = input.engine.indicatorCache.snapshot(
            for: input.panel, period: input.panelState.period, currentIdx: input.currentIdx,
            candles: input.candles[0...input.currentIdx], config: input.config,
            lastCandleOverride: synthesizedPartial
        )
        let focusIndex = resolveLegendFocusIndex(
            visibleRange: visibleRange, currentIdx: input.currentIdx,
            baseViewport: baseViewport, crosshair: input.crosshair
        )
        let expandedMaxHeight = max(
            input.frames.mainChart.height,
            input.bounds.height - input.frames.mainChart.minY
        )
        let legend = IndicatorLegendLayout.build(
            config: input.config, snapshot: snapshot, focusIndex: focusIndex,
            panelFrames: input.frames, mainExpanded: input.isMainLegendExpanded,
            expandedMaxHeight: expandedMaxHeight,
            topBarStyle: input.topBarStyle,
            maxVisibleSubCharts: input.maxVisibleSubCharts
        )
        return buildPlotViewportAndOutputs(
            baseViewport: baseViewport, slice: slice, visibleRange: visibleRange,
            snapshot: snapshot, input: input, legend: legend
        )
    }

    private static func buildPlotViewportAndOutputs(
        baseViewport: ChartViewport,
        slice: ArraySlice<KLineCandle>,
        visibleRange: Range<Int>,
        snapshot: PanelIndicatorSnapshot,
        input: IndicatorStageInput,
        legend: IndicatorLegendData
    ) -> IndicatorStageOutput {
        let safeBand = legend.mainSafeBandHeight
        let mainPlotFrame = CGRect(
            x: input.frames.mainChart.minX,
            y: input.frames.mainChart.minY + safeBand,
            width: input.frames.mainChart.width,
            height: max(1, input.frames.mainChart.height - safeBand)
        )
        let visibleOverlayValues = IndicatorRenderDataBuilder.collectVisibleMainOverlayValues(
            snapshot: snapshot, config: input.config, visibleIndices: visibleRange
        )
        let renderViewport = ChartViewport(
            startIndex: baseViewport.startIndex,
            visibleCount: baseViewport.visibleCount,
            pixelShift: baseViewport.pixelShift,
            geometry: baseViewport.geometry,
            priceRange: PriceRange.calculate(from: slice, overlayValues: visibleOverlayValues),
            mainChartFrame: mainPlotFrame
        )
        let mapper = CoordinateMapper(viewport: renderViewport, displayScale: 2.0)
        let mainOverlay = IndicatorRenderDataBuilder.buildMainOverlay(
            snapshot: snapshot, config: input.config, visibleIndices: visibleRange, mapper: mapper
        )
        let subCharts = IndicatorRenderDataBuilder.buildSubCharts(
            snapshot: snapshot, config: input.config, candles: slice, viewport: renderViewport,
            panelFrames: input.frames, displayScale: 2.0,
            maxVisibleSubCharts: input.maxVisibleSubCharts
        )
        return IndicatorStageOutput(
            slice: slice, renderViewport: renderViewport,
            mainOverlay: mainOverlay, subCharts: subCharts, legend: legend
        )
    }

    /// 聚合感知 reveal（spec 2026-06-15-aggregate-aware-reveal）：进行中聚合 K 线用已揭示原子 K 线 partial 合成并就地改 base-indexed slice。
    private static func resolveVisibleSliceAndPartial(
        candles: [KLineCandle],
        baseViewport: ChartViewport,
        currentIdx: Int,
        tick: Int,
        atomic: [KLineCandle]?
    ) -> (ArraySlice<KLineCandle>, KLineCandle?)? {
        var slice = candles[baseViewport.startIndex ..< baseViewport.startIndex + baseViewport.visibleCount]
        let lastVisibleIdx = baseViewport.startIndex + baseViewport.visibleCount - 1
        let synthesizedPartial: KLineCandle?
        if let atomic, atomic.indices.contains(tick),
           isInProgressAggregate(candle: candles[currentIdx], atomic: atomic, tick: tick) {
            let prev = currentIdx > 0 ? candles[currentIdx - 1] : nil
            if let synthesized = PartialAggregateCandle.synthesize(
                original: candles[currentIdx], previousCandle: prev, atomic: atomic, tick: tick
            ) {
                synthesizedPartial = synthesized
            } else if lastVisibleIdx == currentIdx {
                return nil
            } else {
                synthesizedPartial = nil
            }
        } else {
            synthesizedPartial = nil
        }
        if lastVisibleIdx == currentIdx, let synthesizedPartial {
            slice[currentIdx] = synthesizedPartial
        }
        return (slice, synthesizedPartial)
    }

    private static func resolveLegendFocusIndex(
        visibleRange: Range<Int>,
        currentIdx: Int,
        baseViewport: ChartViewport,
        crosshair: CGPoint?
    ) -> Int {
        if visibleRange.isEmpty {
            return currentIdx
        }
        guard let crosshair else {
            return visibleRange.upperBound - 1
        }
        let baseMapper = CoordinateMapper(viewport: baseViewport, displayScale: 2.0)
        let nearest = baseMapper.nearestIndex(forX: crosshair.x)
        return min(max(nearest, visibleRange.lowerBound), visibleRange.upperBound - 1)
    }
}
