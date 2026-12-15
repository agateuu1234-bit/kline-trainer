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
            return extraPanelStates[panel] ?? PanelViewState(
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
        for slot in PanelId.allSlots.dropFirst(2) where extraPanelStates[slot] != nil {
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

    /// Atomically applies a resolved iPad multi-grid (or Split View degraded) layout without overwriting
    /// `sessionMultiGridConfig`. Returns without bumping `periodStateRevision` when effective state is unchanged.
    public func applyPadGridLayout(_ resolved: ResolvedPadGridLayout) {
        let previousVisible = paneMode.visiblePanels
        let previousActivePeriod = period(of: activePanel)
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
        guard modeChanged || slotsChanged || nextStart != multiGridWindowStartIndex || nextActive != activePanel else {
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
