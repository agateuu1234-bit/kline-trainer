import CoreGraphics

/// Panel region where the portrait drawing style panel docks.
public enum DrawingStylePanelPosition: Equatable, Sendable {
    case top
    case bottom
}

/// Side on which the compact landscape or iPad portrait drawing style panel docks.
public enum DrawingLandscapeDockSide: String, Equatable, Sendable {
    case leading
    case trailing

    public var toggled: DrawingLandscapeDockSide {
        switch self {
        case .leading: return .trailing
        case .trailing: return .leading
        }
    }
}

/// Input context describing a panel touch for vertical drawing style panel auto-dodging.
public struct VerticalDockTouchContext: Equatable, Sendable {
    public let panel: PanelId
    public let touchYInPanel: CGFloat
    public let panelHeight: CGFloat
    public let paneMode: PaneDisplayMode
    public let dualPaneAxis: DualPaneLayoutAxis
    public let hysteresis: CGFloat

    public init(
        panel: PanelId,
        touchYInPanel: CGFloat,
        panelHeight: CGFloat,
        paneMode: PaneDisplayMode,
        dualPaneAxis: DualPaneLayoutAxis,
        hysteresis: CGFloat = 24
    ) {
        self.panel = panel
        self.touchYInPanel = touchYInPanel
        self.panelHeight = panelHeight
        self.paneMode = paneMode
        self.dualPaneAxis = dualPaneAxis
        self.hysteresis = hysteresis
    }
}

public extension DrawingStylePanelLayout {
    static let padPortraitStylePanelTargetWidth: CGFloat = 360

    /// Resolves compact side-locked card width for iPad portrait (both dual-pane and full-screen single-pane).
    static func padPortraitPanelWidth(containerWidth: CGFloat) -> CGFloat {
        guard containerWidth.isFinite, containerWidth > 0 else {
            return padPortraitStylePanelTargetWidth
        }
        let maxAvailable = max(0, containerWidth - 16)
        return min(padPortraitStylePanelTargetWidth, maxAvailable)
    }

    /// Flips a single-pane portrait style panel vertically away from the latest touch Y coordinate with deadband hysteresis.
    static func autoDodgedVerticalPosition(
        touchYInPanel: CGFloat?,
        panelHeight: CGFloat,
        currentPosition: DrawingStylePanelPosition,
        hysteresis: CGFloat = 24
    ) -> DrawingStylePanelPosition {
        guard isValidAxisCoordinate(touchYInPanel, span: panelHeight), let y = touchYInPanel else {
            return currentPosition
        }
        let midY = panelHeight * 0.5
        let deadband = sanitizedHysteresis(hysteresis)
        return isNearEndEdge(
            coordinate: y,
            midpoint: midY,
            deadband: deadband,
            currentlyAtStart: currentPosition == .top
        ) ? .top : .bottom
    }

    /// Resolves portrait vertical panel position across dual-pane (opposite chart) and single-pane layouts.
    static func resolvedVerticalDockPosition(
        drawingModeActive: Bool,
        touch: VerticalDockTouchContext,
        currentPosition: DrawingStylePanelPosition
    ) -> DrawingStylePanelPosition {
        guard drawingModeActive, touch.dualPaneAxis == .vertical else {
            return currentPosition
        }
        switch touch.paneMode {
        case .dual:
            return touch.panel == .upper ? .bottom : .top
        case .single, .multiGrid:
            return autoDodgedVerticalPosition(
                touchYInPanel: touch.touchYInPanel,
                panelHeight: touch.panelHeight,
                currentPosition: currentPosition,
                hysteresis: touch.hysteresis
            )
        }
    }

    /// Moves the portrait dual-pane style panel to the opposite panel so drawing touches never sit under the panel.
    /// `deviceFamily` is retained for source compatibility across existing callers and tests.
    static func resolvedVerticalDualDockPosition(
        deviceFamily _: AppDeviceFamily,
        drawingModeActive: Bool,
        panel: PanelId,
        paneMode: PaneDisplayMode,
        dualPaneAxis: DualPaneLayoutAxis,
        currentPosition: DrawingStylePanelPosition
    ) -> DrawingStylePanelPosition {
        guard paneMode == .dual else { return currentPosition }
        return resolvedVerticalDockPosition(
            drawingModeActive: drawingModeActive,
            touch: VerticalDockTouchContext(
                panel: panel,
                touchYInPanel: 0,
                panelHeight: 1,
                paneMode: paneMode,
                dualPaneAxis: dualPaneAxis
            ),
            currentPosition: currentPosition
        )
    }

