#if canImport(UIKit)
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import KlineTrainerContracts

@MainActor
@Suite("MultiGridRenderAndSyncUIKitTests")
struct MultiGridRenderAndSyncUIKitTests {

    private static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    private static func makeMultiPeriodEngine(
        paneMode: PaneDisplayMode = .multiGrid(.grid3x3),
        activePanel: PanelId = .upper,
        config: MultiGridLayoutConfig = MultiGridLayoutConfig(
            portraitTemplate: .grid2x2,
            landscapeTemplate: .grid3x3
        ),
        order: [Period] = PeriodPaneConfig.allPeriodsSmallToLarge,
        count: Int = 240
    ) -> TrainingEngine {
        var allCandles: [Period: [KLineCandle]] = [:]
        allCandles[.m1] = (0..<count).map { idx in
            KLineCandle(
                period: .m1,
                datetime: Int64(idx) * 60,
                open: 100,
                high: 102,
                low: 98,
                close: 100 + Double(idx % 5),
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: idx,
                endGlobalIndex: idx
            )
        }
        for p in order where p != .m1 {
            let groupSize: Int
            switch p {
            case .m1: groupSize = 1
            case .m3: groupSize = 2
            case .m5: groupSize = 4
            case .m15: groupSize = 6
            case .m30: groupSize = 8
            case .m60: groupSize = 12
            case .daily: groupSize = 20
            case .weekly: groupSize = 40
            case .monthly: groupSize = 80
            }
            var list: [KLineCandle] = []
            var start = 0
            while start < count {
                let end = min(count - 1, start + groupSize - 1)
                list.append(
                    KLineCandle(
                        period: p,
                        datetime: Int64(end) * 60,
                        open: 100,
                        high: 103,
                        low: 97,
                        close: 100 + Double(end % 7),
                        volume: Int64(1000 * (end - start + 1)),
                        amount: nil,
                        ma66: nil,
                        bollUpper: nil,
                        bollMid: nil,
                        bollLower: nil,
                        macdDiff: nil,
                        macdDea: nil,
                        macdBar: nil,
                        globalIndex: nil,
                        endGlobalIndex: end
                    )
                )
                start = end + 1
            }
            allCandles[p] = list
        }
        return TrainingEngine(
            flow: NormalFlow(fees: fees, maxTick: count - 1),
            allCandles: allCandles,
            maxTick: count - 1,
            initialTick: count - 1,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialSessionPeriodOrder: order,
            initialPaneMode: paneMode,
            initialActivePanel: activePanel,
            initialSinglePaneReturnSide: .lower,
            initialMultiGridConfig: config
        )
    }

    // MARK: - Block 1: 4-cell & 9-cell render + live cell-height subchart capacity

