import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("TrainingEnginePeriodPaneTests")
struct TrainingEnginePeriodPaneTests {

    static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    static func makeMultiPeriodCandles(
        periods: [Period] = PeriodPaneConfig.allPeriodsSmallToLarge,
        count: Int = 200
    ) -> [Period: [KLineCandle]] {
        var result: [Period: [KLineCandle]] = [:]
        for p in periods {
            let list = (0..<count).map { idx in
                KLineCandle(
                    period: p,
                    datetime: Int64(idx) * 3600,
                    open: 100,
                    high: 102,
                    low: 98,
                    close: 100 + Double(idx % 5),
                    volume: 100,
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
            result[p] = list
        }
        return result
    }

    static func makeEngine(
        periods: [Period] = PeriodPaneConfig.allPeriodsSmallToLarge,
        order: [Period] = PeriodPaneConfig.commonPreset,
        paneMode: PaneDisplayMode = .dual,
        activePanel: PanelId = .lower,
        singleReturnSide: PanelId = .lower,
        upper: Period = .m60,
        lower: Period = .daily,
        mode: TrainingEngine.FlowInput = .normal(fees: fees, maxTick: 199),
        boundsBoth: Bool = true
    ) throws -> TrainingEngine {
        let engine = try TrainingEngine.make(
            mode,
            allCandles: makeMultiPeriodCandles(periods: periods),
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: upper,
            initialLowerPeriod: lower,
            initialSessionPeriodOrder: order,
            initialPaneMode: paneMode,
            initialActivePanel: activePanel,
            initialSinglePaneReturnSide: singleReturnSide
        )
        let rect = CGRect(x: 0, y: 0, width: 360, height: 300)
        switch paneMode {
        case .dual:
            if boundsBoth {
                engine.recordRenderBounds(rect, panel: .upper)
                engine.recordRenderBounds(rect, panel: .lower)
            }
        case .single(let side):
            engine.recordRenderBounds(rect, panel: side)
        case .multiGrid(let template):
            for panel in template.panelIds {
                engine.recordRenderBounds(rect, panel: panel)
            }
        }
        return engine
    }

    private func makeEngine(
        periods: [Period] = PeriodPaneConfig.allPeriodsSmallToLarge,
        order: [Period] = PeriodPaneConfig.commonPreset,
        paneMode: PaneDisplayMode = .dual,
        activePanel: PanelId = .lower,
        singleReturnSide: PanelId = .lower,
        upper: Period = .m60,
        lower: Period = .daily,
        mode: TrainingEngine.FlowInput = .normal(fees: fees, maxTick: 199),
        boundsBoth: Bool = true
    ) throws -> TrainingEngine {
        try Self.makeEngine(
            periods: periods,
            order: order,
            paneMode: paneMode,
            activePanel: activePanel,
            singleReturnSide: singleReturnSide,
            upper: upper,
            lower: lower,
            mode: mode,
            boundsBoth: boundsBoth
        )
    }

    @Test("togglePaneMode updates dual/single, activePanel, singlePaneReturnSide, revision, and D31 anchors")
    func togglePaneMode_dualToSingle_preservesAnchors() throws {
        let engine = try makeEngine()
        engine.beginDrawingSession(tool: .trend)
        #expect(engine.drawingSession.drawingModeActive)

        let anchor = DrawingAnchor(period: .m60, candleIndex: 10, price: 100)
        engine.drawingSession.addAnchor(anchor, panel: .upper)
        let revBefore = engine.periodStateRevision

        let outcome1 = engine.togglePaneMode(for: .upper)
        #expect(outcome1 == .switched(.single(.upper)))
        #expect(engine.paneMode == .single(.upper))
        #expect(engine.activePanel == .upper)
        #expect(engine.singlePaneReturnSide == .upper)
        #expect(engine.periodStateRevision == revBefore + 1)
        #expect(engine.drawingSession.pendingAnchors.count == 1)

        // Return immediately to dual on same upper side without swiping
        let outcome2 = engine.togglePaneMode(for: .upper)
        #expect(outcome2 == .switched(.dual))
        #expect(engine.paneMode == .dual)
        #expect(engine.upperPanel.period == .m60)
        #expect(engine.lowerPanel.period == .daily)
        #expect(engine.activePanel == .upper)
        #expect(engine.drawingSession.pendingAnchors.count == 1)
    }

    @Test("single -> dual after vertical swipes pairs current visible period with adjacent neighbor respecting returnSide & edge clamping")
    func singleSwipe_thenReturnToDual_autoPairsNeighbors() throws {
        let order: [Period] = [.m15, .m60, .daily, .weekly]
        let engine = try makeEngine(order: order, upper: .m60, lower: .daily)

        // Enter single via upper (.m60)
        #expect(engine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        // Swipe toLarger twice: .m60 -> .daily -> .weekly (lastIndex == 3)
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(engine.upperPanel.period == .daily)
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(engine.upperPanel.period == .weekly)

        // Returning from last index clamps to (.daily, .weekly) and lands activePanel on .lower
        #expect(engine.togglePaneMode(for: .upper) == .switched(.dual))
        #expect(engine.upperPanel.period == .daily)
        #expect(engine.lowerPanel.period == .weekly)
        #expect(engine.activePanel == .lower)
        #expect(engine.singlePaneReturnSide == .lower)

        // Now enter single via lower (.weekly) and swipe down twice to .m15 (index 0)
        #expect(engine.togglePaneMode(for: .lower) == .switched(.single(.lower)))
        engine.switchPeriodCombo(direction: .toSmaller)
        #expect(engine.lowerPanel.period == .daily)
        engine.switchPeriodCombo(direction: .toSmaller)
        #expect(engine.lowerPanel.period == .m60)
        engine.switchPeriodCombo(direction: .toSmaller)
        #expect(engine.lowerPanel.period == .m15)

        // Returning from index 0 clamps to (.m15, .m60) and lands activePanel on .upper
        #expect(engine.togglePaneMode(for: .lower) == .switched(.dual))
        #expect(engine.upperPanel.period == .m15)
        #expect(engine.lowerPanel.period == .m60)
        #expect(engine.activePanel == .upper)
    }

    @Test("Only 1 available period stays .single(.upper) and returns .stayedSingleOnlyOnePeriod")
    func onlyOneAvailablePeriod_toggleStaysSingle() throws {
        let engine = try makeEngine(
            periods: [.m3],
            order: [.m3],
            paneMode: .single(.upper),
            activePanel: .upper,
            singleReturnSide: .upper,
            upper: .m3,
            lower: .m3,
            boundsBoth: false
        )
        #expect(engine.togglePaneMode(for: .upper) == .stayedSingleOnlyOnePeriod)
        #expect(engine.paneMode == .single(.upper))
        #expect(engine.activePanel == .upper)
    }

    @Test("switchPeriodCombo follows custom large-to-small order and preserves D31 boundary no-op")
    func switchPeriodCombo_customLargeToSmallOrder_andD31NoOp() throws {
        let customOrder: [Period] = [.monthly, .daily, .m60, .m15]
        let engine = try makeEngine(
            order: customOrder,
            upper: .monthly,
            lower: .daily
        )
        engine.beginDrawingSession(tool: .trend)
        let anchor = DrawingAnchor(period: .monthly, candleIndex: 5, price: 100)
        engine.drawingSession.addAnchor(anchor, panel: .upper)

        // Already at first pair (monthly, daily): toSmaller at index 0 is boundary no-op -> preserves anchor
        engine.switchPeriodCombo(direction: .toSmaller)
        #expect(engine.upperPanel.period == .monthly)
        #expect(engine.lowerPanel.period == .daily)
        #expect(engine.drawingSession.pendingAnchors.count == 1)

        // Real transition toLarger -> (daily, m60): clears pending anchor, re-arms both
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(engine.upperPanel.period == .daily)
        #expect(engine.lowerPanel.period == .m60)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)
        #expect(engine.drawingSession.drawingModeActive)
        #expect(engine.isDrawingActive(on: .upper))
        #expect(engine.isDrawingActive(on: .lower))
    }

    @Test("applySessionPeriodOrder & resetSessionPeriodOrderToGlobal live-update session and filter v2 missing periods")
    func applyAndResetOrder_v2Filter() throws {
        let v2Periods: [Period] = [.m3, .m15, .m60, .daily, .weekly, .monthly]
        let engine = try makeEngine(
            periods: v2Periods,
            order: [.m3, .m15, .m60, .daily, .weekly, .monthly],
            upper: .m60,
            lower: .daily
        )
        // Desired order includes v3-only periods (.m1, .m5, .m30) -> filtered out gracefully
        engine.applySessionPeriodOrder([.m1, .weekly, .daily, .m5, .m30, .m15])
        #expect(engine.sessionPeriodOrder == [.weekly, .daily, .m15])
        // (.m60, .daily) is no longer adjacent -> reconciled around activePanel (.lower = .daily -> .weekly/.daily)
        #expect(engine.upperPanel.period == .weekly)
        #expect(engine.lowerPanel.period == .daily)

        let globalConfig = PeriodPaneConfig(
            enabledOrder: [.m3, .m15, .m60, .daily],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .m15, lower: .m60),
            defaultSinglePeriod: .daily
        )
        engine.resetSessionPeriodOrderToGlobal(globalConfig)
        #expect(engine.sessionPeriodOrder == [.m3, .m15, .m60, .daily])
        #expect(engine.upperPanel.period == .m15)
        #expect(engine.lowerPanel.period == .m60)
    }

    @Test("stepReviewForward locks to visiblePanel in .single mode and keeps dual fallback")
    func stepReviewForward_singleVsDual() throws {
        let rec = TrainingRecord(
            id: 1,
            trainingSetFilename: "s.sqlite",
            createdAt: 1,
            stockCode: "000001",
            stockName: "Test",
            startYear: 2020,
            startMonth: 1,
            totalCapital: 100_000,
            profit: 0,
            returnRate: 0,
            maxDrawdown: 0,
            buyCount: 0,
            sellCount: 0,
            feeSnapshot: Self.fees,
            finalTick: 99
        )
        // Make upper=.m60, lower=.daily where candles are indexed 0..199 and each candle spans 1 atomic bar in fixture,
        // or use explicit multi-bar daily candles to differentiate steps!
        var candles = Self.makeMultiPeriodCandles(periods: [.m3, .m15, .m60, .daily], count: 100)
        candles[.daily] = (0..<10).map { i in
            KLineCandle(
                period: .daily,
                datetime: Int64(i) * 86400,
                open: 100, high: 101, low: 99, close: 100,
                volume: 1, amount: nil, ma66: nil,
                bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: i,
                endGlobalIndex: i * 10 + 9
            )
        }
        let reviewEngine = try TrainingEngine.make(
            .review(record: rec, startTick: 0),
            allCandles: candles,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m60,
            initialLowerPeriod: .daily,
            initialSessionPeriodOrder: [.m3, .m15, .m60, .daily],
            initialPaneMode: .single(.lower),
            initialActivePanel: .lower,
            initialSinglePaneReturnSide: .lower
        )

        // Even if stepReviewForward() or stepReviewForward(panel: .upper) is called in .single(.lower),
        // it advances strictly by .lower (.daily -> tick 9), not .upper (.m60 -> tick 1).
        reviewEngine.stepReviewForward()
        #expect(reviewEngine.tick.globalTickIndex == 9)

        reviewEngine.stepReviewForward(panel: .upper)
        #expect(reviewEngine.tick.globalTickIndex == 19)
    }

    @Test("Single-pane drawing arms visible panel bounds and auto-arms hidden panel on dual return")
    func singlePaneDrawing_armsAndAutoArmsHiddenPanelOnReturnToDual() throws {
        // Start directly in .single(.upper); .lower has .zero bounds initially
        let engine = try makeEngine(
            paneMode: .single(.upper),
            activePanel: .upper,
            singleReturnSide: .upper,
            upper: .m60,
            lower: .daily,
            boundsBoth: false
        )
        #expect(!engine.isDrawingActive(on: .lower))

        engine.beginDrawingSession(tool: .horizontal)
        #expect(engine.drawingSession.drawingModeActive)
        #expect(engine.isDrawingActive(on: .upper))
        #expect(!engine.isDrawingActive(on: .lower))

        // Toggle back to .dual before SwiftUI has rendered .lower yet (bounds still .zero): must NOT cancel session!
        let outcome = engine.togglePaneMode(for: .upper)
        #expect(outcome == .switched(.dual))
        #expect(engine.drawingSession.drawingModeActive)
        #expect(engine.isDrawingActive(on: .upper))
        #expect(!engine.isDrawingActive(on: .lower))

        // SwiftUI mounts .lower ChartContainerView and calls recordRenderBounds -> auto-arms .lower!
        engine.recordRenderBounds(CGRect(x: 0, y: 0, width: 360, height: 300), panel: .lower)
        #expect(engine.isDrawingActive(on: .lower))
    }

    private func makeTestMapper() -> CoordinateMapper {
        CoordinateMapper(
            viewport: ChartViewport(
                startIndex: 0,
                visibleCount: 80,
                pixelShift: 0,
                geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
                priceRange: PriceRange(min: 90, max: 110),
                mainChartFrame: CGRect(x: 0, y: 0, width: 360, height: 300)
            ),
            displayScale: 2.0
        )
    }

    @Test("togglePaneMode commits text edit when its panel is hidden, preserves it when panel remains visible")
    func togglePaneMode_dualToSingle_handlesActiveTextEdit() throws {
        let engine = try makeEngine(upper: .m60, lower: .daily)
        engine.beginDrawingSession(tool: .text)
        engine.drawingSession.setViewportMapper(makeTestMapper(), panel: .lower)
        let anchor = DrawingAnchor(period: .daily, candleIndex: 5, price: 100)
        engine.drawingSession.beginTextCreation(
            panel: .lower,
            anchor: anchor,
            tailAnchor: nil,
            style: DrawingTextDefaultStyle()
        )
        engine.drawingSession.updateTextDraft("Hidden Note")
        #expect(engine.drawingSession.isTextEditingActive)

        // Switching to .upper hides .lower -> must commit/close .lower text edit
        #expect(engine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        #expect(engine.drawingSession.activeTextEdit == nil)
        #expect(engine.drawings.contains { $0.text == "Hidden Note" && $0.period == .daily })

        // Return to dual and open text edit on .upper; switching to .upper keeps .upper visible -> stays active
        #expect(engine.togglePaneMode(for: .upper) == .switched(.dual))
        let upperAnchor = DrawingAnchor(period: .m60, candleIndex: 8, price: 102)
        engine.drawingSession.beginTextCreation(
            panel: .upper,
            anchor: upperAnchor,
            tailAnchor: nil,
            style: DrawingTextDefaultStyle()
        )
        #expect(engine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        #expect(engine.drawingSession.activeTextEdit?.panel == .upper)
    }

}

@MainActor
@Suite("TrainingEngineD15SessionModeTests")
struct TrainingEngineD15SessionModeTests {

