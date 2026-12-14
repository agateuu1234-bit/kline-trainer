// Kline Trainer Swift Contracts — C8a RenderStateBuilder（视口几何 + buildRenderState）
// Spec: kline_trainer_modules_v1.4.md §C8 (L1409-1467) + §C1a 几何 (L887-927)
//     + kline_trainer_plan_v1.5.md §坐标映射 (L104-233)
// Design: docs/superpowers/specs/2026-06-07-pr-c8a-chart-container-render-design.md
//
// 平台无关（无 UIKit）：host 全量单测 + C8b H1 handler 复用 makeViewport/visibleCandleRange。
// 视口几何：分母 = panelState.visibleCount（顺位 3 去硬编码；≤0 fallback 80）+ 条件锚定 + offset 分解。

import CoreGraphics

/// WP-A4：打包主操作屏光标与跨屏联动光标输入，保持 `RenderStateBuilder.make` 参数计数稳定。
public struct CrosshairRenderInput: Equatable, Sendable {
    public let primaryPoint: CGPoint?
    public let syncedTarget: SyncedCrosshairTarget?

    public init(primaryPoint: CGPoint? = nil, syncedTarget: SyncedCrosshairTarget? = nil) {
        self.primaryPoint = primaryPoint
        self.syncedTarget = syncedTarget
    }
}

struct RenderBuildOptions {
    let topBarStyle: MainLegendTopBarStyle
    let maxVisibleSubCharts: Int?
    let panelStateOverride: PanelViewState?
    let previewPanelPeriods: (upper: Period, lower: Period)?

    init(
        topBarStyle: MainLegendTopBarStyle = .legacyTrailingPeriod,
        maxVisibleSubCharts: Int? = nil,
        panelStateOverride: PanelViewState? = nil,
        previewPanelPeriods: (upper: Period, lower: Period)? = nil
    ) {
        self.topBarStyle = topBarStyle
        self.maxVisibleSubCharts = maxVisibleSubCharts
        self.panelStateOverride = panelStateOverride
        self.previewPanelPeriods = previewPanelPeriods
    }
}

public enum RenderStateBuilder {
    /// 渲染常量。defaultVisibleCount = seed/fallback 单一来源（engine init 与 ≤0 兜底共用）；zoom clamp 在 PinchZoomModel。
    static let defaultVisibleCount = 80
    static let candleWidthRatio: CGFloat = 0.7
    /// 水平留白布局（B1）：左侧不留空槽（0 槽，首根中心内缩 0.5 槽以完整显示实体不裁切，左缘留 0.15*step 半缝），
    /// 右侧固定物理留白：末根 K 线实体右缘距 mainFrame 右缘恒定 15.0 pt
    /// （iPhone 15 Pro Max 460 PPI @3x ≈ 6.037 pt/mm → 15.0 pt ≈ 2.48 mm，处于 2~3 mm 舒适区）。
    /// 跨全周期与全缩放档位（20..240）一致，不随单根 K 线宽度缩放漂移。
    static let leftPaddingSlotCount = 0
    static let leftSafeMarginSteps: CGFloat = CGFloat(leftPaddingSlotCount) + 0.5
    static let fixedRightPaddingPt: CGFloat = 15.0
    /// 极端窄画布（< 60 pt）退化保护：右留白最多占画布宽 25%，保证 usableWidth > 0。
    static let maxRightPaddingWidthRatio: CGFloat = 0.25

    static func rightPaddingPt(mainFrameWidth: CGFloat) -> CGFloat {
        guard mainFrameWidth.isFinite, mainFrameWidth > 0 else { return 0 }
        return min(fixedRightPaddingPt, mainFrameWidth * maxRightPaddingWidthRatio)
    }

    static func candleStep(mainFrameWidth: CGFloat, targetVisibleCount: Int) -> CGFloat {
        let safeTarget = max(1, targetVisibleCount)
        let halfGapRatio = (1 - candleWidthRatio) * 0.5
        let usableWidth = mainFrameWidth - rightPaddingPt(mainFrameWidth: mainFrameWidth)
        return usableWidth / (CGFloat(safeTarget) + CGFloat(leftPaddingSlotCount) - halfGapRatio)
    }

    /// 首根可见 K 线在无右对齐/无滚动时的基准中心横坐标（左缘不留空槽，仅内缩 0.5 * candleStep 保实体不裁切）。
    static func leftMargin(candleStep: CGFloat) -> CGFloat {
        candleStep * leftSafeMarginSteps
    }

    /// 末根可见 K 线中心距画布右缘的留白（固定实体右缘留白 rightPaddingPt + 0.35 * candleStep）。
    static func rightMargin(mainFrameWidth: CGFloat, targetVisibleCount: Int) -> CGFloat {
        let step = candleStep(mainFrameWidth: mainFrameWidth, targetVisibleCount: targetVisibleCount)
        return rightPaddingPt(mainFrameWidth: mainFrameWidth) + step * (candleWidthRatio * 0.5)
    }

