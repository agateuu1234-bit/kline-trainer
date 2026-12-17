#if canImport(UIKit)
import CoreGraphics
import UIKit

extension ChartContainerView.Coordinator {

    struct RenderInputFingerprint: Equatable {
        let viewportKey: ViewportFreshnessKey
        let panelRevision: UInt64
        let interactionMode: ChartInteractionMode
        let activePanel: PanelId
        let isTemporarilyZoomedFromMultiGrid: Bool
        let padSubChartCapacityConfig: PadSubChartCapacityConfig
        let indicatorCycleState: ChartIndicatorCycleState
        let copySanitizationMode: CopySanitizationMode
        let periodStateRevision: Int
        let crosshairPoint: CGPoint?
        let syncedCrosshairTarget: SyncedCrosshairTarget?
        let syncedCrosshairState: CrosshairSyncState?
        let drawingsRevision: Int
        let markerCount: Int
        let lastMarkerTick: Int?
        let reviewDrawingsRevision: Int
        let loadedReviewHiddenIds: Set<DrawingID>
        let drawingModeActive: Bool
        let selectedPanel: PanelId?
        let selectedDrawingID: DrawingID?
        let selectedNodeIndex: Int?
        let drawModeFocusedNodeIndex: Int?
        let polylineDraftFocusedNodeIndex: Int?
        let pendingAnchors: [DrawingAnchor]
        let pendingAnchorPanel: PanelId?
        let defaultStyle: DrawingDefaultStyle
        let activeDrawingTool: DrawingToolType?
        let interactionToolMode: DrawingSession.DrawingSessionMode
        let isPolylineDraftActive: Bool
        let activeTextEdit: DrawingSession.TextEditSession?
        let selectedLayer: DrawingLayer?
        let revealingHiddenOriginals: Bool
    }

    func currentRenderFingerprint(
        bounds: CGRect,
        view: KLineView,
        engine: TrainingEngine,
        maxVisibleSubCharts: Int,
        activeSynced: SyncedCrosshairTarget?
    ) -> RenderInputFingerprint {
        let slotState = engine.panelState(for: panel)
        let candleCount = engine.allCandles[slotState.period]?.count ?? 0
        let viewportKey = ViewportFreshnessKey(
            viewID: ObjectIdentifier(view),
            engineID: ObjectIdentifier(engine),
            bounds: bounds,
            topBarStyle: topBarStyle,
            maxVisibleSubCharts: maxVisibleSubCharts,
            paneMode: engine.paneMode,
            period: slotState.period,
            intradayMode: engine.intradayMode(of: panel),
            visibleCount: slotState.visibleCount,
            offset: slotState.offset,
            candleCount: candleCount,
            globalTickIndex: engine.tick.globalTickIndex,
            indicatorConfig: engine.effectiveChartIndicatorConfig,
            candleGlyphStyle: engine.candleGlyphStyle,
            subChartBarStyle: engine.subChartBarStyle,
            chartSkin: engine.chartSkin
        )
        let session = engine.drawingSession
        return RenderInputFingerprint(
            viewportKey: viewportKey,
            panelRevision: slotState.revision,
            interactionMode: slotState.interactionMode,
            activePanel: engine.activePanel,
            isTemporarilyZoomedFromMultiGrid: engine.isTemporarilyZoomedFromMultiGrid,
            padSubChartCapacityConfig: engine.padSubChartCapacityConfig,
            indicatorCycleState: engine.indicatorCycleState,
            copySanitizationMode: engine.copySanitizationMode,
            periodStateRevision: engine.periodStateRevision,
            crosshairPoint: crosshairPoint,
            syncedCrosshairTarget: activeSynced,
            syncedCrosshairState: (crosshairPoint == nil) ? syncedCrosshairState : nil,
            drawingsRevision: engine.drawingsRevision,
            markerCount: engine.markers.count,
            lastMarkerTick: engine.markers.last?.globalTick,
            reviewDrawingsRevision: engine.reviewDrawingsRevision,
            loadedReviewHiddenIds: Set(engine.loadedReviewHiddenIds),
            drawingModeActive: session.drawingModeActive,
            selectedPanel: session.selectedPanel,
            selectedDrawingID: session.selectedDrawingID,
            selectedNodeIndex: session.selectedNodeIndex,
            drawModeFocusedNodeIndex: session.drawModeFocusedNodeIndex,
            polylineDraftFocusedNodeIndex: session.polylineDraftFocusedNodeIndex,
            pendingAnchors: session.pendingAnchors,
            pendingAnchorPanel: session.pendingAnchorPanel,
            defaultStyle: session.defaultStyle,
            activeDrawingTool: session.activeDrawingTool,
            interactionToolMode: session.mode,
            isPolylineDraftActive: session.isPolylineDraftActive,
            activeTextEdit: session.activeTextEdit,
            selectedLayer: session.selectedLayer,
            revealingHiddenOriginals: session.revealingHiddenOriginals
        )
    }