    @Test("D1.5: unified single-pane supports bar tap, vertical swipe, return to dual, and global reset")
    func singleLayoutModeFlagsAndTransitions() throws {
        let order: [Period] = [.m15, .m60, .daily, .weekly]
        let engine = try TrainingEnginePeriodPaneTests.makeEngine(order: order, upper: .m60, lower: .daily)
        #expect(engine.paneMode == .dual)
        #expect(engine.availableSessionPeriodOrder == order)

        #expect(engine.togglePaneMode(for: .lower) == .switched(.single(.lower)))
        #expect(engine.visibleSinglePanePeriod == .daily)

        // Single-finger vertical swipe still steps periods when in single-pane
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(engine.lowerPanel.period == .weekly)

        // Clicking period chip selects directly and keeps hidden panel distinct
        engine.selectSinglePanePeriod(.m60)
        #expect(engine.lowerPanel.period == .m60)
        #expect(engine.upperPanel.period != engine.lowerPanel.period)

        // Return to dual pairs around current visible period (.m60)
        #expect(engine.togglePaneMode(for: .lower) == .switched(.dual))
        #expect(engine.upperPanel.period == .m15)
        #expect(engine.lowerPanel.period == .m60)

        let globalSingleCfg = PeriodPaneConfig(
            enabledOrder: [.m15, .m60, .daily],
            defaultPaneMode: .single,
            defaultDualPair: PeriodPair(upper: .m15, lower: .m60),
            defaultSinglePeriod: .m60
        )
        engine.resetSessionPeriodOrderToGlobal(globalSingleCfg)
        #expect(engine.paneMode == .single(.upper))
        #expect(engine.upperPanel.period == .m60)
        #expect(engine.upperPanel.period != engine.lowerPanel.period)

        // Resetting into single mode still allows toggling back to dual
        #expect(engine.togglePaneMode(for: .upper) == .switched(.dual))
    }

