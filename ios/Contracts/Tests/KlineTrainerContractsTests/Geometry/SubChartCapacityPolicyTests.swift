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

    @Test("Large tablet/desktop scales 0~4 sub-charts dynamically by live panel height")
    func largeScreenDynamicHeightCapacity() {
        let heightExpectations: [(CGFloat?, Int)] = [
            (nil, 4), (420, 4), (300, 4), (299, 3), (230, 3),
            (229, 2), (160, 2), (159, 1), (110, 1), (109, 0), (0, 0)
        ]
        for pane in [PaneDisplayMode.single(.upper), .single(.lower), .dual] {
            for orient in [SubChartCapacityPolicy.ScreenOrientation.portrait, .landscape] {
                for (height, expected) in heightExpectations {
                    #expect(
                        SubChartCapacityPolicy.maxVisibleSubCharts(
                            paneMode: pane,
                            orientation: orient,
                            formFactor: .largeTabletOrDesktop,
                            panelHeight: height
                        ) == expected
                    )
                }
            }
        }
        // iPhone remains unchanged even when panelHeight is tall
        #expect(
            SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .portrait,
                formFactor: .compactPhone,
                panelHeight: 420
            ) == 2
        )
        #expect(
            SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .single(.upper),
                orientation: .landscape,
                formFactor: .compactPhone,
                panelHeight: 100
            ) == 4
        )
    }

    @Test("Orientation and form factor helpers classify bounds and size classes cleanly")
    func helperClassifiers() {
        #expect(SubChartCapacityPolicy.orientation(boundsSize: CGSize(width: 390, height: 844)) == .portrait)
        #expect(SubChartCapacityPolicy.orientation(boundsSize: CGSize(width: 844, height: 390)) == .landscape)
        #expect(SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight: false) == .compactPhone)
        #expect(SubChartCapacityPolicy.formFactor(isRegularWidthAndHeight: true) == .largeTabletOrDesktop)
    }
}

#if canImport(UIKit)
import UIKit

@Suite("SubChartCapacityPolicy iPad UIKit Render & Interaction")
@MainActor
struct SubChartCapacityPolicyUIKitTests {

    private func makeFourSubSlotConfig() -> ChartIndicatorConfig {
        var config = ChartIndicatorConfig.default
        config.main.setMainEnabled(.ma, true)
        config.main.setMainEnabled(.boll, true)
        config.main.mainOrder = [.ma, .boll] + MainIndicatorType.allCases.filter { $0 != .ma && $0 != .boll }
        config.subChartSlots = [
            SubChartSlotConfig(items: [.vol, .macd]),
            SubChartSlotConfig(items: [.macd, .rsi]),
            SubChartSlotConfig(items: [.rsi, .kdj]),
            SubChartSlotConfig(items: [.kdj, .wr])
        ]
        return config
    }

    @Test("iPad panel renders 0..4 sub-charts by height, supports crosshair and indicator cycling, and keeps bounce bounds valid")
    func tabletPanelHeightSubChartsCrosshairCyclingAndBounce() throws {
        let engine = TrainingEngine.preview()
        engine.chartIndicatorConfig = makeFourSubSlotConfig()
        let panelBounds = CGRect(x: 0, y: 0, width: 510, height: 680)
        let view = KLineView(frame: panelBounds)
        let coord = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        coord.attach(to: view)
        coord.sync(
            panel: .upper,
            engine: engine,
            view: view,
            onTogglePane: {},
            onActivatePanel: nil
        )

        try withExtendedLifetime(engine) {
            let maxFour = SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .landscape,
                formFactor: .largeTabletOrDesktop,
                panelHeight: panelBounds.height
            )
            #expect(maxFour == 4)

            let fullState = RenderStateBuilder.make(
                engine: engine,
                panel: .upper,
                bounds: panelBounds,
                maxVisibleSubCharts: maxFour
            )
            #expect(fullState.subCharts.count == 4)

            let zeroCap = SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .landscape,
                formFactor: .largeTabletOrDesktop,
                panelHeight: 100
            )
            #expect(zeroCap == 0)
            let compactSplitState = RenderStateBuilder.make(
                engine: engine,
                panel: .upper,
                bounds: CGRect(x: 0, y: 0, width: 320, height: 100),
                maxVisibleSubCharts: zeroCap
            )
            #expect(compactSplitState.subCharts.isEmpty)

            try verifyCrosshairCyclingAndBounce(
                engine: engine,
                view: view,
                coord: coord,
                panelBounds: panelBounds,
                fullState: fullState
            )
        }
    }

    private func verifyCrosshairCyclingAndBounce(
        engine: TrainingEngine,
        view: KLineView,
        coord: ChartContainerView.Coordinator,
        panelBounds: CGRect,
        fullState: KLineRenderState
    ) throws {
        // Apply 4-sub-chart state onto live KLineView + verify crosshair in sub-chart 4 & indicator cycling.
        view.renderState = fullState
        coord.rebuildRenderState(bounds: panelBounds)
        let lastSub = try #require(fullState.subCharts.last)
        let crosshairPoint = CGPoint(x: lastSub.plotFrame.midX, y: lastSub.plotFrame.midY)
        let mapper = CoordinateMapper(viewport: fullState.viewport, displayScale: 2.0)
        let resolved = try #require(CrosshairLayout.resolve(
            at: crosshairPoint,
            mapper: mapper,
            candles: fullState.visibleCandles,
            frames: fullState.frames,
            subCharts: fullState.subCharts
        ))
        if case .subChart(let slotIndex, let type, _, _) = resolved.hoverZone {
            #expect(slotIndex == 3)
            #expect(type == .kdj)
        } else {
            Issue.record("Expected 4th sub-chart hoverZone, got \(resolved.hoverZone)")
        }

        // Cycle main indicator through coordinated arbiter tap.
        let initialMain = engine.indicatorCycleState.mainMode
        let mainTap = CGPoint(x: view.renderState.viewport.mainChartFrame.midX, y: view.renderState.viewport.mainChartFrame.midY)
        coord.arbiterForTesting.handleTapForTesting(at: mainTap)
        #expect(engine.indicatorCycleState.mainMode != initialMain)

        // Bilateral horizontal bounce model converges back inside bounds cleanly.
        var leftBounce = EdgeBounceModel(initialVelocity: 0, offset: 120, minOffset: -400, maxOffset: 0)
        var rightBounce = EdgeBounceModel(initialVelocity: 0, offset: -520, minOffset: -400, maxOffset: 0)
        for _ in 0..<240 {
            _ = leftBounce.advance(dt: 1.0 / 60.0)
            _ = rightBounce.advance(dt: 1.0 / 60.0)
        }
        #expect(leftBounce.debugOffset <= 0.5 && leftBounce.debugOffset >= -0.5)
        #expect(rightBounce.debugOffset >= -400.5 && rightBounce.debugOffset <= -399.5)
    }
}
#endif
