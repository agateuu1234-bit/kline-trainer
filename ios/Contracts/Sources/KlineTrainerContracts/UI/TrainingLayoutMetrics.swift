import CoreGraphics
import Foundation

/// Layout stack axis for dual-pane training panels (vertical on compact portrait/D2 tablet, horizontal on compact landscape).
public enum DualPaneLayoutAxis: Equatable, Sendable {
    case vertical
    case horizontal
}

/// Dynamic Island horizontal edge position when running on iPhone in landscape orientation.
public enum LandscapeDynamicIslandEdge: Equatable, Sendable {
    case none
    case leading
    case trailing
}

/// Asymmetric leading/trailing insets applied to landscape chart panels to clear only the Dynamic Island edge.
public struct LandscapeHorizontalInsets: Equatable, Sendable {
    public let leading: CGFloat
    public let trailing: CGFloat

    public init(leading: CGFloat, trailing: CGFloat) {
        self.leading = leading
        self.trailing = trailing
    }
}

/// Preferred horizontal ergonomics for action controls in landscape training mode.
public enum LandscapeHandedness: String, Equatable, Sendable, CaseIterable {
    case rightHanded
    case leftHanded

    public var toggled: LandscapeHandedness {
        switch self {
        case .rightHanded: return .leftHanded
        case .leftHanded: return .rightHanded
        }
    }

    public var toggleButtonTitle: String {
        switch self {
        case .rightHanded: return "右手"
        case .leftHanded: return "左手"
        }
    }

    public var toggleAccessibilityLabel: String {
        switch self {
        case .rightHanded: return "切换为左手模式"
        case .leftHanded: return "切换为右手模式"
        }
    }
}

/// Ordered slot arrangement in compact landscape bottom bars (`TradeActionBar` / `ReviewControlBar`).
public enum LandscapeBottomBarSlot: Equatable, Sendable {
    case controls
    case price
    case actions
}

/// Ordered slot arrangement in iPad bottom bars where price stays adjacent to the period cluster.
public enum PadBottomBarSlot: Equatable, Sendable {
    case period
    case handednessToggle
    case price
    case spacer
    case actions
}

public extension LandscapeHandedness {
    var bottomBarSlotOrder: [LandscapeBottomBarSlot] {
        switch self {
        case .rightHanded:
            return [.controls, .price, .actions]
        case .leftHanded:
            return [.actions, .price, .controls]
        }
    }

    var padBottomBarSlotOrder: [PadBottomBarSlot] {
        switch self {
        case .rightHanded:
            return [.period, .handednessToggle, .price, .spacer, .actions]
        case .leftHanded:
            return [.actions, .spacer, .price, .handednessToggle, .period]
        }
    }
}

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

/// Compact landscape and horizontal-dual sizing and single-pane auto-dodging rules for `DrawingStylePanel`.
public enum DrawingStylePanelLayout {
    public static let compactLandscapeTargetWidth: CGFloat = 292
    public static let padLandscapeStylePanelTargetWidth: CGFloat = 360
    public static let padPortraitStylePanelTargetWidth: CGFloat = 360

    /// Resolves a compact landscape card width that fits cleanly inside the current dual/single layout.
    public static func compactLandscapePanelWidth(
        containerWidth: CGFloat,
        paneMode: PaneDisplayMode
    ) -> CGFloat {
        guard containerWidth.isFinite, containerWidth > 0 else {
            return compactLandscapeTargetWidth
        }
        let horizontalMargin: CGFloat = 16
        let maxAvailable = max(0, containerWidth - horizontalMargin)
        let preferredWidth: CGFloat
        switch paneMode {
        case .dual:
            let half = max(0, floor((containerWidth - 1) * 0.5) - horizontalMargin)
            preferredWidth = min(compactLandscapeTargetWidth, max(220, half))
        case .single:
            preferredWidth = min(compactLandscapeTargetWidth, max(220, maxAvailable))
        }
        return min(preferredWidth, maxAvailable)
    }

