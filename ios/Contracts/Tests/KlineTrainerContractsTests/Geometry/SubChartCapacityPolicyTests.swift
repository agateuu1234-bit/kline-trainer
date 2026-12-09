import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("B2.6 SubChartCapacityPolicy: 0~4 Sub-Chart Capacity Matrix")
struct SubChartCapacityPolicyTests {

    @Test("Portrait single-pane compactPhone allows 4 sub-charts; portrait dual-pane caps at 2")
    func portraitPhoneCapacity() {
        #expect(
            SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .single(.upper),
                orientation: .portrait,
                formFactor: .compactPhone
            ) == 4
        )
        #expect(
            SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .single(.lower),
                orientation: .portrait,
                formFactor: .compactPhone
            ) == 4
        )
        #expect(
            SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .portrait,
                formFactor: .compactPhone
            ) == 2
        )
    }

    @Test("Landscape compactPhone allows 4 sub-charts in single-pane and caps dual-pane at 2")
    func landscapePhoneCapacity() {
        #expect(
            SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .single(.upper),
                orientation: .landscape,
                formFactor: .compactPhone
            ) == 4
        )
        #expect(
            SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .single(.lower),
                orientation: .landscape,
                formFactor: .compactPhone
            ) == 4
        )
        #expect(
            SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .landscape,
                formFactor: .compactPhone
            ) == 2
        )
    }

    @Test("Large tablet/desktop allows 4 sub-charts across pane modes and orientations")
    func largeScreenCapacity() {
        for pane in [PaneDisplayMode.single(.upper), .single(.lower), .dual] {
            for orient in [SubChartCapacityPolicy.ScreenOrientation.portrait, .landscape] {
                #expect(
                    SubChartCapacityPolicy.maxVisibleSubCharts(
                        paneMode: pane,
                        orientation: orient,
                        formFactor: .largeTabletOrDesktop
                    ) == 4
                )
            }
        }
    }

    @Test("Orientation and form factor helpers classify bounds and size classes cleanly")
    func helperClassifiers() {
        #expect(SubChartCapacityPolicy.orientation(boundsSize: CGSize(width: 390, height: 844)) == .portrait)
        #expect(SubChartCapacityPolicy.orientation(boundsSize: CGSize(width: 844, height: 390)) == .landscape)
        #expect(SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight: false) == .compactPhone)
        #expect(SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight: true) == .largeTabletOrDesktop)
    }
}
