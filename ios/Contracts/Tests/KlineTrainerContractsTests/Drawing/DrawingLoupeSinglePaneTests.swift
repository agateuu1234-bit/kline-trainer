import CoreGraphics
import Testing
@testable import KlineTrainerContracts

struct DrawingLoupeSinglePaneTests {

    private let panelFrame = CGRect(x: 0, y: 0, width: 390, height: 600)

    @Test("Single-pane loupe places opposite the finger horizontally with 20pt hysteresis")
    func cornerAvoidanceAndHysteresis() {
        let midX = panelFrame.width * 0.5 // 195
        // Finger on left -> topRight
        let left = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: 100, y: 300),
            topSafeInset: 24,
            previousCorner: nil
        )
        #expect(left.corner == .topRight)
        #expect(left.frame.maxX == panelFrame.maxX - DrawingLoupeLayout.horizontalInset)

        // Finger on right -> topLeft
        let right = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: 280, y: 300),
            topSafeInset: 24,
            previousCorner: nil
        )
        #expect(right.corner == .topLeft)
        #expect(right.frame.minX == panelFrame.minX + DrawingLoupeLayout.horizontalInset)

        // Deadband hysteresis when previousCorner == .topRight (stays until x > midX + 20)
        let stayRight = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: midX + 19, y: 300),
            topSafeInset: 24,
            previousCorner: .topRight
        )
        #expect(stayRight.corner == .topRight)

        let flipToLeft = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: midX + 21, y: 300),
            topSafeInset: 24,
            previousCorner: .topRight
        )
        #expect(flipToLeft.corner == .topLeft)

        // Deadband hysteresis when previousCorner == .topLeft (stays until x < midX - 20)
        let stayLeft = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: midX - 19, y: 300),
            topSafeInset: 24,
            previousCorner: .topLeft
        )
        #expect(stayLeft.corner == .topLeft)

        let flipToRight = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: midX - 21, y: 300),
            topSafeInset: 24,
            previousCorner: .topLeft
        )
        #expect(flipToRight.corner == .topRight)
    }

    @Test("Single-pane loupe stays below fused topSafeInset and handles nil or degenerate bounds safely")
    func safeVerticalPlacementAndFailClosedBounds() {
        let res = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: nil,
            topSafeInset: 40,
            previousCorner: nil
        )
        #expect(res.corner == .topLeft)
        #expect(res.frame.minY >= 44)
        #expect(res.frame.maxY <= panelFrame.maxY - DrawingLoupeLayout.bottomInset)

        let degenerate = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: CGRect(x: 0, y: 0, width: 10, height: 10),
            fingerPointInPanel: CGPoint(x: 5, y: 5),
            topSafeInset: 24,
            previousCorner: nil
        )
        #expect(degenerate.frame == .zero)
        #expect(degenerate.corner == .topLeft)
    }

    @Test("focalPointInPanel projects viewport coordinates accurately and fails closed on invalid step")
    func focalPointProjection() {
        let viewport = ChartViewport(
            startIndex: 10,
            visibleCount: 30,
            pixelShift: 20,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 6, gap: 4),
            priceRange: PriceRange(min: 10, max: 20),
            mainChartFrame: CGRect(x: 0, y: 24, width: 390, height: 400)
        )
        let pt = DrawingLoupeLayout.focalPointInPanel(
            sourceViewport: viewport,
            focalCandleIndex: 15.0,
            focalPrice: 15.0,
            displayScale: 2.0
        )
        #expect(pt != nil)
        #expect(abs((pt?.x ?? 0) - 70) < 0.01)
        #expect(abs((pt?.y ?? 0) - 224) < 0.5)

        let invalid = ChartViewport(
            startIndex: 0,
            visibleCount: 0,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 0, candleWidth: 0, gap: 0),
            priceRange: PriceRange(min: 10, max: 20),
            mainChartFrame: .zero
        )
        #expect(DrawingLoupeLayout.focalPointInPanel(
            sourceViewport: invalid,
            focalCandleIndex: 1,
            focalPrice: 15,
            displayScale: 2
        ) == nil)
    }

    @Test("Single-pane loupe clears top period-bar legend band without overlapping wrapped rows")
    func singlePaneLoupeClearsLegendBandAndAvoidsTopPeriodBarContainer() {
        #expect(SinglePanePeriodBarMetrics.height == 30)
        let panelBelowBar = CGRect(
            x: 0,
            y: SinglePanePeriodBarMetrics.height,
            width: panelFrame.width,
            height: panelFrame.height - SinglePanePeriodBarMetrics.height
        )
        let legendBandHeight: CGFloat = 40
        let loupe = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelBelowBar,
            fingerPointInPanel: CGPoint(x: 90, y: 260),
            topSafeInset: legendBandHeight,
            previousCorner: nil
        )
        #expect(loupe.corner == .topRight)
        #expect(loupe.frame.minY >= panelBelowBar.minY + legendBandHeight + 4)
        #expect(loupe.frame.maxY <= panelBelowBar.maxY - DrawingLoupeLayout.bottomInset)
    }

    @Test("Landscape single-pane loupe caps width at 300pt, avoids finger, and preserves corner hysteresis")
    func landscapeSinglePaneLoupeBoundsAndHysteresis() {
        for landscapePanel in [
            CGRect(x: 0, y: 25, width: 734, height: 285),
            CGRect(x: 0, y: 25, width: 549, height: 270),
        ] {
            let safeInset: CGFloat = 22
            let leftFinger = CGPoint(x: 120, y: 180)
            let rightCorner = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: landscapePanel,
                fingerPointInPanel: leftFinger,
                topSafeInset: safeInset,
                previousCorner: nil
            )
            #expect(rightCorner.corner == .topRight)
            #expect(rightCorner.frame.width <= 300)
            #expect(landscapePanel.contains(rightCorner.frame))
            #expect(rightCorner.frame.minY >= landscapePanel.minY + safeInset + 4)
            #expect(!rightCorner.frame.insetBy(dx: -8, dy: -8).contains(leftFinger))

            let nearDeadband = CGPoint(x: landscapePanel.midX + 10, y: 180)
            let stickyCorner = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: landscapePanel,
                fingerPointInPanel: nearDeadband,
                topSafeInset: safeInset,
                previousCorner: .topRight
            )
            #expect(stickyCorner.corner == .topRight)
            #expect(!stickyCorner.frame.contains(nearDeadband))

            let farRightFinger = CGPoint(x: landscapePanel.maxX - 90, y: 180)
            let flippedCorner = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: landscapePanel,
                fingerPointInPanel: farRightFinger,
                topSafeInset: safeInset,
                previousCorner: .topRight
            )
            #expect(flippedCorner.corner == .topLeft)
            #expect(landscapePanel.contains(flippedCorner.frame))
            #expect(!flippedCorner.frame.insetBy(dx: -8, dy: -8).contains(farRightFinger))
        }
    }
}