    /// Resolves side-docked card width across compact iPhone landscape and spacious iPad landscape.
    public static func horizontalSideDockedPanelWidth(
        containerWidth: CGFloat,
        paneMode: PaneDisplayMode,
        isCompactLandscape: Bool
    ) -> CGFloat {
        if isCompactLandscape {
            return compactLandscapePanelWidth(containerWidth: containerWidth, paneMode: paneMode)
        }
        guard containerWidth.isFinite, containerWidth > 0 else {
            return padLandscapeStylePanelTargetWidth
        }
        let horizontalMargin: CGFloat = 16
        let maxAvailable = max(0, containerWidth - horizontalMargin)
        let preferredWidth: CGFloat
        switch paneMode {
        case .dual:
            let half = max(0, floor((containerWidth - 1) * 0.5) - horizontalMargin)
            preferredWidth = min(padLandscapeStylePanelTargetWidth, max(260, half))
        case .single:
            preferredWidth = min(padLandscapeStylePanelTargetWidth, max(260, maxAvailable))
        }
        return min(preferredWidth, maxAvailable)
    }

    /// Resolves compact side-locked card width for iPad portrait (both dual-pane and full-screen single-pane).
    public static func padPortraitPanelWidth(containerWidth: CGFloat) -> CGFloat {
        guard containerWidth.isFinite, containerWidth > 0 else {
            return padPortraitStylePanelTargetWidth
        }
        let horizontalMargin: CGFloat = 16
        let maxAvailable = max(0, containerWidth - horizontalMargin)
        return min(padPortraitStylePanelTargetWidth, maxAvailable)
    }

    /// Moves the single-pane style panel to the opposite horizontal side of active drawing touches with hysteresis.
    public static func autoDodgedDockSide(
        touchXInContainer: CGFloat?,
        containerWidth: CGFloat,
        currentSide: DrawingLandscapeDockSide,
        hysteresis: CGFloat = 24
    ) -> DrawingLandscapeDockSide {
        guard let x = touchXInContainer,
              x.isFinite,
              containerWidth.isFinite,
              containerWidth > 0 else {
            return currentSide
        }
        let midX = containerWidth * 0.5
        let safeHysteresis = (hysteresis.isFinite && hysteresis >= 0) ? hysteresis : 0
        switch currentSide {
        case .trailing:
            return (x > midX + safeHysteresis) ? .leading : .trailing
        case .leading:
            return (x < midX - safeHysteresis) ? .trailing : .leading
        }
    }

