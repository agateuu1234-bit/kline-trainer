import Foundation
import Testing
@preconcurrency import GRDB
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("PeriodPanePersistenceTests", .serialized)
struct PeriodPanePersistenceTests {

    private static let fee = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)

    private func makeCustomConfig() -> PeriodPaneConfig {
        PeriodPaneConfig(
            enabledOrder: [.monthly, .weekly, .daily, .m15, .m1],
            defaultPaneMode: .single,
            defaultDualPair: PeriodPair(upper: .daily, lower: .m15),
            defaultSinglePeriod: .m15
        )
    }

    private func makeSampleState() -> SessionPeriodPaneState {
        SessionPeriodPaneState(
            periodOrder: [.m5, .m30, .daily],
            paneMode: .single(.lower),
            activePanel: .lower,
            singlePaneReturnSide: .lower
        )
    }

    private func insertEpochRecord(
        db: DefaultAppDB,
        filename: String = "z.sqlite",
        epoch: TrainingEpoch? = nil
    ) throws -> Int64 {
        let resolvedEpoch = try epoch ?? db.activeEpoch()
        return try db.finalizeSession(
            record: TrainingRecord(
                id: nil,
                trainingSetFilename: filename,
                createdAt: 1,
                stockCode: "000001",
                stockName: "测试",
                startYear: 2020,
                startMonth: 1,
                totalCapital: resolvedEpoch.initialCapital,
                profit: 0,
                returnRate: 0,
                maxDrawdown: 0,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: Self.fee,
                finalTick: 10
            ).withEpoch(id: resolvedEpoch.id, revision: resolvedEpoch.revision),
            ops: [],
            drawings: [],
            sessionKey: "sk-\(UUID().uuidString)"
        ).id
    }

    private func makePendingTraining(
        sessionKey: String,
        filename: String = "t.sqlite",
        periodPaneState: SessionPeriodPaneState?
    ) throws -> PendingTraining {
        try PendingTraining(
            trainingSetFilename: filename,
            globalTickIndex: 10,
            upperPeriod: .m30,
            lowerPeriod: .daily,
            positionData: Data([1, 2]),
            cashBalance: 90_000,
            feeSnapshot: Self.fee,
            tradeOperations: [],
            drawings: [],
            startedAt: 100,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: sessionKey,
            periodPaneState: periodPaneState
        )
    }

    private func makePendingReplay(
        recordId: Int64,
        startedAt: Int64,
        filename: String = "z.sqlite",
        periodPaneState: SessionPeriodPaneState?
    ) throws -> PendingReplay {
        try PendingReplay(
            recordId: recordId,
            trainingSetFilename: filename,
            globalTickIndex: 5,
            upperPeriod: .m30,
            lowerPeriod: .daily,
            positionData: Data([3]),
            cashBalance: 95_000,
            feeSnapshot: Self.fee,
            tradeOperations: [],
            drawings: [],
            startedAt: startedAt,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: periodPaneState
        )
    }

    @Test("SettingsDAOImpl: default config keeps settings COUNT(*) == 4, non-default roundtrips, corrupt JSON falls back")
    func settingsDAO_periodPaneConfig_roundtripAndDefaultInvariant() throws {
        let dbURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: dbURL)
        let rawQueue = try AppDBFixture.openRaw(at: dbURL)

        let baselineCount: Int = try rawQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM settings") ?? -1
        }
        #expect(baselineCount == 0)

        var settings = try db.loadSettings()
        #expect(settings.periodPaneConfig == .default)
        try db.saveSettings(settings)
        let savedDefaultCount: Int = try rawQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM settings") ?? -1
        }
        #expect(savedDefaultCount == 4)

        // Saving custom config writes period_pane_config and preserves all fields.
        let custom = makeCustomConfig()
        settings.periodPaneConfig = custom
        try db.saveSettings(settings)

        let loadedCustom = try db.loadSettings()
        #expect(loadedCustom.periodPaneConfig == custom)

        let customRowPresent: Int = try rawQueue.read {
            try Int.fetchOne(
                $0,
                sql: "SELECT COUNT(*) FROM settings WHERE key = ?",
                arguments: ["period_pane_config"]
            ) ?? -1
        }
        #expect(customRowPresent == 1)

        // Corrupt JSON falls back safely to .default instead of throwing.
        try rawQueue.write { rawDB in
            try rawDB.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: ["period_pane_config", "{corrupt_json"]
            )
        }
        let loadedCorrupt = try db.loadSettings()
        #expect(loadedCorrupt.periodPaneConfig == .default)

        // Saving .default removes the key so fresh-install COUNT(*) == 4 holds.
        settings.periodPaneConfig = .default
        try db.saveSettings(settings)
        let afterDefaultSaveCount: Int = try rawQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM settings") ?? -1
        }
        #expect(afterDefaultSaveCount == 4)

        // Custom -> repairAllToDefaults removes period_pane_config key too (5 core settings rows remain).
        settings.periodPaneConfig = custom
        try db.saveSettings(settings)
        try db.repairAllToDefaults()
        let afterRepairCount: Int = try rawQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM settings") ?? -1
        }
        #expect(afterRepairCount == 5)
        let repairedSidecarRows: Int = try rawQueue.read {
            try Int.fetchOne(
                $0,
                sql: "SELECT COUNT(*) FROM settings WHERE key = ?",
                arguments: ["period_pane_config"]
            ) ?? -1
        }
        #expect(repairedSidecarRows == 0)
        #expect(try db.loadSettings().periodPaneConfig == .default)
    }

    @Test("PendingTraining: atomic sidecar roundtrip, nil clears stale sidecar, sessionKey mismatch/corrupt JSON returns nil")
    func pendingTraining_periodPaneState_atomicSidecarAndGuards() throws {
        let dbURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: dbURL)
        let rawQueue = try AppDBFixture.openRaw(at: dbURL)

        let state = makeSampleState()
        try db.savePending(try makePendingTraining(sessionKey: "sk-1", periodPaneState: state))
        let loaded1 = try db.loadPending()
        #expect(loaded1?.periodPaneState == state)

        // Corrupt JSON in sidecar returns nil without failing loadPending.
        try rawQueue.write { rawDB in
            try rawDB.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [PendingPeriodStateSidecar.keyTrainingState, "{bad"]
            )
        }
        let loadedCorrupt = try db.loadPending()
        #expect(loadedCorrupt != nil)
        #expect(loadedCorrupt?.periodPaneState == nil)

        // sessionKey mismatch ignores stale sidecar.
        try db.savePending(try makePendingTraining(sessionKey: "sk-1", periodPaneState: state))
        try rawQueue.write { rawDB in
            try rawDB.execute(
                sql: "UPDATE pending_training SET session_key = ? WHERE id = 1",
                arguments: ["sk-other"]
            )
        }
        let loadedMismatch = try db.loadPending()
        #expect(loadedMismatch?.sessionKey == "sk-other")
        #expect(loadedMismatch?.periodPaneState == nil)

        // Saving with periodPaneState == nil cleans up stale sidecar row.
        try db.savePending(try makePendingTraining(sessionKey: "sk-2", periodPaneState: state))
        try db.savePending(try makePendingTraining(sessionKey: "sk-3", periodPaneState: nil))
        let sidecarRows: Int = try rawQueue.read {
            try Int.fetchOne(
                $0,
                sql: "SELECT COUNT(*) FROM settings WHERE key = ?",
                arguments: [PendingPeriodStateSidecar.keyTrainingState]
            ) ?? -1
        }
        #expect(sidecarRows == 0)

        // Modifying global settings does not affect saved session periodPaneState.
        try db.savePending(try makePendingTraining(sessionKey: "sk-4", periodPaneState: state))
        var settings = try db.loadSettings()
        settings.periodPaneConfig = makeCustomConfig()
        try db.saveSettings(settings)
        #expect(try db.loadPending()?.periodPaneState == state)
        #expect(try db.loadSettings().periodPaneConfig == makeCustomConfig())
    }

    @Test("PendingReplay: atomic sidecar roundtrip, recordId/startedAt mismatch returns nil, nil clears stale sidecar")
    func pendingReplay_periodPaneState_atomicSidecarAndGuards() throws {
        let dbURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: dbURL)
        let rawQueue = try AppDBFixture.openRaw(at: dbURL)

        let recordId = try insertEpochRecord(db: db)
        let state = makeSampleState()
        try db.saveReplay(try makePendingReplay(recordId: recordId, startedAt: 555, periodPaneState: state))
        #expect(try db.loadReplay()?.periodPaneState == state)

        // Corrupt JSON returns nil periodPaneState without failing loadReplay.
        try rawQueue.write { rawDB in
            try rawDB.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [PendingPeriodStateSidecar.keyReplayState, "not-json"]
            )
        }
        let corruptReplay = try db.loadReplay()
        #expect(corruptReplay != nil)
        #expect(corruptReplay?.periodPaneState == nil)

        // startedAt mismatch rejects stale sidecar.
        try db.saveReplay(try makePendingReplay(recordId: recordId, startedAt: 555, periodPaneState: state))
        try rawQueue.write { rawDB in
            try rawDB.execute(sql: "UPDATE pending_replay SET started_at = 777 WHERE id = 1")
        }
        let startedMismatch = try db.loadReplay()
        #expect(startedMismatch?.startedAt == 777)
        #expect(startedMismatch?.periodPaneState == nil)

        // Saving with periodPaneState == nil deletes sidecar.
        try db.saveReplay(try makePendingReplay(recordId: recordId, startedAt: 888, periodPaneState: state))
        try db.saveReplay(try makePendingReplay(recordId: recordId, startedAt: 999, periodPaneState: nil))
        let sidecarRows: Int = try rawQueue.read {
            try Int.fetchOne(
                $0,
                sql: "SELECT COUNT(*) FROM settings WHERE key = ?",
                arguments: [PendingPeriodStateSidecar.keyReplayState]
            ) ?? -1
        }
        #expect(sidecarRows == 0)
    }

    @Test("Sidecar cleanup symmetry across clearPending, clearReplay, clearReplay(ifRecordId:), clearPendingSlots, deleteArchivedEpoch")
    func sidecarCleanup_symmetry() throws {
        let dbURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: dbURL)
        let rawQueue = try AppDBFixture.openRaw(at: dbURL)
        let state = makeSampleState()

        func countSidecar(_ key: String) throws -> Int {
            try rawQueue.read {
                try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM settings WHERE key = ?", arguments: [key]) ?? -1
            }
        }

        // 1. clearPending clears training sidecar
        try db.savePending(try makePendingTraining(sessionKey: "c-1", periodPaneState: state))
        #expect(try countSidecar(PendingPeriodStateSidecar.keyTrainingState) == 1)
        try db.clearPending()
        #expect(try countSidecar(PendingPeriodStateSidecar.keyTrainingState) == 0)

        // 2. clearReplay + clearReplay(ifRecordId:) symmetry
        let recA = try insertEpochRecord(db: db, filename: "a.sqlite")
        let recB = try insertEpochRecord(db: db, filename: "b.sqlite")
        try db.saveReplay(try makePendingReplay(recordId: recA, startedAt: 10, filename: "a.sqlite", periodPaneState: state))
        try db.clearReplay()
        #expect(try countSidecar(PendingPeriodStateSidecar.keyReplayState) == 0)

        try db.saveReplay(try makePendingReplay(recordId: recA, startedAt: 10, filename: "a.sqlite", periodPaneState: state))
        try db.clearReplay(ifRecordId: recB) // non-matching must keep sidecar!
        #expect(try countSidecar(PendingPeriodStateSidecar.keyReplayState) == 1)
        try db.clearReplay(ifRecordId: recA) // matching clears sidecar
        #expect(try countSidecar(PendingPeriodStateSidecar.keyReplayState) == 0)

        // 3. clearPendingSlots(matchingFilename:) conditional cleanup
        try db.savePending(try makePendingTraining(sessionKey: "c-2", filename: "keep.sqlite", periodPaneState: state))
        try db.saveReplay(try makePendingReplay(recordId: recA, startedAt: 20, filename: "drop.sqlite", periodPaneState: state))
        try db.clearPendingSlots(matchingFilename: "drop.sqlite")
        #expect(try countSidecar(PendingPeriodStateSidecar.keyTrainingState) == 1)
        #expect(try countSidecar(PendingPeriodStateSidecar.keyReplayState) == 0)
        try db.clearPendingSlots(matchingFilename: "keep.sqlite")
        #expect(try countSidecar(PendingPeriodStateSidecar.keyTrainingState) == 0)

        // 4. deleteArchivedEpoch clears replay sidecar only when matching pending_replay was deleted
        let ep1 = try db.activeEpoch()
        let ep1Rec = try insertEpochRecord(db: db, filename: "ep1.sqlite", epoch: ep1)
        try db.resetAllTrainingProgress(toCapital: 150_000)
        let ep2 = try db.activeEpoch()
        _ = try insertEpochRecord(db: db, filename: "ep2.sqlite", epoch: ep2)
        try db.resetAllTrainingProgress(toCapital: 200_000)

        try db.saveReplay(try makePendingReplay(recordId: ep1Rec, startedAt: 30, filename: "ep1.sqlite", periodPaneState: state))
        try db.deleteArchivedEpoch(id: ep2.id) // deleting unrelated archived epoch leaves ep1Rec replay + sidecar intact
        #expect(try countSidecar(PendingPeriodStateSidecar.keyReplayState) == 1)
        try db.deleteArchivedEpoch(id: ep1.id)
        #expect(try countSidecar(PendingPeriodStateSidecar.keyReplayState) == 0)
    }

    @Test("SessionPeriodPaneState roundtrips cleanly across pending_training/pending_replay and ignores extra layoutMode key")
    func layoutModeSidecarRoundtripAndLegacyDecode() throws {
        let dbURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: dbURL)
        let rawQueue = try AppDBFixture.openRaw(at: dbURL)

        let singleState = SessionPeriodPaneState(
            periodOrder: [.m15, .m60, .daily],
            paneMode: .single(.lower),
            activePanel: .lower,
            singlePaneReturnSide: .lower
        )
        try db.savePending(try makePendingTraining(sessionKey: "lm-1", periodPaneState: singleState))
        #expect(try db.loadPending()?.periodPaneState == singleState)

        let recId = try insertEpochRecord(db: db)
        try db.saveReplay(try makePendingReplay(recordId: recId, startedAt: 42, periodPaneState: singleState))
        #expect(try db.loadReplay()?.periodPaneState == singleState)

        // Envelope containing deprecated layoutMode field decodes safely into 4-field state
        let legacyEnvelopeJSON = """
        {
          "sessionKey": "lm-1",
          "startedAt": 100,
          "state": {
            "periodOrder": ["\(Period.m15.rawValue)", "\(Period.m60.rawValue)"],
            "paneMode": {"kind": "single", "panel": "upper"},
            "activePanel": "upper",
            "singlePaneReturnSide": "upper",
            "layoutMode": "single"
          }
        }
        """
        try rawQueue.write { rawDB in
            try rawDB.execute(
                sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                arguments: [PendingPeriodStateSidecar.keyTrainingState, legacyEnvelopeJSON]
            )
        }
        let decodedLegacy = try db.loadPending()?.periodPaneState
        #expect(decodedLegacy?.paneMode == .single(.upper))
        #expect(decodedLegacy?.periodOrder == [.m15, .m60])
    }
}
