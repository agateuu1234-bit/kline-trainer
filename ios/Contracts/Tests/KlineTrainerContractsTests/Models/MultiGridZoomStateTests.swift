import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("WP-A6 Multi-Grid Temporary 1x1 Zoom & Sync Decision")
struct MultiGridZoomStateTests {

    @Test("PadGridSyncDecision holds steady-state temporary 1x1 zoom and yields on resize/rotation/explicit triggers")
    func syncDecisionRespectsTemporaryZoom() {
        let order: [Period] = [.m3, .m15, .m60, .daily, .weekly, .monthly]
        let config = MultiGridLayoutConfig(portraitTemplate: .grid2x2, landscapeTemplate: .grid3x3)
        let key = MultiGridLayoutResolver.makeSyncKey(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 1112, height: 834),
            isCompactHorizontalSizeClass: false,
            config: config,
            availableOrder: order,
            fallbackPaneMode: .dual
        )
        let resolved = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 1112, height: 834),
            isCompactHorizontalSizeClass: false,
            config: config,
            availableOrder: order,
            fallbackPaneMode: .dual
        )

        #expect(PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: resolved,
            currentPaneMode: .single(.cell4),
            lastSyncKey: key,
            currentSyncKey: key,
            isExplicitTrigger: false,
            config: config,
            isTemporarilyZoomedFromMultiGrid: true
        ) == false)

        #expect(PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: resolved,
            currentPaneMode: .single(.cell4),
            lastSyncKey: key,
            currentSyncKey: key,
            isExplicitTrigger: true,
            config: config,
            isTemporarilyZoomedFromMultiGrid: true
        ) == true)

        let rotatedKey = MultiGridLayoutResolver.makeSyncKey(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 834, height: 1112),
            isCompactHorizontalSizeClass: false,
            config: config,
            availableOrder: order,
            fallbackPaneMode: .dual
        )
        #expect(PadGridSyncDecision.shouldApplyResolvedLayout(
            resolved: resolved,
            currentPaneMode: .single(.cell4),
            lastSyncKey: key,
            currentSyncKey: rotatedKey,
            isExplicitTrigger: false,
            config: config,
            isTemporarilyZoomedFromMultiGrid: true
        ) == true)
    }
}