    /// Converts panel-local horizontal touch coordinates into container-wide metrics (panels stack without safe-area padding).
    public static func containerTouchMetrics(
        panel: PanelId,
        touchXInPanel: CGFloat,
        panelWidth: CGFloat,
        containerWidth: CGFloat? = nil,
        paneMode: PaneDisplayMode,
        dualPaneAxis: DualPaneLayoutAxis,
        upperPanelWidth: CGFloat? = nil,
        dividerWidth: CGFloat = 1
    ) -> (touchXInContainer: CGFloat, containerWidth: CGFloat)? {
        guard touchXInPanel.isFinite,
              panelWidth.isFinite,
              panelWidth > 0 else {
            return nil
        }
        switch paneMode {
        case .single:
            let totalWidth = containerWidth.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil } ?? panelWidth
            return (touchXInPanel, totalWidth)
        case .dual:
            guard dualPaneAxis == .horizontal else { return nil }
            let safeDivider = (dividerWidth.isFinite && dividerWidth >= 0) ? dividerWidth : 0
            let leftWidth: CGFloat = switch panel {
            case .upper:
                panelWidth
            case .lower:
                upperPanelWidth.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil } ?? panelWidth
            }
            let touchXInContainer = panel == .upper ? touchXInPanel : (leftWidth + safeDivider + touchXInPanel)
            let inferredTotal = panel == .upper ? (panelWidth * 2 + safeDivider) : (leftWidth + safeDivider + panelWidth)
            let resolvedContainerWidth: CGFloat
            if let containerWidth, containerWidth.isFinite, containerWidth >= panelWidth {
                resolvedContainerWidth = containerWidth
            } else {
                resolvedContainerWidth = inferredTotal
            }
            return (touchXInContainer, resolvedContainerWidth)
        }
    }

    /// Resolves landscape dock side across both compact landscape single-pane and horizontal dual-pane layouts.
    public static func resolvedLandscapeDockSide(
        isCompactLandscape: Bool,
        drawingModeActive: Bool,
        panel: PanelId,
        touchXInPanel: CGFloat,
        panelWidth: CGFloat,
        containerWidth: CGFloat? = nil,
        paneMode: PaneDisplayMode,
        dualPaneAxis: DualPaneLayoutAxis,
        upperPanelWidth: CGFloat? = nil,
        dividerWidth: CGFloat = 1,
        currentSide: DrawingLandscapeDockSide,
        hysteresis: CGFloat = 24
    ) -> DrawingLandscapeDockSide {
        guard isCompactLandscape || dualPaneAxis == .horizontal,
              drawingModeActive,
              let metrics = containerTouchMetrics(
                  panel: panel,
                  touchXInPanel: touchXInPanel,
                  panelWidth: panelWidth,
                  containerWidth: containerWidth,
                  paneMode: paneMode,
                  dualPaneAxis: dualPaneAxis,
                  upperPanelWidth: upperPanelWidth,
                  dividerWidth: dividerWidth
              ) else {
            return currentSide
        }
        return autoDodgedDockSide(
            touchXInContainer: metrics.touchXInContainer,
            containerWidth: metrics.containerWidth,
            currentSide: currentSide,
            hysteresis: hysteresis
        )
    }

    /// Flips a single-pane portrait style panel vertically away from the latest touch Y coordinate with deadband hysteresis.
    public static func autoDodgedVerticalPosition(
        touchYInPanel: CGFloat?,
        panelHeight: CGFloat,
        currentPosition: DrawingStylePanelPosition,
        hysteresis: CGFloat = 24
    ) -> DrawingStylePanelPosition {
        guard let y = touchYInPanel,
              y.isFinite,
              panelHeight.isFinite,
              panelHeight > 0 else {
            return currentPosition
        }
        let midY = panelHeight * 0.5
        let safeHysteresis = (hysteresis.isFinite && hysteresis >= 0) ? hysteresis : 0
        switch currentPosition {
        case .bottom:
            return (y > midY + safeHysteresis) ? .top : .bottom
        case .top:
            return (y < midY - safeHysteresis) ? .bottom : .top
        }
    }

    /// Resolves portrait vertical style panel position across dual-pane (opposite chart) and single-pane (Y-axis hysteresis) on all devices.
    public static func resolvedVerticalDockPosition(
        drawingModeActive: Bool,
        panel: PanelId,
        touchYInPanel: CGFloat,
        panelHeight: CGFloat,
        paneMode: PaneDisplayMode,
        dualPaneAxis: DualPaneLayoutAxis,
        currentPosition: DrawingStylePanelPosition,
        hysteresis: CGFloat = 24
    ) -> DrawingStylePanelPosition {
        guard drawingModeActive,
              dualPaneAxis == .vertical else {
            return currentPosition
        }
        switch paneMode {
        case .dual:
            return panel == .upper ? .bottom : .top
        case .single:
            return autoDodgedVerticalPosition(
                touchYInPanel: touchYInPanel,
                panelHeight: panelHeight,
                currentPosition: currentPosition,
                hysteresis: hysteresis
            )
        }
    }

    /// Moves the portrait dual-pane style panel to the opposite panel so drawing touches never sit under the panel.
    /// `deviceFamily` is retained for source compatibility across existing callers and tests.
    public static func resolvedVerticalDualDockPosition(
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
            panel: panel,
            touchYInPanel: 0,
            panelHeight: 1,
            paneMode: paneMode,
            dualPaneAxis: dualPaneAxis,
            currentPosition: currentPosition
        )
    }

    /// Suppresses the drawing style panel while a conflicting magnifier loupe is active across all devices and pane modes.
    /// Trailing layout parameters (`isCompactLandscape`, `paneMode`, `dualPaneAxis`, `deviceFamily`) are retained for source compatibility.
    public static func shouldSuppressForLoupe(
        isCompactLandscape _: Bool,
        drawingModeActive: Bool,
        isLoupeActive: Bool,
        paneMode _: PaneDisplayMode,
        dualPaneAxis _: DualPaneLayoutAxis,
        deviceFamily _: AppDeviceFamily = .phone
    ) -> Bool {
        drawingModeActive && isLoupeActive
    }
}

