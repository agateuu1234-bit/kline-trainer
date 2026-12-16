import Foundation

extension TrainingEngine {

    public var sessionPeriodPaneState: SessionPeriodPaneState {
        if let restore = multiGridZoomRestoreState {
            let visible = restore.template.panelIds
            let clampedActive = visible.contains(restore.zoomedPanel) ? restore.zoomedPanel : (visible.first ?? .upper)
            return SessionPeriodPaneState(
                periodOrder: sessionPeriodOrder,
                paneMode: .multiGrid(restore.template),
                activePanel: clampedActive,
                singlePaneReturnSide: singlePaneReturnSide,
                multiGridConfig: sessionMultiGridConfig == .default ? nil : sessionMultiGridConfig,
                multiGridWindowStartIndex: restore.windowStartIndex,
                globalPeriodOrderBaseline: sessionGlobalPeriodOrderBaseline,
                globalMultiGridConfigBaseline: sessionGlobalMultiGridConfigBaseline
            )
        }
        let hasMultiGrid = (paneMode.multiGridTemplate != nil) || (sessionMultiGridConfig != .default)
        return SessionPeriodPaneState(
            periodOrder: sessionPeriodOrder,
            paneMode: paneMode,
            activePanel: activePanel,
            singlePaneReturnSide: singlePaneReturnSide,
            multiGridConfig: sessionMultiGridConfig == .default ? nil : sessionMultiGridConfig,
            multiGridWindowStartIndex: hasMultiGrid ? multiGridWindowStartIndex : nil,
            globalPeriodOrderBaseline: sessionGlobalPeriodOrderBaseline,
            globalMultiGridConfigBaseline: sessionGlobalMultiGridConfigBaseline
        )
    }

    func seedMultiGridSlotStatesIfNeeded(
        template: MultiGridTemplate?,
        availableOrder: [Period],
        windowStartIndex clampedStart: Int,
        fallbackPeriod: Period
    ) {
        guard let template else { return }
        let slotPeriods = SessionPeriodPlanner.resolvedSlotPeriods(
            template: template,
            availableOrder: availableOrder,
            windowStartIndex: clampedStart,
            fallbackPeriod: fallbackPeriod
        )
        if let p0 = slotPeriods[.upper] { setPanelPeriod(p0, panel: .upper) }
        if template.cellCount >= 2, let p1 = slotPeriods[.lower] {
            setPanelPeriod(p1, panel: .lower)
        }
        for panel in template.panelIds where panel != .upper && panel != .lower {
            let p = slotPeriods[panel] ?? fallbackPeriod
            extraPanelSlots[panel]?.state = PanelViewState(
                period: p,
                interactionMode: .autoTracking,
                visibleCount: RenderStateBuilder.defaultVisibleCount,
                offset: 0,
                revision: 0
            )
        }
    }

    public func canSwitchPeriodCombo(direction: PeriodDirection) -> Bool {
        if case .multiGrid(let template) = paneMode {
            return SessionPeriodPlanner.stepMultiGrid(
                template: template,
                windowStartIndex: multiGridWindowStartIndex,
                direction: direction,
                order: sessionPeriodOrder,
                allCandles: allCandles
            ) != nil
        }
        return previewAllVisiblePanelStatesAfterStep(direction) != nil
    }

    func resolvePeriodComboStepPair(direction: PeriodDirection) -> (upper: Period, lower: Period)? {
        switch paneMode {
        case .dual:
            guard let pair = SessionPeriodPlanner.stepDual(
                currentUpper: upperPanel.period,
                currentLower: lowerPanel.period,
                direction: direction,
                order: sessionPeriodOrder,
                allCandles: allCandles
            ) else { return nil }
            return (pair.upper, pair.lower)
        case .single(let visiblePanel):
            guard let target = SessionPeriodPlanner.stepSingle(
                current: period(of: visiblePanel),
                direction: direction,
                order: sessionPeriodOrder,
                allCandles: allCandles
            ) else { return nil }
            if isTemporarilyZoomedFromMultiGrid || (visiblePanel != .upper && visiblePanel != .lower) {
                commitSingleVisiblePanelPeriodChange(panel: visiblePanel, target: target)
                return nil
            }
            return resolvedSinglePanePair(visiblePanel: visiblePanel, target: target)
        case .multiGrid(let template):
            switchMultiGridWindowCombo(template: template, direction: direction)
            return nil
        }
    }
}