    @Test("D1.5: selectSinglePanePeriod and single vertical swipe preserve hidden panel distinctness & D31 invariants")
    func singlePeriodTransitions_distinctHiddenAndD31() throws {
        let order: [Period] = [.m15, .m60, .daily]
        let engine = try TrainingEnginePeriodPaneTests.makeEngine(
            order: order,
            paneMode: .single(.upper),
            activePanel: .upper,
            singleReturnSide: .upper,
            upper: .m15,
            lower: .m60
        )
        engine.beginDrawingSession(tool: .trend)
        let anchor = DrawingAnchor(period: .m15, candleIndex: 4, price: 100)
        engine.drawingSession.addAnchor(anchor, panel: .upper)

        // Same period selection and disabled period selection are D31 no-ops: keep pending anchor
        #expect(engine.visibleSinglePanePeriod == .m15)
        engine.selectSinglePanePeriod(.m15)
        engine.selectSinglePanePeriod(.m5)
        #expect(engine.visibleSinglePanePeriod == .m15)
        #expect(engine.drawingSession.pendingAnchors.count == 1)

        // Switching to current hidden period shifts hidden panel to adjacentNeighbor so upper != lower
        engine.selectSinglePanePeriod(.m60)
        #expect(engine.upperPanel.period == .m60)
        #expect(engine.lowerPanel.period != .m60)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)

        // Swiping vertically in single mode also keeps hidden panel distinct
        engine.switchPeriodCombo(direction: .toSmaller)
        #expect(engine.upperPanel.period == .m15)
        #expect(engine.lowerPanel.period != .m15)
    }

