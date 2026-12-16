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
