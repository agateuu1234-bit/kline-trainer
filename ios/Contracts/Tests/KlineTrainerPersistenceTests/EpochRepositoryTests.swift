import Testing
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("EpochRepository & M0.4 Gate 1 Runtime Failure-Injection Matrix")
struct EpochRepositoryTests {

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EpochRepoTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeRecord(
        createdAt: Int64 = 1_700_000_100,
        totalCapital: Double = AppSettings.defaultTotalCapital,
        profit: Double = 10_000,
        epochId: Int64? = nil,
        epochRevision: Int64? = nil
    ) -> TrainingRecord {
        TrainingRecord(
            id: nil,
            trainingSetFilename: "set.sqlite",
            createdAt: createdAt,
            stockCode: "600001",
            stockName: "测试股",
            startYear: 2024,
            startMonth: 1,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: profit / max(1, totalCapital),
            maxDrawdown: -0.05,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            finalTick: 10
        ).withEpoch(id: epochId, revision: epochRevision)
    }

    private static func makePending(
        sessionKey: String = "SK-1",
        accumulatedCapital: Double = AppSettings.defaultTotalCapital,
        epochId: Int64? = 1,
        epochRevision: Int64? = 1
    ) throws -> PendingTraining {
        try PendingTraining(
            trainingSetFilename: "set.sqlite",
            globalTickIndex: 3,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: JSONEncoder().encode(PositionManager()),
            cashBalance: accumulatedCapital,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_000,
            accumulatedCapital: accumulatedCapital,
            drawdown: DrawdownAccumulator(peakCapital: accumulatedCapital, maxDrawdown: 0),
            sessionKey: sessionKey
        ).withEpoch(id: epochId, revision: epochRevision)
    }

    private static func makeReplay(recordId: Int64) throws -> PendingReplay {
        try PendingReplay(
            recordId: recordId,
            trainingSetFilename: "set.sqlite",
            globalTickIndex: 3,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        )
    }

    private static func makeOp(tick: Int = 1) -> TradeOperation {
        TradeOperation(
            globalTick: tick, period: .m3, direction: .buy, price: 10,
            shares: 100, positionTier: .tier1, commission: 1, stampDuty: 0,
            totalCost: 1001, createdAt: 1_700_000_000)
    }