/// Platform-agnostic responsive layout specification resolved from container bounds and size class.
public struct TrainingLayoutConfiguration: Equatable, Sendable {
    public static let compactLandscapeTopBarHeight: CGFloat = 34
    public static let sharedBottomBarHeight: CGFloat = 43
    public static let compactLandscapeBottomBarHeight: CGFloat = 36
    public static let compactLandscapeMaxBottomSafeInset: CGFloat = 12

    public static func bottomBarHeight(isCompactLandscape: Bool) -> CGFloat {
        isCompactLandscape ? compactLandscapeBottomBarHeight : sharedBottomBarHeight
    }

    public static func compactLandscapeBottomSafeInset(safeBottom: CGFloat) -> CGFloat {
        guard safeBottom.isFinite, safeBottom > 0 else { return 0 }
        return min(safeBottom, compactLandscapeMaxBottomSafeInset)
    }

    public let formFactor: SubChartCapacityPolicy.ScreenFormFactor
    public let orientation: SubChartCapacityPolicy.ScreenOrientation
    public let dualPaneAxis: DualPaneLayoutAxis
    public let isCompactLandscape: Bool
    public let topBarHeight: CGFloat?
    public let singlePanePeriodBarHeight: CGFloat
    public let bottomBarHeight: CGFloat
    public let showsManualRotationButton: Bool
    public let isWideTopBar: Bool
    public let isSpaciousBottomBar: Bool
    public let padTradeActionButtonWidth: CGFloat

    public init(
        formFactor: SubChartCapacityPolicy.ScreenFormFactor,
        orientation: SubChartCapacityPolicy.ScreenOrientation,
        dualPaneAxis: DualPaneLayoutAxis,
        isCompactLandscape: Bool,
        topBarHeight: CGFloat?,
        singlePanePeriodBarHeight: CGFloat,
        bottomBarHeight: CGFloat,
        showsManualRotationButton: Bool,
        isWideTopBar: Bool = false,
        isSpaciousBottomBar: Bool = false,
        padTradeActionButtonWidth: CGFloat = 112
    ) {
        self.formFactor = formFactor
        self.orientation = orientation
        self.dualPaneAxis = dualPaneAxis
        self.isCompactLandscape = isCompactLandscape
        self.topBarHeight = topBarHeight
        self.singlePanePeriodBarHeight = singlePanePeriodBarHeight
        self.bottomBarHeight = bottomBarHeight
        self.showsManualRotationButton = showsManualRotationButton
        self.isWideTopBar = isWideTopBar
        self.isSpaciousBottomBar = isSpaciousBottomBar
        self.padTradeActionButtonWidth = padTradeActionButtonWidth
    }

    /// Resolves button width for the iPad Buy / Sell / Hold action cluster across Split View, portrait, and landscape.
    public static func padTradeActionButtonWidth(containerWidth: CGFloat) -> CGFloat {
        guard containerWidth.isFinite, containerWidth > 0 else { return 112 }
        if containerWidth >= 960 { return 120 }
        if containerWidth >= 700 { return 112 }
        return 68
    }

