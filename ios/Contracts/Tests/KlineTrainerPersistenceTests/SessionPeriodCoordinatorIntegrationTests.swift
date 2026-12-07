import Foundation
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

#if DEBUG
@MainActor
@Suite("SessionPeriodCoordinatorIntegrationTests", .serialized)
struct SessionPeriodCoordinatorIntegrationTests {

    private static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    private func makeFreshDB() throws -> (url: URL, db: DefaultAppDB) {
        let url = try AppDBFixture.makeFreshDB()
        let db = try DefaultAppDB(dbPath: url)
        try db.resetAllTrainingProgress(toCapital: 100_000)
        return (url, db)
    }

    private static func makeCandles(
        periods: [Period],
        m3Count: Int = 12
    ) -> [Period: [KLineCandle]] {
        let atomicPeriod: Period = periods.contains(.m1) ? .m1 : .m3
        func makeCandle(_ p: Period, gi: Int, egi: Int, close: Double) -> KLineCandle {
            let dtIdx = TrainingSetPeriodSemantics.isCloseLabelled(p) ? egi : gi
            return KLineCandle(
                period: p,
                datetime: 1_700_000_000 + Int64(dtIdx) * 180,
                open: close,
                high: close + 1,
                low: close - 1,
                close: close,
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: p == atomicPeriod ? gi : nil,
                endGlobalIndex: egi
            )
        }
        var result: [Period: [KLineCandle]] = [:]
        let last = m3Count - 1
        for p in periods {
            if p == atomicPeriod {
                result[p] = (0..<m3Count).map { makeCandle(p, gi: $0, egi: $0, close: 10 + Double($0) * 0.1) }
            } else {
                result[p] = [
                    makeCandle(p, gi: 0, egi: last, close: 10.6)
                ]
            }
        }
        return result
    }

