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
            #expect(config.topBarHeight == 35)
            #expect(config.singlePanePeriodBarHeight == 25)
            #expect(config.bottomBarHeight == 43)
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
}

#if canImport(UIKit)
struct TrainingLayoutMetricsUIKitTests {
    @Test func sharedBottomBarHeightMatchesBottomBarMetricsHeight() {
        #expect(TrainingLayoutConfiguration.sharedBottomBarHeight == BottomBarMetrics.height)
    }
}
#endif
