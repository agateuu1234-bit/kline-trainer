import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("WP-A6 Per-Orientation x Row-Count SubChartCapacityPolicy")
struct PadSubChartCapacityTests {

    @Test("All 6 orientation x row groups override auto on iPad when explicitly configured 0...4")
    func manualLimitsAcrossSixGroups() {
        var config = PadSubChartCapacityConfig.default
        config.portrait1Row = .zero
        config.portrait2Rows = .four
        config.portrait3Rows = .three
        config.landscape1Row = .one
        config.landscape2Rows = .two
        config.landscape3Rows = .four

        // Portrait 1 row (.single or 1x2)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .single(.upper),
            orientation: .portrait,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 900,
            customConfig: config,
            dualPaneAxis: .vertical
        ) == 0)

        // Portrait 2 rows (.dual vertical or 2x2)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .multiGrid(.grid2x2),
            orientation: .portrait,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 200,
            customConfig: config,
            dualPaneAxis: .vertical
        ) == 4)

        // Portrait 3 rows (3x2 / 3x3)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .multiGrid(.grid3x2),
            orientation: .portrait,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 190,
            customConfig: config,
            dualPaneAxis: .vertical
        ) == 3)

        // Landscape 1 row (.dual horizontal or 1x2)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .dual,
            orientation: .landscape,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 700,
            customConfig: config,
            dualPaneAxis: .horizontal
        ) == 1)

        // Landscape 2 rows (2x3)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .multiGrid(.grid2x3),
            orientation: .landscape,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 310,
            customConfig: config,
            dualPaneAxis: .horizontal
        ) == 2)

        // Landscape 3 rows (3x3) even with compact cell height
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .multiGrid(.grid3x3),
            orientation: .landscape,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 180,
            customConfig: config,
            dualPaneAxis: .horizontal
        ) == 4)
    }

    @Test("Auto preference preserves WP-A5 height-based dynamic degradation verbatim")
    func autoPreservesDynamicDegradation() {
        let config = PadSubChartCapacityConfig.default
        let heights: [CGFloat] = [180, 220, 300, 380, 440]
        for orientation in [SubChartCapacityPolicy.ScreenOrientation.portrait, .landscape] {
            for template in MultiGridTemplate.allCases {
                for h in heights {
                    let expected = SubChartCapacityPolicy.maxVisibleSubCharts(
                        paneMode: .multiGrid(template),
                        orientation: orientation,
                        formFactor: .largeTabletOrDesktop,
                        panelHeight: h
                    )
                    let actual = SubChartCapacityPolicy.maxVisibleSubCharts(
                        paneMode: .multiGrid(template),
                        orientation: orientation,
                        formFactor: .largeTabletOrDesktop,
                        panelHeight: h,
                        customConfig: config
                    )
                    #expect(actual == expected)
                }
            }
        }
    }

    @Test("iPhone compactPhone completely ignores PadSubChartCapacityConfig (100% zero regression)")
    func iPhoneIgnoresPadSubChartConfig() {
        let extremeZero = PadSubChartCapacityConfig(
            portrait1Row: .zero, portrait2Rows: .zero, portrait3Rows: .zero,
            landscape1Row: .zero, landscape2Rows: .zero, landscape3Rows: .zero
        )
        let extremeFour = PadSubChartCapacityConfig(
            portrait1Row: .four, portrait2Rows: .four, portrait3Rows: .four,
            landscape1Row: .four, landscape2Rows: .four, landscape3Rows: .four
        )

        for cfg in [extremeZero, extremeFour] {
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .single(.upper),
                orientation: .portrait,
                formFactor: .compactPhone,
                panelHeight: 600,
                customConfig: cfg,
                dualPaneAxis: .vertical
            ) == 4)
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .portrait,
                formFactor: .compactPhone,
                panelHeight: 300,
                customConfig: cfg,
                dualPaneAxis: .vertical
            ) == 2)
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .landscape,
                formFactor: .compactPhone,
                panelHeight: 300,
                customConfig: cfg,
                dualPaneAxis: .horizontal
            ) == 2)
        }
    }
}