    @Test("D1.5: 1 available period stays .single(.upper) across reset and togglePaneMode")
    func onlyOnePeriod_resetAndToggleStaySingle() throws {
        let engine = try TrainingEngine.make(
            .normal(fees: TrainingEnginePeriodPaneTests.fees, maxTick: 199),
            allCandles: TrainingEnginePeriodPaneTests.makeMultiPeriodCandles(periods: [.m3]),
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m3,
            initialSessionPeriodOrder: [.m3],
            initialPaneMode: .single(.upper),
            initialActivePanel: .upper,
            initialSinglePaneReturnSide: .upper
        )
        #expect(engine.togglePaneMode(for: .upper) == .stayedSingleOnlyOnePeriod)
        #expect(engine.paneMode == .single(.upper))
        engine.resetSessionPeriodOrderToGlobal(PeriodPaneConfig.default)
        #expect(engine.paneMode == .single(.upper))
    }

    @Test("D1.6.2 previewPanelStatesAfterStep computes target snapshots read-only and respects boundaries")
    @MainActor
    func d162PreviewPanelStatesReadOnly() throws {
        let engine = try TrainingEnginePeriodPaneTests.makeEngine(
            order: [.m3, .m15, .m60, .daily],
            paneMode: .dual,
            upper: .m3,
            lower: .m15
        )
        engine.beginDrawingSession(tool: .horizontal)
        engine.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 5, price: 100), panel: .upper)
        let beforeUpper = engine.upperPanel
        let beforeLower = engine.lowerPanel
        let beforeTick = engine.tick
        let beforeRevision = engine.periodStateRevision
        let beforePending = engine.drawingSession.pendingAnchors.count

