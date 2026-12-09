import CoreGraphics
import Testing
@testable import KlineTrainerContracts

struct TrainingLayoutMetricsTests {
    @Test func compactPortraitResolvesVerticalDualAxisAndPortraitMetrics() {
        let config = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 393, height: 852),
            isRegularWidthAndHeight: false
        )
        #expect(config.formFactor == .compactPhone)
        #expect(config.orientation == .portrait)
        #expect(config.dualPaneAxis == .vertical)
        #expect(config.isCompactLandscape == false)
        #expect(config.topBarHeight == nil)
        #expect(config.singlePanePeriodBarHeight == 30)
        #expect(config.bottomBarHeight == 43)
        #expect(config.showsManualRotationButton == true)
    }

    @Test func compactLandscapeResolvesHorizontalDualAxisAndCompactMetrics() {
        for size in [
            CGSize(width: 852, height: 393),
            CGSize(width: 667, height: 375),
            CGSize(width: 932, height: 430),
        ] {
            let config = TrainingLayoutConfiguration.resolve(
                containerSize: size,
                isRegularWidthAndHeight: false
            )
            #expect(config.formFactor == .compactPhone)
            #expect(config.orientation == .landscape)
            #expect(config.dualPaneAxis == .horizontal)
            #expect(config.isCompactLandscape == true)
            #expect(config.topBarHeight == 34)
            #expect(config.singlePanePeriodBarHeight == 24)
            #expect(config.bottomBarHeight == 36)
            #expect(config.showsManualRotationButton == true)
        }
    }

    @Test func degenerateContainerSizeFallsBackToPortrait() {
        for size in [CGSize.zero, CGSize(width: -10, height: 300), CGSize(width: 400, height: 0)] {
            let config = TrainingLayoutConfiguration.resolve(
                containerSize: size,
                isRegularWidthAndHeight: false
            )
            #expect(config.orientation == .portrait)
            #expect(config.dualPaneAxis == .vertical)
            #expect(config.isCompactLandscape == false)
        }
    }

    @Test func largeTabletOrDesktopKeepsVerticalDualAxisAndHidesManualRotationButton() {
        let config = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 1024, height: 768),
            isRegularWidthAndHeight: true
        )
        #expect(config.formFactor == .largeTabletOrDesktop)
        #expect(config.dualPaneAxis == .vertical)
        #expect(config.isCompactLandscape == false)
        #expect(config.topBarHeight == nil)
        #expect(config.singlePanePeriodBarHeight == 30)
        #expect(config.showsManualRotationButton == false)
        #expect(config.maxVisibleSubCharts(paneMode: .single(.upper)) == 4)
        #expect(config.maxVisibleSubCharts(paneMode: .dual) == 4)
    }

    @Test func subChartCapacityCapsCompactLandscapeAtTwoAndRestoresFourInPortraitSinglePane() {
        let landscape = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 852, height: 393),
            isRegularWidthAndHeight: false
        )
        #expect(landscape.maxVisibleSubCharts(paneMode: .dual) == 2)
        #expect(landscape.maxVisibleSubCharts(paneMode: .single(.upper)) == 2)
        #expect(landscape.maxVisibleSubCharts(paneMode: .single(.lower)) == 2)

        let portrait = TrainingLayoutConfiguration.resolve(
            containerSize: CGSize(width: 393, height: 852),
            isRegularWidthAndHeight: false
        )
        #expect(portrait.maxVisibleSubCharts(paneMode: .dual) == 2)
        #expect(portrait.maxVisibleSubCharts(paneMode: .single(.upper)) == 4)
        #expect(portrait.maxVisibleSubCharts(paneMode: .single(.lower)) == 4)
    }

    @Test func chartHorizontalInsetsProtectOnlyDynamicIslandEdge() {
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: true,
                safeLeading: 59,
                safeTrailing: 59,
                islandEdge: .leading
            ) == LandscapeHorizontalInsets(leading: 59, trailing: 0)
        )
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: true,
                safeLeading: 59,
                safeTrailing: 59,
                islandEdge: .trailing
            ) == LandscapeHorizontalInsets(leading: 0, trailing: 59)
        )
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: true,
                safeLeading: 59,
                safeTrailing: 59,
                islandEdge: .none
            ) == LandscapeHorizontalInsets(leading: 0, trailing: 0)
        )
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: false,
                safeLeading: 59,
                safeTrailing: 59,
                islandEdge: .leading
            ) == LandscapeHorizontalInsets(leading: 0, trailing: 0)
        )
        #expect(
            TrainingLayoutConfiguration.chartHorizontalInsets(
                isCompactLandscape: true,
                safeLeading: .nan,
                safeTrailing: -12,
                islandEdge: .leading
            ) == LandscapeHorizontalInsets(leading: 0, trailing: 0)
        )
    }

    @Test func landscapeHandednessTogglesAndExposesLabels() {
        #expect(LandscapeHandedness.rightHanded.toggled == .leftHanded)
        #expect(LandscapeHandedness.leftHanded.toggled == .rightHanded)
        #expect(LandscapeHandedness.rightHanded.toggleButtonTitle == "右手")
        #expect(LandscapeHandedness.leftHanded.toggleButtonTitle == "左手")
        #expect(LandscapeHandedness.rightHanded.toggleAccessibilityLabel == "切换为左手模式")
        #expect(LandscapeHandedness.leftHanded.toggleAccessibilityLabel == "切换为右手模式")
    }

    @Test func drawingStylePanelWidthFitsHalfPaneInDualAndCompactCardInSingle() {
        for width in [CGFloat(667), CGFloat(734), CGFloat(852), CGFloat(932)] {
            let dualWidth = DrawingStylePanelLayout.compactLandscapePanelWidth(
                containerWidth: width,
                paneMode: .dual
            )
            let halfWidth = floor((width - 1) * 0.5)
            #expect(dualWidth >= 220 && dualWidth <= DrawingStylePanelLayout.compactLandscapeTargetWidth)
            #expect(dualWidth <= halfWidth)

            let singleWidth = DrawingStylePanelLayout.compactLandscapePanelWidth(
                containerWidth: width,
                paneMode: .single(.upper)
            )
            #expect(singleWidth == DrawingStylePanelLayout.compactLandscapeTargetWidth)
        }
    }

    @Test func singlePaneStylePanelAutoDodgesActiveTouchWithHysteresis() {
        let width: CGFloat = 800
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 450,
                containerWidth: width,
                currentSide: .trailing
            ) == .leading
        )
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 410,
                containerWidth: width,
                currentSide: .trailing
            ) == .trailing
        )
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 350,
                containerWidth: width,
                currentSide: .leading
            ) == .trailing
        )
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 390,
                containerWidth: width,
                currentSide: .leading
            ) == .leading
        )
        for badX in [CGFloat?.none, CGFloat.nan, CGFloat.infinity] {
            #expect(
                DrawingStylePanelLayout.autoDodgedDockSide(
                    touchXInContainer: badX,
                    containerWidth: width,
                    currentSide: .leading
                ) == .leading
            )
        }
        #expect(
            DrawingStylePanelLayout.autoDodgedDockSide(
                touchXInContainer: 200,
                containerWidth: 0,
                currentSide: .trailing
            ) == .trailing
        )
    }

    @Test func compactLandscapeBottomSafeInsetClampsToMax12ptAndRejectsInvalidInputs() {
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: -5) == 0)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 0) == 0)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 8) == 8)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 12) == 12)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 21) == 12)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: 34) == 12)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: .nan) == 0)
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomSafeInset(safeBottom: .infinity) == 0)
        #expect(TrainingLayoutConfiguration.bottomBarHeight(isCompactLandscape: false) == 43)
        #expect(TrainingLayoutConfiguration.bottomBarHeight(isCompactLandscape: true) == 36)
    }

    @Test("D1.6.1: LandscapeHandedness bottomBarSlotOrder places price adjacent to action buttons symmetrically")
    func bottomBarSlotOrderMirrorsByHandedness() {
        #expect(LandscapeHandedness.rightHanded.bottomBarSlotOrder == [.controls, .price, .actions])
        #expect(LandscapeHandedness.leftHanded.bottomBarSlotOrder == [.actions, .price, .controls])
    }
}

#if canImport(UIKit)
struct TrainingLayoutMetricsUIKitTests {
    @Test func sharedBottomBarHeightMatchesBottomBarMetricsHeight() {
        #expect(TrainingLayoutConfiguration.sharedBottomBarHeight == BottomBarMetrics.height)
    }

    @Test("D1.6.1-1B compactLandscapeBottomBarHeightMatchesBottomBarMetrics")
    func compactLandscapeBottomBarHeightMatchesBottomBarMetrics() {
        #expect(TrainingLayoutConfiguration.compactLandscapeBottomBarHeight == BottomBarMetrics.compactLandscapeHeight)
        #expect(BottomBarMetrics.height(isCompactLandscape: true) == 36)
        #expect(BottomBarMetrics.height(isCompactLandscape: false) == 43)
    }
}
#endif
