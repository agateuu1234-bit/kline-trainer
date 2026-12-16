import CoreGraphics
import Testing
@testable import KlineTrainerContracts
#if canImport(UIKit)
import UIKit
#endif

@Suite("WP-A6 Multi-Grid Drawing Snap Loupe Geometry & Host View")
struct DrawingLoupeMultiGridTests {

    private let landscapeBounds = CGRect(x: 0, y: 0, width: 1200, height: 810)
    private let portraitBounds = CGRect(x: 0, y: 0, width: 810, height: 1080)
    private let inset = DrawingLoupeLayout.horizontalInset

    @Test("Landscape 1-column templates (.grid1x1, .grid2x1) occupy ~1/3 screen width and full height")
    func landscapeOneColumn() throws {
        for template in [MultiGridTemplate.grid1x1, .grid2x1] {
            for panel in template.panelIds {
                let leftFinger = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: landscapeBounds,
                    containerOrientation: .landscape,
                    handedness: .rightHanded,
                    fingerPointInPanel: CGPoint(x: 200, y: 200)
                ))
                // Finger on left pushes loupe to right band (~1/3 width, full height minus inset*2)
                #expect(leftFinger.width <= floor(landscapeBounds.width / 3.0))
                #expect(leftFinger.height == landscapeBounds.height - inset * 2)
                #expect(leftFinger.minX > landscapeBounds.midX)

                let rightFinger = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: landscapeBounds,
                    containerOrientation: .landscape,
                    handedness: .leftHanded,
                    fingerPointInPanel: CGPoint(x: 1000, y: 200)
                ))
                #expect(rightFinger.width <= floor(landscapeBounds.width / 3.0))
                #expect(rightFinger.height == landscapeBounds.height - inset * 2)
                #expect(rightFinger.maxX < landscapeBounds.midX)
            }
        }
    }

    @Test("Landscape 2-column templates (.grid1x2, .grid2x2, .grid3x2) place loupe on opposite half width and full height")
    func landscapeTwoColumns() throws {
        let halfWidth = landscapeBounds.width * 0.5
        let expectedWidth = halfWidth - inset * 2
        let expectedHeight = landscapeBounds.height - inset * 2

        for template in [MultiGridTemplate.grid1x2, .grid2x2, .grid3x2] {
            for (idx, panel) in template.panelIds.enumerated() {
                let col = idx % 2
                for handedness in LandscapeHandedness.allCases {
                    let rect = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                        template: template,
                        sourcePanel: panel,
                        containerBounds: landscapeBounds,
                        containerOrientation: .landscape,
                        handedness: handedness
                    ))
                    #expect(abs(rect.width - expectedWidth) < 0.01)
                    #expect(abs(rect.height - expectedHeight) < 0.01)
                    if col == 0 {
                        // Drawn in left column -> displayed on right half
                        #expect(abs(rect.minX - (halfWidth + inset)) < 0.01)
                    } else {
                        // Drawn in right column -> displayed on left half
                        #expect(abs(rect.minX - inset) < 0.01)
                    }
                }
            }
        }
    }

    @Test("Landscape 3-column templates (.grid2x3, .grid3x3) avoid edges to center and center column tracks handedness")
    func landscapeThreeColumns() throws {
        let colWidth = landscapeBounds.width / 3.0
        let expectedWidth = colWidth - inset * 2
        let expectedHeight = landscapeBounds.height - inset * 2

        for template in [MultiGridTemplate.grid2x3, .grid3x3] {
            for (idx, panel) in template.panelIds.enumerated() {
                let col = idx % 3
                let rightHandedRect = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: landscapeBounds,
                    containerOrientation: .landscape,
                    handedness: .rightHanded
                ))
                let leftHandedRect = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: landscapeBounds,
                    containerOrientation: .landscape,
                    handedness: .leftHanded
                ))
                #expect(abs(rightHandedRect.width - expectedWidth) < 0.01)
                #expect(abs(rightHandedRect.height - expectedHeight) < 0.01)
                #expect(abs(leftHandedRect.width - expectedWidth) < 0.01)
                #expect(abs(leftHandedRect.height - expectedHeight) < 0.01)

                switch col {
                case 0, 2:
                    // Leftmost or rightmost column -> center column (column 1), regardless of handedness
                    let expectedMinX = colWidth + inset
                    #expect(abs(rightHandedRect.minX - expectedMinX) < 0.01)
                    #expect(abs(leftHandedRect.minX - expectedMinX) < 0.01)
                case 1:
                    // Center column -> rightHanded puts loupe in leftmost col (0); leftHanded puts loupe in rightmost col (2)
                    #expect(abs(rightHandedRect.minX - inset) < 0.01)
                    #expect(abs(leftHandedRect.minX - (colWidth * 2 + inset)) < 0.01)
                default:
                    Issue.record("Unexpected column \(col)")
                }
            }
        }
    }

    @Test("Portrait 1-row templates (.grid1x1, .grid1x2) occupy ~1/3 screen height and full width regardless of handedness")
    func portraitOneRow() throws {
        let expectedWidth = portraitBounds.width - inset * 2
        let expectedHeight = floor(portraitBounds.height / 3.0)

        for template in [MultiGridTemplate.grid1x1, .grid1x2] {
            for panel in template.panelIds {
                let rRight = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: portraitBounds,
                    containerOrientation: .portrait,
                    handedness: .rightHanded,
                    fingerPointInPanel: CGPoint(x: 200, y: 120),
                    topSafeInset: 24
                ))
                let rLeft = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: portraitBounds,
                    containerOrientation: .portrait,
                    handedness: .leftHanded,
                    fingerPointInPanel: CGPoint(x: 200, y: 120),
                    topSafeInset: 24
                ))
                #expect(rRight == rLeft)
                #expect(rRight.width == expectedWidth)
                #expect(rRight.height == expectedHeight)
                #expect(rRight.maxY == portraitBounds.maxY - DrawingLoupeLayout.bottomInset)

                let lowerFinger = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: portraitBounds,
                    containerOrientation: .portrait,
                    handedness: .leftHanded,
                    fingerPointInPanel: CGPoint(x: 200, y: 900),
                    topSafeInset: 24
                ))
                #expect(lowerFinger.minY == 28)
            }
        }
    }

    @Test("Portrait 2-row templates (.grid2x1, .grid2x2, .grid2x3) occupy opposite 1/2 screen height and full width, ignoring handedness")
    func portraitTwoRows() throws {
        let halfHeight = portraitBounds.height * 0.5
        let expectedWidth = portraitBounds.width - inset * 2
        let expectedHeight = halfHeight - inset * 2

        for template in [MultiGridTemplate.grid2x1, .grid2x2, .grid2x3] {
            for (idx, panel) in template.panelIds.enumerated() {
                let row = idx / template.columns
                let rRight = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: portraitBounds,
                    containerOrientation: .portrait,
                    handedness: .rightHanded
                ))
                let rLeft = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: portraitBounds,
                    containerOrientation: .portrait,
                    handedness: .leftHanded
                ))
                #expect(rRight == rLeft)
                #expect(abs(rRight.width - expectedWidth) < 0.01)
                #expect(abs(rRight.height - expectedHeight) < 0.01)
                if row == 0 {
                    #expect(abs(rRight.minY - (halfHeight + inset)) < 0.01)
                } else {
                    #expect(abs(rRight.minY - inset) < 0.01)
                }
            }
        }
    }

    @Test("Portrait 3-row templates (.grid3x2, .grid3x3) follow bottom->middle, middle->top, top->middle and ignore handedness")
    func portraitThreeRows() throws {
        let rowHeight = portraitBounds.height / 3.0
        let expectedWidth = portraitBounds.width - inset * 2
        let expectedHeight = rowHeight - inset * 2

        for template in [MultiGridTemplate.grid3x2, .grid3x3] {
            for (idx, panel) in template.panelIds.enumerated() {
                let row = idx / template.columns
                let rRight = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: portraitBounds,
                    containerOrientation: .portrait,
                    handedness: .rightHanded
                ))
                let rLeft = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
                    template: template,
                    sourcePanel: panel,
                    containerBounds: portraitBounds,
                    containerOrientation: .portrait,
                    handedness: .leftHanded
                ))
                #expect(rRight == rLeft)
                #expect(abs(rRight.width - expectedWidth) < 0.01)
                #expect(abs(rRight.height - expectedHeight) < 0.01)

                let expectedTargetRow: Int
                switch row {
                case 2: expectedTargetRow = 1
                case 1: expectedTargetRow = 0
                default: expectedTargetRow = 1
                }
                let expectedMinY = CGFloat(expectedTargetRow) * rowHeight + inset
                #expect(abs(rRight.minY - expectedMinY) < 0.01)
            }
        }
    }

    @Test("Fail-closed on invalid bounds, excessive horizontal insets, or sourcePanel outside template")
    func failClosedOnInvalidInputs() {
        #expect(DrawingLoupeLayout.multiGridLoupeFrame(
            template: .grid3x3,
            sourcePanel: .cell4,
            containerBounds: .zero
        ) == nil)
        #expect(DrawingLoupeLayout.multiGridLoupeFrame(
            template: .grid3x3,
            sourcePanel: .cell4,
            containerBounds: CGRect(x: 0, y: 0, width: CGFloat.nan, height: 800)
        ) == nil)
        #expect(DrawingLoupeLayout.multiGridLoupeFrame(
            template: .grid2x2,
            sourcePanel: .cell8,
            containerBounds: landscapeBounds
        ) == nil)
        #expect(DrawingLoupeLayout.multiGridLoupeFrame(
            template: .grid3x3,
            sourcePanel: .cell4,
            containerBounds: CGRect(x: 0, y: 0, width: 100, height: 600),
            horizontalLeadingInset: 60,
            horizontalTrailingInset: 60
        ) == nil)
    }

    @Test("Square container bounds resolve to portrait row-based loupe placement rather than landscape columns")
    func squareContainerResolvesToPortraitRowBasedPlacement() throws {
        let squareBounds = CGRect(x: 0, y: 0, width: 800, height: 800)
        let rect = try #require(DrawingLoupeLayout.multiGridLoupeFrame(
            template: .grid3x3,
            sourcePanel: .cell6,
            containerBounds: squareBounds,
            containerOrientation: nil,
            handedness: .rightHanded,
            topSafeInset: 24
        ))
        let rowHeight = squareBounds.height / 3.0
        #expect(abs(rect.width - (squareBounds.width - inset * 2)) < 0.01)
        #expect(abs(rect.minY - (rowHeight + inset)) < 0.01)
        #expect(abs(rect.height - (rowHeight - inset * 2)) < 0.01)
    }

    #if canImport(UIKit)
    @MainActor
    @Test("DrawingLoupeHostView.Coordinator resolves both .multiGrid and zoomed .single(.cell4) frames cleanly")
    func loupeHostViewCoordinatorResolvesMultiGridAndZoomedCell() throws {
        let viewport = ChartViewport(
            startIndex: 0,
            visibleCount: 40,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 6, gap: 4),
            priceRange: PriceRange(min: 90, max: 110),
            mainChartFrame: CGRect(x: 0, y: 20, width: 380, height: 220)
        )
        let candles: [KLineCandle] = (0..<40).map { i in
            KLineCandle(
                period: .m60,
                datetime: 1_700_000_000 + Int64(i * 3600),
                open: 100,
                high: 103,
                low: 97,
                close: 101,
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: i,
                endGlobalIndex: i
            )
        }
        let stateCell4 = DrawingLoupeState(
            sourcePanel: .cell4,
            scheme: .dark,
            magnification: 2.0,
            sourceViewport: viewport,
            visibleCandles: candles[0..<40],
            drawings: [],
            draggingDrawingID: nil,
            draggingNodeIndex: nil,
            focalCandleIndex: 10,
            focalPrice: 100,
            snapMatch: nil,
            showCycleVerticalGuide: false,
            displayScale: 2,
            focalPointInPanel: CGPoint(x: 150, y: 120)
        )

        let container = DrawingLoupeContainerView(frame: landscapeBounds)
        let multiHost = DrawingLoupeHostView(
            session: DrawingSession(),
            upperFrame: nil,
            lowerFrame: nil,
            paneMode: .multiGrid(.grid3x3),
            deviceFamily: .padOrDesktop,
            handedness: .leftHanded
        )
        let multiCoordinator = multiHost.makeCoordinator()
        let multiRect = try #require(multiCoordinator.resolvedLoupeFrame(for: stateCell4, in: container))
        let colWidth = landscapeBounds.width / 3.0
        #expect(abs(multiRect.minX - (colWidth * 2 + inset)) < 0.01)

        // Portrait container bounds resolve via portrait row-based rule directly from container.bounds (ignoring handedness)
        let portraitContainer = DrawingLoupeContainerView(frame: CGRect(x: 0, y: 0, width: 760, height: 820))
        let portraitRect = try #require(multiCoordinator.resolvedLoupeFrame(for: stateCell4, in: portraitContainer))
        #expect(abs(portraitRect.width - (760 - inset * 2)) < 0.01)
        #expect(abs(portraitRect.minY - inset) < 0.01)
        #expect(abs(portraitRect.height - (820.0 / 3.0 - inset * 2)) < 0.01)

        // Temporarily zoomed `.single(.cell4)` resolves using zoomedPanelFrame
        let zoomedFrame = CGRect(x: 0, y: 40, width: landscapeBounds.width, height: landscapeBounds.height - 40)
        let zoomedHost = DrawingLoupeHostView(
            session: DrawingSession(),
            upperFrame: nil,
            lowerFrame: nil,
            paneMode: .single(.cell4),
            deviceFamily: .padOrDesktop,
            singlePanePeriodBarHeight: 40,
            zoomedPanelFrame: zoomedFrame
        )
        let zoomedCoordinator = zoomedHost.makeCoordinator()
        let zoomedRect = try #require(zoomedCoordinator.resolvedLoupeFrame(for: stateCell4, in: container))
        #expect(zoomedRect.minY >= 40)
        #expect(zoomedRect.width > 0 && zoomedRect.height > 0)
    }
    #endif
}
