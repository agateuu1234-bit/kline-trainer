#if canImport(UIKit)
import SwiftUI

struct SingleZoomedPanelFrameKey: PreferenceKey {
    static var defaultValue: CGRect? { nil }
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let updated = nextValue() {
            value = updated
        }
    }
}

extension TrainingView {

    func syncPortraitMultiGridDock() {
        guard layoutConfig.dualPaneAxis == .vertical,
              case .multiGrid(let template) = engine.paneMode,
              template.rows >= 2 else {
            if multiGridVerticalDock != nil {
                multiGridVerticalDock = nil
            }
            return
        }
        if !isCurrentPortraitMultiGridDockValid(for: template) {
            multiGridVerticalDock = DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                template: template,
                sourcePanel: activePanel
            )
        }
    }

    private func isCurrentPortraitMultiGridDockValid(for template: MultiGridTemplate) -> Bool {
        guard let current = multiGridVerticalDock else { return false }
        if template.rows == 2 {
            return (current.targetRow == 0 && current.edge == .bottomOfRow)
                || (current.targetRow == 1 && current.edge == .topOfRow)
        }
        return (current.targetRow == 0 && current.edge == .bottomOfRow)
            || (current.targetRow == 1 && current.edge == .centerOfRow)
    }

    func handleToggleStylePanelPosition() {
        if layoutConfig.isCompactLandscape || layoutConfig.dualPaneAxis == .horizontal {
            landscapeStylePanelSide = landscapeStylePanelSide.toggled
        } else if case .multiGrid(let template) = engine.paneMode, template.rows >= 2 {
            let current = multiGridVerticalDock
                ?? DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                    template: template,
                    sourcePanel: activePanel
                )
                ?? MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
            multiGridVerticalDock = DrawingStylePanelLayout.toggledPortraitMultiGridDock(
                template: template,
                current: current
            )
        } else {
            stylePanelPosition = (stylePanelPosition == .bottom ? .top : .bottom)
        }
    }

    func multiGridPanelContent<CellContent: View>(
        template: MultiGridTemplate,
        @ViewBuilder cellContent: @escaping (PanelId) -> CellContent
    ) -> AnyView {
        AnyView(
            MultiGridChartContainer(
                template: template,
                paneMode: engine.paneMode,
                activePanel: activePanel,
                showsActivePanelHighlight: showsActivePanelHighlight,
                chartSkin: activeChartSkin,
                cellPeriod: { currentPeriod(of: $0) },
                onActivateCell: { engine.setActivePanel($0) },
                onTogglePane: isExplicitPadSingleCell ? nil : { handleTogglePane(for: $0) },
                cellContent: cellContent
            )
        )
    }
}

extension ChartPanelsContainer {

    var portraitMultiGridRowDockTemplate: MultiGridTemplate? {
        guard deviceFamily == .padOrDesktop,
              !isCompactLandscape,
              dualPaneAxis == .vertical,
              case .multiGrid(let template) = engine.paneMode,
              template.rows >= 2 else {
            return nil
        }
        return template
    }