    func handleZeroBoundsRenderReset(engine: TrainingEngine) {
        lastRebuiltRenderBounds = .zero
        lastRenderFingerprint = nil
        engine.drawingSession.clearViewportMapper(panel: panel)
        engine.drawingSession.setPreviewSource(nil, panel: panel)
        lastBuiltViewportKey = nil
        refreshSelectionGeometryHint(engine: engine)
    }

    func shouldSkipRedundantRenderRebuild(
        force: Bool,
        engine: TrainingEngine,
        view: KLineView,
        fingerprint: RenderInputFingerprint
    ) -> Bool {
        guard !force,
              engine.drawingSession.nodeDragOwner == nil,
              lastRenderFingerprint == fingerprint else {
            return false
        }
        return !view.renderState.visibleCandles.isEmpty
            || view.renderState.intradayState != nil
            || engine.allCandles[fingerprint.viewportKey.period]?.isEmpty == true
    }

    func capturePreviewSwipeSnapshot(
        direction: PeriodDirection,
        sourceView view: KLineView
    ) -> PanelSnapshot? {
        guard let engine,
              view.bounds.width > 0, view.bounds.height > 0,
              let previewMap = engine.previewAllVisiblePanelStatesAfterStep(direction),
              let targetPanelState = previewMap[panel] else {
            return nil
        }
        let previewView = resolvedOffscreenPreviewView(bounds: view.bounds)
        configureOffscreenPreviewView(previewView, sourceView: view, engine: engine)
        let maxSubCharts = currentMaxVisibleSubCharts(for: view.bounds, view: view, engine: engine)
        let previewPeriodsMap = previewMap.mapValues(\.period)
        previewView.renderState = RenderStateBuilder.make(
            engine: engine,
            panel: panel,
            bounds: view.bounds,
            crosshairInput: CrosshairRenderInput(primaryPoint: nil, syncedTarget: nil),
            options: RenderBuildOptions(
                topBarStyle: topBarStyle,
                maxVisibleSubCharts: maxSubCharts,
                panelStateOverride: targetPanelState,
                previewPanelPeriods: (
                    previewPeriodsMap[.upper] ?? engine.upperPanel.period,
                    previewPeriodsMap[.lower] ?? engine.lowerPanel.period
                ),
                previewSlotPeriods: previewPeriodsMap,
                compactMainLegend: engine.paneMode.isMultiGrid
            )
        )
        guard let image = Self.rasterizeKLineView(
            previewView,
            traitCollection: view.traitCollection,
            forceRedraw: true
        ) else {
            return nil
        }
        return PanelSnapshot(image: image, size: view.bounds.size)
    }

    private func resolvedOffscreenPreviewView(bounds: CGRect) -> KLineView {
        if let existing = offscreenPreviewView {
            existing.frame = bounds
            return existing
        }
        let created = KLineView(frame: bounds)
        offscreenPreviewView = created
        return created
    }

    private func configureOffscreenPreviewView(
        _ previewView: KLineView,
        sourceView: KLineView,
        engine: TrainingEngine
    ) {
        previewView.panel = panel
        previewView.overrideUserInterfaceStyle = sourceView.overrideUserInterfaceStyle != .unspecified
            ? sourceView.overrideUserInterfaceStyle
            : sourceView.traitCollection.userInterfaceStyle
        previewView.showsFusedTopBar = (topBarStyle == .fusedLeadingPeriodTrailingToggle)
        previewView.isCompactMultiGridLegend = engine.paneMode.isMultiGrid
        previewView.showsLegacyPeriodBadge = (topBarStyle == .legacyTrailingPeriod)
        previewView.paneDisplayMode = engine.paneMode
        previewView.isPanelActive = (engine.activePanel == panel)
    }
}
#endif
