// ios/Contracts/Sources/KlineTrainerContracts/Render/ChartContainerView+CrosshairSync.swift
// WP-A4: 跨屏联动十字光标桥接、生命周期协调、Tick 续播与主副屏状态同步扩展。

#if canImport(UIKit)
import CoreGraphics
import UIKit

extension ChartContainerView.Coordinator {

    func enterCrosshairForTesting(at location: CGPoint) { enterCrosshair(at: location) }
    func moveCrosshairForTesting(to location: CGPoint) { moveCrosshair(to: location) }
    func exitCrosshairForTesting() { exitCrosshair(releaseOwnership: true) }

    func setSyncedCrosshair(_ target: SyncedCrosshairTarget?) {
        syncedCrosshairTarget = target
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
        let currentPeriod = (panel == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
        let periodChanged = lastSyncedPeriod != nil && lastSyncedPeriod != currentPeriod
        let paneModeChanged = lastSyncedPaneMode != nil && lastSyncedPaneMode != engine.paneMode
        lastSyncedPeriod = currentPeriod
        lastSyncedPaneMode = engine.paneMode
        guard periodChanged || paneModeChanged,
              crosshairActive || syncedCrosshairTarget != nil else {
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
            if incomingOwner == nil, lastSyncedOwner != nil, syncedCrosshairTarget != nil {
                setSyncedCrosshair(nil)
            }
        }
        lastSyncedOwner = incomingOwner
    }

    private func clearCrosshairIfDisallowed(engine: TrainingEngine, drawing: Bool) {
        if engine.paneMode != .dual, syncedCrosshairTarget != nil {
            setSyncedCrosshair(nil)
        }
        if drawing, crosshairActive || syncedCrosshairTarget != nil {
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
        visibleCandles: ArraySlice<KLineCandle>,
        engine: TrainingEngine
    ) -> CrosshairSyncState? {
        guard visibleCandles.indices.contains(snappedIndex) else { return nil }
        let period = (panel == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
        return CrosshairSyncState(
            sourcePanel: panel,
            sourcePeriod: period,
            sourceCandle: visibleCandles[snappedIndex],
            sourceIndex: snappedIndex
        )
    }

    func publishSyncedCrosshair(
        snappedIndex: Int,
        visibleCandles: ArraySlice<KLineCandle>,
        engine: TrainingEngine
    ) {
        guard engine.paneMode == .dual,
              let syncState = buildSyncState(
                  snappedIndex: snappedIndex,
                  visibleCandles: visibleCandles,
                  engine: engine
              ),
              syncState != lastPublishedSyncState else {
            return
        }
        lastPublishedSyncState = syncState
        crosshairSyncBridge?.publish(syncState)
    }

    private static func snappedIndex(
        forPointX pointX: CGFloat,
        in state: KLineRenderState,
        displayScale: CGFloat
    ) -> Int? {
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
              engine.paneMode == .dual,
              let snappedIdx = Self.snappedIndex(
                  forPointX: point.x,
                  in: state,
                  displayScale: view.traitCollection.displayScale
              ),
              let updated = buildSyncState(
                  snappedIndex: snappedIdx,
                  visibleCandles: state.visibleCandles,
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
              engine.paneMode == .dual,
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
            visibleCandles: latestState.visibleCandles,
            engine: engine
        )
    }

    private func applySyncedCrosshair(_ state: CrosshairSyncState?) {
        guard let state else {
            if syncedCrosshairTarget != nil {
                setSyncedCrosshair(nil)
            }
            return
        }
        guard let engine,
              let view,
              engine.paneMode == .dual,
              !isDrawing(engine: engine),
              state.sourcePanel != panel else {
            return
        }
        clearPrimaryCrosshairIfActive()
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
        let targetPeriod = (panel == .upper) ? engine.upperPanel.period : engine.lowerPanel.period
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