@MainActor
@Suite("WP-A6 Multi-Grid Temporary 1x1 Zoom Engine Behavior")
struct MultiGridZoomEngineTests {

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
        paneMode: PaneDisplayMode = .multiGrid(.grid2x3),
        activePanel: PanelId = .upper,
        config: MultiGridLayoutConfig = MultiGridLayoutConfig(portraitTemplate: .grid2x3, landscapeTemplate: .grid2x3),
        startIndex: Int = 1,
        initialTick: Int = 20
    ) -> TrainingEngine {
        TrainingEngine(
            flow: NormalFlow(fees: Self.fees, maxTick: 239),
            allCandles: Self.makeCandles(),
            maxTick: 239,
            initialTick: initialTick,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialSessionPeriodOrder: PeriodPaneConfig.allPeriodsSmallToLarge,
            initialPaneMode: paneMode,
            initialActivePanel: activePanel,
            initialSinglePaneReturnSide: .lower,
            initialMultiGridConfig: config,
            initialMultiGridWindowStartIndex: startIndex
        )
    }

    @Test("Zooming .cell4 preserves active binding, trade/step semantics, and lossless sessionPeriodPaneState normalization")
    func zoomCell4FromGrid2x3PreservesBindingAndPersistence() {
        let engine = makeEngine(paneMode: .multiGrid(.grid2x3), activePanel: .upper, startIndex: 1)
        // Order: [m1, m3, m5, m15, m30, m60, daily, weekly, monthly], startIndex=1 -> cell4 is m60
        #expect(engine.period(of: .cell4) == .m60)

        let zoomOutcome = engine.togglePaneMode(for: .cell4)
        #expect(zoomOutcome == .switched(.single(.cell4)))
        #expect(engine.paneMode == .single(.cell4))
        #expect(engine.activePanel == .cell4)
        #expect(engine.isTemporarilyZoomedFromMultiGrid == true)
        #expect(engine.multiGridZoomRestoreState == MultiGridZoomRestoreState(
            template: .grid2x3,
            windowStartIndex: 1,
            zoomedPanel: .cell4,
            originPeriod: .m60
        ))

        // Persistence normalization must never serialize transient `.single(.cell4)`
        let persisted = engine.sessionPeriodPaneState
        #expect(persisted.paneMode == .multiGrid(.grid2x3))
        #expect(persisted.multiGridWindowStartIndex == 1)
        #expect(persisted.activePanel == .cell4)

        // Trading / observing while zoomed stays bound to activePanel == .cell4
        let tickBefore = engine.tick.globalTickIndex
        engine.holdOrObserve(panel: .cell4)
        #expect(engine.tick.globalTickIndex > tickBefore)
        #expect(engine.activePanel == .cell4)

        // Restore without period change preserves exact template, startIndex, activePanel & re-arms drawing mode
        engine.toggleDrawingMode()
        #expect(engine.drawingSession.drawingModeActive == true)
        let restoreOutcome = engine.togglePaneMode(for: .cell4)
        #expect(restoreOutcome == .switched(.multiGrid(.grid2x3)))
        #expect(engine.paneMode == .multiGrid(.grid2x3))
        #expect(engine.multiGridWindowStartIndex == 1)
        #expect(engine.activePanel == .cell4)
        #expect(engine.isTemporarilyZoomedFromMultiGrid == false)
        #expect(engine.multiGridZoomRestoreState == nil)
        #expect(engine.drawingSession.drawingModeActive == true)
    }

    @Test("Period changes while zoomed (.cell4) work via period bar & swipe and choose restore active/drawing semantics cleanly")
    func periodChangesWhileZoomedAndRestoreSemantics() {
        // Case A: Change period to another period inside original window (.m15 is at cell2 in startIndex=1)
        let engineA = makeEngine(paneMode: .multiGrid(.grid2x3), activePanel: .upper, startIndex: 1)
        _ = engineA.togglePaneMode(for: .cell4)
        #expect(engineA.canSelectSinglePanePeriod(.m60) == false)
        #expect(engineA.canSelectSinglePanePeriod(.m15) == true)
        #expect(engineA.canSwitchPeriodCombo(direction: .toLarger) == true)
        let preview = engineA.previewAllVisiblePanelStatesAfterStep(.toSmaller)
        #expect(preview?[.cell4]?.period == .m30)

        engineA.toggleDrawingMode()
        engineA.drawingSession.addAnchor(DrawingAnchor(period: .m60, candleIndex: 0, price: 100), panel: .cell4)
        #expect(engineA.drawingSession.pendingAnchors.isEmpty == false)

        engineA.selectSinglePanePeriod(.m15)
        #expect(engineA.period(of: .cell4) == .m15)
        #expect(engineA.drawingSession.pendingAnchors.isEmpty == true)

        _ = engineA.togglePaneMode(for: .cell4)
        #expect(engineA.paneMode == .multiGrid(.grid2x3))
        #expect(engineA.multiGridWindowStartIndex == 1)
        // `.m15` belongs to `.cell2` in startIndex=1 window
        #expect(engineA.activePanel == .cell2)
        #expect(engineA.period(of: .cell4) == .m60)

        // Case B: Switch period combo via vertical swipe outside original window (.monthly), while drafting
        let engineB = makeEngine(paneMode: .multiGrid(.grid2x3), activePanel: .upper, startIndex: 1)
        _ = engineB.togglePaneMode(for: .cell4)
        engineB.selectSinglePanePeriod(.weekly)
        #expect(engineB.canSwitchPeriodCombo(direction: .toLarger) == true)
        engineB.switchPeriodCombo(direction: .toLarger)
        #expect(engineB.period(of: .cell4) == .monthly)

        engineB.toggleDrawingMode()
        engineB.drawingSession.addAnchor(DrawingAnchor(period: .monthly, candleIndex: 0, price: 100), panel: .cell4)
        #expect(engineB.drawingSession.pendingAnchors.isEmpty == false)
        _ = engineB.togglePaneMode(for: .cell4)
        #expect(engineB.paneMode == .multiGrid(.grid2x3))
        #expect(engineB.multiGridWindowStartIndex == 1)
        // `.monthly` is outside startIndex=1 2x3 window [m3..daily], so restore falls back to restore.zoomedPanel (.cell4)
        #expect(engineB.activePanel == .cell4)
        // Zoomed cell's period changed (.monthly != .m60), so stale draft anchors are cleared on restore
        #expect(engineB.drawingSession.pendingAnchors.isEmpty == true)
    }

    @Test("applyPadGridLayout clears temporary zoom cleanly on rotation / Split View / template change")
    func applyPadGridLayoutClearsTemporaryZoom() {
        let engine = makeEngine(paneMode: .multiGrid(.grid3x3), activePanel: .upper, startIndex: 0)
        _ = engine.togglePaneMode(for: .cell4)
        #expect(engine.isTemporarilyZoomedFromMultiGrid == true)

        let compactResolved = MultiGridLayoutResolver.resolve(
            deviceFamily: .padOrDesktop,
            containerSize: CGSize(width: 420, height: 900),
            isCompactHorizontalSizeClass: true,
            config: MultiGridLayoutConfig(portraitTemplate: .grid3x3, landscapeTemplate: .grid3x3),
            availableOrder: engine.availableSessionPeriodOrder,
            fallbackPaneMode: .dual,
            preferredWindowStart: 0
        )
        engine.applyPadGridLayout(compactResolved)
        #expect(engine.isTemporarilyZoomedFromMultiGrid == false)
        #expect(engine.multiGridZoomRestoreState == nil)
        #expect(engine.paneMode == .dual)
    }

    @Test("2-pane .dual <-> .single toggle has zero regression")
    func twoPaneToggleZeroRegression() {
        let engine = makeEngine(
            paneMode: .dual,
            activePanel: .lower,
            config: .default,
            startIndex: 0
        )
        let r1 = engine.togglePaneMode(for: .upper)
        #expect(r1 == .switched(.single(.upper)))
        #expect(engine.isTemporarilyZoomedFromMultiGrid == false)
        #expect(engine.activePanel == .upper)

        let r2 = engine.togglePaneMode(for: .upper)
        #expect(r2 == .switched(.dual))
        #expect(engine.paneMode == .dual)
        #expect(engine.isTemporarilyZoomedFromMultiGrid == false)
    }

    @Test("TrainingSessionCoordinator.seedChartIndicatorConfig seeds padSubChartCapacityConfig from settings")
    func coordinatorSeedsPadSubChartCapacityConfig() async throws {
        let candles = TrainingSessionCoordinatorConstructionTests.validCandles(m3Count: 8)
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        let replay = InMemoryPendingReplayRepository()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pending,
                pendingReplay: replay
            )
        )
        cache._seedForTesting([TrainingSessionCoordinatorConstructionTests.cachedFile(id: 1, filename: "set.sqlite")])

        var customSettings = AppSettings.default
        customSettings.padSubChartCapacityConfig = PadSubChartCapacityConfig(
            portrait3Rows: .two,
            landscape3Rows: .one
        )
        let dao = InMemorySettingsDAO()
        try dao.saveSettings(customSettings)
        let settingsStore = SettingsStore(settingsDAO: dao)
        let coord = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(candles: candles),
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: replay,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending),
            settingsDAO: dao,
            cache: cache,
            settings: settingsStore
        )

        let engine = try await coord.startNewNormalSession()
        #expect(engine.padSubChartCapacityConfig == customSettings.padSubChartCapacityConfig)
    }

    @Test("Same-cell zoom and unchanged-period restore skip draft alert and preserve pending anchors; different cell/period require confirmation")
    func togglePaneDraftConfirmationPreservesSameCellAndUnchangedPeriod() {
        let engine = makeEngine(paneMode: .multiGrid(.grid2x2), activePanel: .cell2)
        engine.toggleDrawingMode()
        let pCell2 = engine.period(of: .cell2)
        engine.drawingSession.addAnchor(
            DrawingAnchor(period: pCell2, candleIndex: 10, price: 100),
            panel: .cell2
        )
        #expect(DrawingEditRouter.hasUnfinishedDraft(engine: engine) == true)

        // Same-cell zoom preserves draft without confirmation; different cell requires confirmation
        #expect(engine.togglePaneRequiresDraftConfirmation(for: .cell2) == false)
        #expect(engine.togglePaneRequiresDraftConfirmation(for: .cell3) == true)
        #expect(engine.togglePaneMode(for: .cell2) == .switched(.single(.cell2)))
        #expect(engine.drawingSession.pendingAnchors.count == 1)
        #expect(engine.drawingSession.pendingAnchorPanel == .cell2)

        // Unchanged-period restore preserves draft without confirmation
        #expect(engine.togglePaneRequiresDraftConfirmation(for: .cell2) == false)
        #expect(engine.togglePaneMode(for: .cell2) == .switched(.multiGrid(.grid2x2)))
        #expect(engine.drawingSession.pendingAnchors.count == 1)
        #expect(engine.drawingSession.pendingAnchorPanel == .cell2)

        // Re-zoom .cell2, switch period to .daily -> restore changes period -> requires confirmation
        #expect(engine.togglePaneMode(for: .cell2) == .switched(.single(.cell2)))
        engine.selectSinglePanePeriod(.daily)
        engine.drawingSession.addAnchor(
            DrawingAnchor(period: .daily, candleIndex: 12, price: 101),
            panel: .cell2
        )
        #expect(engine.togglePaneRequiresDraftConfirmation(for: .cell2) == true)

        // Legacy 2-pane .dual <-> .single always requires confirmation
        let legacyEngine = makeEngine(paneMode: .dual, activePanel: .upper)
        legacyEngine.toggleDrawingMode()
        legacyEngine.drawingSession.addAnchor(
            DrawingAnchor(period: legacyEngine.upperPanel.period, candleIndex: 10, price: 100),
            panel: .upper
        )
        #expect(legacyEngine.togglePaneRequiresDraftConfirmation(for: .upper) == true)
        #expect(legacyEngine.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        #expect(legacyEngine.togglePaneRequiresDraftConfirmation(for: .upper) == true)
    }

    @Test("Temporary 1x1 zoom preserves active red border while explicit 1x1 and legacy single-pane hide it")
    func temporaryZoomPreservesActiveRedBorderOnly() {
        #expect(TrainingPanelHighlight.shouldShowRedBorder(
            showsActivePanelHighlight: true,
            paneMode: .single(.cell4),
            panel: .cell4,
            activePanel: .cell4,
            isTemporarilyZoomedFromMultiGrid: true
        ) == true)
        #expect(TrainingPanelHighlight.shouldShowRedBorder(
            showsActivePanelHighlight: true,
            paneMode: .single(.cell4),
            panel: .cell3,
            activePanel: .cell4,
            isTemporarilyZoomedFromMultiGrid: true
        ) == false)
        #expect(TrainingPanelHighlight.shouldShowRedBorder(
            showsActivePanelHighlight: true,
            paneMode: .multiGrid(.grid1x1),
            panel: .upper,
            activePanel: .upper,
            isTemporarilyZoomedFromMultiGrid: false
        ) == false)
        #expect(TrainingPanelHighlight.shouldShowRedBorder(
            showsActivePanelHighlight: true,
            paneMode: .single(.upper),
            panel: .upper,
            activePanel: .upper,
            isTemporarilyZoomedFromMultiGrid: false
        ) == false)
    }
}
