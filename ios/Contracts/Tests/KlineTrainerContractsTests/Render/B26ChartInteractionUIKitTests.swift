// ios/Contracts/Tests/KlineTrainerContractsTests/Render/B26ChartInteractionUIKitTests.swift

#if canImport(UIKit)
import CoreGraphics
import Testing
import UIKit
@testable import KlineTrainerContracts

@Suite("B2.6 Chart Tap-to-Cycle & SubChart Crosshair UIKit Tests")
@MainActor
struct B26ChartInteractionUIKitTests {

    private let panelBounds = CGRect(x: 0, y: 0, width: 360, height: 420)

    private func makeDualSlotConfig() -> ChartIndicatorConfig {
        var config = ChartIndicatorConfig.default
        config.main.setMainEnabled(.ma, true)
        config.main.setMainEnabled(.boll, true)
        config.main.mainOrder = [.ma, .boll] + MainIndicatorType.allCases.filter { $0 != .ma && $0 != .boll }
        config.subChartSlots = [
            SubChartSlotConfig(items: [.vol, .macd, .rsi]),
            SubChartSlotConfig(items: [.kdj, .wr]),
            SubChartSlotConfig(),
            SubChartSlotConfig()
        ]
        return config
    }

    private func makeCoordinator(
        panel: PanelId = .upper,
        engine: TrainingEngine,
        view: KLineView
    ) -> ChartContainerView.Coordinator {
        let coord = ChartContainerView(
            panel: panel,
            engine: engine
        ).makeCoordinator()
        coord.attach(to: view)
        coord.sync(
            panel: panel,
            engine: engine,
            view: view,
            onTogglePane: {},
            onActivatePanel: nil
        )
        coord.rebuildRenderState(bounds: panelBounds)
        return coord
    }

    @Test("Tapping main chart cycles through allOverlay -> single -> naked -> allOverlay")
    func tappingMainChartCyclesModes() throws {
        let engine = TrainingEngine.preview()
        engine.chartIndicatorConfig = makeDualSlotConfig()
        let view = KLineView(frame: panelBounds)
        let coord = makeCoordinator(engine: engine, view: view)

        try withExtendedLifetime(engine) {
            let mainFrame = view.renderState.viewport.mainChartFrame
            let tapPoint = CGPoint(x: mainFrame.midX, y: mainFrame.midY)

            #expect(engine.indicatorCycleState.mainMode == .allOverlay)

            coord.arbiterForTesting.handleTapForTesting(at: tapPoint)
            #expect(engine.indicatorCycleState.mainMode == .single(.ma))

            coord.arbiterForTesting.handleTapForTesting(at: tapPoint)
            #expect(engine.indicatorCycleState.mainMode == .single(.boll))

            coord.arbiterForTesting.handleTapForTesting(at: tapPoint)
            #expect(engine.indicatorCycleState.mainMode == .naked)

            coord.arbiterForTesting.handleTapForTesting(at: tapPoint)
            #expect(engine.indicatorCycleState.mainMode == .allOverlay)
        }
    }

    @Test("Tapping sub-chart cycles configured slot even when earlier slot is closed")
    func tappingSubChartCyclesConfiguredSlotWithSkippedEmptySlot() throws {
        let engine = TrainingEngine.preview()
        var config = makeDualSlotConfig()
        config.subChartSlots = [
            SubChartSlotConfig(),
            SubChartSlotConfig(items: [.vol, .kdj]),
            SubChartSlotConfig(items: [.macd, .rsi]),
            SubChartSlotConfig()
        ]
        engine.chartIndicatorConfig = config
        let view = KLineView(frame: panelBounds)
        let coord = makeCoordinator(engine: engine, view: view)

        try withExtendedLifetime(engine) {
            #expect(view.renderState.subCharts.count == 2)
            let firstRendered = view.renderState.subCharts[0]
            let secondRendered = view.renderState.subCharts[1]
            #expect(firstRendered.slotIndex == 1)
            #expect(secondRendered.slotIndex == 2)

            let firstTap = CGPoint(x: firstRendered.frame.midX, y: firstRendered.frame.midY)
            coord.arbiterForTesting.handleTapForTesting(at: firstTap)
            #expect(engine.indicatorCycleState.subSlotActiveTypes[1] == .kdj)
            #expect(engine.indicatorCycleState.subSlotActiveTypes[2] == .macd)

            coord.rebuildRenderState(bounds: panelBounds)
            let updatedSecond = view.renderState.subCharts[1]
            let secondTap = CGPoint(x: updatedSecond.frame.midX, y: updatedSecond.frame.midY)
            coord.arbiterForTesting.handleTapForTesting(at: secondTap)
            #expect(engine.indicatorCycleState.subSlotActiveTypes[2] == .rsi)
        }
    }

