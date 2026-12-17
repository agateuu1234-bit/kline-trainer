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
        let syncedCrosshairIndex: Int?
        let topBarStyle: MainLegendTopBarStyle
        let maxVisibleSubCharts: Int
        let candleGlyphStyle: CandleGlyphStyle
        var compactMainLegend: Bool = false
    }

    struct IndicatorStageOutput {
        let slice: ArraySlice<KLineCandle>
        let visualCandles: ArraySlice<KLineCandle>?
        let renderViewport: ChartViewport
        let mainOverlay: MainChartOverlayData
        let subCharts: [SubChartRenderData]
        let legend: IndicatorLegendData
        let vpvrState: VpvrRenderState?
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
            baseViewport: baseViewport, crosshair: input.crosshair,
            syncedCrosshairIndex: input.syncedCrosshairIndex
        )
        let legend = IndicatorLegendLayout.build(
            config: input.config, snapshot: snapshot, focusIndex: focusIndex,
            panelFrames: input.frames,
            topBarStyle: input.topBarStyle,
            maxVisibleSubCharts: input.maxVisibleSubCharts,
            compactMainLegend: input.compactMainLegend
        )
        let visualCandles: ArraySlice<KLineCandle>? = input.candleGlyphStyle == .heikinAshi
            ? input.engine.heikinAshiCache.visibleSlice(
                for: input.panel,
                period: input.panelState.period,
                candles: input.candles,
                currentIdx: input.currentIdx,
                visibleRange: visibleRange,
                lastCandleOverride: synthesizedPartial
            )
            : nil
        let plotSlice = VisiblePlotSlice(
            baseViewport: baseViewport,
            slice: slice,
            visualCandles: visualCandles,
            visibleRange: visibleRange
        )
        return buildPlotViewportAndOutputs(
            plotSlice: plotSlice, snapshot: snapshot, input: input, legend: legend
        )
    }

    private struct VisiblePlotSlice {
        let baseViewport: ChartViewport
        let slice: ArraySlice<KLineCandle>
        let visualCandles: ArraySlice<KLineCandle>?
        let visibleRange: Range<Int>
    }

    private static func buildPlotViewportAndOutputs(
        plotSlice: VisiblePlotSlice,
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
            snapshot: snapshot, config: input.config, visibleIndices: plotSlice.visibleRange
        )
        let renderViewport = ChartViewport(
            startIndex: plotSlice.baseViewport.startIndex,
            visibleCount: plotSlice.baseViewport.visibleCount,
            pixelShift: plotSlice.baseViewport.pixelShift,
            geometry: plotSlice.baseViewport.geometry,
            priceRange: PriceRange.calculate(
                from: plotSlice.visualCandles ?? plotSlice.slice,
                overlayValues: visibleOverlayValues,
                maxOverlayExpansionRatio: PriceRange.defaultMainOverlayExpansionRatio
            ),
            mainChartFrame: mainPlotFrame
        )
        let mapper = CoordinateMapper(viewport: renderViewport, displayScale: 2.0)
        let mainOverlay = IndicatorRenderDataBuilder.buildMainOverlay(
            snapshot: snapshot, config: input.config, visibleIndices: plotSlice.visibleRange, mapper: mapper
        )
        let subCharts = IndicatorRenderDataBuilder.buildSubCharts(
            snapshot: snapshot, config: input.config, candles: plotSlice.slice, viewport: renderViewport,
            panelFrames: input.frames, displayScale: 2.0,
            maxVisibleSubCharts: input.maxVisibleSubCharts
        )
        let vpvrState: VpvrRenderState? = (!input.config.main.nakedMode && input.config.vpvr.isEnabled)
            ? VpvrCalculator.compute(
                visibleCandles: plotSlice.slice,
                bucketCount: input.config.vpvr.bucketCount
            )
            : nil
        return IndicatorStageOutput(
            slice: plotSlice.slice, visualCandles: plotSlice.visualCandles, renderViewport: renderViewport,
            mainOverlay: mainOverlay, subCharts: subCharts, legend: legend, vpvrState: vpvrState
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
        crosshair: CGPoint?,
        syncedCrosshairIndex: Int?
    ) -> Int {
        if visibleRange.isEmpty {
            return currentIdx
        }
        if let crosshair {
            let baseMapper = CoordinateMapper(viewport: baseViewport, displayScale: 2.0)
            let nearest = baseMapper.nearestIndex(forX: crosshair.x)
            return min(max(nearest, visibleRange.lowerBound), visibleRange.upperBound - 1)
        }
        if let syncedCrosshairIndex, visibleRange.contains(syncedCrosshairIndex) {
            return syncedCrosshairIndex
        }
        return visibleRange.upperBound - 1
    }
}
