import CoreGraphics
import Foundation

extension TrainingEngine {

    /// Reads the `PanelViewState` for any slot (`0...8`), falling back to a clean auto-tracking snapshot
    /// for `.cell2`..`.cell8` slots not yet populated.
    public func panelState(for panel: PanelId) -> PanelViewState {
        switch panel {
        case .upper:
            return upperPanel
        case .lower:
            return lowerPanel
        default:
            return extraPanelSlots[panel]?.state ?? PanelViewState(
                period: upperPanel.period,
                interactionMode: .autoTracking,
                visibleCount: RenderStateBuilder.defaultVisibleCount,
                offset: 0,
                revision: 0
            )
        }
    }

    var allSlotIdsWithStates: [PanelId] {
        var result: [PanelId] = [.upper, .lower]
        for slot in PanelId.allSlots.dropFirst(2) where extraPanelSlots[slot]?.state != nil {
            result.append(slot)
        }
        return result
    }

    /// Stops instantiated animators and purges transient gesture/bounds state for slots leaving visibility.
    /// Does not trigger lazy creation of untouched `.cell2`..`.cell8` animators.
    func cleanupHiddenSlots(
        previousVisible: [PanelId],
        nextVisible: [PanelId],
        clearRenderedBounds: Bool
    ) {
        let nextSet = Set(nextVisible)
        for slot in previousVisible where !nextSet.contains(slot) {
            stopDecelerationIfInstantiated(for: slot)
            setActiveBounds(nil, panel: slot)
            setDragRaw(nil, panel: slot)
            setOverscrollEdge(nil, panel: slot)
            setPinchBase(nil, panel: slot)
            if clearRenderedBounds {
                clearRenderBounds(for: slot)
            }
        }
    }