    var resolvedStylePanelPosition: DrawingStylePanelPosition {
        guard let template = portraitMultiGridRowDockTemplate else {
            return stylePanelPosition
        }
        let placement = multiGridVerticalDock
            ?? DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                template: template,
                sourcePanel: engine.activePanel
            )
            ?? MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
        return placement.edge == .bottomOfRow ? .top : .bottom
    }

    @ViewBuilder
    var activePaneContent: some View {
        switch engine.paneMode {
        case .dual:
            dualPanelsView
        case .single(.upper):
            upperPanelWithFrameTracking
        case .single(.lower):
            lowerPanelWithFrameTracking
        case .single(let visiblePanel):
            zoomedSinglePanelContent(visiblePanel)
        case .multiGrid(let template):
            if deviceFamily == .padOrDesktop {
                multiGridPanel?(template)
            } else {
                dualPanelsView
            }
        }
    }

    @ViewBuilder
    private func zoomedSinglePanelContent(_ visiblePanel: PanelId) -> some View {
        if let singlePanel {
            trackedChartPanelFrame(
                AnyView(singlePanel(visiblePanel)),
                key: SingleZoomedPanelFrameKey.self
            ) { newFrame in
                zoomedSinglePanelChartFrame = newFrame
                refreshShields()
                refreshTextInputShields()
            }
        }
    }

    func trackedChartPanelFrame<Content: View, Key: PreferenceKey>(
        _ content: Content,
        key: Key.Type,
        onFrameChange: @escaping (CGRect) -> Void
    ) -> some View where Key.Value == CGRect? {
        content
            .background(GeometryReader { proxy in
                Color.clear.preference(key: key, value: proxy.frame(in: .named("chart")))
            })
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("chart"))
            } action: { newFrame in
                onFrameChange(newFrame)
            }
    }

    var padVerticalMidlineDockedStylePanel: some View {
        GeometryReader { geo in
            let halfHeight = max(0, (geo.size.height - 1) * 0.5)
            let isLeading = padPortraitStylePanelSide == .leading
            let sideAlignment: HorizontalAlignment = isLeading ? .leading : .trailing
            let topFrameAlignment: Alignment = isLeading ? .bottomLeading : .bottomTrailing
            let bottomFrameAlignment: Alignment = isLeading ? .topLeading : .topTrailing
            VStack(alignment: sideAlignment, spacing: 0) {
                if stylePanelPosition == .top {
                    VStack(alignment: sideAlignment, spacing: 0) {
                        Spacer(minLength: 0)
                        stylePanelCard
                    }
                    .frame(height: halfHeight, alignment: topFrameAlignment)
                    .frame(maxWidth: .infinity, alignment: topFrameAlignment)
                    Spacer(minLength: 0)
                } else {
                    Color.clear
                        .frame(height: halfHeight + 1)
                        .allowsHitTesting(false)
                    stylePanelCard
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: bottomFrameAlignment)
        }
    }

    @ViewBuilder
    func padPortraitMultiGridRowDockedStylePanel(template: MultiGridTemplate) -> some View {
        let placement = multiGridVerticalDock
            ?? DrawingStylePanelLayout.resolvedPortraitMultiGridDock(
                template: template,
                sourcePanel: engine.activePanel
            )
            ?? MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
        let isLeading = padPortraitStylePanelSide == .leading
        let sideAlignment: HorizontalAlignment = isLeading ? .leading : .trailing
        let topEdgeAlignment: Alignment = isLeading ? .topLeading : .topTrailing
        GeometryReader { geo in
            if let anchor = DrawingStylePanelLayout.portraitMultiGridDockOffset(
                template: template,
                placement: placement,
                containerHeight: geo.size.height
            ) {
                VStack(alignment: sideAlignment, spacing: 0) {
                    dockedMultiGridRowContent(anchor: anchor, isLeading: isLeading, sideAlignment: sideAlignment)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: topEdgeAlignment)
            } else {
                stylePanelCard
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: topEdgeAlignment)
            }
        }
    }

    @ViewBuilder
    private func dockedMultiGridRowContent(
        anchor: DrawingStylePanelLayout.MultiGridVerticalDockAnchor,
        isLeading: Bool,
        sideAlignment: HorizontalAlignment
    ) -> some View {
        switch anchor.edge {
        case .bottomOfRow:
            let alignment: Alignment = isLeading ? .bottomLeading : .bottomTrailing
            VStack(alignment: sideAlignment, spacing: 0) {
                Spacer(minLength: 0)
                stylePanelCard
            }
            .frame(height: anchor.anchorY, alignment: alignment)
            .frame(maxWidth: .infinity, alignment: alignment)
            Spacer(minLength: 0)
        case .topOfRow:
            Color.clear
                .frame(height: anchor.anchorY)
                .allowsHitTesting(false)
            stylePanelCard
            Spacer(minLength: 0)
        case .centerOfRow:
            let alignment: Alignment = isLeading ? .leading : .trailing
            Color.clear
                .frame(height: anchor.rowTopY)
                .allowsHitTesting(false)
            stylePanelCard
                .frame(height: anchor.rowHeight, alignment: alignment)
                .frame(maxWidth: .infinity, alignment: alignment)
            Spacer(minLength: 0)
        }
    }

    @MainActor
    func handlePaneModeGeometryChange(_ newMode: PaneDisplayMode) {
        periodSwipeController?.cancelTransition()
        let visibleSet = Set(newMode.visiblePanels)
        multiGridPanelFrames = multiGridPanelFrames.filter { visibleSet.contains($0.key) }
        switch newMode {
        case .dual:
            zoomedSinglePanelChartFrame = nil
        case .single(.upper):
            lowerPanelChartFrame = nil
            zoomedSinglePanelChartFrame = nil
        case .single(.lower):
            upperPanelChartFrame = nil
            zoomedSinglePanelChartFrame = nil
        case .single:
            upperPanelChartFrame = nil
            lowerPanelChartFrame = nil
        case .multiGrid:
            upperPanelChartFrame = nil
            lowerPanelChartFrame = nil
            zoomedSinglePanelChartFrame = nil
        }
        refreshShields()
        refreshTextInputShields()
    }

    @MainActor
    func refreshMultiGridOrZoomedStyleShieldsIfNeeded() -> Bool {
        guard let (visible, frames) = multiGridOrZoomedFrames() else { return false }
        let result = DrawingShieldGeometry.resolveMultiGridStyleShields(
            visiblePanels: visible,
            stylePanelVisible: stylePanelVisible && !suppressStylePanelForLoupe,
            overlayFrame: stylePanelChartFrame,
            panelFrames: frames
        )
        applyMultiGridStyleShields(result, visiblePanels: visible)
        return true
    }

    @MainActor
    func refreshMultiGridOrZoomedTextInputShieldsIfNeeded() -> Bool {
        guard let (visible, frames) = multiGridOrZoomedFrames() else { return false }
        let result = DrawingShieldGeometry.resolveMultiGridTextInputShields(
            visiblePanels: visible,
            showsTextInputBar: showsTextInputBar,
            overlayFrame: textInputChartFrame,
            panelFrames: frames
        )
        applyMultiGridTextInputShields(result, visiblePanels: visible)
        return true
    }

    private func multiGridOrZoomedFrames() -> ([PanelId], [PanelId: CGRect])? {
        if case .multiGrid = engine.paneMode {
            return (engine.paneMode.visiblePanels, multiGridPanelFrames)
        }
        if case .single(let visiblePanel) = engine.paneMode,
           visiblePanel != .upper && visiblePanel != .lower {
            let frames = zoomedSinglePanelChartFrame.map { [visiblePanel: $0] } ?? [:]
            return ([visiblePanel], frames)
        }
        return nil
    }

    private func applyMultiGridStyleShields(
        _ result: MultiGridPanelShieldResolution,
        visiblePanels: [PanelId]
    ) {
        switch result {
        case .clearAll:
            engine.drawingSession.clearAllShields()
        case .pendingAll:
            engine.drawingSession.setStylePanelPending(panels: visiblePanels)
        case .resolved(let shields):
            engine.drawingSession.applyResolvedStyleShields(shields)
        }
    }

    private func applyMultiGridTextInputShields(
        _ result: MultiGridPanelShieldResolution,
        visiblePanels: [PanelId]
    ) {
        switch result {
        case .clearAll:
            engine.drawingSession.clearTextInputShields()
        case .pendingAll:
            engine.drawingSession.setTextInputShieldPending(panels: visiblePanels)
        case .resolved(let shields):
            engine.drawingSession.applyResolvedTextInputShields(shields)
        }
    }
}
#endif