    private func makeCoordinator(
        db: DefaultAppDB,
        settings: SettingsStore,
        periods: [Period] = PeriodPaneConfig.allPeriodsSmallToLarge,
        schemaVersion: Int = 3
    ) -> TrainingSessionCoordinator {
        let cache = InMemoryCacheManager()
        cache._seedForTesting([
            TrainingSetFile(
                id: 1,
                filename: "set.sqlite",
                localURL: URL(fileURLWithPath: "/tmp/set.sqlite"),
                schemaVersion: schemaVersion,
                lastAccessedAt: 1,
                downloadedAt: 1
            )
        ])
        return TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(
                candles: Self.makeCandles(periods: periods),
                schemaVersion: schemaVersion
            ),
            recordRepo: db,
            pendingRepo: db,
            pendingReplayRepo: db,
            reviewArchiveRepo: db,
            finalization: db,
            settingsDAO: db,
            cache: cache,
            settings: settings
        )
    }

    private func seedFinishedRecord(db: DefaultAppDB, schemaVersion: Int = 3) throws -> Int64 {
        try db.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: "set.sqlite",
                trainingSetSchemaVersion: schemaVersion,
                createdAt: 1,
                stockCode: "000001",
                stockName: "测试股",
                startYear: 2020,
                startMonth: 1,
                totalCapital: 100_000,
                profit: 0,
                returnRate: 0,
                maxDrawdown: -0.02,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: Self.fees,
                finalTick: 11
            ),
            ops: [],
            drawings: []
        )
    }

    @Test("Global/session isolation: global mutations do not pollute running session, and session mutations never write back to global")
    func globalSessionIsolation_normalLifecycle() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let settings = SettingsStore(settingsDAO: db)

        let globalCustom = PeriodPaneConfig(
            enabledOrder: [.weekly, .daily, .m60, .m15],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .daily, lower: .m60),
            defaultSinglePeriod: .daily
        )
        try await settings.update { $0.periodPaneConfig = globalCustom }

        let coord = makeCoordinator(db: db, settings: settings)
        let engine1 = try await coord.startNewNormalSession()
        #expect(engine1.sessionPeriodOrder == [.weekly, .daily, .m60, .m15])
        #expect(engine1.paneMode == .dual)
        #expect(engine1.upperPanel.period == .daily)
        #expect(engine1.lowerPanel.period == .m60)

        // Mutating global settings mid-session does NOT disturb running engine.
        try await settings.update {
            $0.periodPaneConfig = PeriodPaneConfig(
                enabledOrder: [.m1, .m5, .m15, .daily],
                defaultPaneMode: .single,
                defaultDualPair: PeriodPair(upper: .m1, lower: .m5),
                defaultSinglePeriod: .m5
            )
        }
        #expect(engine1.sessionPeriodOrder == [.weekly, .daily, .m60, .m15])
        #expect(engine1.paneMode == .dual)

        // Mutating in-session order & toggling single-pane + saving progress leaves global settings intact.
        engine1.applySessionPeriodOrder([.m15, .m60, .daily, .weekly, .monthly])
        #expect(engine1.togglePaneMode(for: .upper) == .switched(.single(.upper)))
        try await coord.saveProgress(engine: engine1)

        #expect(settings.settings.periodPaneConfig.defaultSinglePeriod == .m5)
        #expect(settings.settings.periodPaneConfig.enabledOrder == [.m1, .m5, .m15, .daily])

        // Quit + resume restores exact in-session state!
        await coord.endSession()
        let resumed = try #require(try await coord.resumePending())
        #expect(resumed.sessionPeriodOrder == [.m15, .m60, .daily, .weekly, .monthly])
        #expect(resumed.paneMode == .single(.upper))
        #expect(resumed.activePanel == .upper)
        #expect(resumed.singlePaneReturnSide == .upper)

        // Finishing session and starting next session cleanly initializes from current global settings!
        _ = try await coord.finalize(engine: resumed)
        let engine2 = try await coord.startNewNormalSession()
        #expect(engine2.sessionPeriodOrder == [.m1, .m5, .m15, .daily])
        #expect(engine2.paneMode == .single(.upper))
        #expect(engine2.upperPanel.period == .m5)
        await coord.endSession()
    }

    @Test("Replay: baseline detects periodPaneState changes, persists & resumes cleanly, never pollutes global")
    func replayPeriodPanePersistenceAndBaseline() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let settings = SettingsStore(settingsDAO: db)
        let globalBefore = PeriodPaneConfig(
            enabledOrder: [.m3, .m15, .m60, .daily],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .m15, lower: .m60),
            defaultSinglePeriod: .m60
        )
        try await settings.update { $0.periodPaneConfig = globalBefore }

        let coord = makeCoordinator(db: db, settings: settings)
        let recId = try seedFinishedRecord(db: db)

        let replayEngine = try await coord.replay(recordId: recId)
        #expect(replayEngine.sessionPeriodOrder == [.m3, .m15, .m60, .daily])
        #expect(replayEngine.upperPanel.period == .m15)
        #expect(replayEngine.lowerPanel.period == .m60)

        // No-op save without edits cleanly skips persisting pending_replay.
        try await coord.saveProgress(engine: replayEngine)
        #expect(try db.loadReplay() == nil)

        // Toggling to single mode dirties ReplayBaseline -> saveProgress persists pending_replay + sidecar!
        #expect(replayEngine.togglePaneMode(for: .lower) == .switched(.single(.lower)))
        replayEngine.applySessionPeriodOrder([.daily, .m60, .m15])
        try await coord.saveProgress(engine: replayEngine)
        #expect(try db.loadReplay() != nil)
        #expect(settings.settings.periodPaneConfig == globalBefore)

        await coord.endSession()
        let resumedReplay = try #require(try await coord.resumePendingReplay(recordId: recId))
        #expect(resumedReplay.paneMode == .single(.lower))
        #expect(resumedReplay.activePanel == .lower)
        #expect(resumedReplay.singlePaneReturnSide == .lower)
        #expect(resumedReplay.sessionPeriodOrder == [.daily, .m60, .m15])
        await coord.endSession()
    }

    @Test("Legacy v1.19 pending record with nil periodPaneState resumes gracefully in .dual")
    func legacyNilSidecarResume() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let settings = SettingsStore(settingsDAO: db)

        let active = try db.activeEpoch()
        let legacyPending = try PendingTraining(
            trainingSetFilename: "set.sqlite",
            trainingSetSchemaVersion: 2,
            globalTickIndex: 3,
            upperPeriod: .m15,
            lowerPeriod: .m60,
            positionData: JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: Self.fees,
            tradeOperations: [],
            drawings: [],
            startedAt: 10,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "legacy-sk",
            periodPaneState: nil
        ).withEpoch(id: active.id, revision: active.revision)
        try db.savePending(legacyPending)

        let v2Periods: [Period] = [.m3, .m15, .m60, .daily, .weekly, .monthly]
        let coord = makeCoordinator(db: db, settings: settings, periods: v2Periods, schemaVersion: 2)
        let resumed = try #require(try await coord.resumePending())
        #expect(resumed.paneMode == .dual)
        #expect(resumed.upperPanel.period == .m15)
        #expect(resumed.lowerPanel.period == .m60)
        await coord.endSession()
    }

    @Test("v2 cached training set with all 9 periods enabled gracefully filters .m1/.m5/.m30 while preserving custom order")
    func v2CachedSet_filtersMissingPeriodsMaintainingOrder() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let settings = SettingsStore(settingsDAO: db)
        try await settings.update {
            $0.periodPaneConfig = PeriodPaneConfig(
                enabledOrder: PeriodPaneConfig.allPeriodsLargeToSmall,
                defaultPaneMode: .dual,
                defaultDualPair: PeriodPair(upper: .m30, lower: .m15),
                defaultSinglePeriod: .m5
            )
        }
        let v2Periods: [Period] = [.m3, .m15, .m60, .daily, .weekly, .monthly]
        let coord = makeCoordinator(db: db, settings: settings, periods: v2Periods, schemaVersion: 2)
        let engine = try await coord.startNewNormalSession()

        // Keeps relative large-to-small order minus v3-only [.m30, .m5, .m1]
        #expect(engine.sessionPeriodOrder == [.monthly, .weekly, .daily, .m60, .m15, .m3])
        #expect(engine.paneMode == .dual)
        #expect(v2Periods.contains(engine.upperPanel.period))
        #expect(v2Periods.contains(engine.lowerPanel.period))
        await coord.endSession()
    }

    @Test("D1.5: Replay baseline detects layoutMode-only change and resumes single mode without mutating global")
    func replayAndNormal_sessionLayoutModePersistsWithoutGlobalWriteback() async throws {
        let (url, db) = try makeFreshDB()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let settings = SettingsStore(settingsDAO: db)
        let globalBefore = PeriodPaneConfig(
            enabledOrder: [.m3, .m15, .m60, .daily],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .m15, lower: .m60),
            defaultSinglePeriod: .m60
        )
        try await settings.update { $0.periodPaneConfig = globalBefore }

        let coord = makeCoordinator(db: db, settings: settings)
        let recId = try seedFinishedRecord(db: db)
        let replayEngine = try await coord.replay(recordId: recId)
        #expect(replayEngine.sessionLayoutMode == .dual)

        // Switching only layoutMode (zoomed .single(.lower) -> pure .single(.lower))
        // dirties ReplayBaseline without mutating global settings
        #expect(replayEngine.togglePaneMode(for: .lower) == .switched(.single(.lower)))
        #expect(replayEngine.sessionLayoutMode == .dual)
        #expect(replayEngine.setSessionLayoutMode(.single) == .switched(.single(.lower)))
        #expect(!replayEngine.allowsVerticalPeriodSwipe)
        #expect(!replayEngine.showsReturnToDualButton)
        try await coord.saveProgress(engine: replayEngine)
        #expect(try db.loadReplay()?.periodPaneState?.layoutMode == .single)
        #expect(settings.settings.periodPaneConfig == globalBefore)

        await coord.endSession()
        let resumedReplay = try #require(try await coord.resumePendingReplay(recordId: recId))
        #expect(resumedReplay.sessionLayoutMode == .single)
        #expect(!resumedReplay.allowsVerticalPeriodSwipe)
        #expect(!resumedReplay.showsReturnToDualButton)
        resumedReplay.resetSessionPeriodOrderToGlobal(globalBefore)
        #expect(resumedReplay.sessionLayoutMode == .dual)
        #expect(resumedReplay.allowsVerticalPeriodSwipe)
        await coord.endSession()
    }
}
#endif