    @Test("Block 1: 2x2 and 3x3 cells render cleanly and dynamically cap subcharts by live cell height")
    func multiGridRenderAndDynamicSubChartCapacity() {
        let engine = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid3x3))
        var subConfig = ChartIndicatorConfig.default
        subConfig.setSubChartSlot(0, items: [.vol])
        subConfig.setSubChartSlot(1, items: [.macd])
        subConfig.setSubChartSlot(2, items: [.rsi])
        subConfig.setSubChartSlot(3, items: [.kdj])
        engine.chartIndicatorConfig = subConfig

        let compact3x3Bounds = CGRect(x: 0, y: 0, width: 320, height: 210)
        for panel in MultiGridTemplate.grid3x3.panelIds {
            let state = RenderStateBuilder.make(
                engine: engine,
                panel: panel,
                bounds: compact3x3Bounds,
                topBarStyle: .legendOnly
            )
            #expect(state.panel.period == engine.period(of: panel))
            #expect(!state.visibleCandles.isEmpty)
            #expect(state.frames.subCharts.count <= 1)
            #expect(state.frames.mainChart.height >= 100)
        }

        engine.applyPadGridLayout(
            MultiGridLayoutResolver.resolve(
                deviceFamily: .padOrDesktop,
                containerSize: CGSize(width: 1194, height: 834),
                isCompactHorizontalSizeClass: false,
                config: MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid2x2),
                availableOrder: engine.availableSessionPeriodOrder,
                fallbackPaneMode: .dual
            )
        )
        let tall2x2Bounds = CGRect(x: 0, y: 0, width: 580, height: 520)
        for panel in MultiGridTemplate.grid2x2.panelIds {
            let state = RenderStateBuilder.make(
                engine: engine,
                panel: panel,
                bounds: tall2x2Bounds,
                topBarStyle: .legendOnly
            )
            #expect(state.frames.subCharts.count >= 2)
        }
    }

    // MARK: - Block 2: Cell activation, exclusive red border & bottom selector smoke render

    @Test("Block 2: multi-grid red border exclusivity, cell tap binding & bottom controls smoke render")
    func multiGridActivationRedBorderAndBars() {
        let engine = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid3x3), activePanel: .upper)

        for slot in MultiGridTemplate.grid3x3.panelIds {
            let highlighted = TrainingPanelHighlight.shouldShowRedBorder(
                showsActivePanelHighlight: true,
                paneMode: engine.paneMode,
                panel: slot,
                activePanel: engine.activePanel
            )
            #expect(highlighted == (slot == .upper))
        }

        engine.setActivePanel(.cell7)
        let highlightedCount = MultiGridTemplate.grid3x3.panelIds.filter {
            TrainingPanelHighlight.shouldShowRedBorder(
                showsActivePanelHighlight: true,
                paneMode: engine.paneMode,
                panel: $0,
                activePanel: engine.activePanel
            )
        }.count
        #expect(highlightedCount == 1)
        #expect(engine.activePanel == .cell7)

        let gridView = MultiGridChartContainer(
            template: .grid3x3,
            paneMode: engine.paneMode,
            activePanel: engine.activePanel,
            showsActivePanelHighlight: true,
            cellPeriod: { engine.period(of: $0) },
            onActivateCell: { engine.setActivePanel($0) },
            cellContent: { panel in
                Color.gray.opacity(0.1).id(panel)
            }
        )
        .frame(width: 1024, height: 700)
        let gridRenderer = ImageRenderer(content: gridView)
        gridRenderer.scale = 1
        #expect(gridRenderer.uiImage != nil)

        let visiblePeriods = engine.paneMode.visiblePanels.map { ($0, engine.period(of: $0)) }
        let tradeBar = TradeActionBar(
            content: TradeActionBarContent(price: engine.currentPrice),
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            activePanel: .constant(.cell7),
            paneMode: engine.paneMode,
            visiblePanelPeriods: visiblePeriods,
            buyEnabled: true,
            sellEnabled: true,
            holdLabel: "观望",
            onBuy: {},
            onSell: {},
            onHold: {}
        )
        .frame(width: 1024)
        let barRenderer = ImageRenderer(content: tradeBar)
        barRenderer.scale = 1
        #expect(barRenderer.uiImage != nil)

        let reviewBar = ReviewControlBar(
            showsJumpToEnd: true,
            price: engine.currentPrice,
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            activePanel: .constant(.cell7),
            paneMode: engine.paneMode,
            visiblePanelPeriods: visiblePeriods,
            onAction: { _ in }
        )
        .frame(width: 1024)
        let reviewRenderer = ImageRenderer(content: reviewBar)
        reviewRenderer.scale = 1
        #expect(reviewRenderer.uiImage != nil)
    }

    // MARK: - Block 3: Hosted TrainingView Split View lifecycle (dual -> single -> stay single -> widen)

    @Test("Block 3: hosted TrainingView preserves manual single/dual under narrow Split View and restores multi-grid on widen")
    func hostedTrainingViewSplitViewLifecycle() {
        let config = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid3x3)
        let engine = Self.makeMultiPeriodEngine(paneMode: .dual, activePanel: .upper, config: config)
        let coordinator = TrainingSessionCoordinator.preview()
        let lifecycle = TrainingSessionLifecycle(engine: engine, coordinator: coordinator)

        let rootView = TrainingView(
            lifecycle: lifecycle,
            onExit: {},
            onSessionEnded: { _ in },
            onReplaySettlement: { _ in }
        )
        let host = UIHostingController(rootView: rootView)
        host.view.frame = CGRect(x: 0, y: 0, width: 375, height: 900)
        host.view.layoutIfNeeded()
        #expect(host.view.bounds.size == CGSize(width: 375, height: 900))

        func renderTrainingView(width: CGFloat, height: CGFloat, hClass: UserInterfaceSizeClass) -> some View {
            TrainingView(
                lifecycle: lifecycle,
                onExit: {},
                onSessionEnded: { _ in },
                onReplaySettlement: { _ in }
            )
            .frame(width: width, height: height)
            .environment(\.horizontalSizeClass, hClass)
            .environment(\.verticalSizeClass, .regular)
        }

        let renderer = ImageRenderer(content: renderTrainingView(width: 375, height: 900, hClass: .compact))
        renderer.scale = 1
        _ = renderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        #expect(engine.paneMode == .dual)
        #expect(engine.sessionMultiGridConfig == config)

        // User toggles to single while narrow; minor narrow resize preserves .single(.upper)
        #expect(engine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        renderer.content = renderTrainingView(width: 380, height: 900, hClass: .compact)
        _ = renderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(engine.paneMode == .single(.upper))

        // Widen back to regular iPad landscape width -> restores .grid3x3 multi-grid
        renderer.content = renderTrainingView(width: 1194, height: 834, hClass: .regular)
        _ = renderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(engine.paneMode == .multiGrid(.grid3x3))
        #expect(engine.paneMode.visiblePanels.count == 9)
    }

    // MARK: - Block 4: CrosshairSyncBridge broadcast & clear across visible multi-grid panels

    @Test("Block 4: CrosshairSyncBridge broadcasts to all visible non-owner cells and clears cleanly")
    func crosshairSyncBridgeMultiGridBroadcastAndClear() {
        let engine = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid2x2))
        let bridge = CrosshairSyncBridge()
        let tokens = (0..<5).map { _ in NSObject() }
        var received: [PanelId: CrosshairSyncState?] = [:]
        let visibleSlots: [PanelId] = MultiGridTemplate.grid2x2.panelIds
        for (idx, slot) in (visibleSlots + [.cell8]).enumerated() {
            bridge.register(panel: slot, owner: tokens[idx]) { state in
                received[slot] = state
            }
        }

        let candle = engine.allCandles[engine.period(of: .upper)]!.last!
        let published = CrosshairSyncState(
            sourcePanel: .upper,
            sourcePeriod: engine.period(of: .upper),
            sourceCandle: candle,
            sourceIndex: engine.allCandles[engine.period(of: .upper)]!.count - 1
        )
        bridge.publish(published)

        #expect(received[.upper] == nil)
        #expect(received[.lower] == published)
        #expect(received[.cell2] == published)
        #expect(received[.cell3] == published)

        bridge.clear()
        #expect(bridge.currentState == nil)
        for slot in visibleSlots {
            #expect(received[slot] ?? nil == nil)
        }
        _ = tokens
    }

    // MARK: - Block 5: N-cell & 2-pane shields (a)-(d)

    @Test("Block 5: N-cell style & text input shields fail-closed, resolve precisely, clear on deactivate, and 2-pane hold locks pending")
    func multiGridAndTwoPaneShieldEnforcement() {
        let engine = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid3x3), activePanel: .cell8)
        engine.beginDrawingSession(tool: .trend)
        let session = engine.drawingSession
        let visible = engine.paneMode.visiblePanels

        // (a) Missing overlay or frame -> pendingAll; valid frames -> local intersection rects
        let pendingRes = DrawingShieldGeometry.resolveMultiGridStyleShields(
            visiblePanels: visible,
            stylePanelVisible: true,
            overlayFrame: CGRect(x: 0, y: 0, width: 100, height: 100),
            panelFrames: [.upper: CGRect(x: 0, y: 0, width: 300, height: 300)]
        )
        #expect(pendingRes == .pendingAll)

        var frames: [PanelId: CGRect] = [:]
        for (idx, panel) in visible.enumerated() {
            let row = idx / 3
            let col = idx % 3
            frames[panel] = CGRect(x: CGFloat(col) * 300, y: CGFloat(row) * 200, width: 300, height: 200)
        }
        let overlay = CGRect(x: 50, y: 420, width: 600, height: 80) // overlaps .cell6 and .cell7 and touches .cell8? (col2 x=600..900 -> 600..650 overlaps!)
        let resolvedStyle = DrawingShieldGeometry.resolveMultiGridStyleShields(
            visiblePanels: visible,
            stylePanelVisible: true,
            overlayFrame: overlay,
            panelFrames: frames
        )
        guard case .resolved(let styleShields) = resolvedStyle else {
            Issue.record("Expected resolved multi-grid shields")
            return
        }
        #expect(styleShields[.cell2] == .unshielded)
        #expect(styleShields[.cell8] == .rect(CGRect(x: 0, y: 20, width: 50, height: 80)))

        // (b) Session pending -> resolved fail-closed enforcement on .cell2 / .cell8
        session.setStylePanelPending(panels: visible)
        #expect(session.isPointShielded(CGPoint(x: 10, y: 10), on: .cell2))
        #expect(session.isPointShielded(CGPoint(x: 10, y: 10), on: .cell8))

        session.applyResolvedStyleShields(styleShields)
        #expect(!session.isPointShielded(CGPoint(x: 10, y: 10), on: .cell2))
        #expect(session.isPointShielded(CGPoint(x: 10, y: 50), on: .cell8))
        #expect(!session.isPointShielded(CGPoint(x: 200, y: 50), on: .cell8))

        session.setTextInputShieldPending(panels: visible)
        #expect(session.isPointShielded(CGPoint(x: 150, y: 100), on: .cell2))
        let textRes = DrawingShieldGeometry.resolveMultiGridTextInputShields(
            visiblePanels: visible,
            showsTextInputBar: true,
            overlayFrame: overlay,
            panelFrames: frames
        )
        guard case .resolved(let textShields) = textRes else {
            Issue.record("Expected resolved multi-grid text shields")
            return
        }
        session.applyResolvedTextInputShields(textShields)
        #expect(session.isTextInputShieldActive)
        #expect(session.isPointShielded(CGPoint(x: 10, y: 50), on: .cell8))

        // (c) deactivate() clears text input shields cleanly
        session.deactivate()
        #expect(!session.isTextInputShieldActive)
        #expect(session.textInputShieldStates.isEmpty)
        #expect(!session.isPointShielded(CGPoint(x: 10, y: 50), on: .cell8))

        // (d) 2-pane ChartPanelsContainer with showsTextInputBar: true and incomplete frame holds fail-closed
        let dualEngine = Self.makeMultiPeriodEngine(paneMode: .dual, activePanel: .upper)
        let container = ChartPanelsContainer(
            engine: dualEngine,
            stylePanelVisible: false,
            scheme: .light,
            stylePanelPosition: .bottom,
            style: DrawingDefaultStyle(),
            styleEnabled: true,
            toolType: .text,
            onStyleChange: { _ in },
            onSelectTool: { _ in },
            onTogglePosition: {},
            showsTextInputBar: true,
            upperPanel: { Color.clear.frame(width: 0, height: 0) },
            lowerPanel: { Color.clear.frame(width: 0, height: 0) }
        )
        .frame(width: 390, height: 600)
        let r = ImageRenderer(content: container)
        r.scale = 1
        _ = r.uiImage
        #expect(dualEngine.drawingSession.isTextInputShieldActive)
        #expect(dualEngine.drawingSession.isPointShielded(CGPoint(x: 50, y: 50), on: .upper))
        #expect(dualEngine.drawingSession.isPointShielded(CGPoint(x: 50, y: 50), on: .lower))
    }
}
#endif
