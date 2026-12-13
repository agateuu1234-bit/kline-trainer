import CoreGraphics
import Testing
@testable import KlineTrainerContracts

struct DrawingLoupeSinglePaneTests {

    private let panelFrame = CGRect(x: 0, y: 0, width: 390, height: 600)

    @Test("Portrait single-pane loupe fills full chart width x 1/3 height with vertical auto-dodge and 20pt hysteresis")
    func cornerAvoidanceAndHysteresis() {
        let expectedWidth = panelFrame.width - DrawingLoupeLayout.horizontalInset * 2 // 378
        let expectedHeight = floor(panelFrame.height / 3.0) // 200
        let midY = panelFrame.height * 0.5 // 300

        // Finger in upper half -> bottomFullWidth
        let upperFinger = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: 100, y: 120),
            topSafeInset: 24,
            previousCorner: nil
        )
        #expect(upperFinger.corner == .bottomFullWidth)
        #expect(upperFinger.frame.width == expectedWidth)
        #expect(upperFinger.frame.height == expectedHeight)
        #expect(upperFinger.frame.minX == panelFrame.minX + DrawingLoupeLayout.horizontalInset)
        #expect(upperFinger.frame.maxY == panelFrame.maxY - DrawingLoupeLayout.bottomInset)

        // Finger in lower half -> topFullWidth
        let lowerFinger = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: 280, y: 480),
            topSafeInset: 24,
            previousCorner: nil
        )
        #expect(lowerFinger.corner == .topFullWidth)
        #expect(lowerFinger.frame.width == expectedWidth)
        #expect(lowerFinger.frame.height == expectedHeight)
        #expect(lowerFinger.frame.minX == panelFrame.minX + DrawingLoupeLayout.horizontalInset)
        #expect(lowerFinger.frame.minY == 28)

        // Deadband hysteresis when previousCorner == .bottomFullWidth (stays until y > midY + 20)
        let stayBottom = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: 195, y: midY + 19),
            topSafeInset: 24,
            previousCorner: .bottomFullWidth
        )
        #expect(stayBottom.corner == .bottomFullWidth)

        let flipToTop = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: 195, y: midY + 21),
            topSafeInset: 24,
            previousCorner: .bottomFullWidth
        )
        #expect(flipToTop.corner == .topFullWidth)

        // Deadband hysteresis when previousCorner == .topFullWidth (stays until y < midY - 20)
        let stayTop = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: 195, y: midY - 19),
            topSafeInset: 24,
            previousCorner: .topFullWidth
        )
        #expect(stayTop.corner == .topFullWidth)

        let flipToBottom = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: CGPoint(x: 195, y: midY - 21),
            topSafeInset: 24,
            previousCorner: .topFullWidth
        )
        #expect(flipToBottom.corner == .bottomFullWidth)
    }

    @Test("Single-pane loupe stays below fused topSafeInset and handles nil or degenerate bounds fail-closed")
    func safeVerticalPlacementAndFailClosedBounds() {
        let res = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelFrame,
            fingerPointInPanel: nil,
            topSafeInset: 40,
            previousCorner: nil
        )
        #expect(res.corner == .topFullWidth)
        #expect(res.frame.minY == 44)
        #expect(res.frame.width == 378)
        #expect(res.frame.height == 200)
        #expect(res.frame.maxY <= panelFrame.maxY - DrawingLoupeLayout.bottomInset)

        let invalidOrPortraitDegenerate: [(rect: CGRect, topInset: CGFloat)] = [
            (.zero, 24),
            (.null, 24),
            (CGRect(x: CGFloat.nan, y: 0, width: 390, height: 600), 24),
            (CGRect(x: 0, y: CGFloat.nan, width: 390, height: 600), 24),
            (CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 600), 24),
            (CGRect(x: 0, y: 0, width: 390, height: CGFloat.infinity), 24),
            (CGRect(x: 0, y: 0, width: -390, height: 600), 24),
            (CGRect(x: 0, y: 0, width: 793, height: -287), 24),
            (CGRect(x: 0, y: 0, width: 10, height: 10), 24),
            (CGRect(x: 0, y: 0, width: 12, height: 600), 24),
            (CGRect(x: 0, y: 0, width: 30, height: 31), 24),
            (CGRect(x: 0, y: 0, width: 390, height: 600), 1000),
            (CGRect(x: 0, y: CGFloat.greatestFiniteMagnitude, width: 390, height: CGFloat.greatestFiniteMagnitude), 24),
        ]
        for family in [AppDeviceFamily.phone, AppDeviceFamily.padOrDesktop] {
            for entry in invalidOrPortraitDegenerate {
                let res = DrawingLoupeLayout.singlePaneLoupeFrame(
                    panelFrame: entry.rect,
                    fingerPointInPanel: CGPoint(x: 5, y: 5),
                    topSafeInset: entry.topInset,
                    previousCorner: .bottomFullWidth,
                    deviceFamily: family
                )
                #expect(res.frame == .zero)
                #expect(res.corner == .topFullWidth)
            }

            for badLandscape in [
                CGRect(x: 0, y: 0, width: 20, height: 10),
                CGRect(x: 0, y: 0, width: 200, height: 12),
                CGRect(x: CGFloat.greatestFiniteMagnitude, y: 0, width: CGFloat.greatestFiniteMagnitude, height: 600),
            ] {
                let res = DrawingLoupeLayout.singlePaneLoupeFrame(
                    panelFrame: badLandscape,
                    fingerPointInPanel: CGPoint(x: 10, y: 5),
                    topSafeInset: 24,
                    previousCorner: .topRight,
                    deviceFamily: family
                )
                #expect(res.frame == .zero)
                #expect(res.corner == .topLeft)
            }
        }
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
        ) // height = 570
        let legendBandHeight: CGFloat = 40
        let topLoupe = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelBelowBar,
            fingerPointInPanel: CGPoint(x: 90, y: 420),
            topSafeInset: legendBandHeight,
            previousCorner: nil
        )
        #expect(topLoupe.corner == .topFullWidth)
        #expect(topLoupe.frame.width == 378)
        #expect(topLoupe.frame.height == 190)
        #expect(topLoupe.frame.minY == panelBelowBar.minY + legendBandHeight + 4)
        #expect(topLoupe.frame.maxY <= panelBelowBar.maxY - DrawingLoupeLayout.bottomInset)

        let bottomLoupe = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: panelBelowBar,
            fingerPointInPanel: CGPoint(x: 90, y: 120),
            topSafeInset: legendBandHeight,
            previousCorner: nil
        )
        #expect(bottomLoupe.corner == .bottomFullWidth)
        #expect(bottomLoupe.frame.width == 378)
        #expect(bottomLoupe.frame.height == 190)
        #expect(bottomLoupe.frame.maxY == panelBelowBar.maxY - DrawingLoupeLayout.bottomInset)
    }

    @Test("Landscape single-pane loupe fills 1/3 width x full chart height while preserving 20pt hysteresis")
    func landscapeSinglePaneLoupeBoundsAndHysteresis() {
        for landscapePanel in [
            CGRect(x: 0, y: 25, width: 734, height: 285),
            CGRect(x: 0, y: 25, width: 549, height: 270),
            CGRect(x: 59, y: 24, width: 793, height: 287),
        ] {
            let safeInset: CGFloat = 22
            let expectedWidth = floor(landscapePanel.width / 3.0)
            let expectedHeight = landscapePanel.height - DrawingLoupeLayout.horizontalInset * 2
            let localMidX = landscapePanel.width * 0.5
            let leftFinger = CGPoint(x: 120, y: 180)
            let leftFingerInGlobal = CGPoint(
                x: landscapePanel.minX + leftFinger.x,
                y: landscapePanel.minY + leftFinger.y
            )
            let rightCorner = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: landscapePanel,
                fingerPointInPanel: leftFinger,
                topSafeInset: safeInset,
                previousCorner: nil
            )
            #expect(rightCorner.corner == .topRight)
            #expect(rightCorner.frame.width == expectedWidth)
            #expect(rightCorner.frame.height == expectedHeight)
            #expect(rightCorner.frame.minY == landscapePanel.minY + DrawingLoupeLayout.horizontalInset)
            #expect(rightCorner.frame.maxX == landscapePanel.maxX - DrawingLoupeLayout.horizontalInset)
            #expect(landscapePanel.contains(rightCorner.frame))
            #expect(!rightCorner.frame.insetBy(dx: -8, dy: -8).contains(leftFingerInGlobal))

            for offset in [CGFloat(10), CGFloat(19)] {
                let nearDeadband = CGPoint(x: localMidX + offset, y: 180)
                let nearDeadbandGlobal = CGPoint(
                    x: landscapePanel.minX + nearDeadband.x,
                    y: landscapePanel.minY + nearDeadband.y
                )
                let stickyCorner = DrawingLoupeLayout.singlePaneLoupeFrame(
                    panelFrame: landscapePanel,
                    fingerPointInPanel: nearDeadband,
                    topSafeInset: safeInset,
                    previousCorner: .topRight
                )
                #expect(stickyCorner.corner == .topRight)
                #expect(!stickyCorner.frame.insetBy(dx: -7, dy: -7).contains(nearDeadbandGlobal))
            }

            let crossLeft = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: landscapePanel,
                fingerPointInPanel: CGPoint(x: localMidX + 21, y: 180),
                topSafeInset: safeInset,
                previousCorner: .topRight
            )
            #expect(crossLeft.corner == .topLeft)

            let farRightFinger = CGPoint(x: landscapePanel.width - 90, y: 180)
            let farRightGlobal = CGPoint(
                x: landscapePanel.minX + farRightFinger.x,
                y: landscapePanel.minY + farRightFinger.y
            )
            let flippedCorner = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: landscapePanel,
                fingerPointInPanel: farRightFinger,
                topSafeInset: safeInset,
                previousCorner: .topRight
            )
            #expect(flippedCorner.corner == .topLeft)
            #expect(landscapePanel.contains(flippedCorner.frame))
            #expect(!flippedCorner.frame.insetBy(dx: -8, dy: -8).contains(farRightGlobal))

            let crossRight = DrawingLoupeLayout.singlePaneLoupeFrame(
                panelFrame: landscapePanel,
                fingerPointInPanel: CGPoint(x: localMidX - 21, y: 180),
                topSafeInset: safeInset,
                previousCorner: .topLeft
            )
            #expect(crossRight.corner == .topRight)
        }
    }

    @Test("Landscape single-pane loupe device matrix (SE / iPhone 15 / Pro Max) & portrait/dual invariance")
    func landscapeSinglePaneLoupeDeviceMatrixAndInvariance() {
        let matrix: [(panel: CGRect, expectedSize: CGSize)] = [
            (CGRect(x: 0, y: 0, width: 667, height: 281), CGSize(width: 222, height: 269)),
            (CGRect(x: 0, y: 0, width: 793, height: 287), CGSize(width: 264, height: 275)),
            (CGRect(x: 0, y: 0, width: 873, height: 324), CGSize(width: 291, height: 312)),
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
            #expect(rightLoupe.frame.minY == panel.minY + DrawingLoupeLayout.horizontalInset)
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

        // Portrait single-pane loupe uses full width x 1/3 height
        let portrait = DrawingLoupeLayout.singlePaneLoupeFrame(
            panelFrame: CGRect(x: 0, y: 0, width: 390, height: 600),
            fingerPointInPanel: CGPoint(x: 90, y: 300),
            topSafeInset: 24,
            previousCorner: nil
        )
        #expect(portrait.corner == .topFullWidth)
        #expect(portrait.frame.size == CGSize(width: 378, height: 200))

        // Dual-pane opposite-side loupe fills the full opposite panel (6pt inset) while single-pane remains unified.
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

    @Test("iPhone (.phone) and iPad (.padOrDesktop) single-pane loupe geometry are 100% identical across portrait, square, and landscape")
    func phoneAndPadSinglePaneLoupeExactParity() {
        let panels = [
            CGRect(x: 0, y: 30, width: 390, height: 600),
            CGRect(x: 0, y: 30, width: 430, height: 740),
            CGRect(x: 0, y: 0, width: 400, height: 400), // square treated as portrait
            CGRect(x: 0, y: 36, width: 744, height: 970),
            CGRect(x: 59, y: 24, width: 793, height: 287),
            CGRect(x: 0, y: 24, width: 873, height: 324),
            CGRect(x: 0, y: 36, width: 1133, height: 650),
        ]
        let prevCorners: [LoupeCorner?] = [nil, .topLeft, .topRight, .topFullWidth, .bottomFullWidth]
        for panel in panels {
            let fingers: [CGPoint?] = [
                nil,
                CGPoint(x: panel.width * 0.2, y: panel.height * 0.2),
                CGPoint(x: panel.width * 0.8, y: panel.height * 0.8),
                CGPoint(x: panel.width * 0.5 + 15, y: panel.height * 0.5 - 15),
            ]
            for finger in fingers {
                for prev in prevCorners {
                    let phone = DrawingLoupeLayout.singlePaneLoupeFrame(
                        panelFrame: panel,
                        fingerPointInPanel: finger,
                        topSafeInset: 28,
                        previousCorner: prev,
                        deviceFamily: .phone
                    )
                    let pad = DrawingLoupeLayout.singlePaneLoupeFrame(
                        panelFrame: panel,
                        fingerPointInPanel: finger,
                        topSafeInset: 28,
                        previousCorner: prev,
                        deviceFamily: .padOrDesktop
                    )
                    #expect(phone.frame == pad.frame)
                    #expect(phone.corner == pad.corner)
                    if panel.width <= panel.height {
                        #expect(phone.frame.width == panel.width - DrawingLoupeLayout.horizontalInset * 2)
                        #expect(phone.frame.height == floor(panel.height / 3.0))
                    } else {
                        #expect(phone.frame.width == floor(panel.width / 3.0))
                        #expect(phone.frame.height == panel.height - DrawingLoupeLayout.horizontalInset * 2)
                    }
                }
            }
        }
    }

    @Test("resolvedSinglePanelFrame enforces safe bounds, handles 180/90-degree stale frames, and fails closed on degenerate inputs")
    func resolvedSinglePanelFrameGuardsSafeAreaAndStaleFrames() {
        // 1. Valid portrait frame inside container
        let portraitContainer = CGRect(x: 0, y: 0, width: 390, height: 660)
        let portraitPanel = CGRect(x: 0, y: 30, width: 390, height: 630)
        #expect(DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: portraitPanel,
            containerBounds: portraitContainer,
            topBarHeight: 30
        ) == portraitPanel)

        // 2. 180-degree Dynamic Island flip: leading=0, trailing=59 with stale leading=59 panel frame
        let landscapeContainer = CGRect(x: 0, y: 0, width: 844, height: 320)
        let staleLeadingFrame = CGRect(x: 59, y: 24, width: 785, height: 296)
        let flippedRightIsland = DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: staleLeadingFrame,
            containerBounds: landscapeContainer,
            horizontalLeadingInset: 0,
            horizontalTrailingInset: 59,
            topBarHeight: 24
        )
        #expect(flippedRightIsland == CGRect(x: 0, y: 24, width: 785, height: 296))

        // 3. 180-degree flip back: leading=59, trailing=0 with stale trailing=59 frame
        let staleTrailingFrame = CGRect(x: 0, y: 24, width: 785, height: 296)
        let flippedLeftIsland = DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: staleTrailingFrame,
            containerBounds: landscapeContainer,
            horizontalLeadingInset: 59,
            horizontalTrailingInset: 0,
            topBarHeight: 24
        )
        #expect(flippedLeftIsland == CGRect(x: 59, y: 24, width: 785, height: 296))

        // 4. 90-degree rotation to portrait with stale landscape panel frame
        let rotatedPortrait = DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: staleLeadingFrame,
            containerBounds: portraitContainer,
            topBarHeight: 30
        )
        #expect(rotatedPortrait == CGRect(x: 0, y: 30, width: 390, height: 630))

        // 5. Nil panelFrame synthesizes safe panel frame from containerBounds
        let synthesized = DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: nil,
            containerBounds: landscapeContainer,
            horizontalLeadingInset: 59,
            horizontalTrailingInset: 0,
            topBarHeight: 24
        )
        #expect(synthesized == CGRect(x: 59, y: 24, width: 785, height: 296))

        // 6. Zero containerBounds passes valid panelFrame through
        #expect(DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: portraitPanel,
            containerBounds: .zero,
            topBarHeight: 30
        ) == portraitPanel)

        // 7. Degenerate insets / negative sizes fail closed to nil
        #expect(DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: nil,
            containerBounds: landscapeContainer,
            horizontalLeadingInset: 500,
            horizontalTrailingInset: 400,
            topBarHeight: 24
        ) == nil)
        #expect(DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: nil,
            containerBounds: portraitContainer,
            topBarHeight: 700
        ) == nil)
        #expect(DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: CGRect(x: 0, y: 0, width: -390, height: 600),
            containerBounds: .zero
        ) == nil)
        #expect(DrawingLoupeLayout.resolvedSinglePanelFrame(
            panelFrame: nil,
            containerBounds: CGRect(x: 0, y: 0, width: 390, height: -600)
        ) == nil)
    }
}
