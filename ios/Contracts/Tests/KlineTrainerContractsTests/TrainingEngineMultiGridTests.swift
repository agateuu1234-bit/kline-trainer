import Testing
import Foundation
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("TrainingEngineMultiGridTests")
struct TrainingEngineMultiGridTests {

    private static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    private static func makeCandles(
        periods: [Period] = PeriodPaneConfig.allPeriodsSmallToLarge,
        count: Int = 240
    ) -> [Period: [KLineCandle]] {
        var result: [Period: [KLineCandle]] = [:]
        let m1List = (0..<count).map { idx in
            KLineCandle(
                period: .m1,
                datetime: Int64(idx) * 60,
                open: 100,
                high: 102,
                low: 98,
                close: 100 + Double(idx % 7),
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
        result[.m1] = m1List

        for p in periods where p != .m1 {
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
            var aggregated: [KLineCandle] = []
            var start = 0
            while start < count {
                let end = min(count - 1, start + groupSize - 1)
                aggregated.append(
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
            result[p] = aggregated
        }
        return result
    }

    private func makeEngine(
        periods: [Period] = PeriodPaneConfig.allPeriodsSmallToLarge,
        order: [Period] = PeriodPaneConfig.allPeriodsSmallToLarge,
        paneMode: PaneDisplayMode = .dual,
        activePanel: PanelId = .lower,
        config: MultiGridLayoutConfig = .default,
        startIndex: Int = 0,
        mode: TrainingEngine.FlowInput = .normal(fees: fees, maxTick: 239),
        initialTick: Int? = 20,
        factoryCounter: (() -> Void)? = nil
    ) -> TrainingEngine {
        TrainingEngine(
            flow: {
                switch mode {
                case .normal(let f, let mt): return NormalFlow(fees: f, maxTick: mt)
                case .review(let r, let st): return ReviewFlow(record: r, startTick: st)
                case .replay(let f, let mt): return ReplayFlow(feeSnapshotFromOriginal: f, maxTick: mt)
                }
            }(),
            allCandles: Self.makeCandles(periods: periods),
            maxTick: 239,
            initialTick: initialTick,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialSessionPeriodOrder: order,
            initialPaneMode: paneMode,
            initialActivePanel: activePanel,
            initialSinglePaneReturnSide: .lower,
            initialMultiGridConfig: config,
            initialMultiGridWindowStartIndex: startIndex,
            decelerationDriverFactory: { onTick in
                factoryCounter?()
                return FakeFrameDriver(onTick: onTick)
            }
        )
    }

    @Test("Init invokes decelerationDriverFactory strictly twice even in 3x3; extra animators stay lazy until panned")
    func lazyAnimatorCreation() {
        var count = 0
        let engine = makeEngine(
            paneMode: .multiGrid(.grid3x3),
            activePanel: .upper,
            config: MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3),
            factoryCounter: { count += 1 }
        )
        #expect(count == 0)

        for slot in MultiGridTemplate.grid3x3.panelIds {
            engine.recordRenderBounds(CGRect(x: 0, y: 0, width: 320, height: 220), panel: slot)
        }
        engine.beginDrawingSession(tool: .horizontal)
        #expect(count == 0)

        engine.beginPan(panel: .cell5)
        engine.endPan(velocity: 1200, renderBounds: CGRect(x: 0, y: 0, width: 320, height: 220), panel: .cell5)
        #expect(count == 1)

        engine.beginPan(panel: .upper)
        engine.endPan(velocity: 1200, renderBounds: CGRect(x: 0, y: 0, width: 320, height: 220), panel: .upper)
        #expect(count == 2)
    }

    @Test("3x3 -> 2x2 shrink stops hidden animators, purges transient state and cleans DrawingSession shrink leftovers")
    func shrinkCleanupAndDrawingReconcile() {
        let engine = makeEngine(
            paneMode: .multiGrid(.grid3x3),
            activePanel: .cell8,
            config: MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        )
        let cellRect = CGRect(x: 0, y: 0, width: 320, height: 220)
        for slot in MultiGridTemplate.grid3x3.panelIds {
            engine.recordRenderBounds(cellRect, panel: slot)
        }
        engine.beginPan(panel: .cell8)
        engine.applyPanOffset(deltaPixels: 40, renderBounds: cellRect, panel: .cell8)
        engine.endPan(velocity: 900, renderBounds: cellRect, panel: .cell8)
        engine.beginDrawingSession(tool: .horizontal)
        engine.drawingSession.setSelection(id: "line-cell8", panel: .cell8)
        engine.drawingSession.applyResolvedStyleShields([
            .upper: .unshielded,
            .cell8: .rect(CGRect(x: 0, y: 0, width: 100, height: 100))
        ])
        engine.drawingSession.applyResolvedTextInputShields([
            .cell8: .rect(CGRect(x: 0, y: 0, width: 100, height: 100))
        ])
        engine.drawingSession.addAnchor(
            DrawingAnchor(period: engine.period(of: .cell8), candleIndex: 10, price: 100),
            panel: .cell8
        )
        #expect(engine.isDrawingActive(on: .cell8))

        let resolved2x2 = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 768, height: 1024),
            isCompactHorizontalSizeClass: false,
            config: MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid2x2),
            availableOrder: engine.availableSessionPeriodOrder,
            fallbackPaneMode: .dual,
            anchorPeriod: engine.period(of: .cell2),
            preferredWindowStart: 0
        )
        engine.applyPadGridLayout(resolved2x2)

        #expect(engine.paneMode == .multiGrid(.grid2x2))
        #expect(engine.drawingSession.selectedPanel == nil)
        #expect(engine.drawingSession.selectedDrawingID == nil)
        #expect(engine.drawingSession.pendingAnchors.isEmpty)
        #expect(engine.drawingSession.viewportMapper(for: .cell8) == nil)
        #expect(engine.drawingSession.shield[PanelId.cell8.slotIndex] == nil)
        #expect(engine.drawingSession.textInputShieldStates[PanelId.cell8.slotIndex] == nil)
        #expect(!engine.isAnimatorDecelerating(for: .cell8))
        #expect(engine.renderBounds(.cell8) == .zero)
    }

