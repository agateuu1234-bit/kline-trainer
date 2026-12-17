// ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView+CrosshairSync.swift
// WP-A4: 跨屏联动十字光标桥接、生命周期协调、Tick 续播与主副屏状态同步扩展。

#if canImport(UIKit)
import CoreGraphics
import UIKit

extension ChartContainerView.Coordinator {

    func enterCrosshairForTesting(at location: CGPoint) { enterCrosshair(at: location) }
    func moveCrosshairForTesting(to location: CGPoint) { moveCrosshair(to: location) }
    func exitCrosshairForTesting() { exitCrosshair(releaseOwnership: true) }

    func setSyncedCrosshair(_ target: SyncedCrosshairTarget?, syncedState: CrosshairSyncState? = nil) {
        syncedCrosshairTarget = target
        syncedCrosshairState = syncedState
        if !crosshairActive {
            setCrosshair(nil)
        }
    }

    func demotePrimaryCrosshair(clearSyncedTarget: Bool) {
        crosshairActive = false
        arbiter.crosshairMode = false
        lastSnappedIndex = nil
        lastPublishedSyncState = nil
        if clearSyncedTarget {
            syncedCrosshairTarget = nil
            syncedCrosshairState = nil
        }
        setCrosshair(nil)
    }

    func syncCrosshairBridge(panel: PanelId, bridge: CrosshairSyncBridge?) {
        if self.crosshairSyncBridge !== bridge || self.panel != panel {
            self.crosshairSyncBridge?.unregister(panel: self.panel, owner: self)
        }
        self.crosshairSyncBridge = bridge
        bridge?.register(panel: panel, owner: self) { [weak self] state in
            self?.applySyncedCrosshair(state)
        }
        scheduleReplayActiveSyncStateIfNeeded(panel: panel, bridge: bridge)
    }

