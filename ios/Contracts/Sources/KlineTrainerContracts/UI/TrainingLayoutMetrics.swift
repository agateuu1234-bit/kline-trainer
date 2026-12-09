import CoreGraphics
import Foundation

/// Layout stack axis for dual-pane training panels (vertical on compact portrait/D2 tablet, horizontal on compact landscape).
public enum DualPaneLayoutAxis: Equatable, Sendable {
    case vertical
    case horizontal
}

/// Platform-agnostic responsive layout specification resolved from container bounds and size class.
public struct TrainingLayoutConfiguration: Equatable, Sendable {
    public static let compactLandscapeTopBarHeight: CGFloat = 35
    public static let sharedBottomBarHeight: CGFloat = 43

    public let formFactor: SubChartCapacityPolicy.ScreenFormFactor
    public let orientation: SubChartCapacityPolicy.ScreenOrientation
    public let dualPaneAxis: DualPaneLayoutAxis
    public let isCompactLandscape: Bool
    public let topBarHeight: CGFloat?
    public let singlePanePeriodBarHeight: CGFloat
    public let bottomBarHeight: CGFloat
    public let showsManualRotationButton: Bool

    public init(
        formFactor: SubChartCapacityPolicy.ScreenFormFactor,
        orientation: SubChartCapacityPolicy.ScreenOrientation,
        dualPaneAxis: DualPaneLayoutAxis,
        isCompactLandscape: Bool,
        topBarHeight: CGFloat?,
        singlePanePeriodBarHeight: CGFloat,
        bottomBarHeight: CGFloat,
        showsManualRotationButton: Bool
    ) {
        self.formFactor = formFactor
        self.orientation = orientation
        self.dualPaneAxis = dualPaneAxis
        self.isCompactLandscape = isCompactLandscape
        self.topBarHeight = topBarHeight
        self.singlePanePeriodBarHeight = singlePanePeriodBarHeight
        self.bottomBarHeight = bottomBarHeight
        self.showsManualRotationButton = showsManualRotationButton
    }

    /// Resolves responsive training layout configuration from the training container bounds.
    public static func resolve(
        containerSize: CGSize,
        isRegularWidthAndHeight: Bool
    ) -> TrainingLayoutConfiguration {
        let formFactor = SubChartCapacityPolicy.formFactor(
            isRegularWidthAndHeight: isRegularWidthAndHeight
        )
        let hasValidBounds = containerSize.width.isFinite
            && containerSize.height.isFinite
            && containerSize.width > 0
            && containerSize.height > 0
        let orientation: SubChartCapacityPolicy.ScreenOrientation = hasValidBounds
            ? SubChartCapacityPolicy.orientation(boundsSize: containerSize)
            : .portrait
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
            bottomBarHeight: sharedBottomBarHeight,
            showsManualRotationButton: formFactor == .compactPhone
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
}
