import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("WP-A5 Multi-Grid Per-Cell Dynamic SubChartCapacityPolicy")
struct MultiGridCapacityTests {

    @Test("Nil and non-finite panel heights use safe row-aware defaults without breaking legacy modes")
    func nilAndNonFiniteHeights() {
        for badHeight: CGFloat? in [nil, .nan, .infinity, -.infinity] {
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .multiGrid(.grid3x3),
                orientation: .landscape,
                formFactor: .largeTabletOrDesktop,
                panelHeight: badHeight
            ) == 1)
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .multiGrid(.grid3x2),
                orientation: .portrait,
                formFactor: .largeTabletOrDesktop,
                panelHeight: badHeight
            ) == 1)
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .multiGrid(.grid2x2),
                orientation: .portrait,
                formFactor: .largeTabletOrDesktop,
                panelHeight: badHeight
            ) == 2)
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .portrait,
                formFactor: .largeTabletOrDesktop,
                panelHeight: badHeight
            ) == 4)
        }
    }

    @Test("iPad multi-grid height thresholds tighten smoothly and keep main K-line height readable across mini 7 & 2017 iPad Pro sizes")
    func deviceSizeCapacityAndMainChartReadabilityOracle() {
        struct DeviceViewport {
            let name: String
            let size: CGSize
        }

        let devices: [DeviceViewport] = [
            DeviceViewport(name: "iPad mini 7 Portrait", size: CGSize(width: 744, height: 1133)),
            DeviceViewport(name: "iPad mini 7 Landscape", size: CGSize(width: 1133, height: 744)),
            DeviceViewport(name: "iPad Pro 10.5 Portrait", size: CGSize(width: 834, height: 1112)),
            DeviceViewport(name: "iPad Pro 10.5 Landscape", size: CGSize(width: 1112, height: 834)),
            DeviceViewport(name: "iPad Pro 12.9 Portrait", size: CGSize(width: 1024, height: 1366)),
            DeviceViewport(name: "iPad Pro 12.9 Landscape", size: CGSize(width: 1366, height: 1024)),
        ]

        let chromeHeight: CGFloat = 160
        for device in devices {
            let usableHeight = device.size.height - chromeHeight
            let orientation = SubChartCapacityPolicy.orientation(boundsSize: device.size)

            for template in MultiGridTemplate.allCases {
                let dividerRows = CGFloat(max(0, template.rows - 1))
                let dividerCols = CGFloat(max(0, template.columns - 1))
                let cellWidth = (device.size.width - dividerCols) / CGFloat(template.columns)
                let cellHeight = (usableHeight - dividerRows) / CGFloat(template.rows)

                let cap = SubChartCapacityPolicy.maxVisibleSubCharts(
                    paneMode: .multiGrid(template),
                    orientation: orientation,
                    formFactor: .largeTabletOrDesktop,
                    panelHeight: cellHeight
                )

                // Threshold consistency checks
                if cellHeight < 210 { #expect(cap == 0) }
                else if cellHeight < 295 { #expect(cap == 1) }
                else if cellHeight < 370 { #expect(cap == 2) }
                else if cellHeight < 420 { #expect(cap == 3) }
                else { #expect(cap == 4) }

                // Numeric readability oracle via production ChartPanelFrames.split
                let frames = ChartPanelFrames.split(
                    in: CGRect(x: 0, y: 0, width: cellWidth, height: cellHeight),
                    subChartCount: cap
                )
                #expect(
                    frames.mainChart.height >= 150.0,
                    "\(device.name) \(template.displayTitle) mainChart.height \(frames.mainChart.height) < 150"
                )
                #expect(
                    frames.mainChart.height >= cellHeight * 0.40,
                    "\(device.name) \(template.displayTitle) ratio too small"
                )
            }
        }
    }

    @Test("Legacy single/dual largeTabletOrDesktop thresholds and compactPhone remain unchanged")
    func legacyThresholdsUnchanged() {
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .dual,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 300
        ) == 4)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .dual,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 230
        ) == 3)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .dual,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 160
        ) == 2)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .dual,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 110
        ) == 1)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .dual,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 109
        ) == 0)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .dual,
            formFactor: .compactPhone,
            panelHeight: 200
        ) == 2)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .single(.upper),
            formFactor: .compactPhone,
            panelHeight: 200
        ) == 4)
    }
}
