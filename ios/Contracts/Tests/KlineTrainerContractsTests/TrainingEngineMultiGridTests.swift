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
                datetime: 1_700_000_000 + Int64(idx) * 60,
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
                        datetime: 1_700_000_000 + Int64(end) * 60,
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

    @Test("Vertical switchPeriodCombo shifts multi-grid window smoothly and togglePaneMode zooms/restores multiGrid")
    func windowShiftAndToggleNoOp() {
        let engine = makeEngine(
            order: [.m1, .m3, .m5, .m15, .m30, .m60, .daily, .weekly, .monthly],
            paneMode: .multiGrid(.grid2x2),
            activePanel: .cell2, // initially .m5 (index 2)
            startIndex: 0
        )
        #expect(engine.canSwitchPeriodCombo(direction: .toLarger))
        engine.switchPeriodCombo(direction: .toLarger)
        #expect(engine.multiGridWindowStartIndex == 1)
        #expect(engine.period(of: .upper) == .m3)
        // Active period .m5 moved from .cell2 to .lower; engine preserves active period!
        #expect(engine.activePanel == PanelId.lower)
        #expect(engine.period(of: engine.activePanel) == .m5)

        #expect(engine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        #expect(engine.togglePaneMode(for: .upper) == .switched(.multiGrid(.grid2x2)))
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

    private static func makeValidV3CoordinatorCandles() -> (candles: [Period: [KLineCandle]], meta: TrainingSetMeta) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func shTS(_ day: Int, _ hour: Int, _ minute: Int) -> Int64 {
            let comps = DateComponents(timeZone: cal.timeZone, year: 2026, month: 4, day: day, hour: hour, minute: minute)
            return Int64(cal.date(from: comps)!.timeIntervalSince1970)
        }
        let m1Times = [
            shTS(1, 9, 31), shTS(1, 9, 32), shTS(1, 9, 33),
            shTS(1, 14, 58), shTS(1, 14, 59), shTS(1, 15, 0)
        ]
        let m1: [KLineCandle] = m1Times.enumerated().map { idx, dt in
            KLineCandle(
                period: .m1, datetime: dt,
                open: 10, high: 11, low: 9, close: 10 + Double(idx) * 0.1, volume: 100,
                amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: idx, endGlobalIndex: idx
            )
        }
        func agg(_ period: Period, dt: Int64, end: Int) -> KLineCandle {
            KLineCandle(
                period: period, datetime: dt,
                open: 10, high: 11, low: 9, close: 10.5, volume: 300,
                amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: end
            )
        }
        let weeklyDt = Int64(cal.date(from: DateComponents(timeZone: cal.timeZone, year: 2026, month: 3, day: 30, hour: 0, minute: 0))!.timeIntervalSince1970)
        let candles: [Period: [KLineCandle]] = [
            .m1: m1,
            .m3: [agg(.m3, dt: shTS(1, 9, 33), end: 2), agg(.m3, dt: shTS(1, 15, 0), end: 5)],
            .m5: [agg(.m5, dt: shTS(1, 9, 35), end: 2), agg(.m5, dt: shTS(1, 15, 0), end: 5)],
            .m15: [agg(.m15, dt: shTS(1, 9, 45), end: 2), agg(.m15, dt: shTS(1, 15, 0), end: 5)],
            .m30: [agg(.m30, dt: shTS(1, 10, 0), end: 2), agg(.m30, dt: shTS(1, 15, 0), end: 5)],
            .m60: [agg(.m60, dt: shTS(1, 10, 30), end: 2), agg(.m60, dt: shTS(1, 15, 0), end: 5)],
            .daily: [agg(.daily, dt: shTS(1, 0, 0), end: 5)],
            .weekly: [agg(.weekly, dt: weeklyDt, end: 5)],
            .monthly: [agg(.monthly, dt: shTS(1, 0, 0), end: 5)]
        ]
        let meta = TrainingSetMeta(stockCode: "999003", stockName: "测试v3", startDatetime: m1Times[0], endDatetime: m1Times[5])
        return (candles, meta)
    }

    private func makeNormalCoordinatorHarness(
        candles: [Period: [KLineCandle]]? = nil,
        meta: TrainingSetMeta? = nil,
        deviceFamily: AppDeviceFamily = .padOrDesktop,
        configureSettings: (@Sendable (inout AppSettings) -> Void)? = nil
    ) async throws -> (TrainingSessionCoordinator, InMemoryPendingTrainingRepository, InMemoryPendingReplayRepository) {
        let bundle = Self.makeValidV3CoordinatorCandles()
        let effectiveCandles = candles ?? bundle.candles
        let effectiveMeta = meta ?? bundle.meta
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        let pendingReplay = InMemoryPendingReplayRepository()
        let port = InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending)
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pending,
                pendingReplay: pendingReplay
            )
        )
        let file = TrainingSetFile(
            id: 1,
            filename: "set.sqlite",
            localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
            schemaVersion: 3,
            lastAccessedAt: 1,
            downloadedAt: 1
        )
        cache._seedForTesting([file])
        let settingsDAO = CoordinatorTestHarness.CapitalDAO(capital: 100_000)
        let store = SettingsStore(settingsDAO: settingsDAO)
        if let configureSettings {
            try await store.update(configureSettings)
        }
        let coord = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: effectiveMeta, candles: effectiveCandles, schemaVersion: 3),
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: pendingReplay,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port,
            settingsDAO: settingsDAO,
            cache: cache,
            settings: store
        )
        coord.deviceFamily = deviceFamily
        return (coord, pending, pendingReplay)
    }

    @Test("Legacy 6-period dual pending save adopts updated 3x3/2x3 and 9-period homepage settings on resume")
    func legacySixPeriodPendingAdoptsUpdatedHomepageMultiGridAndNinePeriods() async throws {
        let bundle = Self.makeValidV3CoordinatorCandles()
        let legacySixOrder: [Period] = [.m5, .m15, .m30, .m60, .daily, .weekly]
        let initialConfig = PeriodPaneConfig(
            enabledOrder: legacySixOrder,
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .daily, lower: .m60),
            defaultSinglePeriod: .daily
        )
        let (coord1, pendingRepo, _) = try await makeNormalCoordinatorHarness(
            candles: bundle.candles,
            meta: bundle.meta,
            deviceFamily: .padOrDesktop
        ) { settings in
            settings.periodPaneConfig = initialConfig
            settings.multiGridLayoutConfig = .default
        }
        let engine1 = try await coord1.startNewNormalSession()
        #expect(engine1.paneMode == .dual)
        #expect(engine1.availableSessionPeriodOrder == legacySixOrder)
        try await coord1.saveProgress(engine: engine1)
        await coord1.endSession()

        // Clear v5+ global baselines on pending payload to simulate legacy pre-fix pending archive
        let savedPending = try #require(try pendingRepo.loadPending())
        let legacyPaneState = savedPending.periodPaneState.map {
            SessionPeriodPaneState(
                periodOrder: $0.periodOrder,
                paneMode: $0.paneMode,
                activePanel: $0.activePanel,
                singlePaneReturnSide: $0.singlePaneReturnSide,
                multiGridConfig: nil,
                multiGridWindowStartIndex: nil,
                globalPeriodOrderBaseline: nil,
                globalMultiGridConfigBaseline: nil
            )
        }
        try pendingRepo.savePending(
            try PendingTraining(
                trainingSetFilename: savedPending.trainingSetFilename,
                trainingSetSchemaVersion: savedPending.trainingSetSchemaVersion,
                globalTickIndex: savedPending.globalTickIndex,
                upperPeriod: savedPending.upperPeriod,
                lowerPeriod: savedPending.lowerPeriod,
                positionData: savedPending.positionData,
                cashBalance: savedPending.cashBalance,
                feeSnapshot: savedPending.feeSnapshot,
                tradeOperations: savedPending.tradeOperations,
                drawings: savedPending.drawings,
                startedAt: savedPending.startedAt,
                accumulatedCapital: savedPending.accumulatedCapital,
                drawdown: savedPending.drawdown,
                sessionKey: savedPending.sessionKey,
                drawingDefaultStyle: savedPending.drawingDefaultStyle,
                periodPaneState: legacyPaneState
            ).withEpoch(id: savedPending.epochId, revision: savedPending.epochRevision)
        )

        let upgradedGrid = MultiGridLayoutConfig(portraitTemplate: .grid2x3, landscapeTemplate: .grid3x3)
        let ledger2 = InMemoryAppLedger(initialCapital: 100_000)
        let records2 = InMemoryRecordRepository(ledger: ledger2)
        let port2 = InMemorySessionFinalizationPort(ledger: ledger2, records: records2, pending: pendingRepo)
        let cache2 = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepo)
        )
        cache2._seedForTesting([
            TrainingSetFile(
                id: 2,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: 3,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        let settingsDAO2 = CoordinatorTestHarness.CapitalDAO(capital: 100_000)
        let store2 = SettingsStore(settingsDAO: settingsDAO2)
        try await store2.update {
            $0.periodPaneConfig = .default.resetAllNine()
            $0.multiGridLayoutConfig = upgradedGrid
        }
        let coord2 = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: bundle.meta, candles: bundle.candles, schemaVersion: 3),
            recordRepo: records2,
            pendingRepo: pendingRepo,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port2,
            settingsDAO: settingsDAO2,
            cache: cache2,
            settings: store2
        )
        coord2.deviceFamily = .padOrDesktop

        let resumed = try #require(try await coord2.resumePending())
        #expect(resumed.availableSessionPeriodOrder.count == 9)
        #expect(resumed.sessionMultiGridConfig == upgradedGrid)
        let portraitResolved = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 744, height: 1133),
            isCompactHorizontalSizeClass: false,
            config: resumed.sessionMultiGridConfig,
            availableOrder: resumed.availableSessionPeriodOrder,
            fallbackPaneMode: .dual,
            anchorPeriod: resumed.period(of: resumed.activePanel),
            preferredWindowStart: resumed.multiGridWindowStartIndex
        )
        resumed.applyPadGridLayout(portraitResolved)
        #expect(resumed.paneMode == .multiGrid(.grid2x3))
        let landscapeResolved = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 1133, height: 744),
            isCompactHorizontalSizeClass: false,
            config: resumed.sessionMultiGridConfig,
            availableOrder: resumed.availableSessionPeriodOrder,
            fallbackPaneMode: .dual,
            anchorPeriod: resumed.period(of: resumed.activePanel),
            preferredWindowStart: resumed.multiGridWindowStartIndex
        )
        resumed.applyPadGridLayout(landscapeResolved)
        #expect(resumed.paneMode == .multiGrid(.grid3x3))
    }

    @Test("Saved 2x2 adopts updated homepage 3x3 while preserving active trade period")
    func savedGrid2x2AdoptsUpdatedHomepageGrid3x3WithActivePeriod() async throws {
        let bundle = Self.makeValidV3CoordinatorCandles()
        let grid2x2 = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid2x2)
        let (coord1, pendingRepo, _) = try await makeNormalCoordinatorHarness(
            candles: bundle.candles,
            meta: bundle.meta,
            deviceFamily: .padOrDesktop
        ) { settings in
            settings.periodPaneConfig = .default.resetAllNine()
            settings.multiGridLayoutConfig = grid2x2
        }
        let engine1 = try await coord1.startNewNormalSession()
        let initial2x2 = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 768, height: 1024),
            isCompactHorizontalSizeClass: false,
            config: grid2x2,
            availableOrder: engine1.availableSessionPeriodOrder,
            fallbackPaneMode: .dual
        )
        engine1.applyPadGridLayout(initial2x2)
        #expect(engine1.paneMode == .multiGrid(.grid2x2))
        engine1.setActivePanel(.cell2)
        #expect(engine1.activePanel == .cell2)
        let activeTradePeriod = engine1.period(of: .cell2)
        try await coord1.saveProgress(engine: engine1)
        await coord1.endSession()

        let grid3x3 = MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        let ledger2 = InMemoryAppLedger(initialCapital: 100_000)
        let records2 = InMemoryRecordRepository(ledger: ledger2)
        let port2 = InMemorySessionFinalizationPort(ledger: ledger2, records: records2, pending: pendingRepo)
        let cache2 = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepo)
        )
        cache2._seedForTesting([
            TrainingSetFile(
                id: 2,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: 3,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        let settingsDAO2 = CoordinatorTestHarness.CapitalDAO(capital: 100_000)
        let store2 = SettingsStore(settingsDAO: settingsDAO2)
        try await store2.update {
            $0.periodPaneConfig = .default.resetAllNine()
            $0.multiGridLayoutConfig = grid3x3
        }
        let coord2 = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: bundle.meta, candles: bundle.candles, schemaVersion: 3),
            recordRepo: records2,
            pendingRepo: pendingRepo,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port2,
            settingsDAO: settingsDAO2,
            cache: cache2,
            settings: store2
        )
        coord2.deviceFamily = .padOrDesktop

        let resumed = try #require(try await coord2.resumePending())
        #expect(resumed.sessionMultiGridConfig == grid3x3)
        #expect(resumed.period(of: resumed.activePanel) == activeTradePeriod)
        let synced3x3 = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 1194, height: 834),
            isCompactHorizontalSizeClass: false,
            config: resumed.sessionMultiGridConfig,
            availableOrder: resumed.availableSessionPeriodOrder,
            fallbackPaneMode: .dual,
            anchorPeriod: resumed.period(of: resumed.activePanel),
            preferredWindowStart: resumed.multiGridWindowStartIndex
        )
        resumed.applyPadGridLayout(synced3x3)
        #expect(resumed.paneMode == .multiGrid(.grid3x3))
        #expect(resumed.period(of: resumed.activePanel) == activeTradePeriod)
    }

    @Test("Saved 3x3 reverts cleanly to dual/single when homepage multiGridLayoutConfig is reset to default")
    func savedGrid3x3RevertsWhenHomepageResetToDefault() async throws {
        let bundle = Self.makeValidV3CoordinatorCandles()
        let grid3x3 = MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        let (coord1, pendingRepo, _) = try await makeNormalCoordinatorHarness(
            candles: bundle.candles,
            meta: bundle.meta,
            deviceFamily: .padOrDesktop
        ) { settings in
            settings.periodPaneConfig = .default.resetAllNine()
            settings.multiGridLayoutConfig = grid3x3
        }
        let engine1 = try await coord1.startNewNormalSession()
        let initial3x3 = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 1194, height: 834),
            isCompactHorizontalSizeClass: false,
            config: grid3x3,
            availableOrder: engine1.availableSessionPeriodOrder,
            fallbackPaneMode: .dual
        )
        engine1.applyPadGridLayout(initial3x3)
        #expect(engine1.paneMode == .multiGrid(.grid3x3))
        engine1.setActivePanel(.cell6)
        #expect(engine1.activePanel == .cell6)
        let activeTradePeriod = engine1.period(of: .cell6)
        try await coord1.saveProgress(engine: engine1)
        await coord1.endSession()

        let ledger2 = InMemoryAppLedger(initialCapital: 100_000)
        let records2 = InMemoryRecordRepository(ledger: ledger2)
        let port2 = InMemorySessionFinalizationPort(ledger: ledger2, records: records2, pending: pendingRepo)
        let cache2 = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepo)
        )
        cache2._seedForTesting([
            TrainingSetFile(
                id: 2,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: 3,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        let settingsDAO2 = CoordinatorTestHarness.CapitalDAO(capital: 100_000)
        let store2 = SettingsStore(settingsDAO: settingsDAO2)
        try await store2.update {
            $0.periodPaneConfig = .default.resetAllNine()
            $0.multiGridLayoutConfig = .default
        }
        let coord2 = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: bundle.meta, candles: bundle.candles, schemaVersion: 3),
            recordRepo: records2,
            pendingRepo: pendingRepo,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port2,
            settingsDAO: settingsDAO2,
            cache: cache2,
            settings: store2
        )
        coord2.deviceFamily = .padOrDesktop

        let resumed = try #require(try await coord2.resumePending())
        #expect(resumed.sessionMultiGridConfig == .default)
        #expect(!resumed.paneMode.isMultiGrid)
        #expect(resumed.period(of: resumed.activePanel) == activeTradePeriod)
    }

    @Test("In-session quick-sheet customization persists across resume when homepage settings are unchanged")
    func inSessionQuickSheetCustomizationPersistsWhenHomepageUnchanged() async throws {
        let bundle = Self.makeValidV3CoordinatorCandles()
        let initialGrid = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid2x3)
        let (coord1, pendingRepo, _) = try await makeNormalCoordinatorHarness(
            candles: bundle.candles,
            meta: bundle.meta,
            deviceFamily: .padOrDesktop
        ) { settings in
            settings.periodPaneConfig = .default.resetAllNine()
            settings.multiGridLayoutConfig = initialGrid
        }
        let engine1 = try await coord1.startNewNormalSession()
        let customSessionOrder: [Period] = [.monthly, .weekly, .daily, .m60, .m30, .m15]
        engine1.applySessionPeriodOrder(customSessionOrder)
        let inSessionGrid = MultiGridLayoutConfig(portraitTemplate: .grid3x2, landscapeTemplate: .grid3x2)
        engine1.sessionMultiGridConfig = inSessionGrid
        engine1.applyPadGridLayout(
            MultiGridLayoutResolver.resolve(
                deviceFamily: .padOrDesktop,
                containerSize: CGSize(width: 768, height: 1024),
                isCompactHorizontalSizeClass: false,
                config: inSessionGrid,
                availableOrder: engine1.availableSessionPeriodOrder,
                fallbackPaneMode: .dual
            )
        )
        engine1.setActivePanel(.cell2)
        let expectedPeriod = engine1.period(of: .cell2)
        try await coord1.saveProgress(engine: engine1)
        await coord1.endSession()

        let ledger2 = InMemoryAppLedger(initialCapital: 100_000)
        let records2 = InMemoryRecordRepository(ledger: ledger2)
        let port2 = InMemorySessionFinalizationPort(ledger: ledger2, records: records2, pending: pendingRepo)
        let cache2 = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepo)
        )
        cache2._seedForTesting([
            TrainingSetFile(
                id: 2,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: 3,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        let settingsDAO2 = CoordinatorTestHarness.CapitalDAO(capital: 100_000)
        let store2 = SettingsStore(settingsDAO: settingsDAO2)
        try await store2.update {
            $0.periodPaneConfig = .default.resetAllNine()
            $0.multiGridLayoutConfig = initialGrid
        }
        let coord2 = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: bundle.meta, candles: bundle.candles, schemaVersion: 3),
            recordRepo: records2,
            pendingRepo: pendingRepo,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port2,
            settingsDAO: settingsDAO2,
            cache: cache2,
            settings: store2
        )
        coord2.deviceFamily = .padOrDesktop

        let resumed = try #require(try await coord2.resumePending())
        #expect(resumed.availableSessionPeriodOrder == customSessionOrder)
        #expect(resumed.sessionMultiGridConfig == inSessionGrid)
        #expect(resumed.paneMode == .multiGrid(.grid3x2))
        #expect(resumed.activePanel == .cell2)
        #expect(resumed.period(of: .cell2) == expectedPeriod)
    }

    @Test("Explicit 1x1 and natural 2-cell configs revert to homepage default mode on resume when grid resets to default")
    func explicit1x1AndNaturalTwoCellRevertToHomepageDefaultOnResume() async throws {
        let bundle = Self.makeValidV3CoordinatorCandles()

        // Subcase A: explicit 1x1 (.single(.upper)) -> homepage reset to .default (dual)
        let explicit1x1 = MultiGridLayoutConfig(portraitTemplate: .grid1x1, landscapeTemplate: .grid1x1)
        let dualHomepageConfig = PeriodPaneConfig(
            enabledOrder: PeriodPaneConfig.default.resetAllNine().enabledOrder,
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .daily, lower: .m60),
            defaultSinglePeriod: .daily
        )
        let (coordA1, pendingRepoA, _) = try await makeNormalCoordinatorHarness(
            candles: bundle.candles,
            meta: bundle.meta,
            deviceFamily: .padOrDesktop
        ) { settings in
            settings.periodPaneConfig = dualHomepageConfig
            settings.multiGridLayoutConfig = explicit1x1
        }
        let engineA1 = try await coordA1.startNewNormalSession()
        engineA1.applyPadGridLayout(
            MultiGridLayoutResolver.resolve(
                deviceFamily: .padOrDesktop,
                containerSize: CGSize(width: 768, height: 1024),
                isCompactHorizontalSizeClass: false,
                config: explicit1x1,
                availableOrder: engineA1.availableSessionPeriodOrder,
                fallbackPaneMode: .dual
            )
        )
        #expect(engineA1.paneMode == .single(.upper))
        let savedActivePeriodA = engineA1.period(of: engineA1.activePanel)
        try await coordA1.saveProgress(engine: engineA1)
        await coordA1.endSession()

        let ledgerA2 = InMemoryAppLedger(initialCapital: 100_000)
        let recordsA2 = InMemoryRecordRepository(ledger: ledgerA2)
        let portA2 = InMemorySessionFinalizationPort(ledger: ledgerA2, records: recordsA2, pending: pendingRepoA)
        let cacheA2 = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepoA)
        )
        cacheA2._seedForTesting([
            TrainingSetFile(
                id: 2,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: 3,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        let daoA2 = CoordinatorTestHarness.CapitalDAO(capital: 100_000)
        let storeA2 = SettingsStore(settingsDAO: daoA2)
        try await storeA2.update {
            $0.periodPaneConfig = dualHomepageConfig
            $0.multiGridLayoutConfig = .default
        }
        let coordA2 = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: bundle.meta, candles: bundle.candles, schemaVersion: 3),
            recordRepo: recordsA2,
            pendingRepo: pendingRepoA,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: portA2,
            settingsDAO: daoA2,
            cache: cacheA2,
            settings: storeA2
        )
        coordA2.deviceFamily = .padOrDesktop

        let resumedA = try #require(try await coordA2.resumePending())
        #expect(resumedA.sessionMultiGridConfig == .default)
        #expect(resumedA.paneMode == .dual)
        #expect(resumedA.period(of: resumedA.activePanel) == savedActivePeriodA)

        // Subcase B: natural two-cell (1x2 / 2x1, .dual) -> homepage reset to .default (.single)
        let naturalTwoCell = MultiGridLayoutConfig(portraitTemplate: .grid2x1, landscapeTemplate: .grid1x2)
        let singleHomepageConfig = PeriodPaneConfig(
            enabledOrder: PeriodPaneConfig.default.resetAllNine().enabledOrder,
            defaultPaneMode: .single,
            defaultDualPair: PeriodPair(upper: .daily, lower: .m60),
            defaultSinglePeriod: .daily
        )
        let (coordB1, pendingRepoB, _) = try await makeNormalCoordinatorHarness(
            candles: bundle.candles,
            meta: bundle.meta,
            deviceFamily: .padOrDesktop
        ) { settings in
            settings.periodPaneConfig = singleHomepageConfig
            settings.multiGridLayoutConfig = naturalTwoCell
        }
        let engineB1 = try await coordB1.startNewNormalSession()
        engineB1.applyPadGridLayout(
            MultiGridLayoutResolver.resolve(
                deviceFamily: .padOrDesktop,
                containerSize: CGSize(width: 1194, height: 834),
                isCompactHorizontalSizeClass: false,
                config: naturalTwoCell,
                availableOrder: engineB1.availableSessionPeriodOrder,
                fallbackPaneMode: .single
            )
        )
        #expect(engineB1.paneMode == .dual)
        engineB1.setActivePanel(.upper)
        let savedActivePeriodB = engineB1.period(of: .upper)
        try await coordB1.saveProgress(engine: engineB1)
        await coordB1.endSession()

        let ledgerB2 = InMemoryAppLedger(initialCapital: 100_000)
        let recordsB2 = InMemoryRecordRepository(ledger: ledgerB2)
        let portB2 = InMemorySessionFinalizationPort(ledger: ledgerB2, records: recordsB2, pending: pendingRepoB)
        let cacheB2 = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepoB)
        )
        cacheB2._seedForTesting([
            TrainingSetFile(
                id: 3,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: 3,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        let daoB2 = CoordinatorTestHarness.CapitalDAO(capital: 100_000)
        let storeB2 = SettingsStore(settingsDAO: daoB2)
        try await storeB2.update {
            $0.periodPaneConfig = singleHomepageConfig
            $0.multiGridLayoutConfig = .default
        }
        let coordB2 = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: bundle.meta, candles: bundle.candles, schemaVersion: 3),
            recordRepo: recordsB2,
            pendingRepo: pendingRepoB,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: portB2,
            settingsDAO: daoB2,
            cache: cacheB2,
            settings: storeB2
        )
        coordB2.deviceFamily = .padOrDesktop

        let resumedB = try #require(try await coordB2.resumePending())
        #expect(resumedB.sessionMultiGridConfig == .default)
        #expect(resumedB.paneMode == .single(.upper))
        #expect(resumedB.period(of: resumedB.activePanel) == savedActivePeriodB)
    }

    @Test("Simultaneous homepage grid and period order change adopts grid while preserving customized session period order")
    func combinedHomepageGridAndOrderChangePreservesCustomizedSessionPeriodOrder() async throws {
        let bundle = Self.makeValidV3CoordinatorCandles()
        let grid2x2 = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid2x2)
        let (coord1, pendingRepo, _) = try await makeNormalCoordinatorHarness(
            candles: bundle.candles,
            meta: bundle.meta,
            deviceFamily: .padOrDesktop
        ) { settings in
            settings.periodPaneConfig = .default.resetAllNine()
            settings.multiGridLayoutConfig = grid2x2
        }
        let engine1 = try await coord1.startNewNormalSession()
        engine1.applyPadGridLayout(
            MultiGridLayoutResolver.resolve(
                deviceFamily: .padOrDesktop,
                containerSize: CGSize(width: 768, height: 1024),
                isCompactHorizontalSizeClass: false,
                config: grid2x2,
                availableOrder: engine1.availableSessionPeriodOrder,
                fallbackPaneMode: .dual
            )
        )
        let customSessionOrder: [Period] = [.monthly, .weekly, .daily, .m60, .m30, .m15]
        engine1.applySessionPeriodOrder(customSessionOrder)
        try await coord1.saveProgress(engine: engine1)
        await coord1.endSession()

        let grid3x3 = MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3)
        let changedHomepagePeriods = PeriodPaneConfig(
            enabledOrder: [.m1, .m3, .m5, .m15, .m30, .m60, .daily],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .m60, lower: .daily),
            defaultSinglePeriod: .daily
        )
        let ledger2 = InMemoryAppLedger(initialCapital: 100_000)
        let records2 = InMemoryRecordRepository(ledger: ledger2)
        let port2 = InMemorySessionFinalizationPort(ledger: ledger2, records: records2, pending: pendingRepo)
        let cache2 = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepo)
        )
        cache2._seedForTesting([
            TrainingSetFile(
                id: 2,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: 3,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        let settingsDAO2 = CoordinatorTestHarness.CapitalDAO(capital: 100_000)
        let store2 = SettingsStore(settingsDAO: settingsDAO2)
        try await store2.update {
            $0.periodPaneConfig = changedHomepagePeriods
            $0.multiGridLayoutConfig = grid3x3
        }
        let coord2 = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: bundle.meta, candles: bundle.candles, schemaVersion: 3),
            recordRepo: records2,
            pendingRepo: pendingRepo,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port2,
            settingsDAO: settingsDAO2,
            cache: cache2,
            settings: store2
        )
        coord2.deviceFamily = .padOrDesktop

        let resumed = try #require(try await coord2.resumePending())
        #expect(resumed.availableSessionPeriodOrder == customSessionOrder)
        #expect(resumed.sessionMultiGridConfig == grid3x3)
    }

    @Test("Coordinator normal-session save -> resume preserves multiGridConfig, activePanel, nonzero windowOffset & recovers on widen")
    func coordinatorNormalResumePreservesMultiGridAndWidenRecovery() async throws {
        let customConfig = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid2x3)
        let bundle = Self.makeValidV3CoordinatorCandles()
        let (coord1, pendingRepo, _) = try await makeNormalCoordinatorHarness(
            candles: bundle.candles,
            meta: bundle.meta,
            deviceFamily: .padOrDesktop
        ) { settings in
            settings.multiGridLayoutConfig = customConfig
        }

        let engine1 = try await coord1.startNewNormalSession()
        // Resolve .grid2x2 first -> shift window -> switch to .cell2
        let resolved2x2 = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 768, height: 1024),
            isCompactHorizontalSizeClass: false,
            config: customConfig,
            availableOrder: engine1.availableSessionPeriodOrder,
            fallbackPaneMode: .dual
        )
        engine1.applyPadGridLayout(resolved2x2)
        engine1.switchPeriodCombo(direction: .toLarger)
        #expect(engine1.multiGridWindowStartIndex == 1)
        engine1.setActivePanel(.cell2)
        #expect(engine1.activePanel == .cell2)

        try await coord1.saveProgress(engine: engine1)
        await coord1.endSession()

        // Reload fresh coordinator reading persisted PendingTraining
        let ledger2 = InMemoryAppLedger(initialCapital: 100_000)
        let records2 = InMemoryRecordRepository(ledger: ledger2)
        let port2 = InMemorySessionFinalizationPort(ledger: ledger2, records: records2, pending: pendingRepo)
        let cache2 = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepo)
        )
        cache2._seedForTesting([
            TrainingSetFile(
                id: 2,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: 3,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        let settingsDAO2 = CoordinatorTestHarness.CapitalDAO(capital: 100_000)
        let store2 = SettingsStore(settingsDAO: settingsDAO2)
        try await store2.update { $0.multiGridLayoutConfig = customConfig }
        let coord2 = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: bundle.meta, candles: bundle.candles, schemaVersion: 3),
            recordRepo: records2,
            pendingRepo: pendingRepo,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port2,
            settingsDAO: settingsDAO2,
            cache: cache2,
            settings: store2
        )
        coord2.deviceFamily = .padOrDesktop

        let resumed = try #require(try await coord2.resumePending())
        #expect(resumed.sessionMultiGridConfig == customConfig)
        #expect(resumed.paneMode == .multiGrid(.grid2x2))
        #expect(resumed.activePanel == .cell2)
        #expect(resumed.multiGridWindowStartIndex == 1)

        // Also test normal session saved while Split-View-degraded (.dual + customConfig) recovers .grid2x3 on widen
        let narrowDual = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 375, height: 1024),
            isCompactHorizontalSizeClass: true,
            config: customConfig,
            availableOrder: resumed.availableSessionPeriodOrder,
            fallbackPaneMode: .dual
        )
        resumed.applyPadGridLayout(narrowDual)
        #expect(resumed.paneMode == .dual)
        try await coord2.saveProgress(engine: resumed)
        await coord2.endSession()

        let resumedDegraded = try #require(try await coord2.resumePending())
        #expect(resumedDegraded.paneMode == .dual)
        #expect(resumedDegraded.sessionMultiGridConfig == customConfig)

        let widened = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 1194, height: 834),
            isCompactHorizontalSizeClass: false,
            config: resumedDegraded.sessionMultiGridConfig,
            availableOrder: resumedDegraded.availableSessionPeriodOrder,
            fallbackPaneMode: .dual,
            anchorPeriod: resumedDegraded.period(of: resumedDegraded.activePanel),
            preferredWindowStart: resumedDegraded.multiGridWindowStartIndex
        )
        resumedDegraded.applyPadGridLayout(widened)
        #expect(resumedDegraded.paneMode == .multiGrid(.grid2x3))
    }

    @Test("Phone resume & SessionPeriodPlanner normalize restored .multiGrid while preserving legacy .single/.dual untouched")
    func phoneResumeNormalizesRestoredMultiGridOnly() async throws {
        let bundle = Self.makeValidV3CoordinatorCandles()
        let candles = bundle.candles
        let customConfig = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid3x3)
        let savedMulti = SessionPeriodPaneState(
            periodOrder: PeriodPaneConfig.allPeriodsSmallToLarge,
            paneMode: .multiGrid(.grid3x3),
            activePanel: .cell7,
            singlePaneReturnSide: .lower,
            multiGridConfig: customConfig,
            multiGridWindowStartIndex: 0
        )

        // Pure planner normalization preserves active cell's period (.weekly at index 7) on iPhone
        let normalizedPhone = SessionPeriodPlanner.resolveInitialSessionState(
            config: PeriodPaneConfig.default,
            multiGridConfig: customConfig,
            allCandles: candles,
            savedPending: savedMulti,
            isResume: true,
            deviceFamily: .phone,
            fallbackUpper: .m1,
            fallbackLower: .m3
        )
        #expect(!normalizedPhone.state.paneMode.isMultiGrid)
        #expect(normalizedPhone.state.paneMode == .dual)
        let landedPeriod = (normalizedPhone.state.activePanel == .upper)
            ? normalizedPhone.upper
            : normalizedPhone.lower
        #expect(landedPeriod == .weekly)

        // Legacy .single(.lower) resume on iPhone must remain completely untouched
        let legacySingle = SessionPeriodPaneState(
            periodOrder: [.m5, .m15, .m60, .daily],
            paneMode: .single(.lower),
            activePanel: .lower,
            singlePaneReturnSide: .lower
        )
        let normalizedLegacy = SessionPeriodPlanner.resolveInitialSessionState(
            config: PeriodPaneConfig.default,
            allCandles: candles,
            savedPending: legacySingle,
            isResume: true,
            deviceFamily: .phone,
            fallbackUpper: .m5,
            fallbackLower: .daily
        )
        #expect(normalizedLegacy.state.paneMode == .single(.lower))
        #expect(normalizedLegacy.state.activePanel == .lower)
        #expect(normalizedLegacy.upper == .m5)
        #expect(normalizedLegacy.lower == .daily)

        // Coordinator resume on .phone normalizes persisted multiGrid PendingTraining
        let (coord, pendingRepo, _) = try await makeNormalCoordinatorHarness(
            candles: candles,
            meta: bundle.meta,
            deviceFamily: .phone
        )
        try pendingRepo.savePending(
            PendingTraining(
                trainingSetFilename: "set.sqlite",
                trainingSetSchemaVersion: 3,
                globalTickIndex: 1,
                upperPeriod: .m1,
                lowerPeriod: .m3,
                positionData: try JSONEncoder().encode(PositionManager(shares: 0, averageCost: 0, totalInvested: 0)),
                cashBalance: 100_000,
                feeSnapshot: Self.fees,
                tradeOperations: [],
                drawings: [],
                startedAt: 1,
                accumulatedCapital: 100_000,
                drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
                sessionKey: "SK-phone-restore",
                periodPaneState: savedMulti
            ).withEpoch(id: 1, revision: 1)
        )
        let phoneResumed = try #require(try await coord.resumePending())
        #expect(!phoneResumed.paneMode.isMultiGrid)
        #expect(phoneResumed.paneMode == .dual)
        #expect(phoneResumed.period(of: phoneResumed.activePanel) == .weekly)
    }

    @Test("applySessionPeriodOrder preserves active trade period instead of shifting slot index")
    func applySessionPeriodOrderPreservesActivePeriodIdentity() {
        let engine = makeEngine(paneMode: .multiGrid(.grid2x2), activePanel: .cell2)
        // [m1, m3, m5, m15] with .cell2 active -> active period is .m5
        #expect(engine.period(of: .upper) == .m1)
        #expect(engine.period(of: .lower) == .m3)
        #expect(engine.period(of: .cell2) == .m5)
        #expect(engine.period(of: .cell3) == .m15)
        #expect(engine.period(of: engine.activePanel) == .m5)

        // Disabling .m1 shifts window to [m3, m5, m15, m30]; active panel must track .m5 (.lower)
        engine.applySessionPeriodOrder([.m3, .m5, .m15, .m30, .m60, .daily, .weekly, .monthly])
        #expect(engine.paneMode == .multiGrid(.grid2x2))
        #expect(engine.activePanel == .lower)
        #expect(engine.period(of: engine.activePanel) == .m5)

        // Move active panel to .m30 (.cell3 at index 3), then prepend .m1 back; window must keep .m30 visible and active
        engine.setActivePanel(.cell3)
        #expect(engine.period(of: engine.activePanel) == .m30)
        engine.applySessionPeriodOrder(PeriodPaneConfig.allPeriodsSmallToLarge)
        #expect(engine.period(of: engine.activePanel) == .m30)

        // Disabling the currently active period (.m30) falls back cleanly to a valid visible panel
        let orderWithoutM30 = PeriodPaneConfig.allPeriodsSmallToLarge.filter { $0 != .m30 }
        engine.applySessionPeriodOrder(orderWithoutM30)
        #expect(engine.paneMode == .multiGrid(.grid2x2))
        #expect(engine.paneMode.visiblePanels.contains(engine.activePanel))
        #expect(engine.period(of: engine.activePanel) != .m30)
    }
}
