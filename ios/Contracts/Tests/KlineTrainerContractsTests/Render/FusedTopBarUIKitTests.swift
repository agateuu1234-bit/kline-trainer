// ios/Contracts/Tests/KlineTrainerContractsTests/Render/FusedTopBarUIKitTests.swift

#if canImport(UIKit)
import CoreGraphics
import Testing
import UIKit
@testable import KlineTrainerContracts

@Suite("FusedTopBar × ChartContainerView UIKit Tests")
@MainActor
struct FusedTopBarUIKitTests {

    private let panelBounds = CGRect(x: 0, y: 0, width: 320, height: 300)

    private func makeOverflowConfig() -> ChartIndicatorConfig {
        var config = ChartIndicatorConfig.default
        for idx in config.main.maLines.indices { config.main.maLines[idx].isEnabled = true }
        for idx in config.main.emaLines.indices { config.main.emaLines[idx].isEnabled = true }
        config.main.kc.isEnabled = true
        return config
    }

    private func makeFusedSetup(
        panel: PanelId = .upper,
        config: ChartIndicatorConfig = .default,
        bridge: ChartDrawingTapBridge? = nil,
        onTogglePane: @escaping () -> Void = {},
        onActivatePanel: @escaping () -> Void = {}
    ) -> (engine: TrainingEngine, view: KLineView, coordinator: ChartContainerView.Coordinator) {
        let engine = TrainingEngine.preview()
        engine.chartIndicatorConfig = config
        let view = KLineView(frame: panelBounds)
        let coord = ChartContainerView(
            panel: panel,
            engine: engine,
            drawingTapBridge: bridge,
            onTogglePane: onTogglePane,
            onActivatePanel: onActivatePanel
        ).makeCoordinator()
        coord.attach(to: view)
        coord.sync(
            panel: panel,
            engine: engine,
            view: view,
            drawingTapBridge: bridge,
            onTogglePane: onTogglePane,
            onActivatePanel: onActivatePanel
        )
        coord.rebuildRenderState(bounds: panelBounds)
        return (engine, view, coord)
    }

    @Test("Top bar tap toggles pane cleanly and consumes drawing tap without dropping anchor")
    func topBarTapTogglesPaneAndSuppressesDrawingAnchor() throws {
        var toggleCount = 0
        var activateCount = 0
        let (engine, view, coord) = makeFusedSetup(
            onTogglePane: { toggleCount += 1 },
            onActivatePanel: { activateCount += 1 }
        )

        #expect(view.showsFusedTopBar == true)
        let legend = try #require(view.renderState.indicatorLegend)
        let topBarPoint = CGPoint(x: legend.topBarRect.midX, y: legend.topBarRect.midY)

        // Non-drawing mode: toggles pane and does NOT fire onActivatePanel.
        coord.arbiterForTesting.handleTapForTesting(at: topBarPoint)
        #expect(toggleCount == 1)
        #expect(activateCount == 0)

        // Drawing mode: still toggles pane and suppresses drawing anchor placement.
        engine.toggleDrawingMode()
        engine.drawingSession.clearAllShields()
        DrawingEditRouter.selectOrToggleTool(.horizontal, engine: engine)
        coord.sync(
            panel: .upper,
            engine: engine,
            view: view,
            onTogglePane: { toggleCount += 1 },
            onActivatePanel: { activateCount += 1 }
        )
        coord.rebuildRenderState(bounds: panelBounds)

        coord.arbiterForTesting.handleTapForTesting(at: topBarPoint)
        #expect(toggleCount == 2)
        #expect(engine.drawings.isEmpty)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)
    }