    /// Resolves responsive training layout configuration from the training container bounds.
    public static func resolve(
        containerSize: CGSize,
        isRegularWidthAndHeight: Bool,
        deviceFamily: AppDeviceFamily = .phone
    ) -> TrainingLayoutConfiguration {
        let hasValidBounds = containerSize.width.isFinite
            && containerSize.height.isFinite
            && containerSize.width > 0
            && containerSize.height > 0
        let orientation: SubChartCapacityPolicy.ScreenOrientation = hasValidBounds
            ? SubChartCapacityPolicy.orientation(boundsSize: containerSize)
            : .portrait

        if deviceFamily == .padOrDesktop {
            let dualPaneAxis: DualPaneLayoutAxis = orientation == .landscape ? .horizontal : .vertical
            let isWideTopBar = hasValidBounds ? containerSize.width >= 900 : true
            let isSpaciousBottomBar = hasValidBounds ? containerSize.width >= 560 : true
            let actionButtonWidth = hasValidBounds
                ? padTradeActionButtonWidth(containerWidth: containerSize.width)
                : 112
            return TrainingLayoutConfiguration(
                formFactor: .largeTabletOrDesktop,
                orientation: orientation,
                dualPaneAxis: dualPaneAxis,
                isCompactLandscape: false,
                topBarHeight: nil,
                singlePanePeriodBarHeight: 36,
                bottomBarHeight: bottomBarHeight(isCompactLandscape: false),
                showsManualRotationButton: true,
                isWideTopBar: isWideTopBar,
                isSpaciousBottomBar: isSpaciousBottomBar,
                padTradeActionButtonWidth: actionButtonWidth
            )
        }

        let formFactor = SubChartCapacityPolicy.formFactor(
            isRegularWidthAndHeight: isRegularWidthAndHeight
        )
        let isCompactLandscape = formFactor == .compactPhone && orientation == .landscape
        let dualPaneAxis: DualPaneLayoutAxis = isCompactLandscape ? .horizontal : .vertical

        return TrainingLayoutConfiguration(
            formFactor: formFactor,
            orientation: orientation,
            dualPaneAxis: dualPaneAxis,
            isCompactLandscape: isCompactLandscape,
            topBarHeight: isCompactLandscape ? compactLandscapeTopBarHeight : nil,
            singlePanePeriodBarHeight: SinglePanePeriodBarMetrics.height(
                isCompactLandscape: isCompactLandscape
            ),
            bottomBarHeight: bottomBarHeight(isCompactLandscape: isCompactLandscape),
            showsManualRotationButton: formFactor == .compactPhone,
            isWideTopBar: false,
            isSpaciousBottomBar: false
        )
    }

    /// Computes maximum visible sub-chart slots for the resolved form factor, orientation, and pane mode.
    public func maxVisibleSubCharts(paneMode: PaneDisplayMode) -> Int {
        SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: paneMode,
            orientation: orientation,
            formFactor: formFactor
        )
    }

    /// Computes horizontal chart container insets so only the Dynamic Island edge avoids cutouts.
    public static func chartHorizontalInsets(
        isCompactLandscape: Bool,
        safeLeading: CGFloat,
        safeTrailing: CGFloat,
        islandEdge: LandscapeDynamicIslandEdge
    ) -> LandscapeHorizontalInsets {
        guard isCompactLandscape else {
            return LandscapeHorizontalInsets(leading: 0, trailing: 0)
        }
        let clampedLeading = (safeLeading.isFinite && safeLeading > 0) ? safeLeading : 0
        let clampedTrailing = (safeTrailing.isFinite && safeTrailing > 0) ? safeTrailing : 0
        switch islandEdge {
        case .leading:
            return LandscapeHorizontalInsets(leading: clampedLeading, trailing: 0)
        case .trailing:
            return LandscapeHorizontalInsets(leading: 0, trailing: clampedTrailing)
        case .none:
            return LandscapeHorizontalInsets(leading: 0, trailing: 0)
        }
    }
}