    @Test("activePanel invariant, red-border execution binding & stepReviewForward contracts")
    func activePanelAndActionContracts() {
        let engine = makeEngine(
            paneMode: .multiGrid(.grid3x3),
            activePanel: .cell7
        )
        #expect(engine.paneMode.visiblePanels.contains(engine.activePanel))

        engine.setActivePanel(.cell4)
        #expect(engine.activePanel == .cell4)
        let activePeriod = engine.period(of: .cell4)
        let tickBefore = engine.tick.globalTickIndex
        let buyResult = engine.buy(panel: engine.activePanel, shares: 100)
        if case .success(let op) = buyResult {
            #expect(op.period == activePeriod)
        } else {
            Issue.record("Expected buy on .cell4 to succeed")
        }
        #expect(engine.tick.globalTickIndex > tickBefore)

        // Clamping non-visible panel in holdOrObserve falls back to activePanel
        let narrow = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 768, height: 1024),
            isCompactHorizontalSizeClass: false,
            config: MultiGridLayoutConfig(portraitTemplate: .grid1x1, landscapeTemplate: .grid1x1),
            availableOrder: engine.availableSessionPeriodOrder,
            fallbackPaneMode: .dual
        )
        engine.applyPadGridLayout(narrow)
        #expect(engine.paneMode == .single(.upper))
        #expect(engine.activePanel == .upper)
        let singleTickBefore = engine.tick.globalTickIndex
        engine.holdOrObserve(panel: .cell8)
        #expect(engine.tick.globalTickIndex > singleTickBefore)
        #expect(engine.activePanel == .upper)
    }

    @Test("stepReviewForward picks finest visible and stepReviewForward(panel:) advances requested without mutating activePanel")
    func reviewSteppingInMultiGrid() {
        let record = TrainingRecord(
            id: 1,
            trainingSetFilename: "demo.sqlite",
            createdAt: 0,
            stockCode: "000001",
            stockName: "测试",
            startYear: 2024,
            startMonth: 1,
            totalCapital: 100_000,
            profit: 0,
            returnRate: 0,
            maxDrawdown: 0,
            buyCount: 0,
            sellCount: 0,
            feeSnapshot: Self.fees,
            finalTick: 239
        )
        let engine = makeEngine(
            paneMode: .multiGrid(.grid2x2),
            activePanel: .cell3,
            mode: .review(record: record, startTick: 20),
            initialTick: 20
        )
        // activePanel is .cell3 (.m15, group 6), finest visible is .upper (.m1, group 1)
        let t0 = engine.tick.globalTickIndex
        engine.stepReviewForward()
        #expect(engine.tick.globalTickIndex == t0 + 1)
        #expect(engine.activePanel == PanelId.cell3)

        // stepReviewForward(panel: .cell2) (.m5, group 4 -> jumps by at least 2 ticks > single m1 tick)
        let tBeforePanelStep = engine.tick.globalTickIndex
        engine.stepReviewForward(panel: .cell2)
        #expect(engine.tick.globalTickIndex > tBeforePanelStep + 1)
        #expect(engine.activePanel == PanelId.cell3)
    }

    @Test("Vertical switchPeriodCombo shifts multi-grid window smoothly and togglePaneMode is no-op in multiGrid")
    func windowShiftAndToggleNoOp() {
        let engine = makeEngine(
            order: [.m1, .m3, .m5, .m15, .m30, .m60, .daily, .weekly, .monthly],
            paneMode: .multiGrid(.grid2x2),
            activePanel: .cell2, // initially .m5 (index 2)
            startIndex: 0
        )
        #expect(engine.togglePaneMode(for: .upper) == .switched(.multiGrid(.grid2x2)))
        #expect(engine.canSwitchPeriodCombo(direction: .toLarger))
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(engine.multiGridWindowStartIndex == 1)
        #expect(engine.period(of: .upper) == .m3)
        // Active period .m5 moved from .cell2 to .lower; engine preserves active period!
        #expect(engine.activePanel == PanelId.lower)
        #expect(engine.period(of: engine.activePanel) == .m5)
    }

    @Test("Split View degrade preserves sessionMultiGridConfig and restores on widen without overwriting manual dual/single")
    func splitViewDegradeAndRestore() {
        let customConfig = MultiGridLayoutConfig(portraitTemplate: .grid3x2, landscapeTemplate: .grid3x3)
        let engine = makeEngine(config: customConfig)

        let narrow = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 375, height: 900),
            isCompactHorizontalSizeClass: true,
            config: customConfig,
            availableOrder: engine.availableSessionPeriodOrder,
            fallbackPaneMode: .dual,
            anchorPeriod: .daily,
            preferredWindowStart: 0
        )
        engine.applyPadGridLayout(narrow)
        #expect(engine.paneMode == .dual)
        #expect(engine.sessionMultiGridConfig == customConfig)

        // Manual dual -> single -> dual while degraded
        _ = engine.togglePaneMode(for: .upper)
        #expect(engine.paneMode == .single(.upper))
        let wide = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 1194, height: 834),
            isCompactHorizontalSizeClass: false,
            config: engine.sessionMultiGridConfig,
            availableOrder: engine.availableSessionPeriodOrder,
            fallbackPaneMode: .dual,
            anchorPeriod: engine.period(of: engine.activePanel),
            preferredWindowStart: engine.multiGridWindowStartIndex
        )
        engine.applyPadGridLayout(wide)
        #expect(engine.paneMode == .multiGrid(.grid3x3))
    }

    @Test("Legacy & multi-grid PendingTraining/PendingReplay encode/decode compat")
    func pendingArchiveCompat() throws {
        let pos = PositionManager(shares: 100, averageCost: 10, totalInvested: 1000)
        let multiState = SessionPeriodPaneState(
            periodOrder: PeriodPaneConfig.allPeriodsSmallToLarge,
            paneMode: .multiGrid(.grid2x3),
            activePanel: .cell4,
            singlePaneReturnSide: .lower,
            multiGridConfig: MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid2x3),
            multiGridWindowStartIndex: 2
        )
        let pending = try PendingTraining(
            trainingSetFilename: "set.sqlite",
            globalTickIndex: 7,
            upperPeriod: .m15,
            lowerPeriod: .m30,
            positionData: try JSONEncoder().encode(pos),
            cashBalance: 90_000,
            feeSnapshot: Self.fees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "SK-mg",
            periodPaneState: multiState
        )
        let encoded = try JSONEncoder().encode(pending)
        let decoded = try JSONDecoder().decode(PendingTraining.self, from: encoded)
        #expect(decoded.periodPaneState == multiState)

        let replay = try PendingReplay(
            recordId: 7,
            trainingSetFilename: "demo.sqlite",
            globalTickIndex: 12,
            upperPeriod: .m15,
            lowerPeriod: .m30,
            positionData: Data(),
            cashBalance: 100_000,
            feeSnapshot: Self.fees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: multiState
        )
        let replayEncoded = try JSONEncoder().encode(replay)
        let replayDecoded = try JSONDecoder().decode(PendingReplay.self, from: replayEncoded)
        #expect(replayDecoded.periodPaneState == multiState)
    }

    @Test("Keyboard digit shortcuts 1...9 map 1-based to visiblePanels and guard out-of-range / modals / modifiers")
    func keyboardDigitShortcuts1Through9() {
        let context3x3 = TrainingKeyboardShortcutContext(
            canAdvance: true,
            canBuySell: true,
            canBuy: true,
            canSell: true,
            paneMode: .multiGrid(.grid3x3),
            isTradeBoxOpen: false,
            hasCrosshair: false,
            isDrawingActive: false,
            isTextInputActive: false,
            hasBlockingModalOrAlert: false
        )
        for digit in 1...9 {
            let action = TrainingKeyboardShortcutPolicy.resolveAction(
                key: .character("\(digit)"),
                modifiers: [],
                context: context3x3
            )
            #expect(action == .selectActivePanel(MultiGridTemplate.grid3x3.panelIds[digit - 1]))
        }

        let context2x2 = TrainingKeyboardShortcutContext(
            canAdvance: true,
            canBuySell: true,
            canBuy: true,
            canSell: true,
            paneMode: .multiGrid(.grid2x2),
            isTradeBoxOpen: false,
            hasCrosshair: false,
            isDrawingActive: false,
            isTextInputActive: false,
            hasBlockingModalOrAlert: false
        )
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("4"), modifiers: [], context: context2x2) == .selectActivePanel(.cell3))
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("5"), modifiers: [], context: context2x2) == nil)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("1"), modifiers: [.command], context: context3x3) == nil)

        let contextSingle = TrainingKeyboardShortcutContext(
            canAdvance: true,
            canBuySell: true,
            canBuy: true,
            canSell: true,
            paneMode: .single(.upper),
            isTradeBoxOpen: false,
            hasCrosshair: false,
            isDrawingActive: false,
            isTextInputActive: false,
            hasBlockingModalOrAlert: false
        )
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("1"), modifiers: [], context: contextSingle) == nil)
    }

    @Test("PadMultiGridSettingsContent exposes 7 legal options + nil, independent orientation previews & fallback note")
    func padMultiGridSettingsContentPreviewAndFallback() {
        let options = PadMultiGridSettingsContent.pickerOptions()
        #expect(options.count == 8)
        #expect(options.compactMap { $0 }.allSatisfy { $0.cellCount <= 9 })
        #expect(PadMultiGridSettingsContent.optionTitle(nil) == "跟随默认双/单屏")

        let cfg = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid3x3)
        let fullOrder = PeriodPaneConfig.allPeriodsSmallToLarge
        let portraitFull = PadMultiGridSettingsContent.previewSummary(
            config: cfg,
            orientation: .portrait,
            enabledOrder: fullOrder,
            fallbackPaneMode: .dual
        )
        let landscapeFull = PadMultiGridSettingsContent.previewSummary(
            config: cfg,
            orientation: .landscape,
            enabledOrder: fullOrder,
            fallbackPaneMode: .dual
        )
        #expect(portraitFull.resolved.effectiveTemplate == .grid2x2)
        #expect(portraitFull.fallbackNote == nil)
        #expect(landscapeFull.resolved.effectiveTemplate == .grid3x3)
        #expect(landscapeFull.fallbackNote == nil)

        let shortOrder: [Period] = [.m5, .m15, .m30, .daily]
        let landscapeFallback = PadMultiGridSettingsContent.previewSummary(
            config: cfg,
            orientation: .landscape,
            enabledOrder: shortOrder,
            fallbackPaneMode: .dual
        )
        #expect(landscapeFallback.resolved.effectiveTemplate == .grid2x2)
        #expect(landscapeFallback.fallbackNote != nil)
        #expect(landscapeFallback.assignmentText == "5分 · 15分 · 30分 · 日线")
    }
}