    /// Temporarily zooms a multi-grid cell into `1×1` single-pane mode while preserving its exact
    /// pre-zoom template, window start index, and origin period for lossless restoration.
    func enterMultiGridTemporaryZoom(
        _ panel: PanelId,
        from template: MultiGridTemplate
    ) -> PaneToggleOutcome {
        let visible = template.panelIds
        let target = visible.contains(panel)
            ? panel
            : (visible.contains(activePanel) ? activePanel : (visible.first ?? .upper))
        let targetPeriod = period(of: target)

        drawingSession.endNodeDrag()
        if drawingSession.isTextEditingActive,
           drawingSession.activeTextEdit?.panel != target {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        stopAllDeceleration()
        cleanupHiddenSlots(previousVisible: visible, nextVisible: [target], clearRenderedBounds: false)

        setMultiGridZoomRestoreStateValue(
            MultiGridZoomRestoreState(
                template: template,
                windowStartIndex: multiGridWindowStartIndex,
                zoomedPanel: target,
                originPeriod: targetPeriod
            )
        )
        setPaneModeValue(.single(target))
        setActivePanelValue(target)
        bumpPeriodStateRevision()
        drawingSession.reconcileVisiblePanels([target])
        if drawingSession.drawingModeActive, let tool = drawingSession.activeDrawingTool {
            armVisiblePanelsIfActive(tool: tool, panels: [target])
        }
        return .switched(.single(target))
    }

    private struct RestorePlan {
        let clampedStart: Int
        let visiblePanels: [PanelId]
        let nextSlotPeriods: [PanelId: Period]
        let restoredActivePanel: PanelId
        let zoomedCellPeriodChanged: Bool
    }

    private func resolvedRestorePlan(
        for restore: MultiGridZoomRestoreState,
        currentVisiblePanel: PanelId
    ) -> RestorePlan {
        let preRestoreZoomedPeriod = period(of: currentVisiblePanel)
        let available = availableSessionPeriodOrder
        let template = restore.template
        let visiblePanels = template.panelIds
        let maxStart = max(0, available.count - template.cellCount)
        let clampedStart = min(max(0, restore.windowStartIndex), maxStart)
        let nextSlotPeriods = SessionPeriodPlanner.resolvedSlotPeriods(
            template: template,
            availableOrder: available,
            windowStartIndex: clampedStart,
            fallbackPeriod: available.first ?? preRestoreZoomedPeriod
        )

        let restoredActivePanel: PanelId
        if visiblePanels.contains(restore.zoomedPanel),
           nextSlotPeriods[restore.zoomedPanel] == preRestoreZoomedPeriod {
            restoredActivePanel = restore.zoomedPanel
        } else if let matchingSlot = visiblePanels.first(where: { nextSlotPeriods[$0] == preRestoreZoomedPeriod }) {
            restoredActivePanel = matchingSlot
        } else if visiblePanels.contains(restore.zoomedPanel) {
            restoredActivePanel = restore.zoomedPanel
        } else {
            restoredActivePanel = visiblePanels.first ?? .upper
        }

        let zoomedCellPeriodChanged = (preRestoreZoomedPeriod != restore.originPeriod)
            || (nextSlotPeriods[restoredActivePanel] != preRestoreZoomedPeriod)
            || (nextSlotPeriods[currentVisiblePanel] != preRestoreZoomedPeriod)

        return RestorePlan(
            clampedStart: clampedStart,
            visiblePanels: visiblePanels,
            nextSlotPeriods: nextSlotPeriods,
            restoredActivePanel: restoredActivePanel,
            zoomedCellPeriodChanged: zoomedCellPeriodChanged
        )
    }

    /// Returns whether toggling/restoring pane mode on `panel` invalidates the active drawing draft's
    /// slot or period and therefore requires user confirmation before proceeding.
    public func togglePaneRequiresDraftConfirmation(for panel: PanelId) -> Bool {
        guard DrawingEditRouter.hasUnfinishedDraft(engine: self) else { return false }
        switch paneMode {
        case .multiGrid(let template):
            guard template.cellCount > 1 else { return false }
            let target = resolvedZoomTargetPanel(requested: panel, visible: template.panelIds)
            return drawingSession.pendingAnchorPanel != target
        case .single(let visiblePanel):
            guard let restore = multiGridZoomRestoreState else {
                // Legacy dual <-> single always confirms unfinished drafts.
                return true
            }
            let plan = resolvedRestorePlan(for: restore, currentVisiblePanel: visiblePanel)
            return plan.zoomedCellPeriodChanged
                || drawingSession.pendingAnchorPanel != visiblePanel
                || !plan.visiblePanels.contains(visiblePanel)
        case .dual:
            return true
        }
    }

    private func resolvedZoomTargetPanel(requested: PanelId, visible: [PanelId]) -> PanelId {
        if visible.contains(requested) { return requested }
        if visible.contains(activePanel) { return activePanel }
        return visible.first ?? .upper
    }

    /// Losslessly restores the multi-grid template and `multiGridWindowStartIndex` captured prior to
    /// temporary `1×1` zoom, using pre-mutation period deltas to select drawing cleanup vs re-arm.
    func restoreFromMultiGridTemporaryZoom(
        _ restore: MultiGridZoomRestoreState,
        currentVisiblePanel: PanelId
    ) -> PaneToggleOutcome {
        let plan = resolvedRestorePlan(for: restore, currentVisiblePanel: currentVisiblePanel)
        let visiblePanels = plan.visiblePanels
        drawingSession.endNodeDrag()
        setMultiGridZoomRestoreStateValue(nil)

        if drawingSession.isTextEditingActive,
           plan.zoomedCellPeriodChanged || drawingSession.activeTextEdit?.panel != plan.restoredActivePanel {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        stopAllDeceleration()
        cleanupHiddenSlots(
            previousVisible: [currentVisiblePanel],
            nextVisible: visiblePanels,
            clearRenderedBounds: false
        )

        setPaneModeValue(.multiGrid(restore.template))
        setMultiGridWindowStartIndexValue(plan.clampedStart)
        applyRestoredSlotPeriods(
            visiblePanels: visiblePanels,
            nextSlotPeriods: plan.nextSlotPeriods,
            previousVisiblePanel: currentVisiblePanel
        )
        setActivePanelValue(plan.restoredActivePanel)
        bumpPeriodStateRevision()
        drawingSession.reconcileVisiblePanels(visiblePanels)
        reconcileDrawingSessionAfterZoomRestore(
            zoomedCellPeriodChanged: plan.zoomedCellPeriodChanged,
            visiblePanels: visiblePanels
        )
        return .switched(paneMode)
    }

    private func applyRestoredSlotPeriods(
        visiblePanels: [PanelId],
        nextSlotPeriods: [PanelId: Period],
        previousVisiblePanel: PanelId
    ) {
        for panel in visiblePanels {
            guard let nextPeriod = nextSlotPeriods[panel] else { continue }
            guard nextPeriod != period(of: panel) || panel != previousVisiblePanel else { continue }
            setPanelPeriod(nextPeriod, panel: panel)
            _ = reduce(.periodComboSwitched, on: panel)
            resetOffsetAfterAutoTracking(panel)
            reconcileVisibleCountForCurrentPeriod(panel)
        }
    }

    private func reconcileDrawingSessionAfterZoomRestore(
        zoomedCellPeriodChanged: Bool,
        visiblePanels: [PanelId]
    ) {
        guard drawingSession.drawingModeActive else { return }
        if zoomedCellPeriodChanged {
            restoreDrawingSessionAfterPeriodChangeInternal()
        } else if let tool = drawingSession.activeDrawingTool {
            armVisiblePanelsIfActive(tool: tool, panels: visiblePanels)
        }
    }

    /// Read-only preview of all visible slots after stepping one period slot in `direction`.
    /// Covers `.dual`, `.single(anyPanel)`, and `.multiGrid(template)` without mutating state.
    public func previewAllVisiblePanelStatesAfterStep(_ direction: PeriodDirection) -> [PanelId: PanelViewState]? {
        switch paneMode {
        case .dual:
            guard let pair = previewPanelStatesAfterStep(direction) else { return nil }
            return [.upper: pair.upper, .lower: pair.lower]
        case .single(let visiblePanel):
            return previewSinglePaneStatesAfterStep(visiblePanel: visiblePanel, direction: direction)
        case .multiGrid(let template):
            return previewMultiGridPanelStatesAfterStep(template: template, direction: direction)
        }
    }

    private func previewSinglePaneStatesAfterStep(
        visiblePanel: PanelId,
        direction: PeriodDirection
    ) -> [PanelId: PanelViewState]? {
        if !isTemporarilyZoomedFromMultiGrid, visiblePanel == .upper || visiblePanel == .lower {
            guard let pair = previewPanelStatesAfterStep(direction) else { return nil }
            return [visiblePanel: visiblePanel == .upper ? pair.upper : pair.lower]
        }
        guard let target = SessionPeriodPlanner.stepSingle(
            current: period(of: visiblePanel),
            direction: direction,
            order: sessionPeriodOrder,
            allCandles: allCandles
        ),
              target != period(of: visiblePanel) else {
            return nil
        }
        return [visiblePanel: previewSingleSlotState(for: visiblePanel, nextPeriod: target)]
    }

    /// Read-only preview of multi-grid slots after stepping the sliding window in `direction`.
    public func previewMultiGridPanelStatesAfterStep(
        template: MultiGridTemplate,
        direction: PeriodDirection
    ) -> [PanelId: PanelViewState]? {
        let available = availableSessionPeriodOrder
        guard let stepped = SessionPeriodPlanner.stepMultiGrid(
            template: template,
            windowStartIndex: multiGridWindowStartIndex,
            direction: direction,
            order: available,
            allCandles: allCandles
        ) else {
            return nil
        }
        let visiblePanels = template.panelIds
        var result: [PanelId: PanelViewState] = [:]
        for (idx, panel) in visiblePanels.enumerated() where idx < stepped.periods.count {
            result[panel] = previewSingleSlotState(for: panel, nextPeriod: stepped.periods[idx])
        }
        return result.isEmpty ? nil : result
    }

    /// Atomically applies a resolved iPad multi-grid (or Split View degraded) layout without overwriting
    /// `sessionMultiGridConfig`. Returns without bumping `periodStateRevision` when effective state is unchanged.
    public func applyPadGridLayout(_ resolved: ResolvedPadGridLayout) {
        let previousVisible = paneMode.visiblePanels
        let previousActivePeriod = period(of: activePanel)
        let hadZoomRestore = (multiGridZoomRestoreState != nil)
        setMultiGridZoomRestoreStateValue(nil)
        let nextMode = resolved.effectivePaneMode
        let nextVisible = nextMode.visiblePanels
        let nextSlotPeriods = resolvedPadGridSlotAssignments(
            resolved: resolved,
            nextVisible: nextVisible,
            available: availableSessionPeriodOrder
        )
        let nextStart = resolved.resolvedWindowStartIndex
        let nextActive = resolvedActivePanelForPadGrid(
            nextVisible: nextVisible,
            nextSlotPeriods: nextSlotPeriods,
            previousActivePeriod: previousActivePeriod
        )

        let modeChanged = nextMode != paneMode
        let slotsChanged = nextSlotPeriods.contains { $0.value != period(of: $0.key) }
        guard hadZoomRestore || modeChanged || slotsChanged || nextStart != multiGridWindowStartIndex || nextActive != activePanel else {
            return
        }

        prepareEngineForPadGridTransition(modeChanged: modeChanged, slotsChanged: slotsChanged)
        cleanupHiddenSlots(previousVisible: previousVisible, nextVisible: nextVisible, clearRenderedBounds: modeChanged)
        setPaneModeValue(nextMode)
        applySlotPeriodAssignments(nextSlotPeriods, nextVisible: nextVisible, previousSet: Set(previousVisible))
        setMultiGridWindowStartIndexValue(nextStart)
        setActivePanelValue(nextActive)
        bumpPeriodStateRevision()
        reconcileDrawingSessionAfterPadGridChange(nextVisible: nextVisible, modeOrSlotsChanged: modeChanged || slotsChanged)
    }

    private func resolvedPadGridSlotAssignments(
        resolved: ResolvedPadGridLayout,
        nextVisible: [PanelId],
        available: [Period]
    ) -> [PanelId: Period] {
        var nextSlotPeriods: [PanelId: Period] = [:]
        for (idx, panel) in nextVisible.enumerated() {
            if idx < resolved.assignedPeriods.count {
                nextSlotPeriods[panel] = resolved.assignedPeriods[idx]
            } else {
                nextSlotPeriods[panel] = available.last ?? period(of: panel)
            }
        }
        if nextVisible.count == 1,
           let visiblePeriod = nextSlotPeriods[nextVisible[0]],
           available.count >= 2 {
            let hiddenSide: PanelId = (nextVisible[0] == .upper) ? .lower : .upper
            if period(of: hiddenSide) == visiblePeriod {
                nextSlotPeriods[hiddenSide] = SessionPeriodPlanner.adjacentNeighbor(to: visiblePeriod, in: available)
            }
        }
        return nextSlotPeriods
    }

    private func resolvedActivePanelForPadGrid(
        nextVisible: [PanelId],
        nextSlotPeriods: [PanelId: Period],
        previousActivePeriod: Period
    ) -> PanelId {
        if nextVisible.contains(activePanel), nextSlotPeriods[activePanel] == previousActivePeriod {
            return activePanel
        }
        return nextVisible.first(where: { nextSlotPeriods[$0] == previousActivePeriod })
            ?? nextVisible.first
            ?? .upper
    }

    private func prepareEngineForPadGridTransition(modeChanged: Bool, slotsChanged: Bool) {
        if drawingSession.isTextEditingActive && (modeChanged || slotsChanged) {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        if modeChanged || slotsChanged {
            stopAllDeceleration()
        }
    }

    private func applySlotPeriodAssignments(
        _ nextSlotPeriods: [PanelId: Period],
        nextVisible: [PanelId],
        previousSet: Set<PanelId>
    ) {
        let nextVisibleSet = Set(nextVisible)
        for (panel, nextPeriod) in nextSlotPeriods {
            let periodChanged = nextPeriod != period(of: panel)
            let newlyShown = nextVisibleSet.contains(panel) && !previousSet.contains(panel)
            if periodChanged || newlyShown {
                setPanelPeriod(nextPeriod, panel: panel)
                _ = reduce(.periodComboSwitched, on: panel)
                resetOffsetAfterAutoTracking(panel)
                reconcileVisibleCountForCurrentPeriod(panel)
            }
        }
    }

    private func reconcileDrawingSessionAfterPadGridChange(
        nextVisible: [PanelId],
        modeOrSlotsChanged: Bool
    ) {
        drawingSession.reconcileVisiblePanels(nextVisible)
        guard drawingSession.drawingModeActive else { return }
        if modeOrSlotsChanged {
            restoreDrawingSessionAfterPeriodChangeInternal()
        } else if paneMode.isMultiPanel, let tool = drawingSession.activeDrawingTool {
            armVisiblePanelsIfActive(tool: tool, panels: nextVisible)
        }
    }

    func switchMultiGridWindowCombo(template: MultiGridTemplate, direction: PeriodDirection) {
        let available = availableSessionPeriodOrder
        guard let stepped = SessionPeriodPlanner.stepMultiGrid(
            template: template,
            windowStartIndex: multiGridWindowStartIndex,
            direction: direction,
            order: available,
            allCandles: allCandles
        ) else {
            return
        }
        let visiblePanels = template.panelIds
        let previousActivePeriod = period(of: activePanel)

        if drawingSession.isTextEditingActive {
            _ = DrawingEditRouter.commitOrCancelTextEdit(engine: self)
        }
        stopAllDeceleration()

        for (idx, panel) in visiblePanels.enumerated() where idx < stepped.periods.count {
            let nextPeriod = stepped.periods[idx]
            if nextPeriod != period(of: panel) {
                setPanelPeriod(nextPeriod, panel: panel)
                _ = reduce(.periodComboSwitched, on: panel)
                resetOffsetAfterAutoTracking(panel)
                reconcileVisibleCountForCurrentPeriod(panel)
            }
        }

        let nextActive = visiblePanels.first(where: { period(of: $0) == previousActivePeriod })
            ?? visiblePanels.first
            ?? .upper
        setMultiGridWindowStartIndexValue(stepped.nextStartIndex)
        setActivePanelValue(nextActive)
        bumpPeriodStateRevision()

        drawingSession.reconcileVisiblePanels(visiblePanels)
        restoreDrawingSessionAfterPeriodChangeInternal()
    }
}