    private func scheduleReplayActiveSyncStateIfNeeded(panel: PanelId, bridge: CrosshairSyncBridge?) {
        guard !pendingSyncReplayScheduled,
              !crosshairActive,
              syncedCrosshairTarget == nil,
              syncedCrosshairState == nil,
              let activeState = bridge?.currentState,
              activeState.sourcePanel != panel else {
            return
        }
        pendingSyncReplayScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingSyncReplayScheduled = false
            guard !self.crosshairActive,
                  self.syncedCrosshairTarget == nil,
                  self.syncedCrosshairState == nil,
                  let latestState = self.crosshairSyncBridge?.currentState,
                  latestState.sourcePanel != self.panel else {
                return
            }
            self.applySyncedCrosshair(latestState)
        }
    }

    func unregisterCrosshairSyncBridge() {
        crosshairSyncBridge?.unregister(panel: panel, owner: self)
        crosshairSyncBridge = nil
    }

    func reconcileCrosshairLifecycleInSync(
        engine: TrainingEngine,
        crosshairOwner: PanelId?,
        drawing: Bool
    ) {
        clearCrosshairIfPeriodOrPaneChanged(engine: engine)
        reconcileOwnerTransition(incomingOwner: crosshairOwner)
        clearCrosshairIfDisallowed(engine: engine, drawing: drawing)
    }

    private func clearCrosshairIfPeriodOrPaneChanged(engine: TrainingEngine) {
        let currentPeriod = engine.period(of: panel)
        let currentIntradayMode = engine.intradayMode(of: panel)
        let periodChanged = lastSyncedPeriod != nil && lastSyncedPeriod != currentPeriod
        let paneModeChanged = lastSyncedPaneMode != nil && lastSyncedPaneMode != engine.paneMode
        let intradayChanged = lastSyncedIntradayMode != nil && lastSyncedIntradayMode != currentIntradayMode
        lastSyncedPeriod = currentPeriod
        lastSyncedPaneMode = engine.paneMode
        lastSyncedIntradayMode = currentIntradayMode
        guard periodChanged || paneModeChanged || intradayChanged,
              crosshairActive || syncedCrosshairTarget != nil || syncedCrosshairState != nil else {
            return
        }
        demotePrimaryCrosshair(clearSyncedTarget: true)
        scheduleAsyncBridgeClear()
    }

    private func reconcileOwnerTransition(incomingOwner: PanelId?) {
        switch CrosshairTapResolver.resolveSyncExit(
            incomingOwner: incomingOwner,
            previousOwner: lastSyncedOwner,
            panel: panel,
            crosshairActive: crosshairActive
        ) {
        case .exitTakenOver:
            demotePrimaryCrosshair(clearSyncedTarget: false)
        case .exitOwnerCleared:
            demotePrimaryCrosshair(clearSyncedTarget: true)
        case .none:
            if incomingOwner == nil, lastSyncedOwner != nil,
               syncedCrosshairTarget != nil || syncedCrosshairState != nil {
                setSyncedCrosshair(nil)
            }
        }
        lastSyncedOwner = incomingOwner
    }

    private func clearCrosshairIfDisallowed(engine: TrainingEngine, drawing: Bool) {
        if !engine.paneMode.isMultiPanel,
           syncedCrosshairTarget != nil || syncedCrosshairState != nil {
            setSyncedCrosshair(nil)
        }
        if drawing, crosshairActive || syncedCrosshairTarget != nil || syncedCrosshairState != nil {
            demotePrimaryCrosshair(clearSyncedTarget: true)
            scheduleAsyncBridgeClear()
        }
    }

    private func scheduleAsyncBridgeClear() {
        let release = setCrosshairOwner
        let bridge = crosshairSyncBridge
        DispatchQueue.main.async {
            bridge?.clear()
            release?(nil)
        }
    }

    private func buildSyncState(
        snappedIndex: Int,
        state: KLineRenderState,
        engine: TrainingEngine
    ) -> CrosshairSyncState? {
        if let intraday = state.intradayState {
            guard intraday.points.indices.contains(snappedIndex),
                  let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: engine.allCandles)?.candles else {
                return nil
            }
            let globalTick = intraday.points[snappedIndex].globalTick
            guard atomic.indices.contains(globalTick) else { return nil }
            return CrosshairSyncState(
                sourcePanel: panel,
                sourcePeriod: intraday.atomicPeriod,
                sourceCandle: atomic[globalTick],
                sourceIndex: globalTick
            )
        }
        guard state.visibleCandles.indices.contains(snappedIndex) else { return nil }
        let period = engine.period(of: panel)
        return CrosshairSyncState(
            sourcePanel: panel,
            sourcePeriod: period,
            sourceCandle: state.visibleCandles[snappedIndex],
            sourceIndex: snappedIndex
        )
    }

    func publishSyncedCrosshair(
        snappedIndex: Int,
        state: KLineRenderState,
        engine: TrainingEngine,
        force: Bool = false
    ) {
        guard engine.paneMode.isMultiPanel,
              engine.paneMode.visiblePanels.contains(panel),
              let syncState = buildSyncState(
                  snappedIndex: snappedIndex,
                  state: state,
                  engine: engine
              ),
              force || syncState != lastPublishedSyncState else {
            return
        }
        lastPublishedSyncState = syncState
        crosshairSyncBridge?.publish(syncState, force: force)
    }

    func clampStickyCrosshairIfNeeded(
        boundsChanged: Bool,
        state: KLineRenderState,
        bounds: CGRect,
        view: KLineView,
        engine: TrainingEngine
    ) -> KLineRenderState {
        guard boundsChanged,
              crosshairActive,
              let point = crosshairPoint else {
            return state
        }
        let clampedPoint: CGPoint?
        if let intraday = state.intradayState {
            guard !IntradayRenderBuilder.containsInteractivePoint(point, in: intraday) else {
                return state
            }
            clampedPoint = IntradayRenderBuilder.clampedInteractivePoint(point, in: intraday)
        } else {
            guard !CrosshairLayout.containsInteractivePoint(
                point,
                mainPlotFrame: state.viewport.mainChartFrame,
                frames: state.frames,
                subCharts: state.subCharts
            ) else {
                return state
            }
            clampedPoint = CrosshairLayout.clampedInteractivePoint(
                point,
                mainPlotFrame: state.viewport.mainChartFrame,
                frames: state.frames,
                subCharts: state.subCharts
            )
        }
        guard let clamped = clampedPoint else { return state }
        crosshairPoint = clamped
        let maxVisibleSubs = currentMaxVisibleSubCharts(for: bounds, view: view, engine: engine)
        return RenderStateBuilder.make(
            engine: engine,
            panel: panel,
            bounds: bounds,
            crosshairInput: CrosshairRenderInput(primaryPoint: clamped, syncedTarget: nil),
            options: RenderBuildOptions(
                topBarStyle: topBarStyle,
                maxVisibleSubCharts: maxVisibleSubs,
                compactMainLegend: engine.paneMode.isMultiGrid
            )
        )
    }

    func scheduleSyncedTargetRevealIfNeeded(
        boundsChanged: Bool,
        bounds: CGRect,
        engine: TrainingEngine
    ) {
        guard boundsChanged,
              !crosshairActive,
              crosshairPoint == nil,
              !pendingSyncedRevealScheduled,
              !engine.intradayMode(of: panel).isActive,
              let target = syncedCrosshairTarget,
              engine.paneMode.isMultiPanel,
              engine.paneMode.visiblePanels.contains(panel),
              !isDrawing(engine: engine) else {
            return
        }
        let panelState = engine.panelState(for: panel)
        let candles = engine.allCandles[panelState.period] ?? []
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: engine.allCandles)?.candles
        guard CrosshairAutoScrollPlanner.targetOffsetIfOutOfBounds(
            targetIndex: target.snappedIndex,
            panelState: panelState,
            candles: candles,
            tick: engine.tick.globalTickIndex,
            bounds: bounds,
            atomic: atomic
        ) != nil else {
            return
        }
        pendingSyncedRevealScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.revealSyncedTargetIfStillNeeded()
        }
    }

    private func revealSyncedTargetIfStillNeeded() {
        pendingSyncedRevealScheduled = false
        guard !crosshairActive,
              crosshairPoint == nil,
              let target = syncedCrosshairTarget,
              let engine,
              let view,
              !engine.intradayMode(of: panel).isActive,
              engine.paneMode.isMultiPanel,
              engine.paneMode.visiblePanels.contains(panel),
              !isDrawing(engine: engine),
              !view.bounds.isEmpty else {
            return
        }
        if engine.scrollPanelToRevealCandle(index: target.snappedIndex, renderBounds: view.bounds, panel: panel) {
            setSyncedCrosshair(target)
        }
    }

    private static func snappedIndex(
        forPointX pointX: CGFloat,
        in state: KLineRenderState,
        displayScale: CGFloat
    ) -> Int? {
        if let intraday = state.intradayState {
            return IntradayRenderBuilder.snappedPointIndex(at: pointX, in: intraday)
        }
        guard state.viewport.geometry.candleStep > 0,
              !state.visibleCandles.isEmpty else {
            return nil
        }
        let mapper = CoordinateMapper(viewport: state.viewport, displayScale: displayScale)
        return CrosshairLayout.snappedCandleIndex(at: pointX, mapper: mapper, candles: state.visibleCandles)
    }

    func scheduleStickyCrosshairRepublishIfNeeded(
        state: KLineRenderState,
        view: KLineView,
        engine: TrainingEngine
    ) {
        guard crosshairActive,
              let point = crosshairPoint,
              engine.paneMode.isMultiPanel,
              engine.paneMode.visiblePanels.contains(panel),
              let snappedIdx = Self.snappedIndex(
                  forPointX: point.x,
                  in: state,
                  displayScale: view.traitCollection.displayScale
              ),
              let updated = buildSyncState(
                  snappedIndex: snappedIdx,
                  state: state,
                  engine: engine
              ),
              updated != lastPublishedSyncState else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.republishStickyCrosshairIfStillActive()
        }
    }

    private func republishStickyCrosshairIfStillActive() {
        guard crosshairActive,
              let engine,
              let view,
              engine.paneMode.isMultiPanel,
              engine.paneMode.visiblePanels.contains(panel),
              let point = crosshairPoint else {
            return
        }
        let latestState = view.renderState
        guard let latestIdx = Self.snappedIndex(
            forPointX: point.x,
            in: latestState,
            displayScale: view.traitCollection.displayScale
        ) else {
            return
        }
        lastSnappedIndex = latestIdx
        publishSyncedCrosshair(
            snappedIndex: latestIdx,
            state: latestState,
            engine: engine
        )
    }

    private func applySyncedCrosshair(_ state: CrosshairSyncState?) {
        guard let state else {
            if syncedCrosshairTarget != nil || syncedCrosshairState != nil {
                setSyncedCrosshair(nil)
            }
            return
        }
        guard let engine,
              let view,
              engine.paneMode.isMultiPanel,
              engine.paneMode.visiblePanels.contains(panel),
              !isDrawing(engine: engine),
              state.sourcePanel != panel else {
            return
        }
        clearPrimaryCrosshairIfActive()
        if engine.intradayMode(of: panel).isActive {
            setSyncedCrosshair(nil, syncedState: state)
            return
        }
        let aligned = resolveAlignedSyncedTarget(for: state, engine: engine)
        if let aligned, !view.bounds.isEmpty {
            _ = engine.scrollPanelToRevealCandle(index: aligned.snappedIndex, renderBounds: view.bounds, panel: panel)
        }
        setSyncedCrosshair(aligned)
    }

    private func clearPrimaryCrosshairIfActive() {
        guard crosshairActive else { return }
        crosshairActive = false
        arbiter.crosshairMode = false
        lastSnappedIndex = nil
        lastPublishedSyncState = nil
        crosshairPoint = nil
    }

    private func resolveAlignedSyncedTarget(
        for state: CrosshairSyncState,
        engine: TrainingEngine
    ) -> SyncedCrosshairTarget? {
        let targetPeriod = engine.period(of: panel)
        let allTarget = engine.allCandles[targetPeriod] ?? []
        let atomic = TrainingSetPeriodSemantics.resolveAtomicCandles(in: engine.allCandles)?.candles
        guard let currentIdx = RenderStateBuilder.effectiveCurrentCandleIndex(
            candles: allTarget,
            tick: engine.tick.globalTickIndex,
            atomic: atomic
        ) else {
            return nil
        }
        return CrosshairTimeAlignment.align(
            sourcePeriod: state.sourcePeriod,
            sourceCandle: state.sourceCandle,
            sourceIndex: state.sourceIndex,
            targetPeriod: targetPeriod,
            revealedTargetCandles: allTarget[0...currentIdx]
        )
    }
}
#endif
