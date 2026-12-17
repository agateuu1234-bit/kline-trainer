// ios/Contracts/Sources/KlineTrainerContracts/Render/RenderStateBuilder+DrawingAssembly.swift
// 从 RenderStateBuilder 主文件拆出的画线/标记装配与节点选中解析阶段，保持单文件内聚与低圈复杂度。

import CoreGraphics
import Foundation

extension RenderStateBuilder {

    struct RenderAssemblyContext {
        let engine: TrainingEngine
        let panel: PanelId
        let panelState: PanelViewState
        let candles: [KLineCandle]
        let stage: IndicatorStageOutput
        let frames: ChartPanelFrames
        let crosshairInput: CrosshairRenderInput
        let options: RenderBuildOptions
    }

    private struct DrawingAssemblyOutput {
        let visible: [DrawingObject]
        let ghostDrawingIDs: Set<DrawingID>
        let pendingAnchors: [DrawingAnchor]
        let pendingStyle: DrawingDefaultStyle
        let selectedDrawingID: DrawingID?
        let selectedDrawingIsReadOnly: Bool
        let renderSelectedNodeIndex: Int?
    }

    @MainActor
    static func assembleRenderState(_ ctx: RenderAssemblyContext) -> KLineRenderState {
        let tick = ctx.engine.tick.globalTickIndex
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: ctx.engine.allCandles)?.candles
        let slice = ctx.stage.slice
        let volumeRange = NonDegenerateRange.make(
            values: [0.0] + slice.map { Double($0.volume) }, fallback: 0.0...1.0)
        let macdRange = NonDegenerateRange.make(
            values: slice.flatMap { [$0.macdDiff, $0.macdDea, $0.macdBar].compactMap { $0 } },
            fallback: -0.001...0.001)
        let isPreview = ctx.options.panelStateOverride != nil
        let drawingOut = resolveDrawingAssembly(ctx, tick: tick)
        return KLineRenderState(
            panel: ctx.panelState,
            frames: ctx.frames,
            viewport: ctx.stage.renderViewport,
            visibleCandles: slice,
            volumeRange: volumeRange,
            macdRange: macdRange,
            markers: ctx.engine.markers,
            drawings: drawingOut.visible,
            crosshairPoint: ctx.crosshairInput.primaryPoint,
            previousCloseBeforeVisible: previousCloseBeforeVisible(
                candles: ctx.candles, startIndex: ctx.stage.renderViewport.startIndex),
            selectedDrawingID: drawingOut.selectedDrawingID,
            selectedNodeIndex: drawingOut.renderSelectedNodeIndex,
            pendingAnchors: drawingOut.pendingAnchors,
            pendingStyle: drawingOut.pendingStyle,
            pendingSelectedNodeIndex: resolvePendingSelectedNodeIndex(
                engine: ctx.engine,
                pendingAnchors: drawingOut.pendingAnchors,
                panel: ctx.panel
            ),
            resolvedMarkers: resolveMarkers(
                engine: ctx.engine, candles: ctx.candles, atomic: atomic, tick: tick, slice: slice),
            timeRulerDays: resolveTimeRulerDays(
                visible: drawingOut.visible, period: ctx.panelState.period, candles: ctx.candles),
            nodelessDragPreview: isPreview
                ? nil : makeNodelessDragPreview(engine: ctx.engine, panel: ctx.panel, visible: drawingOut.visible),
            editingTextDrawingID: resolveEditingTextDrawingID(
                engine: ctx.engine,
                isPreview: isPreview,
                panel: ctx.panel,
                period: ctx.panelState.period,
                visible: drawingOut.visible
            ),
            mainOverlayData: ctx.stage.mainOverlay,
            subCharts: ctx.stage.subCharts,
            indicatorLegend: ctx.stage.legend,
            ghostDrawingIDs: drawingOut.ghostDrawingIDs,
            selectedDrawingIsReadOnly: drawingOut.selectedDrawingIsReadOnly,
            candleGlyphStyle: ctx.engine.candleGlyphStyle,
            visualCandles: ctx.stage.visualCandles,
            subChartBarStyle: ctx.engine.subChartBarStyle,
            chartSkin: ctx.engine.chartSkin,
            syncedCrosshair: ctx.crosshairInput.syncedTarget,
            vpvrState: ctx.stage.vpvrState)
    }

    @MainActor
    private static func resolveDrawingAssembly(_ ctx: RenderAssemblyContext, tick: Int) -> DrawingAssemblyOutput {
        let isPreview = ctx.options.panelStateOverride != nil
        let layered = visibleDrawingsWithLayers(
            engine: ctx.engine,
            panel: ctx.panel,
            tick: tick,
            revealingHiddenOriginals: ctx.engine.drawingSession.revealingHiddenOriginals,
            upperPeriodOverride: ctx.options.previewPanelPeriods?.upper,
            lowerPeriodOverride: ctx.options.previewPanelPeriods?.lower,
            slotPeriodOverrides: ctx.options.previewSlotPeriods
        )
        let visible = layered.entries.map(\.drawing)
        let pendingAnchors = isPreview ? [] : visiblePendingAnchors(engine: ctx.engine, panel: ctx.panel)
        let pendingStyle = pendingAnchors.isEmpty
            ? DrawingDefaultStyle()
            : ctx.engine.drawingSession.defaultStyle.sanitized(for: ctx.engine.drawingSession.activeDrawingTool ?? .horizontal)
        let selectedDrawingID = isPreview ? nil : (ctx.engine.drawingSession.selectedPanel == ctx.panel
            ? ctx.engine.drawingSession.selectedDrawingID : nil)
        let selectedDrawingIsReadOnly = selectedDrawingID != nil
            && ctx.engine.flow.mode == .review
            && ctx.engine.drawingSession.selectedLayer == .original
        let renderSelectedNodeIndex = resolveRenderSelectedNodeIndex(
            engine: ctx.engine,
            selectedDrawingID: selectedDrawingID,
            selectedDrawingIsReadOnly: selectedDrawingIsReadOnly,
            panel: ctx.panel,
            visible: visible
        )
        return DrawingAssemblyOutput(
            visible: visible,
            ghostDrawingIDs: layered.ghostDrawingIDs,
            pendingAnchors: pendingAnchors,
            pendingStyle: pendingStyle,
            selectedDrawingID: selectedDrawingID,
            selectedDrawingIsReadOnly: selectedDrawingIsReadOnly,
            renderSelectedNodeIndex: renderSelectedNodeIndex
        )
    }

    @MainActor
    private static func resolveRenderSelectedNodeIndex(
        engine: TrainingEngine,
        selectedDrawingID: DrawingID?,
        selectedDrawingIsReadOnly: Bool,
        panel: PanelId,
        visible: [DrawingObject]
    ) -> Int? {
        guard !selectedDrawingIsReadOnly, let selID = selectedDrawingID else { return nil }
        guard let drawing = visible.last(where: { $0.id == selID }) else {
            return (engine.drawingSession.mode == .draw) ? nil : engine.drawingSession.selectedNodeIndex
        }
        if let dragged = draggedNodeIndex(engine: engine, panel: panel, drawing: drawing, selID: selID) {
            return dragged
        }
        if drawing.toolType == .text {
            return (drawing.textForm != .plain && drawing.tailAnchor != nil)
                ? DrawingNodeGeometry.textTailNodeIndex : nil
        }
        if engine.drawingSession.mode == .draw {
            return drawModeNodeIndex(engine: engine, drawing: drawing)
        }
        return engine.drawingSession.selectedNodeIndex
    }

    @MainActor
    private static func consumedAnchorCount(for drawing: DrawingObject) -> Int? {
        guard DrawingNodeGeometry.toolsWithNodes.contains(drawing.toolType),
              let maxAnchors = DrawingToolRegistry.tools[drawing.toolType]?.requiredAnchors.upperBound else {
            return nil
        }
        return min(drawing.anchors.count, max(0, maxAnchors))
    }

    @MainActor
    private static func draggedNodeIndex(
        engine: TrainingEngine,
        panel: PanelId,
        drawing: DrawingObject,
        selID: DrawingID
    ) -> Int? {
        guard let owner = engine.drawingSession.nodeDragOwner,
              owner.panel == panel,
              owner.drawingID == selID,
              let consumed = consumedAnchorCount(for: drawing),
              owner.anchorIndex >= 0,
              owner.anchorIndex < consumed else {
            return nil
        }
        return owner.anchorIndex
    }

    @MainActor
    private static func drawModeNodeIndex(engine: TrainingEngine, drawing: DrawingObject) -> Int? {
        guard engine.drawingSession.pendingAnchors.isEmpty,
              let consumed = consumedAnchorCount(for: drawing),
              consumed > 0 else {
            return nil
        }
        if let focused = engine.drawingSession.drawModeFocusedNodeIndex,
           focused >= 0,
           focused < consumed {
            return focused
        }
        return consumed - 1
    }

    @MainActor
    private static func resolveEditingTextDrawingID(
        engine: TrainingEngine,
        isPreview: Bool,
        panel: PanelId,
        period: Period,
        visible: [DrawingObject]
    ) -> DrawingID? {
        guard !isPreview, let edit = engine.drawingSession.activeTextEdit,
              edit.panel == panel,
              case .editing(let id, _) = edit.kind,
              visible.contains(where: { $0.id == id && $0.period == period })
        else { return nil }
        return id
    }

    @MainActor
    private static func resolvePendingSelectedNodeIndex(
        engine: TrainingEngine,
        pendingAnchors: [DrawingAnchor],
        panel: PanelId
    ) -> Int? {
        guard !pendingAnchors.isEmpty, engine.drawingSession.isPolylineDraftActive else { return nil }
        if let owner = engine.drawingSession.nodeDragOwner,
           owner.mode == .polylineDraftAnchor,
           owner.panel == panel,
           owner.drawingID == DrawingSession.polylineDraftPreviewID,
           pendingAnchors.indices.contains(owner.anchorIndex) {
            return owner.anchorIndex
        }
        if let focused = engine.drawingSession.polylineDraftFocusedNodeIndex,
           pendingAnchors.indices.contains(focused) {
            return focused
        }
        return pendingAnchors.count - 1
    }

    @MainActor
    private static func resolveMarkers(
        engine: TrainingEngine,
        candles: [KLineCandle],
        atomic: [KLineCandle]?,
        tick: Int,
        slice: ArraySlice<KLineCandle>
    ) -> [ResolvedMarker] {
        engine.markers.compactMap { marker in
            guard marker.globalTick <= tick,
                  let idx = MarkersLayout.findCandleIndex(for: marker, in: candles[...], atomic: atomic),
                  slice.indices.contains(idx) else { return nil }
            return ResolvedMarker(candleIndex: idx, direction: marker.direction)
        }
    }

    private static func resolveTimeRulerDays(
        visible: [DrawingObject],
        period: Period,
        candles: [KLineCandle]
    ) -> [DrawingID: Int] {
        var result: [DrawingID: Int] = [:]
        for d in visible where d.toolType == .timeRuler {
            if let days = TimeRulerMetrics.estimatedDays(drawing: d, period: period, candles: candles) {
                result[d.id] = days
            }
        }
        return result
    }
}