    /// RFC-C：可见切片首根之前一根的收盘（startIndex>0 时存在于完整数组、在切片外）。
    /// 供十字光标信息栏算最左可见 K 线的真实涨跌基准（codex R2-M）。
    static func previousCloseBeforeVisible(candles: [KLineCandle], startIndex: Int) -> Double? {
        startIndex > 0 ? candles[startIndex - 1].close : nil
    }

    /// 主入口：装配完整 KLineRenderState。空 candle / bounds.width 或 height <=0 → .empty。
    /// 不取 displayScale（renderState 无该字段；亚像素对齐在 KLineView.draw 用 traitCollection.displayScale）。
    @MainActor
    public static func make(engine: TrainingEngine, panel: PanelId, bounds: CGRect,
                            crosshair: CGPoint? = nil,
                            topBarStyle: MainLegendTopBarStyle = .legacyTrailingPeriod,
                            maxVisibleSubCharts: Int? = nil,
                            panelStateOverride: PanelViewState? = nil,
                            previewPanelPeriods: (upper: Period, lower: Period)? = nil) -> KLineRenderState {
        make(
            engine: engine,
            panel: panel,
            bounds: bounds,
            crosshairInput: CrosshairRenderInput(primaryPoint: crosshair, syncedTarget: nil),
            options: RenderBuildOptions(
                topBarStyle: topBarStyle,
                maxVisibleSubCharts: maxVisibleSubCharts,
                panelStateOverride: panelStateOverride,
                previewPanelPeriods: previewPanelPeriods
            )
        )
    }