    private static func isValidAxisCoordinate(_ value: CGFloat?, span: CGFloat) -> Bool {
        guard let value else { return false }
        return value.isFinite && span.isFinite && span > 0
    }

    private static func sanitizedHysteresis(_ value: CGFloat) -> CGFloat {
        value.isFinite ? max(0, value) : 0
    }

    private static func isNearEndEdge(
        coordinate: CGFloat,
        midpoint: CGFloat,
        deadband: CGFloat,
        currentlyAtStart: Bool
    ) -> Bool {
        currentlyAtStart ? (coordinate >= midpoint - deadband) : (coordinate > midpoint + deadband)
    }
}

/// Portrait multi-grid style panel dock placement pinned to a target row boundary or vertical center.
public struct MultiGridVerticalDockPlacement: Equatable, Hashable, Sendable {
    public enum Edge: Equatable, Hashable, Sendable {
        case bottomOfRow
        case topOfRow
        case centerOfRow
    }

    public let targetRow: Int
    public let edge: Edge

    public init(targetRow: Int, edge: Edge) {
        self.targetRow = targetRow
        self.edge = edge
    }
}

extension DrawingStylePanelLayout {
    /// Resolves portrait multi-grid row dodging placement based on the row being touched:
    /// - 2 rows: bottom row (1) -> row 0 bottom; top row (0) -> row 1 top.
    /// - 3 rows: row 0 or row 2 -> row 1 vertical center; row 1 -> row 0 bottom.
    /// Returns `nil` when `template.rows < 2`.
    public static func resolvedPortraitMultiGridDock(
        template: MultiGridTemplate,
        sourcePanel: PanelId
    ) -> MultiGridVerticalDockPlacement? {
        guard template.rows >= 2 else { return nil }
        let slotIndex = template.panelIds.firstIndex(of: sourcePanel) ?? 0
        let row = min(max(0, slotIndex / max(1, template.columns)), template.rows - 1)
        if template.rows == 2 {
            return row == 0
                ? MultiGridVerticalDockPlacement(targetRow: 1, edge: .topOfRow)
                : MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
        }
        if row == 1 {
            return MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
        }
        return MultiGridVerticalDockPlacement(targetRow: 1, edge: .centerOfRow)
    }

    /// Manual toggle cycle for portrait multi-grid dock placements.
    public static func toggledPortraitMultiGridDock(
        template: MultiGridTemplate,
        current: MultiGridVerticalDockPlacement
    ) -> MultiGridVerticalDockPlacement {
        if template.rows == 2 {
            return current.targetRow == 0
                ? MultiGridVerticalDockPlacement(targetRow: 1, edge: .topOfRow)
                : MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
        }
        return current == MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
            ? MultiGridVerticalDockPlacement(targetRow: 1, edge: .centerOfRow)
            : MultiGridVerticalDockPlacement(targetRow: 0, edge: .bottomOfRow)
    }

    /// Resolved vertical anchor and target row bounds for portrait multi-grid row-docking.
    public struct MultiGridVerticalDockAnchor: Equatable, Sendable {
        public let edge: MultiGridVerticalDockPlacement.Edge
        public let anchorY: CGFloat
        public let rowTopY: CGFloat
        public let rowHeight: CGFloat
    }

    /// Computes vertical anchor offset and row bounds inside the chart panels container for a row-docked card.
    public static func portraitMultiGridDockOffset(
        template: MultiGridTemplate,
        placement: MultiGridVerticalDockPlacement,
        containerHeight: CGFloat,
        dividerThickness: CGFloat = 1
    ) -> MultiGridVerticalDockAnchor? {
        guard template.rows >= 2,
              containerHeight > 0,
              (0..<template.rows).contains(placement.targetRow) else {
            return nil
        }
        let rows = CGFloat(template.rows)
        let rowDividers = CGFloat(max(0, template.rows - 1)) * dividerThickness
        let rowHeight = max(0, (containerHeight - rowDividers) / rows)
        let rowTopY = CGFloat(placement.targetRow) * (rowHeight + dividerThickness)
        let anchorY: CGFloat
        switch placement.edge {
        case .topOfRow:
            anchorY = rowTopY
        case .bottomOfRow:
            anchorY = rowTopY + rowHeight
        case .centerOfRow:
            anchorY = rowTopY + rowHeight * 0.5
        }
        return MultiGridVerticalDockAnchor(
            edge: placement.edge,
            anchorY: anchorY,
            rowTopY: rowTopY,
            rowHeight: rowHeight
        )
    }
}