    @Test("Fused top bar stays single-row on overflow and tapping anywhere on topBarRect toggles pane")
    func fusedTopBarTapTogglesAndStaysSingleRow() throws {
        var toggleCount = 0
        let (engine, view, coord) = makeFusedSetup(
            config: makeOverflowConfig(),
            onTogglePane: { toggleCount += 1 }
        )

        try withExtendedLifetime(engine) {
            let legend = try #require(view.renderState.indicatorLegend)
            #expect(legend.hasMainOverflow)
            #expect(legend.mainRows.count == 1)
            #expect(legend.mainSafeBandHeight == 24)
            #expect(legend.maxHorizontalScrollOffset > 0)

            // Tapping anywhere in topBarRect toggles pane without changing band height.
            coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: legend.mainScrollRect.midX, y: legend.topBarRect.midY))
            #expect(toggleCount == 1)
            #expect(view.renderState.indicatorLegend?.mainSafeBandHeight == 24)

            let togglePoint = CGPoint(x: legend.toggleIconRect.midX, y: legend.toggleIconRect.midY)
            coord.arbiterForTesting.handleTapForTesting(at: togglePoint)
            #expect(toggleCount == 2)
            #expect(view.renderState.indicatorLegend?.mainRows.count == 1)
        }
    }

    @Test("Non-drawing body tap on inactive panel fires onActivatePanel while top bar tap does not")
    func nonDrawingBodyTapFiresActivatePanel() throws {
        var toggleCount = 0
        var activateCount = 0
        let (engine, view, coord) = makeFusedSetup(
            panel: .upper,
            onTogglePane: { toggleCount += 1 },
            onActivatePanel: { activateCount += 1 }
        )
        try withExtendedLifetime(engine) {
            let legend = try #require(view.renderState.indicatorLegend)
            let bodyPoint = CGPoint(x: panelBounds.midX, y: legend.topBarRect.maxY + 40)

            coord.arbiterForTesting.handleTapForTesting(at: bodyPoint)
            #expect(activateCount == 1)
            #expect(toggleCount == 0)
        }
    }

    @Test("Single-pane suppresses forwardLowerPanelTopTapIfNeeded across panels")
    func singlePaneSuppressesLowerEdgeForwarding() throws {
        let engine = TrainingEngine.preview()
        let bridge = ChartDrawingTapBridge()
        let upperC = ChartContainerView(panel: .upper, engine: engine, drawingTapBridge: bridge, onTogglePane: {}).makeCoordinator()
        let lowerC = ChartContainerView(panel: .lower, engine: engine, drawingTapBridge: bridge, onTogglePane: {}).makeCoordinator()
        let upperV = KLineView(frame: panelBounds)
        let lowerV = KLineView(frame: panelBounds)
        upperC.attach(to: upperV)
        lowerC.attach(to: lowerV)
        upperC.sync(panel: .upper, engine: engine, view: upperV, drawingTapBridge: bridge, onTogglePane: {})
        lowerC.sync(panel: .lower, engine: engine, view: lowerV, drawingTapBridge: bridge, onTogglePane: {})
        upperC.rebuildRenderState(bounds: panelBounds)
        lowerC.rebuildRenderState(bounds: panelBounds)

        #expect(engine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        engine.toggleDrawingMode()
        engine.drawingSession.clearAllShields()
        DrawingEditRouter.selectOrToggleTool(.polyline, engine: engine)
        upperC.sync(panel: .upper, engine: engine, view: upperV, drawingTapBridge: bridge, onTogglePane: {})
        upperC.rebuildRenderState(bounds: panelBounds)

        // Tap near bottom edge of upper mainChartFrame in single mode: should NOT forward to .lower!
        let vp = upperV.renderState.viewport
        let nearBottomMain = CGPoint(x: vp.mainChartFrame.midX, y: vp.mainChartFrame.maxY - 2)
        upperC.arbiterForTesting.handleTapForTesting(at: nearBottomMain)
        #expect(engine.drawingSession.pendingAnchorPanel != .lower)
    }

    @Test("D1.5+D1.6.1: Single-pane switches KLineView to .legendOnly, keeps vertical swipe & legend scroll, and returns on topBar tap")
    func singlePaneLegendOnlyAndVerticalSwipeGate() throws {
        var toggleCount = 0
        let (engine, view, coord) = makeFusedSetup(
            panel: .upper,
            config: makeOverflowConfig(),
            onTogglePane: { toggleCount += 1 }
        )
        #expect(engine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: { toggleCount += 1 })
        coord.rebuildRenderState(bounds: panelBounds)

        #expect(view.showsFusedTopBar == false)
        #expect(view.showsLegacyPeriodBadge == false)
        let legend = try #require(view.renderState.indicatorLegend)
        #expect(legend.topBarRect == legend.mainHitRect)
        #expect(legend.toggleIconRect == .zero)

        // Unified single-pane keeps vertical swipe active in both directions
        let zoomedBefore = engine.upperPanel.period
        coord.arbiterForTesting.onVerticalSwipe?(.up)
        #expect(engine.upperPanel.period != zoomedBefore)
        coord.arbiterForTesting.onVerticalSwipe?(.down)
        #expect(engine.upperPanel.period == zoomedBefore)

        // Single-pane supports horizontal legend scrolling and returns to dual when tapping topBarRect
        #expect(legend.hasMainOverflow == true)
        #expect(legend.mainRows.count == 1)
        #expect(legend.maxHorizontalScrollOffset > 0)
        let scrollMid = CGPoint(x: legend.mainScrollRect.midX, y: legend.mainScrollRect.midY)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .began, location: scrollMid, translation: .zero)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: scrollMid, translation: CGPoint(x: -40, y: 0))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .ended, location: scrollMid, translation: CGPoint(x: -40, y: 0))
        #expect(view.horizontalLegendScrollOffset > 0)
        coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: legend.topBarRect.midX, y: legend.topBarRect.midY))
        #expect(toggleCount == 1)
    }

    @Test("D1.6.1-2A: Single-pane legend tap & pan respect DrawingShield and toggle when unshielded")
    func singlePaneLegendTapRespectsDrawingShieldAndTogglesWhenUnshielded_D161_2A() throws {
        var toggleCount = 0
        let (engine, view, coord) = makeFusedSetup(
            panel: .upper,
            config: makeOverflowConfig(),
            onTogglePane: { toggleCount += 1 }
        )
        #expect(engine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        engine.toggleDrawingMode()
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: { toggleCount += 1 })
        coord.rebuildRenderState(bounds: panelBounds)

        let legend = try #require(view.renderState.indicatorLegend)
        let tapPoint = CGPoint(x: legend.topBarRect.midX, y: legend.topBarRect.midY)

        // 1. .pending shield blocks both topBar tap return and legend horizontal pan
        engine.drawingSession.setShield(.pending, panel: .upper)
        coord.arbiterForTesting.handleTapForTesting(at: tapPoint)
        #expect(toggleCount == 0)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .began, location: tapPoint, translation: .zero)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: tapPoint, translation: CGPoint(x: -40, y: 0))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .ended, location: tapPoint, translation: CGPoint(x: -40, y: 0))
        #expect(view.horizontalLegendScrollOffset == 0)

        // 2. .rect shield covering topBarRect blocks both tap and pan
        engine.drawingSession.setShield(.rect(legend.topBarRect.insetBy(dx: -4, dy: -4)), panel: .upper)
        coord.arbiterForTesting.handleTapForTesting(at: tapPoint)
        #expect(toggleCount == 0)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .began, location: tapPoint, translation: .zero)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: tapPoint, translation: CGPoint(x: -40, y: 0))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .ended, location: tapPoint, translation: CGPoint(x: -40, y: 0))
        #expect(view.horizontalLegendScrollOffset == 0)

        // 3. textInputShields covering topBarRect blocks tap when panel shield is .unshielded
        engine.drawingSession.setShield(.unshielded, panel: .upper)
        engine.drawingSession.setTextInputShield(legend.topBarRect.insetBy(dx: -4, dy: -4), panel: .upper)
        coord.arbiterForTesting.handleTapForTesting(at: tapPoint)
        #expect(toggleCount == 0)

        // 4. Completely unshielded toggles back to dual without consuming drawing anchor
        engine.drawingSession.clearTextInputShields()
        coord.arbiterForTesting.handleTapForTesting(at: tapPoint)
        #expect(toggleCount == 1)
        #expect(engine.drawings.isEmpty)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)
    }
}
#endif