        // At start boundary (m3/m15), stepping .toSmaller returns nil.
        #expect(engine.previewPanelStatesAfterStep(.toSmaller) == nil)

        // Stepping .toLarger predicts (m15, m60) without mutating any engine state.
        let nextPreview = try #require(engine.previewPanelStatesAfterStep(.toLarger))
        #expect(nextPreview.upper.period == .m15)
        #expect(nextPreview.lower.period == .m60)

        // Engine state, pending anchors, and revision remain strictly unmutated.
        #expect(engine.upperPanel == beforeUpper)
        #expect(engine.lowerPanel == beforeLower)
        #expect(engine.tick == beforeTick)
        #expect(engine.periodStateRevision == beforeRevision)
        #expect(engine.drawingSession.pendingAnchors.count == beforePending)

        // RenderStateBuilder.make with panelStateOverride builds candles for target period without touching engine.
        let bounds = CGRect(x: 0, y: 0, width: 390, height: 280)
        let previewRender = RenderStateBuilder.make(
            engine: engine,
            panel: .lower,
            bounds: bounds,
            panelStateOverride: nextPreview.lower,
            previewPanelPeriods: (nextPreview.upper.period, nextPreview.lower.period)
        )
        #expect(previewRender.panel.period == .m60)
        #expect(!previewRender.visibleCandles.isEmpty)
        #expect(previewRender.visibleCandles.first?.period == .m60)
        #expect(engine.lowerPanel == beforeLower)
    }

    @Test("R2：canSwitchPeriodCombo 与 canSelectSinglePanePeriod 为只读边界判定，零副作用")
    @MainActor
    func readOnlyPeriodSwitchBoundaryQueriesHaveNoSideEffects() throws {
        let dualEngine = try TrainingEnginePeriodPaneTests.makeEngine(
            order: [.m3, .m15, .m60, .daily],
            paneMode: .dual,
            upper: .m3,
            lower: .m15
        )
        dualEngine.beginDrawingSession(tool: .polyline)
        dualEngine.drawingSession.addAnchor(DrawingAnchor(period: .m3, candleIndex: 5, price: 100), panel: .upper)
        let dualRevBefore = dualEngine.periodStateRevision
        let dualPendingBefore = dualEngine.drawingSession.pendingAnchors.count

        #expect(dualEngine.canSwitchPeriodCombo(direction: .toSmaller) == false)
        #expect(dualEngine.canSwitchPeriodCombo(direction: .toLarger) == true)
        // 双屏状态下不可走单屏点选切周期
        #expect(dualEngine.canSelectSinglePanePeriod(.m60) == false)
        #expect(dualEngine.periodStateRevision == dualRevBefore)
        #expect(dualEngine.drawingSession.pendingAnchors.count == dualPendingBefore)

        let singleEngine = try TrainingEnginePeriodPaneTests.makeEngine(
            order: [.m3, .m15, .m60, .daily],
            paneMode: .single(.upper),
            upper: .m15,
            lower: .m60
        )
        singleEngine.beginDrawingSession(tool: .polyline)
        singleEngine.drawingSession.addAnchor(DrawingAnchor(period: .m15, candleIndex: 5, price: 100), panel: .upper)
        let singleRevBefore = singleEngine.periodStateRevision
        let singlePendingBefore = singleEngine.drawingSession.pendingAnchors.count

        // 同周期或未启用周期返回 false；可用其它周期返回 true
        #expect(singleEngine.canSelectSinglePanePeriod(.m15) == false)
        #expect(singleEngine.canSelectSinglePanePeriod(.m5) == false)
        #expect(singleEngine.canSelectSinglePanePeriod(.m60) == true)
        #expect(singleEngine.canSelectSinglePanePeriod(.daily) == true)
        #expect(singleEngine.periodStateRevision == singleRevBefore)
        #expect(singleEngine.drawingSession.pendingAnchors.count == singlePendingBefore)
    }
}