    @Test("Dual pane shares indicator cycle state across both panels without switching activePanel")
    func dualPaneSyncsCycleAcrossPanelsWithoutChangingActivePanel() throws {
        let engine = TrainingEngine.preview()
        #expect(engine.paneMode == .dual)
        engine.setActivePanel(.upper)
        engine.chartIndicatorConfig = makeDualSlotConfig()

        let upperView = KLineView(frame: panelBounds)
        let lowerView = KLineView(frame: panelBounds)
        let upperCoord = makeCoordinator(panel: .upper, engine: engine, view: upperView)
        let lowerCoord = makeCoordinator(panel: .lower, engine: engine, view: lowerView)

        try withExtendedLifetime(engine) {
            let lowerSub = lowerView.renderState.subCharts[0]
            let tapPoint = CGPoint(x: lowerSub.frame.midX, y: lowerSub.frame.midY)

            // Tapping lower sub-chart cycles slot 0 and keeps activePanel as .upper.
            lowerCoord.arbiterForTesting.handleTapForTesting(at: tapPoint)
            #expect(engine.activePanel == .upper)
            #expect(engine.indicatorCycleState.subSlotActiveTypes[0] == .macd)

            upperCoord.rebuildRenderState(bounds: panelBounds)
            lowerCoord.rebuildRenderState(bounds: panelBounds)
            #expect(upperView.renderState.subCharts.first?.type == .macd)
            #expect(lowerView.renderState.subCharts.first?.type == .macd)
        }
    }

    @Test("Drawing mode, active crosshair, and legend tap never cycle indicators")
    func cycleBlockedByDrawingCrosshairAndLegendTap() throws {
        let engine = TrainingEngine.preview()
        engine.chartIndicatorConfig = makeDualSlotConfig()
        let view = KLineView(frame: panelBounds)
        let coord = makeCoordinator(engine: engine, view: view)

        try withExtendedLifetime(engine) {
            let mainFrame = view.renderState.viewport.mainChartFrame
            let mainTap = CGPoint(x: mainFrame.midX, y: mainFrame.midY)

            // 1. Drawing mode blocks cycling
            engine.toggleDrawingMode()
            DrawingEditRouter.selectOrToggleTool(.horizontal, engine: engine)
            coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {}, onActivatePanel: nil)
            coord.arbiterForTesting.handleTapForTesting(at: mainTap)
            #expect(engine.indicatorCycleState.mainMode == .allOverlay)

            // Exit drawing mode
            engine.toggleDrawingMode()
            coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {}, onActivatePanel: nil)

            // 2. Active crosshair blocks cycling and exits crosshair on tap
            coord.arbiterForTesting.onLongPress?(mainTap, .began)
            #expect(view.renderState.crosshairPoint != nil)
            coord.arbiterForTesting.handleTapForTesting(at: mainTap)
            #expect(view.renderState.crosshairPoint == nil)
            #expect(engine.indicatorCycleState.mainMode == .allOverlay)

            // 3. Fused top bar / legend tap blocks cycling
            let legend = try #require(view.renderState.indicatorLegend)
            let topBarTap = CGPoint(x: legend.topBarRect.midX, y: legend.topBarRect.midY)
            coord.arbiterForTesting.handleTapForTesting(at: topBarTap)
            #expect(engine.indicatorCycleState.mainMode == .allOverlay)
        }
    }

    @Test("Long press in sub-chart activates crosshair and tracks dragging across plots")
    func crosshairEntersAndDragsInsideSubCharts() throws {
        let engine = TrainingEngine.preview()
        engine.chartIndicatorConfig = makeDualSlotConfig()
        let view = KLineView(frame: panelBounds)
        let coord = makeCoordinator(engine: engine, view: view)

        try withExtendedLifetime(engine) {
            let sub = try #require(view.renderState.subCharts.first)
            let subPoint = CGPoint(x: sub.plotFrame.midX, y: sub.plotFrame.midY)

            coord.arbiterForTesting.onLongPress?(subPoint, .began)
            let enteredPoint = try #require(view.renderState.crosshairPoint)
            let mapper = CoordinateMapper(viewport: view.renderState.viewport, displayScale: 2.0)
            let entered = try #require(CrosshairLayout.resolve(
                at: enteredPoint,
                mapper: mapper,
                candles: view.renderState.visibleCandles,
                frames: view.renderState.frames,
                subCharts: view.renderState.subCharts
            ))
            if case .subChart(let slotIndex, let type, _, _) = entered.hoverZone {
                #expect(slotIndex == 0)
                #expect(type == .vol)
            } else {
                Issue.record("Expected .subChart hoverZone, got \(entered.hoverZone)")
            }
            #expect(!entered.cursorReadingText.isEmpty)

            let mainPlot = view.renderState.viewport.mainChartFrame
            let mainPoint = CGPoint(x: mainPlot.midX, y: mainPlot.midY)
            coord.arbiterForTesting.onCrosshairMove?(mainPoint)
            let movedPoint = try #require(view.renderState.crosshairPoint)
            let moved = try #require(CrosshairLayout.resolve(
                at: movedPoint,
                mapper: mapper,
                candles: view.renderState.visibleCandles,
                frames: view.renderState.frames,
                subCharts: view.renderState.subCharts
            ))
            #expect(moved.hoverZone == .mainChart)
            #expect(moved.cursorReadingText == moved.priceLabel.text)
        }
    }
}
#endif