    /// WP-A4：5 参数内部入口，同时支持主操作屏光标与跨屏联动光标（保 public 8-arg `make` 兼容）。
    @MainActor
    static func make(
        engine: TrainingEngine,
        panel: PanelId,
        bounds: CGRect,
        crosshairInput: CrosshairRenderInput,
        options: RenderBuildOptions = .init()
    ) -> KLineRenderState {
        let panelState = options.panelStateOverride ?? ((panel == .upper) ? engine.upperPanel : engine.lowerPanel)
        let candles = engine.allCandles[panelState.period] ?? []
        guard !candles.isEmpty, bounds.width > 0, bounds.height > 0 else { return .empty }
        let tick = engine.tick.globalTickIndex
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: engine.allCandles)?.candles
        guard let currentIdx = effectiveCurrentCandleIndex(candles: candles, tick: tick, atomic: atomic) else { return .empty }
        let config = engine.effectiveChartIndicatorConfig
        let capacityLimit = options.maxVisibleSubCharts ?? SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: engine.paneMode,
            orientation: SubChartCapacityPolicy.orientation(boundsSize: bounds.size),
            formFactor: .compactPhone
        )
        let frames = ChartPanelFrames.split(in: bounds, subChartCount: min(config.subChartCount, max(0, capacityLimit)))
        let isPreview = options.panelStateOverride != nil
        let effectiveSyncedCrosshair: SyncedCrosshairTarget? =
            (crosshairInput.primaryPoint == nil && !isPreview) ? crosshairInput.syncedTarget : nil
        let stageInput = IndicatorStageInput(
            engine: engine, panel: panel, panelState: panelState, candles: candles,
            tick: tick, atomic: atomic, currentIdx: currentIdx, bounds: bounds,
            config: config, frames: frames, crosshair: crosshairInput.primaryPoint,
            syncedCrosshairIndex: effectiveSyncedCrosshair?.snappedIndex,
            topBarStyle: options.topBarStyle,
            maxVisibleSubCharts: capacityLimit,
            candleGlyphStyle: engine.candleGlyphStyle
        )
        guard let stage = resolveIndicatorStage(stageInput) else { return .empty }
        return assembleRenderState(
            RenderAssemblyContext(
                engine: engine,
                panel: panel,
                panelState: panelState,
                candles: candles,
                stage: stage,
                frames: frames,
                crosshairInput: CrosshairRenderInput(
                    primaryPoint: crosshairInput.primaryPoint,
                    syncedTarget: effectiveSyncedCrosshair
                ),
                options: options
            )
        )
    }

    private struct RenderAssemblyContext {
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
    private static func resolveDrawingAssembly(_ ctx: RenderAssemblyContext, tick: Int) -> DrawingAssemblyOutput {
        let isPreview = ctx.options.panelStateOverride != nil
        let layered = visibleDrawingsWithLayers(
            engine: ctx.engine,
            panel: ctx.panel,
            tick: tick,
            revealingHiddenOriginals: ctx.engine.drawingSession.revealingHiddenOriginals,
            upperPeriodOverride: ctx.options.previewPanelPeriods?.upper,
            lowerPeriodOverride: ctx.options.previewPanelPeriods?.lower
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
    private static func assembleRenderState(_ ctx: RenderAssemblyContext) -> KLineRenderState {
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
            syncedCrosshair: ctx.crosshairInput.syncedTarget)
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
        if let owner = engine.drawingSession.nodeDragOwner,
           owner.panel == panel,
           owner.drawingID == selID,
           let drawing = visible.last(where: { $0.id == selID }),
           DrawingNodeGeometry.toolsWithNodes.contains(drawing.toolType),
           let maxAnchors = DrawingToolRegistry.tools[drawing.toolType]?.requiredAnchors.upperBound {
            let consumed = min(drawing.anchors.count, max(0, maxAnchors))
            if owner.anchorIndex >= 0 && owner.anchorIndex < consumed {
                return owner.anchorIndex
            }
        }
        if let drawing = visible.last(where: { $0.id == selID }),
           drawing.toolType == .text {
            return (drawing.textForm != .plain && drawing.tailAnchor != nil)
                ? DrawingNodeGeometry.textTailNodeIndex : nil
        }
        if engine.drawingSession.mode == .draw {
            guard engine.drawingSession.pendingAnchors.isEmpty,
                  let drawing = visible.last(where: { $0.id == selID }),
                  DrawingNodeGeometry.toolsWithNodes.contains(drawing.toolType),
                  let maxAnchors = DrawingToolRegistry.tools[drawing.toolType]?.requiredAnchors.upperBound
            else { return nil }
            let consumed = min(drawing.anchors.count, max(0, maxAnchors))
            guard consumed > 0 else { return nil }
            if let focused = engine.drawingSession.drawModeFocusedNodeIndex,
               focused >= 0 && focused < consumed {
                return focused
            }
            return consumed - 1
        }
        return engine.drawingSession.selectedNodeIndex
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

    @MainActor
    private static func makeNodelessDragPreview(
        engine: TrainingEngine,
        panel: PanelId,
        visible: [DrawingObject]
    ) -> NodelessDragPreview? {
        let session = engine.drawingSession
        let sourceDrawings = (engine.flow.mode == .review) ? engine.reviewDrawings : engine.drawings
        guard let owner = session.nodeDragOwner,
              let tx = session.nodeDragTranslationX,
              tx.isFinite,
              owner.panel == panel,
              owner.panel == session.selectedPanel,
              owner.drawingID == session.selectedDrawingID,
              owner.mode == .cycleSpacing || owner.mode == .translateAll,
              visible.contains(where: { $0.id == owner.drawingID }),
              let committed = sourceDrawings.first(where: { $0.id == owner.drawingID })
        else { return nil }

        switch committed.toolType {
        case .cycle:
            guard committed.anchors.count >= 2 else { return nil }
            return NodelessDragPreview(
                drawingID: committed.id,
                mode: owner.mode == .cycleSpacing ? .cycleSpacing : .translateAll,
                baseAnchor0Index: committed.anchors[0].candleIndex,
                baseAnchor1Index: committed.anchors[1].candleIndex,
                translationX: tx
            )
        case .fib:
            guard !committed.anchors.isEmpty else { return nil }
            return NodelessDragPreview(
                drawingID: committed.id,
                mode: .translateAll,
                baseAnchor0Index: committed.anchors[0].candleIndex,
                baseAnchor1Index: nil,
                translationX: tx
            )
        default:
            return nil
        }
    }

    /// D147：返回本面板此刻可见且正在落点中的 pending 锚（非 `.draw` / 非属主面板 / 混周期 / 异周期均返回空）。
    @MainActor
    static func visiblePendingAnchors(engine: TrainingEngine, panel: PanelId) -> [DrawingAnchor] {
        let session = engine.drawingSession
        guard session.drawingModeActive,
              session.mode == .draw,
              session.pendingAnchorPanel == panel,
              !session.pendingAnchors.isEmpty else {
            return []
        }
        let panelPeriod = (panel == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
        guard session.pendingAnchors.allSatisfy({ $0.period == panelPeriod }) else {
            return []
        }
        var anchors = session.pendingAnchors
        if let owner = session.nodeDragOwner,
           owner.mode == .polylineDraftAnchor,
           owner.panel == panel,
           owner.drawingID == DrawingSession.polylineDraftPreviewID,
           case .polylineDraft(_, let currentAnchor) = session.nodeDragPayload,
           anchors.indices.contains(owner.anchorIndex) {
            anchors[owner.anchorIndex] = currentAnchor
        }
        return anchors
    }

    /// **D40（1b-i PR-3）：命中集合 ≡ 渲染集合的唯一真相。** 返回某面板此刻看得见的画线，**按渲染序**
    /// （数组序 = z-order，后画的在上）。渲染方（`make`）**原样消费**；命中方（`DrawingHitTester`）
    /// `.reversed()` 后取第一个命中（D33 最上层优先）。
    /// 三条判据只在这里出现一次，**不得在别处再写一遍**（spec §3）：
    ///   ① review 叠加层（只读原训练线 `drawings` + 复盘新画线 `reviewDrawings`）；
    ///   ② `belongsToPanel`（D29 周期绑定 + `upper.period == lower.period` 损坏态下退回 `panelPosition`）；
    ///   ③ `revealTick <= tick` 渐显。
    /// 各写一遍的后果不是"多一份代码"：同周期 fail-safe 那个损坏态下，点一个面板会命中甚至（PR-4 起）
    /// 删除**渲染在另一个面板上**的线。
    /// D40 / D212：双层（`.original` + `.review`）渲染/命中统一真相；同步产出复盘「全部显示」虚影 id 集合。
    @MainActor
    static func visibleDrawingsWithLayers(
        engine: TrainingEngine,
        panel: PanelId,
        tick: Int,
        revealingHiddenOriginals: Bool = false,
        upperPeriodOverride: Period? = nil,
        lowerPeriodOverride: Period? = nil
    ) -> (entries: [(drawing: DrawingObject, layer: DrawingLayer)], ghostDrawingIDs: Set<DrawingID>) {
        let isReview = (engine.flow.mode == .review)
        let hiddenOriginals: Set<DrawingID> = isReview ? Set(engine.loadedReviewHiddenIds) : []
        var ghostIDs: Set<DrawingID> = []
        let resolvedUpper = upperPeriodOverride ?? engine.upperPanel.period
        let resolvedLower = lowerPeriodOverride ?? engine.lowerPanel.period
        let candidates: [(drawing: DrawingObject, layer: DrawingLayer)] =
            engine.drawings.map { ($0, DrawingLayer.original) }
            + (isReview ? engine.reviewDrawings.map { ($0, DrawingLayer.review) } : [])
        let filtered = candidates.filter { entry in
            let drawing = entry.drawing
            guard belongsToPanel(drawing, panel: panel,
                                 upperPeriod: resolvedUpper, lowerPeriod: resolvedLower),
                  drawing.revealTick <= tick,
                  DrawingToolRegistry.tools[drawing.toolType] != nil else {
                return false
            }
            if entry.layer == .original && hiddenOriginals.contains(drawing.id) {
                if revealingHiddenOriginals {
                    ghostIDs.insert(drawing.id)
                } else {
                    return false
                }
            }
            return true
        }
        let dragged = applyNodeDragOverride(filtered, engine: engine, panel: panel)
        let projected = applyTextEditProjection(dragged, engine: engine, panel: panel)
        return (entries: projected, ghostDrawingIDs: ghostIDs)
    }

    @MainActor
    static func visibleDrawings(engine: TrainingEngine, panel: PanelId, tick: Int) -> [DrawingObject] {
        visibleDrawingsWithLayers(
            engine: engine,
            panel: panel,
            tick: tick,
            revealingHiddenOriginals: engine.drawingSession.revealingHiddenOriginals
        ).entries.map(\.drawing)
    }

    @MainActor
    private static func applyTextEditProjection(
        _ list: [(drawing: DrawingObject, layer: DrawingLayer)],
        engine: TrainingEngine,
        panel: PanelId
    ) -> [(drawing: DrawingObject, layer: DrawingLayer)] {
        guard let edit = engine.drawingSession.activeTextEdit, edit.panel == panel else {
            return list
        }
        let isReview = (engine.flow.mode == .review)
        let panelPeriod = (panel == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
        switch edit.kind {
        case .creating(let anchor, let tailAnchor, let style):
            guard anchor.period == panelPeriod else { return list }
            let preview = DrawingObject(
                id: DrawingSession.textDraftPreviewID,
                toolType: .text,
                anchors: [anchor],
                isExtended: false,
                panelPosition: panel == .upper ? 0 : 1,
                revealTick: engine.tick.globalTickIndex,
                period: anchor.period,
                colorToken: style.textColorToken,
                text: edit.draftText,
                fontSize: style.fontSize,
                textColorToken: style.textColorToken,
                textForm: style.textForm,
                tailAnchor: style.textForm == .plain ? nil : tailAnchor
            )
            return list + [(preview, isReview ? .review : .original)]

        case .editing(let drawingID, _):
            return list.map { entry in
                let d = entry.drawing
                guard d.id == drawingID, d.period == panelPeriod, !(isReview && entry.layer == .original) else {
                    return entry
                }
                let updated = DrawingObject(
                    id: d.id, toolType: d.toolType, anchors: d.anchors,
                    isExtended: d.isExtended, panelPosition: d.panelPosition,
                    revealTick: d.revealTick, period: d.period,
                    lineSubType: d.lineSubType, lineStyle: d.lineStyle,
                    thickness: d.thickness, colorToken: d.colorToken,
                    labelMode: d.labelMode, locked: d.locked,
                    text: edit.draftText, fontSize: d.fontSize,
                    textColorToken: d.textColorToken, textForm: d.textForm,
                    tailAnchor: d.tailAnchor
                )
                return (updated, entry.layer)
            }
        }
    }

    /// D135 第 2 条：把**正在被拖**的那一条替换成拖动中的样子。落在这一处（而不是只落渲染路径），
    /// 是为了让 D40「命中集合 ≡ 渲染集合」在拖动的**每一个瞬间**都字面成立。
    ///
    /// ⛔⛔ **本函数零写入**（D135b 末段 / G10）：不变量不成立时**只是不施加覆盖**（fail-closed 读）。
    /// 「就地定住」是**写入**，只允许发生在手势回调里 —— 在渲染求值里写状态会造成
    /// 「写 → 失效 → 再渲染」的循环（同 `DrawingSession.swift:57-59` 记录的那条陷阱）。
    @MainActor
    private static func applyNodeDragOverride(_ list: [(drawing: DrawingObject, layer: DrawingLayer)], engine: TrainingEngine,
                                              panel: PanelId) -> [(drawing: DrawingObject, layer: DrawingLayer)] {
        let session = engine.drawingSession
        guard let owner = session.nodeDragOwner, let payload = session.nodeDragPayload,
              owner.panel == panel,
              owner.panel == session.selectedPanel,
              owner.drawingID == session.selectedDrawingID           // D135b 不变量
        else { return list }
        let isReview = (engine.flow.mode == .review)
        return list.map { entry in
            let d = entry.drawing
            guard d.id == owner.drawingID, !(isReview && entry.layer == .original) else { return entry }
            let anchors: [DrawingAnchor]
            var tailAnchor = d.tailAnchor
            switch payload {
            case .single(let current):
                guard d.anchors.indices.contains(owner.anchorIndex) else { return entry }
                var copy = d.anchors
                copy[owner.anchorIndex] = current
                anchors = copy
            case .all(let nextAnchors):
                guard nextAnchors.count == d.anchors.count else { return entry }
                anchors = nextAnchors
            case .textGeometry(let nextAnchor, let nextTail):
                guard d.toolType == .text else { return entry }
                anchors = [nextAnchor]
                tailAnchor = nextTail
            case .polylineDraft:
                return entry
            }
            let updated = DrawingObject(
                id: d.id, toolType: d.toolType, anchors: anchors,
                isExtended: d.isExtended, panelPosition: d.panelPosition,
                revealTick: d.revealTick, period: d.period,
                lineSubType: d.lineSubType, lineStyle: d.lineStyle,
                thickness: d.thickness, colorToken: d.colorToken,
                labelMode: d.labelMode, locked: d.locked,
                text: d.text, fontSize: d.fontSize,
                textColorToken: d.textColorToken, textForm: d.textForm,
                tailAnchor: tailAnchor)
            return (updated, entry.layer)
        }
    }

    /// D29（1a-i Task 6）：画线归属哪个面板——按 `drawing.period` 落该 period 当前所在的面板，
    /// 不再看 `panelPosition`（命中集合 `visibleDrawings`（1b-i PR-3）复用本函数）。
    static func belongsToPanel(_ drawing: DrawingObject, panel: PanelId,
                               upperPeriod: Period, lowerPeriod: Period) -> Bool {
        // 先 period 匹配（codex plan-high）：period 不符一律不属于本面板——即使在同周期 fail-safe 下也不例外，
        // 否则一条 .weekly 线会在两面板都 .m60 的损坏态下被 panelPosition 硬塞进 .m60 面板，坐标系错。
        let panelPeriod = (panel == .upper) ? upperPeriod : lowerPeriod
        guard drawing.period == panelPeriod else { return false }
        // fail-safe（D29）：period 已匹配，且两面板同周期（损坏/版本错位 resume）→ 再用 panelPosition 破平局，只渲染在一个面板
        if upperPeriod == lowerPeriod {
            return drawing.panelPosition == (panel == .upper ? 0 : 1)
        }
        return true
    }

    /// C8b H1 handler 复用：当前可见 candle 索引半开区间。委托 makeViewport 单一真相。
    /// 〔C8b 调用面 provisional〕：handler 在 animator.stop() 后取当时 engine 的 panelState（offset 冻结）
    /// + candles + tick + bounds 调本函数；若 C8b 实测签名不足按 C8b 自有 review 调整，不回改 C8a 数学。
    public static func visibleCandleRange(panelState: PanelViewState, candles: [KLineCandle],
                                          tick: Int, bounds: CGRect, atomic: [KLineCandle]?) -> Range<Int> {
        guard !candles.isEmpty, bounds.width > 0 else { return 0..<0 }
        guard effectiveCurrentCandleIndex(candles: candles, tick: tick, atomic: atomic) != nil else { return 0..<0 }
        let vp = makeViewport(panelState: panelState, candles: candles, tick: tick, bounds: bounds, atomic: atomic)
        return vp.startIndex ..< vp.startIndex + vp.visibleCount
    }

    public static func visibleCandleRange(panelState: PanelViewState, candles: [KLineCandle],
                                          tick: Int, bounds: CGRect, m3: [KLineCandle]? = nil) -> Range<Int> {
        visibleCandleRange(panelState: panelState, candles: candles, tick: tick, bounds: bounds, atomic: m3)
    }

    /// 共享几何内核（spec §二.B1 / D4 单一真相）：makeViewport 的 startIndex 派生与 offsetBounds 的边界派生
    /// 都消费它，杜绝两套几何公式漂移。纯值、平台无关。
    struct GeometryCore: Equatable, Sendable {
        let baseStartIndex: Int
        let upperBound: Int
        let candleStep: CGFloat
        let leftMargin: CGFloat
        let visibleCount: Int
    }

    static func geometryCore(mainFrameWidth: CGFloat, rawVisible: Int,
                             candleCount: Int, currentIdx: Int) -> GeometryCore {
        let target = rawVisible > 0 ? rawVisible : defaultVisibleCount
        let visibleCount = min(target, candleCount)
        let candleStep = Self.candleStep(mainFrameWidth: mainFrameWidth, targetVisibleCount: target)
        let leftMargin = Self.leftMargin(candleStep: candleStep)
        // B1：以目标屏宽根数 target（而非 visibleCount）推导基准起始索引；
        // 当已揭示根数 <= target 时 baseStartIndex <= 0，-baseStartIndex 给出右侧对齐所需左侧空槽数。
        let baseStartIndex = currentIdx - (target - 1)
        // reveal RFC（2026-06-15, #113）：upperBound = max(0, baseStartIndex)
        // = autoTracking 锚（baseStartIndex）即最新可见边，前向滚动（朝新）不可越当前 tick（禁前窥）。
        // 少根数/早 tick base<=0 → upperBound=0（无滚动空间，最新根右对齐至右安全边线）。
        let upperBound = max(0, baseStartIndex)
        return GeometryCore(baseStartIndex: baseStartIndex, upperBound: upperBound,
                            candleStep: candleStep, leftMargin: leftMargin,
                            visibleCount: visibleCount)
    }

    /// bounce 接线所需的 offset 边界：`minOffset = 0`（最新边），`maxOffset = max(0, baseStartIndex)·step`（最老边）。
    /// 所有有效非空正几何（含无滚动空间 `upperBound == 0`）均开放双边对称阻尼弹簧边（`[.min, .max]`）；
    /// 仅空 K 线或非有限/非正退化几何为 `[]`。
    struct OffsetBounds: Equatable, Sendable {
        let minOffset: CGFloat       // 最新边（当前 tick 处，offset 0；可对称弹簧过拖留白，0 未来 K 线泄露）
        let maxOffset: CGFloat       // 最老边（≥ minOffset）
        let candleStep: CGFloat
        let bounceEdges: Set<Edge>
        enum Edge: Hashable, Sendable { case min, max }

        init(minOffset: CGFloat, maxOffset: CGFloat, candleStep: CGFloat, bounceEdges: Set<Edge>? = nil) {
            self.minOffset = minOffset
            self.maxOffset = maxOffset
            self.candleStep = candleStep
            self.bounceEdges = bounceEdges ?? ((candleStep.isFinite && candleStep > 0) ? [.min, .max] : [])
        }
    }

    static func offsetBounds(mainFrameWidth: CGFloat, rawVisible: Int,
                             candleCount: Int, currentIdx: Int) -> OffsetBounds {
        let core = geometryCore(mainFrameWidth: mainFrameWidth, rawVisible: rawVisible,
                                candleCount: candleCount, currentIdx: currentIdx)
        // 空 candle（visibleCount == 0）或非有限/非正几何（width <= 0 / NaN / inf）→ 退化单点 [0, 0] 且不可弹（codex R3 / R2-M / 退化）。
        guard core.visibleCount > 0, core.candleStep.isFinite, core.candleStep > 0 else {
            let safeStep = (core.visibleCount > 0 && core.candleStep.isFinite) ? core.candleStep : 0
            return OffsetBounds(minOffset: 0, maxOffset: 0, candleStep: safeStep, bounceEdges: [])
        }
        // 无滚动空间（upperBound == 0，如少根数/早 tick/缩到最小全部在屏内）：
        // 静止区间为 [0, 0]，但仍允许双边对称弹性回弹 [.min, .max]，避免拖动时纹丝不动像卡死。
        guard core.upperBound > 0 else {
            return OffsetBounds(minOffset: 0, maxOffset: 0, candleStep: core.candleStep, bounceEdges: [.min, .max])
        }
        let maxOffset = roundTripEdge(integer: core.baseStartIndex, step: core.candleStep)
        let minOffset = roundTripEdge(integer: core.baseStartIndex - core.upperBound, step: core.candleStep)
        return OffsetBounds(minOffset: minOffset, maxOffset: maxOffset, candleStep: core.candleStep, bounceEdges: [.min, .max])
    }

    /// R1b-wire 便捷重载（D1）：从 engine 抽取 candles/tick/visibleCount + split 出 mainChart 宽，算 numeric
    /// offset 边界喂 engine（Coordinator 用；engine 不反向依赖 ChartPanelFrames/像素）。复用 `make` 的 extraction。
    /// M4：传 **raw** `visibleCount`（与 makeViewport 一致；≤0→80 fallback 在 geometryCore 内统一）。
    @MainActor
    static func offsetBounds(engine: TrainingEngine, panel: PanelId, bounds: CGRect) -> OffsetBounds {
        let ps = (panel == .upper) ? engine.upperPanel : engine.lowerPanel
        let candles = engine.allCandles[ps.period] ?? []
        let mainW = ChartPanelFrames.split(in: bounds).mainChart.width
        guard let currentIdx = effectiveCurrentCandleIndex(
            candles: candles,
            tick: engine.tick.globalTickIndex,
            atomic: TrainingSetPeriodSemantics.resolveAtomicCandles(in: engine.allCandles)?.candles
        ) else {
            return OffsetBounds(minOffset: 0, maxOffset: 0, candleStep: 0)
        }
        return offsetBounds(mainFrameWidth: mainW, rawVisible: ps.visibleCount,
                            candleCount: candles.count, currentIdx: currentIdx)
    }

    /// FP round-trip 守门（codex R1-M / C1a verify-and-correct）：返回一个 edge，使 makeViewport 的
    /// plain `Int((edge/step).rounded(.down)) == integer`。`integer·step` 在非整除 step 下可 FP 偏移致 floor 偏 1；
    /// 按 floor 方向 ULP-nudge 至吻合（bounded）。**调用方须先保 step 有限正（offsetBounds 已守，codex R2-M）**——
    /// 但本函数对非有限 quotient 仍 fail-safe（quotient 非有限 → 直接返 integer·step 不进 Int() 防 trap）。
    static func roundTripEdge(integer: Int, step: CGFloat) -> CGFloat {
        guard step.isFinite, step > 0 else { return CGFloat(integer) * step }
        var edge = CGFloat(integer) * step
        var n = 0
        while n < 32 {
            let q = edge / step
            guard q.isFinite else { break }   // 防 Int(NaN/inf) trap（codex R2-M）
            let f = Int(q.rounded(.down))
            if f == integer { break }
            edge = f < integer ? edge.nextUp : edge.nextDown
            n += 1
        }
        return edge
    }

    /// 视口几何推导（唯一拥有 startIndex/pixelShift 装配的函数；make 与 visibleCandleRange 都经它）。
    /// **前置约束**：`candles` 非空、`bounds.width > 0`（调用方 make/visibleCandleRange 已守 .empty/空）。
    /// 支持 autoTracking（offset=0）与 freeScrolling（非零 offset 分解 + 边界饱和）；C8b H1 handler 复用点。
    static func makeViewport(panelState: PanelViewState, candles: [KLineCandle],
                             tick: Int, bounds: CGRect, atomic: [KLineCandle]?,
                             mainChartFrame: CGRect? = nil) -> ChartViewport {
        let mainFrame = mainChartFrame ?? ChartPanelFrames.split(in: bounds).mainChart
        let count = candles.count
        guard let currentIdx = effectiveCurrentCandleIndex(candles: candles, tick: tick, atomic: atomic) else {
            return ChartViewport(startIndex: 0, visibleCount: 0, pixelShift: 0,
                                 geometry: ChartGeometry(candleStep: 0, candleWidth: 0, gap: 0),
                                 priceRange: PriceRange(min: 0, max: 1),
                                 mainChartFrame: mainFrame)
        }
        let core = geometryCore(mainFrameWidth: mainFrame.width, rawVisible: panelState.visibleCount,
                                candleCount: count, currentIdx: currentIdx)
        let candleStep = core.candleStep
        let geometry = ChartGeometry(candleStep: candleStep,
                                     candleWidth: candleStep * candleWidthRatio,
                                     gap: candleStep - candleStep * candleWidthRatio)
        let baseStartIndex = core.baseStartIndex
        let upperBound = core.upperBound        // reveal RFC：= max(0, baseStartIndex)（禁前窥，语义在 geometryCore）
        // offset 分解（C8b freeScrolling 复用；C8a offset=0 且满屏时 rightAlignShift=0/scrollShift=0）。
        // 符号契约（CoordinateMapper Geometry.swift）：pixelShift>0 = candles 右移。
        let wholeShift = Int((panelState.offset / candleStep).rounded(.down))   // floor
        let startIndex = min(max(baseStartIndex - wholeShift, 0), upperBound)
        let rightAlignShift = CGFloat(max(0, -baseStartIndex)) * candleStep
        let scrollShift = resolveScrollShift(
            offset: panelState.offset,
            baseStartIndex: baseStartIndex,
            upperBound: upperBound,
            startIndex: startIndex,
            wholeShift: wholeShift,
            candleStep: candleStep
        )
        let pixelShift = core.leftMargin + rightAlignShift + scrollShift
        let sliceEnd = resolveSliceEnd(
            startIndex: startIndex,
            currentIdx: currentIdx,
            visibleCount: core.visibleCount,
            mainFrameWidth: mainFrame.width,
            pixelShift: pixelShift,
            candleStep: candleStep
        )
        let slice = candles[startIndex ..< sliceEnd]
        return ChartViewport(startIndex: startIndex, visibleCount: slice.count,
                             pixelShift: pixelShift, geometry: geometry,
                             priceRange: PriceRange.calculate(from: slice),
                             mainChartFrame: mainFrame)
    }

    /// 余量 ∈ [0,candleStep)；按 startIndex *落位* 判饱和（非按 clamp 是否改值，F3）。
    /// ⚠️ 分支顺序硬约束：必须先判 `upperBound == 0`，再判 `startIndex == upperBound`，最后判 `startIndex == 0`。
    private static func resolveScrollShift(
        offset: CGFloat,
        baseStartIndex: Int,
        upperBound: Int,
        startIndex: Int,
        wholeShift: Int,
        candleStep: CGFloat
    ) -> CGFloat {
        if upperBound == 0 {
            // 无滚动空间（少根数/早 tick/缩到最小全在屏内）：静止锚定右对齐基线，非零渲染对称回弹。
            return offset.isFinite ? offset : 0
        }
        if startIndex == upperBound {
            return offset < 0 ? offset : 0
        }
        if startIndex == 0 {
            let maxOffset = roundTripEdge(integer: baseStartIndex, step: candleStep)
            return offset > maxOffset ? offset - maxOffset : 0
        }
        return offset - CGFloat(wholeShift) * candleStep
    }

    /// reveal RFC + 历史平移右缘铺满（消除历史查看时右侧空白，同时严格 ≤ currentIdx + 1 禁前窥）。
    private static func resolveSliceEnd(
        startIndex: Int,
        currentIdx: Int,
        visibleCount: Int,
        mainFrameWidth: CGFloat,
        pixelShift: CGFloat,
        candleStep: CGFloat
    ) -> Int {
        let halfBodyRatio = candleWidthRatio * 0.5
        var rightmostOnScreenOffset = max(0, visibleCount - 1)
        if candleStep.isFinite, candleStep > 0 {
            let rawRightIndex = ((mainFrameWidth - pixelShift) / candleStep + halfBodyRatio).rounded(.down)
            if rawRightIndex.isFinite {
                rightmostOnScreenOffset = max(0, Int(rawRightIndex))
            }
        }
        return min(startIndex + rightmostOnScreenOffset + 1, currentIdx + 1)
    }

    static func makeViewport(panelState: PanelViewState, candles: [KLineCandle],
                             tick: Int, bounds: CGRect, m3: [KLineCandle]? = nil) -> ChartViewport {
        makeViewport(panelState: panelState, candles: candles, tick: tick, bounds: bounds, atomic: m3)
    }

    /// 当前有效 K 线索引：若提供有效 `atomic`，按 `coverageEnd >= atomic[tick].datetime` 与 `candleHasStarted`
    /// 处理轴前并列与跨界周洞（洞内回退至洞前已完成 K 线；开盘前返回 `nil`）。
    /// 未提供 `atomic` 时沿用传统 `endGlobalIndex >= tick` 定位（空数组返回 `nil`）。
    static func isInProgressAggregate(
        candle: KLineCandle,
        atomic: [KLineCandle],
        tick: Int
    ) -> Bool {
        if candle.endGlobalIndex > tick { return true }
        guard candle.endGlobalIndex == tick,
              candle.period != atomic[0].period else {
            return false
        }
        let closeTime = TrainingSetPeriodSemantics.sessionClose(
            datetime: candle.datetime,
            period: candle.period
        )
        return atomic[tick].datetime < closeTime
    }

    static func effectiveCurrentCandleIndex(candles: [KLineCandle], tick: Int,
                                            atomic: [KLineCandle]?) -> Int? {
        guard !candles.isEmpty else { return nil }
        if let atomic, atomic.indices.contains(tick) {
            let (candidateIdx, hasStarted) = TrainingSetPeriodSemantics.resolveCandidate(
                in: candles, atomic: atomic, tick: tick)
            if candidateIdx < candles.count {
                if hasStarted { return candidateIdx }
                return candidateIdx > 0 ? candidateIdx - 1 : nil
            }
            return candles.count - 1
        }
        let rawIdx = candles.partitioningIndex { $0.endGlobalIndex >= tick }
        return min(rawIdx, candles.count - 1)
    }

    static func effectiveCurrentCandleIndex(candles: [KLineCandle], tick: Int,
                                            m3: [KLineCandle]? = nil) -> Int? {
        effectiveCurrentCandleIndex(candles: candles, tick: tick, atomic: m3)
    }

    static func currentCandleIndex(candles: [KLineCandle], tick: Int,
                                   atomic: [KLineCandle]?) -> Int {
        effectiveCurrentCandleIndex(candles: candles, tick: tick, atomic: atomic) ?? 0
    }

    static func currentCandleIndex(candles: [KLineCandle], tick: Int,
                                   m3: [KLineCandle]? = nil) -> Int {
        effectiveCurrentCandleIndex(candles: candles, tick: tick, atomic: m3) ?? 0
    }
}