    private static func makeDrawing(id: String = "d1") -> DrawingObject {
        DrawingObject(
            id: id,
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m3, candleIndex: 0, price: 10)],
            isExtended: false,
            panelPosition: 0)
    }

    // MARK: - DefaultAppDB.init Gate 1

    @Test("DefaultAppDB.init Gate 1: grandparent regular file / parent regular file / non-SQLite / diskFull")
    func defaultAppDB_init_gate1_allFailureModes() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let blocker = dir.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)

        // 1) grandparent regular file -> FileManager.createDirectory fails -> .ioError("io_error")
        let nestedPath = blocker.appendingPathComponent("nested/app.sqlite")
        #expect(throws: AppError.persistence(.ioError("io_error"))) {
            _ = try DefaultAppDB(dbPath: nestedPath)
        }

        // 2) immediate parent regular file -> fileExists skips createDirectory -> SQLITE_CANTOPEN
        let directChildPath = blocker.appendingPathComponent("app.sqlite")
        #expect(throws: AppError.persistence(.ioError("sqlite_cantopen"))) {
            _ = try DefaultAppDB(dbPath: directChildPath)
        }

        // 3) non-SQLite bytes -> SQLITE_NOTADB -> .dbCorrupted
        let corruptDB = dir.appendingPathComponent("corrupt.sqlite")
        try Data("not a sqlite database file".utf8).write(to: corruptDB)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try DefaultAppDB(dbPath: corruptDB)
        }

        // 4) SQLITE_FULL translation + prepareDatabaseHook PRAGMA max_page_count = 1
        #expect(
            PersistenceErrorMapping.translate(DatabaseError(resultCode: .SQLITE_FULL))
                == AppError.persistence(.diskFull)
        )
        let fullDB = dir.appendingPathComponent("diskfull.sqlite")
        #expect(throws: AppError.persistence(.diskFull)) {
            _ = try DefaultAppDB(dbPath: fullDB) { db in
                try db.execute(sql: "PRAGMA max_page_count = 1")
            }
        }
    }

    // MARK: - T1: finalizeSession & authoritativeActiveCapital

    @Test("T1: fresh install allows_missing_total_capital == 1, turns 0 after first finalize; bankrupt & drift fail-closed")
    func t1_finalize_capitalTruth_revision_and_bankruptcy() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))

        let active = try db.activeEpoch()
        #expect(active.epochNumber == 1)
        #expect(active.revision == 1)
        #expect(try db.activeBalance() == AppSettings.defaultTotalCapital)

        // Missing total_capital still forbidden when revision > 1
        try db.resetAllTrainingProgress(toCapital: 200_000)
        try db.dbQueue.write { try $0.execute(sql: "DELETE FROM settings WHERE key = 'total_capital'") }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.activeBalance()
        }

        // Restore cleanly via resetAllTrainingProgress
        try db.resetAllTrainingProgress(toCapital: 200_000)
        let rev3Epoch = try db.activeEpoch()
        #expect(rev3Epoch.revision == 3)

        // Stale revision rejected even with matching capital
        let staleRec = Self.makeRecord(
            totalCapital: 200_000, profit: 5_000, epochId: rev3Epoch.id, epochRevision: 1)
        do {
            _ = try db.finalizeSession(record: staleRec, ops: [], drawings: [], sessionKey: "SK-STALE")
            Issue.record("expected stale revision rejection")
        } catch let appErr as AppError {
            guard case .internalError(module: "P4-Epoch", _) = appErr else {
                Issue.record("expected P4-Epoch internalError, got \(appErr)")
                return
            }
        }

        // Unbound epochId rejected
        let unboundRec = Self.makeRecord(totalCapital: 200_000, profit: 5_000, epochId: nil, epochRevision: nil)
        do {
            _ = try db.finalizeSession(record: unboundRec, ops: [], drawings: [], sessionKey: "SK-UNBOUND")
            Issue.record("expected unbound epoch rejection")
        } catch let appErr as AppError {
            guard case .internalError(module: "P4-Epoch", _) = appErr else {
                Issue.record("expected P4-Epoch internalError, got \(appErr)")
                return
            }
        }

        // 1e-6 tolerance boundary: 0.001 drift rejected
        let driftRec = Self.makeRecord(
            totalCapital: 200_000.001, profit: 1_000, epochId: rev3Epoch.id, epochRevision: rev3Epoch.revision)
        do {
            _ = try db.finalizeSession(record: driftRec, ops: [], drawings: [], sessionKey: "SK-DRIFT")
            Issue.record("expected capital drift rejection")
        } catch let appErr as AppError {
            guard case .internalError = appErr else {
                Issue.record("expected internalError for drift, got \(appErr)")
                return
            }
        }

        // Valid finalize advances balance and clears matching pending
        try db.savePending(try Self.makePending(
            sessionKey: "SK-OK", accumulatedCapital: 200_000,
            epochId: rev3Epoch.id, epochRevision: rev3Epoch.revision))
        let okRec = Self.makeRecord(
            totalCapital: 200_000, profit: -200_000, epochId: rev3Epoch.id, epochRevision: rev3Epoch.revision)
        let res = try db.finalizeSession(record: okRec, ops: [], drawings: [], sessionKey: "SK-OK")
        #expect(res.totalCapital == 0)
        #expect(try db.activeBalance() == 0)

        // Bankrupt state rejects new finalize with .trade(.insufficientCash)
        let bankruptRec = Self.makeRecord(
            totalCapital: 1, profit: 10, epochId: rev3Epoch.id, epochRevision: rev3Epoch.revision)
        #expect(throws: AppError.trade(.insufficientCash)) {
            _ = try db.finalizeSession(record: bankruptRec, ops: [], drawings: [], sessionKey: "SK-BANKRUPT")
        }

        // Idempotent retry fails closed if total_capital missing/corrupted
        try db.dbQueue.write { try $0.execute(sql: "DELETE FROM settings WHERE key = 'total_capital'") }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.finalizeSession(record: okRec, ops: [], drawings: [], sessionKey: "SK-OK")
        }
    }

    // MARK: - T2: Reset, UpdateInitialCapitalAndReset, Repair & Monotonic Sequence

    @Test("T2: 0-record reset bumps revision; non-empty archives & monotonic sequence survives tail delete; rollback preserves all")
    func t2_reset_updateInitialCapital_and_repair() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))

        // 0-record in-place reset preserves epochNumber == 1 and increments revision
        let ep1 = try db.activeEpoch()
        try db.resetAllTrainingProgress(toCapital: 300_000)
        let ep1Rev2 = try db.activeEpoch()
        #expect(ep1Rev2.id == ep1.id)
        #expect(ep1Rev2.epochNumber == 1)
        #expect(ep1Rev2.revision == 2)
        #expect(ep1Rev2.initialCapital == 300_000)
        #expect(try db.listEpochs().count == 1)

        // Settle one record in Epoch 1, then updateInitialCapitalAndReset archives Epoch 1 and starts Epoch 2
        _ = try db.finalizeSession(
            record: Self.makeRecord(totalCapital: 300_000, profit: 25_000, epochId: ep1Rev2.id, epochRevision: ep1Rev2.revision),
            ops: [], drawings: [], sessionKey: "SK-E1")
        try db.updateInitialCapitalAndResetTrainingProgress(toCapital: 500_000)

        let epochsAfterReset = try db.listEpochs()
        #expect(epochsAfterReset.count == 2)
        let active2 = try db.activeEpoch()
        #expect(active2.epochNumber == 2)
        #expect(active2.initialCapital == 500_000)
        #expect(try db.loadSettings().initialCapital == 500_000)
        #expect(try db.loadSettings().totalCapital == 500_000)

        // Settle record in Epoch 2, archive it -> Epoch 3, delete Epoch 2 (wait: delete tail if Ep1 & Ep2 archived)
        _ = try db.finalizeSession(
            record: Self.makeRecord(totalCapital: 500_000, profit: 10_000, epochId: active2.id, epochRevision: active2.revision),
            ops: [], drawings: [], sessionKey: "SK-E2")
        try db.resetAllTrainingProgress(toCapital: 500_000)
        let ep3 = try db.activeEpoch()
        #expect(ep3.epochNumber == 3)

        // Delete archived Epoch 2, then finalize + reset on Epoch 3 -> Epoch 4 (never reuses #2 or #3)
        let archived2 = epochsAfterReset.first { $0.id == ep1Rev2.id }!.id
        try db.deleteArchivedEpoch(id: archived2)
        try db.deleteArchivedEpoch(id: active2.id)
        #expect(try db.listEpochs().count == 1)
        _ = try db.finalizeSession(
            record: Self.makeRecord(totalCapital: 500_000, profit: 5_000, epochId: ep3.id, epochRevision: ep3.revision),
            ops: [], drawings: [], sessionKey: "SK-E3")
        try db.resetAllTrainingProgress(toCapital: 500_000)
        let ep4 = try db.activeEpoch()
        #expect(ep4.epochNumber == 4)

        // Failed updateInitialCapitalAndResetTrainingProgress rolls back cleanly
        #expect(throws: AppError.self) {
            try db.updateInitialCapitalAndResetTrainingProgress(toCapital: 1_000) // below range min
        }
        #expect(try db.loadSettings().initialCapital == 500_000)
        #expect(try db.activeEpoch().id == ep4.id)

        // repairActiveEpochPreservingSettings: when healthy, returns no-op; when active row corrupted/missing, heals preserving commissionRate & initialCapital
        try db.saveSettings(AppSettings(
            commissionRate: 0.0005, minCommissionEnabled: true,
            totalCapital: 500_000, displayMode: .dark,
            initialCapital: 500_000, backendBaseURL: "https://example.local"))
        try db.savePending(try Self.makePending(
            sessionKey: "SK-KEEP", accumulatedCapital: 500_000,
            epochId: ep4.id, epochRevision: ep4.revision))
        try db.repairActiveEpochPreservingSettings()
        #expect(try db.loadPending()?.sessionKey == "SK-KEEP")
        #expect(try db.activeEpoch().id == ep4.id)

        // Archive active row to inject 0-active-row corruption -> repairActiveEpochPreservingSettings restores active=500k while preserving custom settings
        try db.dbQueue.write {
            try $0.execute(
                sql: "UPDATE training_epochs SET status = 'archived', ended_at = 1 WHERE id = ?",
                arguments: [ep4.id]
            )
        }
        try db.repairActiveEpochPreservingSettings()
        let repaired = try db.activeEpoch()
        #expect(repaired.epochNumber == 5)
        #expect(repaired.initialCapital == 500_000)
        let keptSettings = try db.loadSettings()
        #expect(keptSettings.commissionRate == 0.0005)
        #expect(keptSettings.initialCapital == 500_000)
        #expect(keptSettings.backendBaseURL == "https://example.local")
        #expect(try db.loadPending() == nil)
    }

    // MARK: - T3 & T4: Metadata, 6-Table Cascade Delete, Atomic Rollback & Pending Snapshot Isolation

    @Test("T3/T4: updateEpochMetadata validation, 6-table delete cascade, mid-cascade rollback & snapshot pending isolation")
    func t3_t4_metadata_deleteCascade_rollback_and_snapshot() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))

        let ep1 = try db.activeEpoch()
        let updatedMeta = try db.updateEpochMetadata(id: ep1.id, customName: "  第一阶段  ", note: "  复盘笔记  ")
        #expect(updatedMeta.customName == "第一阶段")
        #expect(updatedMeta.note == "复盘笔记")

        do {
            _ = try db.updateEpochMetadata(id: ep1.id, customName: String(repeating: "a", count: 31), note: nil)
            Issue.record("expected name length error")
        } catch let err as AppError {
            guard case .internalError(module: "P4-Epoch", _) = err else {
                Issue.record("expected P4-Epoch internalError, got \(err)")
                return
            }
        }
        do {
            _ = try db.updateEpochMetadata(id: ep1.id, customName: nil, note: String(repeating: "b", count: 121))
            Issue.record("expected note length error")
        } catch let err as AppError {
            guard case .internalError(module: "P4-Epoch", _) = err else {
                Issue.record("expected P4-Epoch internalError, got \(err)")
                return
            }
        }

        // Seed Epoch 1 full 6-table footprint
        let ep1Rec = Self.makeRecord(
            totalCapital: AppSettings.defaultTotalCapital, profit: 20_000,
            epochId: ep1.id, epochRevision: ep1.revision)
        let rec1Id = try db.finalizeSession(
            record: ep1Rec, ops: [Self.makeOp()], drawings: [Self.makeDrawing()], sessionKey: "SK-D1").id
        try db.saveReplay(try Self.makeReplay(recordId: rec1Id))
        try db.commitSaved(
            recordId: rec1Id,
            lossy: try LossyDrawingArray(drawings: [Self.makeDrawing(id: "rev1")]),
            hiddenOriginalIds: [], unknownTopLevel: [])

        // Archive Epoch 1 cleanly into Epoch 2, and orphan-protect replay
        try db.updateInitialCapitalAndResetTrainingProgress(toCapital: 800_000)
        // Re-seed replay pointing to rec1Id (because reset cleared replay)
        try db.saveReplay(try Self.makeReplay(recordId: rec1Id))
        // Cannot delete active Epoch 2
        let ep2 = try db.activeEpoch()
        #expect(throws: AppError.self) {
            try db.deleteArchivedEpoch(id: ep2.id)
        }

        // Inject BEFORE DELETE abort trigger on training_epochs -> full 6-table rollback!
        try db.dbQueue.write { raw in
            try raw.execute(sql: """
                CREATE TRIGGER trg_inject_delete_abort BEFORE DELETE ON training_epochs
                BEGIN
                    SELECT RAISE(ABORT, 'inject');
                END;
                """)
        }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_19"))) {
            try db.deleteArchivedEpoch(id: ep1.id)
        }
        try db.dbQueue.write { raw in
            try raw.execute(sql: "DROP TRIGGER trg_inject_delete_abort")
        }
        let seqNext = try db.dbQueue.read { raw in
            try Int.fetchOne(raw, sql: "SELECT next_number FROM training_epoch_sequence WHERE id = 1") ?? 0
        }
        let countsBeforeRealDelete = try db.dbQueue.read { raw in
            (
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM pending_replay WHERE record_id = ?", arguments: [rec1Id]) ?? 0,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM review_archive WHERE record_id = ?", arguments: [rec1Id]) ?? 0,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM drawings WHERE record_id = ?", arguments: [rec1Id]) ?? 0,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM trade_operations WHERE record_id = ?", arguments: [rec1Id]) ?? 0,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM training_records WHERE epoch_id = ?", arguments: [ep1.id]) ?? 0,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM training_epochs WHERE id = ?", arguments: [ep1.id]) ?? 0
            )
        }
        #expect(countsBeforeRealDelete == (1, 1, 1, 1, 1, 1))
        #expect(seqNext == 3)

        // Delete archived Epoch 1 -> all 6 tables swept, orphan saveReplay fails
        try db.deleteArchivedEpoch(id: ep1.id)
        let countsAfterDelete = try db.dbQueue.read { raw in
            (
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM pending_replay") ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM review_archive") ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM drawings") ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM trade_operations") ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM training_records") ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM training_epochs WHERE id = ?", arguments: [ep1.id]) ?? -1
            )
        }
        #expect(countsAfterDelete == (0, 0, 0, 0, 0, 0))
        #expect(throws: AppError.self) {
            try db.saveReplay(try Self.makeReplay(recordId: rec1Id))
        }

        // Snapshot pending isolation: corrupt pending_training throws on loadLedgerSnapshot() but succeeds on loadLedgerSnapshotIgnoringPending()
        let ep2RecId = try db.finalizeSession(
            record: Self.makeRecord(totalCapital: 800_000, profit: 5_000, epochId: ep2.id, epochRevision: ep2.revision),
            ops: [], drawings: [], sessionKey: "SK-E2").id
        try db.savePending(try Self.makePending(sessionKey: "SK-BAD", accumulatedCapital: 805_000, epochId: ep2.id, epochRevision: ep2.revision))
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET position_data = '!!not_base64!!' WHERE id = 1")
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadLedgerSnapshot()
        }
        let recoverySnap = try db.loadLedgerSnapshotIgnoringPending()
        #expect(recoverySnap.activeEpoch.id == ep2.id)
        #expect(recoverySnap.auxiliary.hasPending == false)

        // Corrupt pending_replay JSON is ignored by loadLedgerSnapshot().auxiliary after fixing pending_training
        try db.clearPending()
        try db.saveReplay(try Self.makeReplay(recordId: ep2RecId))
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_replay SET position_data = '!!not_base64!!' WHERE id = 1")
        }
        let snapWithCorruptReplay = try db.loadLedgerSnapshot()
        #expect(snapWithCorruptReplay.auxiliary.replaySlotRecordId == ep2RecId)
    }

    // MARK: - Complete Gate 1 Runtime Matrix Across All Repositories

    @Test("Gate 1 Matrix: EpochRepository + RecordRepository + Pending + ReviewArchive + Settings + Journal fail-closed AppError")
    func gate1_completeRepositoryFailureInjectionMatrix() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))

        let ep = try db.activeEpoch()
        let recId = try db.insertRecord(
            Self.makeRecord(epochId: ep.id, epochRevision: ep.revision),
            ops: [Self.makeOp()], drawings: [Self.makeDrawing()])

        // insertRecord into archived epoch -> .internalError
        try db.resetAllTrainingProgress(toCapital: 500_000)
        #expect(throws: AppError.self) {
            _ = try db.insertRecord(Self.makeRecord(epochId: ep.id), ops: [], drawings: [])
        }
        // loadRecordBundle missing record -> .dbCorrupted
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadRecordBundle(id: 999_999)
        }

        // ReviewArchive corrupt JSON -> .dbCorrupted
        try db.dbQueue.write { raw in
            try raw.execute(sql: """
                INSERT INTO review_archive (record_id, saved_drawings, working_step_tick, working_drawings, updated_at)
                VALUES (?, '{bad_json', 5, '{bad_json', 1)
                """, arguments: [recId])
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.loadArchive(recordId: recId) }
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.loadWorking(recordId: recId) }
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.loadSaved(recordId: recId) }
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.loadSavedLossy(recordId: recId) }
        // loadMarkers projects IS NOT NULL without decoding JSON!
        #expect((try db.loadMarkers())[recId] == .inProgress)

        // ReviewArchive write trigger -> .ioError(...)
        try db.dbQueue.write { raw in
            try raw.execute(sql: """
                CREATE TRIGGER trg_ra_abort_ins BEFORE INSERT ON review_archive BEGIN SELECT RAISE(ABORT, 'x'); END;
                CREATE TRIGGER trg_ra_abort_upd BEFORE UPDATE ON review_archive BEGIN SELECT RAISE(ABORT, 'x'); END;
                CREATE TRIGGER trg_ra_abort_del BEFORE DELETE ON review_archive BEGIN SELECT RAISE(ABORT, 'x'); END;
                """)
        }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_19"))) {
            try db.saveWorking(recordId: recId, stepTick: 2, lossy: LossyDrawingArray(elements: []), hiddenOriginalIds: [], unknownTopLevel: [])
        }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_19"))) {
            try db.commitSaved(recordId: recId, lossy: LossyDrawingArray(elements: []), hiddenOriginalIds: [], unknownTopLevel: [])
        }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_19"))) { try db.clearWorking(recordId: recId) }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_19"))) { try db.clearSaved(recordId: recId) }

        // DROP tables in FK-safe order for IO error verification across remaining DAOs/repos
        try db.dbQueue.write { raw in
            try raw.execute(sql: "DROP TABLE review_archive")
            try raw.execute(sql: "DROP TABLE pending_training")
            try raw.execute(sql: "DROP TABLE pending_replay")
            try raw.execute(sql: "DROP TABLE drawings")
            try raw.execute(sql: "DROP TABLE trade_operations")
            try raw.execute(sql: "DROP TABLE training_records")
            try raw.execute(sql: "DROP TABLE download_acceptance_journal")
            try raw.execute(sql: "DROP TABLE settings")
            try raw.execute(sql: "DROP TABLE training_epochs")
        }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.loadMarkers() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.reviewMarker(recordId: recId) }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.loadPending() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { try db.clearPending() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.loadReplay() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.loadReplaySlotInfo() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { try db.clearReplay() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { try db.clearReplay(ifRecordId: recId) }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { try db.clearPendingSlots(matchingFilename: "set.sqlite") }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) {
            try db.upsert(trainingSetId: 1, leaseId: "L1", state: .downloaded, sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.listByState(.downloaded) }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { try db.deleteByIdLease(trainingSetId: 1, leaseId: "L1") }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.loadSettings() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { try db.saveSettings(.default) }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { try db.resetCapital() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { try db.repairAllToDefaults() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.listEpochs() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.activeEpoch() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.activeBalance() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.statistics(epochId: 1) }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.listRecords(epochId: 1, limit: nil) }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.loadLedgerSnapshot() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { _ = try db.loadLedgerSnapshotIgnoringPending() }
        #expect(throws: AppError.persistence(.ioError("sqlite_error_1"))) { try db.repairActiveEpochPreservingSettings() }
    }

    @Test("修复含无效 initial_capital 的非空活跃期：同步清洗坏字段并确保 loadLedgerSnapshot 与 activeBalance 恢复可读")
    func repairActiveEpoch_sanitizesNonFiniteActiveInitialCapitalAndPreservesRecords() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.updateInitialCapitalAndResetTrainingProgress(toCapital: 250_000)
        let active = try db.activeEpoch()
        _ = try db.insertRecord(
            Self.makeRecord(totalCapital: 250_000, profit: 15_000, epochId: active.id, epochRevision: active.revision),
            ops: [],
            drawings: []
        )
        // 1e999 stores +Inf (> 0 satisfies CHECK, fails Swift isFinite decoding in epochFromRow)
        try db.dbQueue.write { raw in
            try raw.execute(
                sql: "UPDATE training_epochs SET initial_capital = 1e999 WHERE id = ?",
                arguments: [active.id]
            )
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.activeEpoch() }
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.loadLedgerSnapshot() }

        try db.repairActiveEpochPreservingSettings()
        let repairedSnapshot = try db.loadLedgerSnapshot()
        #expect(repairedSnapshot.activeEpoch.isActive == true)
        #expect(repairedSnapshot.activeEpoch.epochNumber == 2)
        #expect(repairedSnapshot.activeEpoch.initialCapital == 250_000)
        #expect(try db.activeBalance() == 250_000)

        let archived = try #require(repairedSnapshot.epochs.first { $0.id == active.id })
        #expect(!archived.isActive)
        #expect(archived.endedAt != nil)
        #expect(archived.initialCapital == 250_000)
        #expect(try db.listRecords(epochId: archived.id, limit: nil).count == 1)
    }

    @Test("仅已归档期损坏而活跃期健康：定向修复只清洗归档行，不清空暂存也不重置活跃期余额与轮次")
    func repairActiveEpoch_archivedOnlyCorruptionPreservesActiveEpochBalanceAndPendingSlots() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))

        // Epoch 1 with 1 settled record
        let ep1 = try db.activeEpoch()
        let ep1RecId = try db.insertRecord(
            Self.makeRecord(totalCapital: 100_000, profit: 5_000, epochId: ep1.id, epochRevision: ep1.revision),
            ops: [],
            drawings: []
        )

        // Roll over to active Epoch 2 with custom balance 123_456 and active pending_training
        try db.resetAllTrainingProgress(toCapital: 120_000)
        let ep2 = try db.activeEpoch()
        _ = try db.finalizeSession(
            record: Self.makeRecord(
                createdAt: 1_700_000_200,
                totalCapital: 120_000,
                profit: 3_456,
                epochId: ep2.id,
                epochRevision: ep2.revision
            ),
            ops: [],
            drawings: [],
            sessionKey: "SK-ep2-settled"
        )
        try db.savePending(try Self.makePending(
            sessionKey: "SK-active-keep",
            accumulatedCapital: 123_456,
            epochId: ep2.id,
            epochRevision: ep2.revision
        ))
        try db.saveReplay(try Self.makeReplay(recordId: ep1RecId))

        // Corrupt ONLY archived Epoch 1
        try db.dbQueue.write { raw in
            try raw.execute(
                sql: "UPDATE training_epochs SET initial_capital = 1e999 WHERE id = ?",
                arguments: [ep1.id]
            )
        }
        #expect(try db.activeEpoch().id == ep2.id)
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.listEpochs() }
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.loadLedgerSnapshot() }

        try db.repairActiveEpochPreservingSettings()

        let repairedSnapshot = try db.loadLedgerSnapshot()
        #expect(repairedSnapshot.activeEpoch.id == ep2.id)
        #expect(repairedSnapshot.activeEpoch.epochNumber == ep2.epochNumber)
        #expect(repairedSnapshot.activeEpoch.revision == ep2.revision)
        #expect(repairedSnapshot.activeEpoch.initialCapital == 120_000)
        #expect(try db.activeBalance() == 123_456)
        #expect(try db.loadPending()?.sessionKey == "SK-active-keep")
        #expect(try db.loadReplay()?.recordId == ep1RecId)

        let repairedArchived = try #require(repairedSnapshot.epochs.first { $0.id == ep1.id })
        #expect(!repairedArchived.isActive)
        #expect(repairedArchived.initialCapital == 100_000)
        #expect(try db.listRecords(epochId: ep1.id, limit: nil).count == 1)
    }

    @Test("非 STRICT 类型错乱（started_at='bad' 与 BLOB custom_name）返回 .dbCorrupted 不崩并可无损修复归档")
    func repairActiveEpoch_mismatchedSQLiteStorageTypesThrowDbCorruptedAndSanitizeCleanly() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))

        let ep1 = try db.activeEpoch()
        _ = try db.finalizeSession(
            record: Self.makeRecord(
                createdAt: 1_700_000_111,
                totalCapital: ep1.initialCapital,
                profit: 2_000,
                epochId: ep1.id,
                epochRevision: ep1.revision
            ),
            ops: [],
            drawings: [],
            sessionKey: "SK-ep1-type-check"
        )
        try db.resetAllTrainingProgress(toCapital: 150_000)
        let ep2 = try db.activeEpoch()

        try db.dbQueue.write { raw in
            try raw.execute(
                sql: "UPDATE training_epochs SET started_at = 'bad', custom_name = X'DEADBEEF' WHERE id = ?",
                arguments: [ep1.id]
            )
        }
        #expect(try db.activeEpoch().id == ep2.id)
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.listEpochs() }
        #expect(throws: AppError.persistence(.dbCorrupted)) { _ = try db.loadLedgerSnapshot() }

        try db.repairActiveEpochPreservingSettings()
        let snapshot = try db.loadLedgerSnapshot()
        #expect(snapshot.activeEpoch.id == ep2.id)
        #expect(try db.activeBalance() == 150_000)
        let repairedArchived = try #require(snapshot.epochs.first { $0.id == ep1.id })
        #expect(repairedArchived.customName == nil)
        #expect(repairedArchived.startedAt == 1_700_000_111)
        #expect(try db.listRecords(epochId: ep1.id, limit: nil).count == 1)
    }
}
