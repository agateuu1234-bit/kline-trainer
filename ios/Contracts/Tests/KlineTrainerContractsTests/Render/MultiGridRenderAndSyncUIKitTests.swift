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

        var activeBinding: PanelId = engine.activePanel
        let gridView = MultiGridChartContainer(
            template: .grid3x3,
            paneMode: engine.paneMode,
            activePanel: activeBinding,
            showsActivePanelHighlight: true,
            cellPeriod: { engine.period(of: $0) },
            onActivateCell: { tapped in
                activeBinding = tapped
                engine.setActivePanel(tapped)
            },
            cellContent: { panel in
                Color.gray.opacity(0.1).id(panel)
            }
        )
        // Exercise MultiGridChartContainer 9-cell frame geometry & button/menu action helpers
        var reportedFrames: [PanelId: CGRect] = [:]
        let measuredGrid = gridView
            .coordinateSpace(name: "chart")
            .onPreferenceChange(MultiGridPanelFramesKey.self) { next in
                reportedFrames = next
            }
            .frame(width: 1024, height: 700)
        let gridRenderer = ImageRenderer(content: measuredGrid)
        gridRenderer.scale = 1
        #expect(gridRenderer.uiImage != nil)
        #expect(reportedFrames.count == 9)
        for panel in MultiGridTemplate.grid3x3.panelIds {
            let rect = try? #require(reportedFrames[panel])
            #expect((rect?.width ?? 0) > 100 && (rect?.height ?? 0) > 100)
        }
        gridView.activateCellAction(.cell4)
        #expect(activeBinding == .cell4)
        #expect(engine.activePanel == .cell4)

        let visiblePeriods = engine.paneMode.visiblePanels.map { ($0, engine.period(of: $0)) }
        let barBinding = Binding<PanelId>(
            get: { engine.activePanel },
            set: { engine.setActivePanel($0) }
        )
        let rawTradeBar = TradeActionBar(
            content: TradeActionBarContent(price: engine.currentPrice),
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            activePanel: barBinding,
            paneMode: engine.paneMode,
            visiblePanelPeriods: visiblePeriods,
            buyEnabled: true,
            sellEnabled: true,
            holdLabel: "观望",
            onBuy: {},
            onSell: {},
            onHold: {}
        )
        let barRenderer = ImageRenderer(content: rawTradeBar.frame(width: 1024))
        barRenderer.scale = 1
        #expect(barRenderer.uiImage != nil)
        rawTradeBar.selectActivePanelAction(.cell6)
        #expect(engine.activePanel == .cell6)

        let rawReviewBar = ReviewControlBar(
            showsJumpToEnd: true,
            price: engine.currentPrice,
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            activePanel: barBinding,
            paneMode: engine.paneMode,
            visiblePanelPeriods: visiblePeriods,
            onAction: { _ in }
        )
        let reviewRenderer = ImageRenderer(content: rawReviewBar.frame(width: 1024))
        reviewRenderer.scale = 1
        #expect(reviewRenderer.uiImage != nil)
        rawReviewBar.selectActivePanelAction(.cell7)
        #expect(engine.activePanel == .cell7)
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
            onReplaySettlement: { _ in },
            deviceFamily: .padOrDesktop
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
                onReplaySettlement: { _ in },
                deviceFamily: .padOrDesktop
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

        // Rotating from explicit portrait 1x1 to inherited landscape restores .dual instead of staying stuck in .single
        let mixedConfig = MultiGridLayoutConfig(portraitTemplate: .grid1x1, landscapeTemplate: nil)
        let mixedEngine = Self.makeMultiPeriodEngine(paneMode: .dual, activePanel: .lower, config: mixedConfig)
        let mixedLifecycle = TrainingSessionLifecycle(engine: mixedEngine, coordinator: coordinator)
        func renderMixedTrainingView(width: CGFloat, height: CGFloat) -> some View {
            TrainingView(
                lifecycle: mixedLifecycle,
                onExit: {},
                onSessionEnded: { _ in },
                onReplaySettlement: { _ in },
                deviceFamily: .padOrDesktop
            )
            .frame(width: width, height: height)
            .environment(\.horizontalSizeClass, .regular)
            .environment(\.verticalSizeClass, .regular)
        }
        let mixedRenderer = ImageRenderer(content: renderMixedTrainingView(width: 768, height: 1024))
        mixedRenderer.scale = 1
        _ = mixedRenderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(mixedEngine.paneMode == .single(.upper))

        mixedRenderer.content = renderMixedTrainingView(width: 1024, height: 768)
        _ = mixedRenderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(mixedEngine.paneMode == .dual)

        #expect(mixedEngine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        mixedRenderer.content = renderMixedTrainingView(width: 1024, height: 768)
        _ = mixedRenderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(mixedEngine.paneMode == .single(.upper))

        mixedRenderer.content = renderMixedTrainingView(width: 768, height: 1024)
        _ = mixedRenderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(mixedEngine.paneMode == .single(.upper))

        mixedRenderer.content = renderMixedTrainingView(width: 1024, height: 768)
        _ = mixedRenderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(mixedEngine.paneMode == .dual)

        // SinglePanePeriodBar disables return-to-dual when onReturnToDual == nil (explicit 1x1),
        // while keeping return-to-dual active when allowsReturnToDual == true (inherited / Split View)
        var didReturnToDual = false
        let explicitSingleBar = SinglePanePeriodBar(
            periods: [.m5, .m15, .daily],
            currentPeriod: .daily,
            onSelectPeriod: { _ in },
            onReturnToDual: nil
        )
        .frame(width: 768)
        let explicitBarRenderer = ImageRenderer(content: explicitSingleBar)
        explicitBarRenderer.scale = 1
        let explicitBarPng = explicitBarRenderer.uiImage?.pngData()
        #expect(explicitBarPng != nil)

        let returnableSingleBar = SinglePanePeriodBar(
            periods: [.m5, .m15, .daily],
            currentPeriod: .daily,
            onSelectPeriod: { _ in },
            onReturnToDual: { didReturnToDual = true }
        )
        .frame(width: 768)
        let returnableBarRenderer = ImageRenderer(content: returnableSingleBar)
        returnableBarRenderer.scale = 1
        let returnableBarPng = returnableBarRenderer.uiImage?.pngData()
        #expect(returnableBarPng != nil)
        #expect(explicitBarPng != returnableBarPng)

        let explicitSingleEngine = Self.makeMultiPeriodEngine(paneMode: .single(.upper), activePanel: .upper, config: mixedConfig)
        let defaultSingleEngine = Self.makeMultiPeriodEngine(paneMode: .single(.upper), activePanel: .upper, config: mixedConfig)
        func makeChartPanels(
            engine targetEngine: TrainingEngine,
            allowsReturnToDual: Bool,
            onReturnToDualAction: (() -> Void)?
        ) -> ChartPanelsContainer<Color, Color> {
            ChartPanelsContainer(
                engine: targetEngine,
                stylePanelVisible: false,
                scheme: .light,
                stylePanelPosition: .bottom,
                style: DrawingDefaultStyle(),
                styleEnabled: true,
                toolType: .horizontal,
                onStyleChange: { _ in },
                onSelectTool: { _ in },
                onTogglePosition: {},
                allowsReturnToDual: allowsReturnToDual,
                onReturnToDual: onReturnToDualAction,
                deviceFamily: .padOrDesktop,
                upperPanel: { Color.clear },
                lowerPanel: { Color.clear }
            )
        }

        let guardedContainer = makeChartPanels(
            engine: explicitSingleEngine,
            allowsReturnToDual: false,
            onReturnToDualAction: { didReturnToDual = true }
        )
        let returnableContainer = makeChartPanels(
            engine: explicitSingleEngine,
            allowsReturnToDual: true,
            onReturnToDualAction: { didReturnToDual = true }
        )
        let defaultReturnableContainer = makeChartPanels(
            engine: defaultSingleEngine,
            allowsReturnToDual: true,
            onReturnToDualAction: nil
        )

        let guardedBarRenderer = ImageRenderer(content: guardedContainer.singlePanePeriodBar.frame(width: 768))
        guardedBarRenderer.scale = 1
        let guardedBarPng = guardedBarRenderer.uiImage?.pngData()
        let returnableContainerBarRenderer = ImageRenderer(content: returnableContainer.singlePanePeriodBar.frame(width: 768))
        returnableContainerBarRenderer.scale = 1
        let returnableContainerBarPng = returnableContainerBarRenderer.uiImage?.pngData()
        #expect(guardedBarPng != nil)
        #expect(returnableContainerBarPng != nil)
        #expect(guardedBarPng != returnableContainerBarPng)

        let guardedSmokeRenderer = ImageRenderer(content: guardedContainer.frame(width: 768, height: 600))
        guardedSmokeRenderer.scale = 1
        #expect(guardedSmokeRenderer.uiImage != nil)

        #expect(guardedContainer.resolvedReturnToDualAction(for: .upper) == nil)
        #expect(!didReturnToDual)
        #expect(explicitSingleEngine.paneMode == .single(.upper))

        let returnAction = returnableContainer.resolvedReturnToDualAction(for: .upper)
        #expect(returnAction != nil)
        returnAction?()
        #expect(didReturnToDual)

        let defaultReturnAction = defaultReturnableContainer.resolvedReturnToDualAction(for: .upper)
        #expect(defaultReturnAction != nil)
        defaultReturnAction?()
        #expect(defaultSingleEngine.paneMode == .dual)

        // Positive & negative controls for PadGridSyncDecision.isExplicitSingleCell and toggle-back round-trips
        #expect(PadGridSyncDecision.isExplicitSingleCell(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 768, height: 1024),
            config: mixedConfig
        ))
        #expect(!PadGridSyncDecision.isExplicitSingleCell(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 1024, height: 768),
            config: mixedConfig
        ))
        #expect(mixedEngine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        #expect(mixedEngine.togglePaneMode(for: .upper) == .switched(.dual))
        #expect(mixedEngine.paneMode == .dual)

        let grid3x3Config = MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        #expect(!PadGridSyncDecision.isExplicitSingleCell(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 375, height: 900),
            config: grid3x3Config
        ))
        let splitViewEngine = Self.makeMultiPeriodEngine(paneMode: .dual, activePanel: .upper, config: grid3x3Config)
        #expect(splitViewEngine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        #expect(splitViewEngine.togglePaneMode(for: .upper) == .switched(.dual))
        #expect(splitViewEngine.paneMode == .dual)
    }

    // MARK: - Block 4: CrosshairSyncBridge through real ChartContainerView.Coordinator instances

    @Test("Block 4: CrosshairSyncBridge broadcasts across visible cell coordinators and clears on exitCrosshair")
    func crosshairSyncBridgeMultiGridBroadcastAndClear() {
        let engine = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid2x2))
        let bridge = CrosshairSyncBridge()
        var owner: PanelId?
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 260)
        let visibleSlots: [PanelId] = MultiGridTemplate.grid2x2.panelIds
        var views: [PanelId: KLineView] = [:]
        var coords: [PanelId: ChartContainerView.Coordinator] = [:]

        func syncAllCoordinators() {
            for slot in visibleSlots {
                guard let view = views[slot], let coord = coords[slot] else { continue }
                coord.syncCrosshairBridge(panel: slot, bridge: bridge)
                coord.sync(
                    panel: slot,
                    engine: engine,
                    view: view,
                    crosshairOwner: owner,
                    setCrosshairOwner: { next in owner = next }
                )
                coord.rebuildRenderState(bounds: bounds)
            }
        }

        for slot in visibleSlots {
            let v = KLineView(frame: bounds)
            let c = ChartContainerView.Coordinator(panel: slot, engine: engine)
            c.attach(to: v)
            views[slot] = v
            coords[slot] = c
        }
        syncAllCoordinators()

        let upperFrame = views[.upper]!.renderState.viewport.mainChartFrame
        coords[.upper]!.enterCrosshairForTesting(at: CGPoint(x: upperFrame.midX, y: upperFrame.midY))
        syncAllCoordinators()

        #expect(owner == .upper)
        #expect(views[.upper]!.renderState.crosshairPoint != nil)
        #expect(views[.upper]!.renderState.syncedCrosshair == nil)
        #expect(views[.lower]!.renderState.syncedCrosshair != nil)
        #expect(views[.cell2]!.renderState.syncedCrosshair != nil)
        #expect(views[.cell3]!.renderState.syncedCrosshair != nil)

        coords[.upper]!.exitCrosshairForTesting()
        syncAllCoordinators()
        #expect(owner == nil)
        #expect(bridge.currentState == nil)
        for slot in visibleSlots {
            #expect(views[slot]!.renderState.crosshairPoint == nil)
            #expect(views[slot]!.renderState.syncedCrosshair == nil)
        }
    }

    // MARK: - Block 5: N-cell & 2-pane shields through coordinator touch path + missing-geometry invalidation

    @Test("Block 5: N-cell style & text input shields fail-closed, block/allow taps via Coordinator, and invalidate on missing geometry")
    func multiGridAndTwoPaneShieldEnforcement() {
        let engine = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid3x3), activePanel: .cell8)
        engine.beginDrawingSession(tool: .horizontal)
        let session = engine.drawingSession
        let visible = engine.paneMode.visiblePanels

        let cell8Bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let cell8View = KLineView(frame: cell8Bounds)
        let cell8Coord = ChartContainerView(panel: .cell8, engine: engine).makeCoordinator()
        cell8Coord.attach(to: cell8View)
        cell8Coord.rebuildRenderState(bounds: cell8Bounds)
        let cell8Main = cell8View.renderState.viewport.mainChartFrame
        let shieldedTapPoint = CGPoint(x: cell8Main.minX + 12, y: cell8Main.midY)
        let clearTapPoint = CGPoint(x: max(cell8Main.maxX - 18, cell8Main.midX), y: cell8Main.midY)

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
        // Overlay covers left half of .cell8 (global x: 50..<660 -> local cell8 x: 0..<60, full height)
        let overlay = CGRect(x: 50, y: 400, width: 610, height: 200)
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
        #expect(styleShields[.cell8] == .rect(CGRect(x: 0, y: 0, width: 60, height: 200)))

        // (b) Session pending -> blocks handleDrawingTapForTesting; resolved -> blocks inside rect, allows outside rect
        session.setStylePanelPending(panels: visible)
        let initialCount = engine.drawings.count
        cell8Coord.handleDrawingTapForTesting(at: clearTapPoint)
        #expect(engine.drawings.count == initialCount)

        session.applyResolvedStyleShields(styleShields)
        cell8Coord.handleDrawingTapForTesting(at: shieldedTapPoint)
        #expect(engine.drawings.count == initialCount)
        cell8Coord.handleDrawingTapForTesting(at: clearTapPoint)
        #expect(engine.drawings.count == initialCount + 1)

        // Resolved rect -> missing geometry -> .pendingAll invalidates stale rect and blocks clearTapPoint again
        let invalidated = DrawingShieldGeometry.resolveMultiGridStyleShields(
            visiblePanels: visible,
            stylePanelVisible: true,
            overlayFrame: nil,
            panelFrames: frames
        )
        #expect(invalidated == .pendingAll)
        session.setStylePanelPending(panels: visible)
        cell8Coord.handleDrawingTapForTesting(at: clearTapPoint)
        #expect(engine.drawings.count == initialCount + 1)

        // (c) Text input shields resolve & deactivate() clears them cleanly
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
        #expect(session.isPointShielded(shieldedTapPoint, on: .cell8))

        session.deactivate()
        #expect(!session.isTextInputShieldActive)
        #expect(session.textInputShieldStates.isEmpty)
        #expect(!session.isPointShielded(shieldedTapPoint, on: .cell8))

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

    // MARK: - Block 6: Hosted TrainingView on iPhone ignores/normalizes restored .multiGrid & preserves legacy .single

    @Test("Block 6: hosted TrainingView on iPhone normalizes restored .multiGrid across portrait/landscape and keeps legacy .single")
    func hostedPhoneTrainingViewNormalizesRestoredMultiGrid() {
        let config = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid3x3)
        let restoredEngine = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid3x3), activePanel: .cell7, config: config)
        let coordinator = TrainingSessionCoordinator.preview()
        let lifecycle = TrainingSessionLifecycle(engine: restoredEngine, coordinator: coordinator)

        func phoneView(width: CGFloat, height: CGFloat, vClass: UserInterfaceSizeClass) -> some View {
            TrainingView(
                lifecycle: lifecycle,
                onExit: {},
                onSessionEnded: { _ in },
                onReplaySettlement: { _ in },
                deviceFamily: .phone
            )
            .frame(width: width, height: height)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.verticalSizeClass, vClass)
        }

        let portraitRenderer = ImageRenderer(content: phoneView(width: 390, height: 844, vClass: .regular))
        portraitRenderer.scale = 1
        _ = portraitRenderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(!restoredEngine.paneMode.isMultiGrid)
        #expect(restoredEngine.paneMode == .dual)

        // Even if re-seeded in landscape, iPhone normalizes it rather than rendering 9 panels
        let landscapeMulti = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid3x3), activePanel: .cell8, config: config)
        let lifecycle2 = TrainingSessionLifecycle(engine: landscapeMulti, coordinator: coordinator)
        let landscapeRenderer = ImageRenderer(
            content: TrainingView(
                lifecycle: lifecycle2,
                onExit: {},
                onSessionEnded: { _ in },
                onReplaySettlement: { _ in },
                deviceFamily: .phone
            )
            .frame(width: 844, height: 390)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.verticalSizeClass, .compact)
        )
        landscapeRenderer.scale = 1
        _ = landscapeRenderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(!landscapeMulti.paneMode.isMultiGrid)
        #expect(landscapeMulti.paneMode == .dual)

        // Legacy .single(.lower) restored on iPhone stays untouched
        let legacySingleEngine = Self.makeMultiPeriodEngine(paneMode: .single(.lower), activePanel: .lower)
        let lifecycle3 = TrainingSessionLifecycle(engine: legacySingleEngine, coordinator: coordinator)
        let singleRenderer = ImageRenderer(
            content: TrainingView(
                lifecycle: lifecycle3,
                onExit: {},
                onSessionEnded: { _ in },
                onReplaySettlement: { _ in },
                deviceFamily: .phone
            )
            .frame(width: 390, height: 844)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.verticalSizeClass, .regular)
        )
        singleRenderer.scale = 1
        _ = singleRenderer.uiImage
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(legacySingleEngine.paneMode == .single(.lower))
        #expect(legacySingleEngine.activePanel == .lower)

        // Pre-normalization ChartPanelsContainer on .phone renders dualPanelsView (upper+lower only) and never multiGridPanel
        let unnormalizedPhoneEngine = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid2x2), activePanel: .cell2, config: config)
        var renderedMultiGridContainer = false
        var mountedPhonePanels: Set<PanelId> = []
        let phonePanelsContainer = ChartPanelsContainer(
            engine: unnormalizedPhoneEngine,
            stylePanelVisible: false,
            scheme: .light,
            stylePanelPosition: .bottom,
            style: DrawingDefaultStyle(),
            styleEnabled: true,
            toolType: .horizontal,
            onStyleChange: { _ in },
            onSelectTool: { _ in },
            onTogglePosition: {},
            deviceFamily: .phone,
            multiGridPanel: { _ in
                renderedMultiGridContainer = true
                return AnyView(Color.clear)
            },
            upperPanel: {
                Color.clear
                    .frame(height: 150)
                    .preference(key: MultiGridPanelFramesKey.self, value: [.upper: CGRect(x: 0, y: 0, width: 390, height: 150)])
            },
            lowerPanel: {
                Color.clear
                    .frame(height: 150)
                    .preference(key: MultiGridPanelFramesKey.self, value: [.lower: CGRect(x: 0, y: 150, width: 390, height: 150)])
            }
        )
        .onPreferenceChange(MultiGridPanelFramesKey.self) { next in
            mountedPhonePanels = Set(next.keys)
        }
        .frame(width: 390, height: 600)
        let containerRenderer = ImageRenderer(content: phonePanelsContainer)
        containerRenderer.scale = 1
        #expect(containerRenderer.uiImage != nil)
        #expect(!renderedMultiGridContainer)
        #expect(mountedPhonePanels == [.upper, .lower])
    }

    @Test("iPad portrait 3x3 and 2x3 dark mode: no top/bottom bar overflow, equal column widths per row, and clear KLineView without gray haze")
    func iPadPortraitDarkModeOverflowEqualColumnsAndNoGrayHaze() throws {
        func collectViews<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
            var results: [T] = []
            if let match = root as? T {
                results.append(match)
            }
            for child in root.subviews {
                results.append(contentsOf: collectViews(of: type, in: child))
            }
            return results
        }

        func collectVisibleViewFrames(in root: UIView, rootCoordinateView: UIView) -> [CGRect] {
            guard !root.isHidden, root.alpha > 0.01 else { return [] }
            var rects: [CGRect] = []
            if root.bounds.width > 0.5, root.bounds.height > 0.5 {
                rects.append(root.convert(root.bounds, to: rootCoordinateView))
            }
            // Do not inspect internal sublayers/children of KLineView; check outer cell bounds and UI bars.
            if root is KLineView {
                return rects
            }
            for child in root.subviews {
                rects.append(contentsOf: collectVisibleViewFrames(in: child, rootCoordinateView: rootCoordinateView))
            }
            return rects
        }

        func hasSemiOpaqueGrayColor(_ color: UIColor?) -> Bool {
            guard let color else { return false }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
                return a > 0.01 && a < 0.99 && (r + g + b) / 3.0 > 0.02
            }
            return false
        }

        let cases: [(CGSize, MultiGridTemplate)] = [
            (CGSize(width: 744, height: 1133), .grid3x3),
            (CGSize(width: 834, height: 1194), .grid2x3)
        ]

        for (size, template) in cases {
            let config = MultiGridLayoutConfig(portraitTemplate: template, landscapeTemplate: template)
            let engine = Self.makeMultiPeriodEngine(
                paneMode: .multiGrid(template),
                activePanel: .upper,
                config: config
            )
            let coordinator = TrainingSessionCoordinator.preview()
            let lifecycle = TrainingSessionLifecycle(engine: engine, coordinator: coordinator)

            let hostedRoot = TrainingView(
                lifecycle: lifecycle,
                onExit: {},
                onSessionEnded: { _ in },
                onReplaySettlement: { _ in },
                deviceFamily: .padOrDesktop
            )
            .environment(\.colorScheme, .dark)
            .environment(\.horizontalSizeClass, .regular)
            .environment(\.verticalSizeClass, .regular)

            let hostVC = UIHostingController(rootView: hostedRoot)
            hostVC.overrideUserInterfaceStyle = .dark
            hostVC.view.frame = CGRect(origin: .zero, size: size)
            hostVC.view.setNeedsLayout()
            hostVC.view.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            hostVC.view.layoutIfNeeded()

            let fitted = hostVC.sizeThatFits(in: size)
            #expect(fitted.width <= size.width + 0.5)
            #expect(hostVC.view.bounds.size == size)

            // Every visible materialized subview must stay strictly inside [0, size.width]
            let allFrames = collectVisibleViewFrames(in: hostVC.view, rootCoordinateView: hostVC.view)
            for rect in allFrames {
                #expect(rect.minX >= -1.0)
                #expect(rect.maxX <= size.width + 1.0)
            }

            // Verify TrainingView renders cleanly on iPad portrait dark mode
            let trainingRenderer = ImageRenderer(content: hostedRoot.frame(width: size.width, height: size.height))
            trainingRenderer.scale = 1
            #expect(trainingRenderer.uiImage != nil)

            // Direct KLineView transparency & non-opaque guarantee
            let sampleKLine = KLineView(frame: CGRect(x: 0, y: 0, width: 240, height: 280))
            #expect(sampleKLine.isOpaque == false)
            #expect(sampleKLine.backgroundColor == nil || sampleKLine.backgroundColor == .clear)

            // If headless UIHostingController materialized KLineViews, validate every cell & ancestor too
            let klineViews = collectViews(of: KLineView.self, in: hostVC.view)
                .filter { !$0.isHidden && $0.bounds.width > 1 && $0.bounds.height > 1 }
            if !klineViews.isEmpty {
                #expect(klineViews.count == template.cellCount)
                var rowsByY: [(midY: CGFloat, frames: [CGRect])] = []
                for kline in klineViews {
                    #expect(kline.isOpaque == false)
                    #expect(kline.backgroundColor == nil || kline.backgroundColor == .clear)

                    var ancestor = kline.superview
                    while let current = ancestor, current !== hostVC.view {
                        #expect(!hasSemiOpaqueGrayColor(current.backgroundColor))
                        if let layerBg = current.layer.backgroundColor {
                            #expect(!hasSemiOpaqueGrayColor(UIColor(cgColor: layerBg)))
                        }
                        ancestor = current.superview
                    }

                    let frame = kline.convert(kline.bounds, to: hostVC.view)
                    if let idx = rowsByY.firstIndex(where: { abs($0.midY - frame.midY) <= 12 }) {
                        rowsByY[idx].frames.append(frame)
                    } else {
                        rowsByY.append((midY: frame.midY, frames: [frame]))
                    }
                }
                #expect(rowsByY.count == template.rows)
                for row in rowsByY {
                    #expect(row.frames.count == template.columns)
                    let firstWidth = try #require(row.frames.first?.width)
                    for frame in row.frames {
                        #expect(abs(frame.width - firstWidth) <= 1.0)
                    }
                }
            }

            // Deterministic MultiGridChartContainer equal-width GeometryReader & pixel-level dark-mode black check
            var reportedFrames: [PanelId: CGRect] = [:]
            let containerHeight: CGFloat = 880
            let container = ZStack {
                Color.black
                MultiGridChartContainer(
                    template: template,
                    paneMode: .multiGrid(template),
                    activePanel: .upper,
                    showsActivePanelHighlight: false,
                    cellPeriod: { engine.period(of: $0) },
                    onActivateCell: { _ in },
                    cellContent: { panel in
                        Color.clear.id(panel)
                    }
                )
            }
            .coordinateSpace(name: "chart")
            .onPreferenceChange(MultiGridPanelFramesKey.self) { next in
                reportedFrames = next
            }
            .frame(width: size.width, height: containerHeight)

            let renderer = ImageRenderer(content: container)
            renderer.scale = 1
            let renderedGridImage = try #require(renderer.uiImage)
            let cgGridImage = try #require(renderedGridImage.cgImage)
            #expect(reportedFrames.count == template.cellCount)

            // Sample pixel at center of each cell in rendered image: must be pure black (0,0,0), zero gray haze
            let bytesPerPixel = 4
            let widthPx = cgGridImage.width
            let heightPx = cgGridImage.height
            var pixelData = [UInt8](repeating: 0, count: widthPx * heightPx * bytesPerPixel)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(
                CGContext(
                    data: &pixelData,
                    width: widthPx,
                    height: heightPx,
                    bitsPerComponent: 8,
                    bytesPerRow: widthPx * bytesPerPixel,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            ctx.draw(cgGridImage, in: CGRect(x: 0, y: 0, width: widthPx, height: heightPx))

            for panel in template.panelIds {
                let rect = try #require(reportedFrames[panel])
                let cx = min(max(0, Int(rect.midX)), widthPx - 1)
                let cy = min(max(0, Int(rect.midY)), heightPx - 1)
                let offset = (cy * widthPx + cx) * bytesPerPixel
                let r = pixelData[offset]
                let g = pixelData[offset + 1]
                let b = pixelData[offset + 2]
                #expect(r <= 2 && g <= 2 && b <= 2)
            }

            for r in 0..<template.rows {
                let rowPanels = (0..<template.columns).map { c in
                    template.panelIds[r * template.columns + c]
                }
                let widths = rowPanels.compactMap { reportedFrames[$0]?.width }
                #expect(widths.count == template.columns)
                let baselineWidth = try #require(widths.first)
                for w in widths {
                    #expect(abs(w - baselineWidth) <= 1.0)
                }
                let totalRowWidth = widths.reduce(0, +) + CGFloat(max(0, template.columns - 1))
                #expect(abs(totalRowWidth - size.width) <= 1.5)
            }
        }
    }

    @Test("UIKit 键盘桥接：1-9 数字键直达多宫格活跃格切换，且 UITextField 聚焦时不抢占数字输入")
    func multiGridUIKitKeyboardBridgeNumericAndTextFieldIsolation() async throws {
        @MainActor
        final class SimulatedFirstResponderTextField: UITextField {
            var simulatedFirstResponder = false
            override var isFirstResponder: Bool { simulatedFirstResponder }
        }

        let engine = Self.makeMultiPeriodEngine(paneMode: .multiGrid(.grid3x3), activePanel: .upper)
        var dispatchedActions: [TrainingKeyboardAction] = []

        func makeShortcutContext(paneMode: PaneDisplayMode, isTextInputActive: Bool = false) -> TrainingKeyboardShortcutContext {
            TrainingKeyboardShortcutContext(
                canAdvance: true,
                canBuySell: true,
                canBuy: true,
                canSell: true,
                paneMode: paneMode,
                isTradeBoxOpen: false,
                hasCrosshair: false,
                isDrawingActive: false,
                isTextInputActive: isTextInputActive,
                hasBlockingModalOrAlert: false
            )
        }

        let controller = TrainingKeyboardShortcutHostController(
            context: makeShortcutContext(paneMode: engine.paneMode),
            onAction: { action in
                dispatchedActions.append(action)
                if case .selectActivePanel(let panel) = action {
                    engine.setActivePanel(panel)
                }
            }
        )
        controller.loadViewIfNeeded()

        let commands3x3 = try #require(controller.keyCommands)
        let expectedSpecialInputs: [String] = [
            " ", UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputEscape, "b", "s"
        ]
        for special in expectedSpecialInputs {
            #expect(commands3x3.contains { $0.input == special && $0.action != nil })
        }

        for digit in 1...9 {
            let key = "\(digit)"
            let cmd = try #require(
                commands3x3.first { $0.input == key && $0.modifierFlags == [] },
                "Missing UIKeyCommand for digit \(digit)"
            )
            let selector = try #require(cmd.action)
            controller.perform(selector, with: cmd)
            let expectedPanel = PanelId.allSlots[digit - 1]
            #expect(engine.activePanel == expectedPanel)
            #expect(engine.period(of: engine.activePanel) == engine.period(of: expectedPanel))
        }
        #expect(dispatchedActions.count == 9)

        // Switch to 2x2: digits 1..4 select upper/lower/cell2/cell3, while 5..9 are ignored safely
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
        controller.updateState(
            context: makeShortcutContext(paneMode: engine.paneMode),
            onAction: controller.onAction
        )
        let actionsBefore2x2 = dispatchedActions.count
        for digit in 1...4 {
            let cmd = try #require(commands3x3.first { $0.input == "\(digit)" && $0.modifierFlags == [] })
            let selector = try #require(cmd.action)
            controller.perform(selector, with: cmd)
            #expect(engine.activePanel == PanelId.allSlots[digit - 1])
        }
        #expect(dispatchedActions.count == actionsBefore2x2 + 4)

        for digit in 5...9 {
            let cmd = try #require(commands3x3.first { $0.input == "\(digit)" && $0.modifierFlags == [] })
            let selector = try #require(cmd.action)
            controller.perform(selector, with: cmd)
            #expect(engine.activePanel == .cell3)
        }
        #expect(dispatchedActions.count == actionsBefore2x2 + 4)

        // Focused UITextField receives digits without UIKit keyCommands intercepting or changing activePanel
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let textField = SimulatedFirstResponderTextField(frame: CGRect(x: 0, y: 0, width: 120, height: 36))
        container.addSubview(controller.view)
        container.addSubview(textField)
        controller.responderLookupRootProvider = { container }

        let cmd2 = try #require(commands3x3.first { $0.input == "2" && $0.modifierFlags == [] })
        let cmd2Selector = try #require(cmd2.action)
        let cmd3 = try #require(commands3x3.first { $0.input == "3" && $0.modifierFlags == [] })
        let cmd3Selector = try #require(cmd3.action)

        textField.simulatedFirstResponder = true
        #expect(controller.keyCommands == nil)
        textField.insertText("34")
        #expect(textField.text == "34")
        controller.perform(cmd3Selector, with: cmd3)
        #expect(engine.activePanel == .cell3)
        #expect(dispatchedActions.count == actionsBefore2x2 + 4)

        // Blur restores 1-9 keyCommands and dispatch resumes
        textField.simulatedFirstResponder = false
        let restoredCommands = try #require(controller.keyCommands)
        #expect((1...9).allSatisfy { d in restoredCommands.contains { $0.input == "\(d)" && $0.modifierFlags == [] } })
        controller.perform(cmd2Selector, with: cmd2)
        #expect(engine.activePanel == .lower)
        #expect(dispatchedActions.count == actionsBefore2x2 + 5)

        // SwiftUI-driven text input suppression also disables responder eligibility & keyCommands
        controller.updateState(
            context: makeShortcutContext(paneMode: engine.paneMode, isTextInputActive: true),
            onAction: controller.onAction
        )
        #expect(!controller.canBecomeFirstResponder)
        #expect(controller.keyCommands == nil)
        let cmd4 = try #require(commands3x3.first { $0.input == "4" && $0.modifierFlags == [] })
        let cmd4Selector = try #require(cmd4.action)
        controller.perform(cmd4Selector, with: cmd4)
        #expect(engine.activePanel == .lower)
        #expect(dispatchedActions.count == actionsBefore2x2 + 5)

        // Post-blur TradeBox dismissal race: SwiftUI clears isTextInputActive while UITextField is still resigning,
        // then UITextField tears down & posts textDidEndEditingNotification -> deferred responder re-claim recovers.
        textField.simulatedFirstResponder = true
        controller.updateState(
            context: makeShortcutContext(paneMode: engine.paneMode, isTextInputActive: false),
            onAction: controller.onAction
        )
        let attemptsBeforeBlur = controller.responderClaimAttempts
        try await Task.sleep(for: .milliseconds(30))
        #expect(controller.responderClaimAttempts == attemptsBeforeBlur)
        #expect(controller.keyCommands == nil)

        textField.simulatedFirstResponder = false
        NotificationCenter.default.post(name: UITextField.textDidEndEditingNotification, object: textField)
        try await Task.sleep(for: .milliseconds(50))
        #expect(controller.responderClaimAttempts > attemptsBeforeBlur)
        #expect(controller.keyCommands != nil)
        controller.perform(cmd3Selector, with: cmd3)
        #expect(engine.activePanel == .cell2)
        #expect(dispatchedActions.count == actionsBefore2x2 + 6)
    }

    @Test("Block 6: multi-grid cell fused top bar tap triggers zoom instead of border-only activation, with compact reserves")
    func multiGridCellFusedTopBarTapZoomsAndDrawsCompact() throws {
        let engine = Self.makeMultiPeriodEngine(
            paneMode: .multiGrid(.grid3x3),
            activePanel: .upper,
            config: MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        )
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 220)
        let view = KLineView(frame: bounds)
        var toggleCount = 0
        var activateCount = 0
        let coord = ChartContainerView(
            panel: .cell4,
            engine: engine,
            drawingTapBridge: nil,
            onTogglePane: { toggleCount += 1 },
            onActivatePanel: { activateCount += 1 }
        ).makeCoordinator()
        coord.attach(to: view)
        coord.sync(
            panel: .cell4,
            engine: engine,
            view: view,
            onTogglePane: { toggleCount += 1 },
            onActivatePanel: { activateCount += 1 }
        )
        coord.rebuildRenderState(bounds: bounds)

        #expect(coord.topBarStyle == MainLegendTopBarStyle.fusedLeadingPeriodTrailingToggle)
        #expect(view.showsFusedTopBar == true)
        #expect(view.isCompactMultiGridLegend == true)

        let legend = try #require(view.renderState.indicatorLegend)
        #expect(legend.mainScrollRect.minX == 42)
        #expect(legend.toggleIconRect.width == 38)

        // Tapping empty space in top bar AND trailing corner both trigger zoom immediately without border-only miss
        coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: legend.topBarRect.midX, y: legend.topBarRect.midY))
        coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: legend.toggleIconRect.midX, y: legend.toggleIconRect.midY))
        #expect(toggleCount == 2)
        #expect(activateCount == 0)

        // Tapping chart plot body below top bar activates the panel instead
        coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: bounds.midX, y: bounds.midY + 20))
        #expect(toggleCount == 2)
        #expect(activateCount == 1)

        // Render pass succeeds with fused compact top bar (leading period + trailing ⤢)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in
            view.layer.render(in: UIGraphicsGetCurrentContext()!)
        }
        #expect(image.size == bounds.size)
    }

    @Test("Block 7: sticky crosshair clamping across bounds resize preserves compact multi-grid legend reserves")
    func stickyCrosshairClampPreservesCompactMultiGridLegend() throws {
        let engine = Self.makeMultiPeriodEngine(
            paneMode: .multiGrid(.grid3x3),
            activePanel: .cell4,
            config: MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        )
        let initialBounds = CGRect(x: 0, y: 0, width: 380, height: 260)
        let view = KLineView(frame: initialBounds)
        let coord = ChartContainerView(
            panel: .cell4,
            engine: engine,
            drawingTapBridge: nil,
            onTogglePane: {},
            onActivatePanel: {}
        ).makeCoordinator()
        coord.attach(to: view)
        coord.sync(panel: .cell4, engine: engine, view: view, onTogglePane: {}, onActivatePanel: {})
        coord.rebuildRenderState(bounds: initialBounds)

        // Activate sticky crosshair near the right plot edge so shrinking bounds forces clamping
        let initialPlot = view.renderState.viewport.mainChartFrame
        let edgePoint = CGPoint(x: initialPlot.maxX - 8, y: initialPlot.midY)
        coord.enterCrosshair(at: edgePoint)
        #expect(coord.crosshairActive == true)

        let shrunkBounds = CGRect(x: 0, y: 0, width: 220, height: 180)
        view.frame = shrunkBounds
        coord.rebuildRenderState(bounds: shrunkBounds)

        let legend = try #require(view.renderState.indicatorLegend)
        #expect(view.isCompactMultiGridLegend == true)
        #expect(legend.mainScrollRect.minX == 42)
        #expect(legend.toggleIconRect == CGRect(x: 182, y: 0, width: 38, height: 24))
    }
}
#endif
