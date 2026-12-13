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

    @Test("Landscape single-pane loupe enlarges height >= 220pt and deadband-safe width <= 380pt while preserving hysteresis")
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
            #expect(rightCorner.frame.width >= 240 && rightCorner.frame.width <= 380)
            #expect(rightCorner.frame.height >= 220)
            #expect(landscapePanel.contains(rightCorner.frame))
            #expect(rightCorner.frame.minY >= landscapePanel.minY + safeInset + 4)
            #expect(!rightCorner.frame.insetBy(dx: -8, dy: -8).contains(leftFinger))

            for offset in [CGFloat(10), CGFloat(19)] {
                let nearDeadband = CGPoint(x: landscapePanel.midX + offset, y: 180)
                let stickyCorner = DrawingLoupeLayout.singlePaneLoupeFrame(
                    panelFrame: landscapePanel,
                    fingerPointInPanel: nearDeadband,
                    topSafeInset: safeInset,
                    previousCorner: .topRight
                )
                #expect(stickyCorner.corner == .topRight)
                #expect(!stickyCorner.frame.insetBy(dx: -7, dy: -7).contains(nearDeadband))
            }

            let crossLeft = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: landscapePanel,
                fingerPointInPanel: CGPoint(x: landscapePanel.midX + 21, y: 180),
                topSafeInset: safeInset,
                previousCorner: .topRight
            )
            #expect(crossLeft.corner == .topLeft)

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

            let crossRight = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: landscapePanel,
                fingerPointInPanel: CGPoint(x: landscapePanel.midX - 21, y: 180),
                topSafeInset: safeInset,
                previousCorner: .topLeft
            )
            #expect(crossRight.corner == .topRight)
        }
    }

    @Test("D1.6.1: Landscape single-pane loupe device matrix (SE / iPhone 15 / Pro Max) & portrait/dual invariance")
    func landscapeSinglePaneLoupeDeviceMatrixAndInvariance() {
        let matrix: [(panel: CGRect, expectedSize: CGSize)] = [
            (CGRect(x: 0, y: 0, width: 667, height: 281), CGSize(width: 299, height: 220)),
            (CGRect(x: 0, y: 0, width: 793, height: 287), CGSize(width: 356, height: 223)),
            (CGRect(x: 0, y: 0, width: 873, height: 324), CGSize(width: 380, height: 252)),
        ]
        for entry in matrix {
            let panel = entry.panel
            let leftFinger = CGPoint(x: 110, y: 140)
            let rightLoupe = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: leftFinger,
                topSafeInset: 24,
                previousCorner: nil
            )
            #expect(rightLoupe.corner == .topRight)
            #expect(rightLoupe.frame.size == entry.expectedSize)
            #expect(rightLoupe.frame.height >= 220)
            #expect(panel.contains(rightLoupe.frame))
            #expect(!rightLoupe.frame.insetBy(dx: -8, dy: -8).contains(leftFinger))

            let deadbandRight = CGPoint(x: panel.midX + 19, y: 140)
            let stickyRight = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: deadbandRight,
                topSafeInset: 24,
                previousCorner: .topRight
            )
            #expect(stickyRight.corner == .topRight)
            #expect(!stickyRight.frame.contains(deadbandRight))

            let deadbandLeft = CGPoint(x: panel.midX - 19, y: 140)
            let stickyLeft = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: deadbandLeft,
                topSafeInset: 24,
                previousCorner: .topLeft
            )
            #expect(stickyLeft.corner == .topLeft)
            #expect(!stickyLeft.frame.contains(deadbandLeft))
        }

        // Portrait single-pane loupe size remains 100% unchanged
        let portrait = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: CGRect(x: 0, y: 0, width: 390, height: 600),
            fingerPointInPanel: CGPoint(x: 90, y: 300),
            topSafeInset: 24,
            previousCorner: nil
        )
        #expect(portrait.frame.size == CGSize(width: 179, height: 180))

        // Dual-pane opposite-side loupe fills the full opposite panel (6pt inset) while single-pane remains untouched.
        let upper = CGRect(x: 0, y: 0, width: 400, height: 280)
        let lower = CGRect(x: 404, y: 0, width: 400, height: 280)
        let dualLoupe = DrawingLoupeLayout.loupeFrame(
            sourcePanel: .upper,
            upperFrame: upper,
            lowerFrame: lower,
            dualAxis: .horizontal
        )
        #expect(lower.contains(dualLoupe))
        #expect(dualLoupe == lower.insetBy(dx: DrawingLoupeLayout.horizontalInset, dy: DrawingLoupeLayout.horizontalInset))
    }

    @Test("D2a iPad portrait single-pane loupe fills full chart width x 1/3 height with vertical auto-dodge & hysteresis")
    func padPortraitSinglePaneFullWidthOneThirdHeightLoupe() {
        for panel in [
            CGRect(x: 0, y: 0, width: 744, height: 970),
            CGRect(x: 0, y: 36, width: 834, height: 1050),
        ] {
            let expectedWidth = panel.width - DrawingLoupeLayout.horizontalInset * 2
            let expectedHeight = floor(panel.height / 3.0)
            let midY = panel.height * 0.5

            // Finger in upper half -> bottomFullWidth
            let upperFinger = CGPoint(x: 320, y: 180)
            let bottomDock = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: upperFinger,
                topSafeInset: 24,
                previousCorner: nil,
                deviceFamily: .padOrDesktop
            )
            #expect(bottomDock.corner == .bottomFullWidth)
            #expect(bottomDock.frame.width == expectedWidth)
            #expect(bottomDock.frame.height == expectedHeight)
            #expect(bottomDock.frame.maxY == panel.maxY - DrawingLoupeLayout.bottomInset)
            #expect(panel.contains(bottomDock.frame))

            // Vertical 20pt deadband hysteresis around midY
            let stayBottom = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: CGPoint(x: 320, y: midY + 19),
                topSafeInset: 24,
                previousCorner: .bottomFullWidth,
                deviceFamily: .padOrDesktop
            )
            #expect(stayBottom.corner == .bottomFullWidth)

            let flipTop = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: CGPoint(x: 320, y: midY + 21),
                topSafeInset: 24,
                previousCorner: .bottomFullWidth,
                deviceFamily: .padOrDesktop
            )
            #expect(flipTop.corner == .topFullWidth)
            #expect(flipTop.frame.width == expectedWidth)
            #expect(flipTop.frame.height == expectedHeight)
            #expect(flipTop.frame.minY >= panel.minY + 28)

            let stayTop = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: CGPoint(x: 320, y: midY - 19),
                topSafeInset: 24,
                previousCorner: .topFullWidth,
                deviceFamily: .padOrDesktop
            )
            #expect(stayTop.corner == .topFullWidth)

            let flipBottom = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: CGPoint(x: 320, y: midY - 21),
                topSafeInset: 24,
                previousCorner: .topFullWidth,
                deviceFamily: .padOrDesktop
            )
            #expect(flipBottom.corner == .bottomFullWidth)

            // Degenerate bounds fail-closed
            let degenerate = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: CGRect(x: 0, y: 0, width: 10, height: 10),
                fingerPointInPanel: CGPoint(x: 5, y: 5),
                topSafeInset: 24,
                previousCorner: nil,
                deviceFamily: .padOrDesktop
            )
            #expect(degenerate.frame == .zero)
            #expect(degenerate.corner == .topFullWidth)
        }
    }

    @Test("D2a iPad landscape single-pane loupe fills 1/3 horizontal width x full chart height with 20pt hysteresis")
    func padLandscapeSinglePaneOneThirdWidthFullHeightLoupe() {
        for panel in [
            CGRect(x: 0, y: 36, width: 1133, height: 650),
            CGRect(x: 0, y: 36, width: 1112, height: 730),
            CGRect(x: 0, y: 36, width: 1366, height: 920),
        ] {
            let expectedWidth = floor(panel.width / 3.0)
            let expectedHeight = panel.height - DrawingLoupeLayout.horizontalInset * 2
            let midX = panel.width * 0.5

            let leftFinger = CGPoint(x: 200, y: 300)
            let rightDock = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: leftFinger,
                topSafeInset: 30,
                previousCorner: nil,
                deviceFamily: .padOrDesktop
            )
            #expect(rightDock.corner == .topRight)
            #expect(rightDock.frame.width == expectedWidth)
            #expect(rightDock.frame.height == expectedHeight)
            #expect(rightDock.frame.minY == panel.minY + DrawingLoupeLayout.horizontalInset)
            #expect(rightDock.frame.maxX == panel.maxX - DrawingLoupeLayout.horizontalInset)
            #expect(panel.contains(rightDock.frame))
            #expect(!rightDock.frame.insetBy(dx: -8, dy: -8).contains(leftFinger))

            let stayRight = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: CGPoint(x: midX + 19, y: 300),
                topSafeInset: 30,
                previousCorner: .topRight,
                deviceFamily: .padOrDesktop
            )
            #expect(stayRight.corner == .topRight)

            let flipLeft = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: CGPoint(x: midX + 21, y: 300),
                topSafeInset: 30,
                previousCorner: .topRight,
                deviceFamily: .padOrDesktop
            )
            #expect(flipLeft.corner == .topLeft)
            #expect(flipLeft.frame.width == expectedWidth)
            #expect(flipLeft.frame.height == expectedHeight)
            #expect(flipLeft.frame.minX == panel.minX + DrawingLoupeLayout.horizontalInset)

            let rightFinger = CGPoint(x: panel.width - 180, y: 300)
            let leftDock = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: panel,
                fingerPointInPanel: rightFinger,
                topSafeInset: 30,
                previousCorner: .topLeft,
                deviceFamily: .padOrDesktop
            )
            #expect(leftDock.corner == .topLeft)
            #expect(!leftDock.frame.insetBy(dx: -8, dy: -8).contains(rightFinger))

            let degenerate = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: CGRect(x: 0, y: 0, width: 20, height: 10),
                fingerPointInPanel: CGPoint(x: 10, y: 5),
                topSafeInset: 24,
                previousCorner: nil,
                deviceFamily: .padOrDesktop
            )
            #expect(degenerate.frame == .zero)
            #expect(degenerate.corner == .topLeft)
        }
    }
}
