import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("RawPendingCASTests (5-Class SQLite Storage + Sidecar Raw CAS)")
struct RawPendingCASTests {

    private static let sampleFees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
    private static let paneStateA = SessionPeriodPaneState(
        periodOrder: [.m5, .m60, .daily],
        paneMode: .dual,
        activePanel: .upper,
        singlePaneReturnSide: .upper
    )
    private static let paneStateB = SessionPeriodPaneState(
        periodOrder: [.m15, .m60, .daily],
        paneMode: .single(.lower),
        activePanel: .lower,
        singlePaneReturnSide: .lower
    )

    private static func makeNormalPending(
        filename: String = "m1_cas.sqlite",
        sessionKey: String = "sk-cas-normal",
        epochId: Int64,
        epochRevision: Int64,
        paneState: SessionPeriodPaneState? = paneStateA
    ) throws -> PendingTraining {
        try PendingTraining(
            trainingSetFilename: filename,
            trainingSetSchemaVersion: 3,
            globalTickIndex: 4,
            upperPeriod: .m60,
            lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: sampleFees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_100,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: sessionKey,
            periodPaneState: paneState,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: epochId, revision: epochRevision)
    }

    private static func makeReplayPending(
        recordId: Int64,
        filename: String = "m1_cas.sqlite",
        replaySessionKey: String? = "rk-cas-1",
        writerVersion: Int? = LedgerWriterVersion.v1ExactCash,
        paneState: SessionPeriodPaneState? = paneStateB
    ) throws -> PendingReplay {
        try PendingReplay(
            recordId: recordId,
            trainingSetFilename: filename,
            trainingSetSchemaVersion: 3,
            globalTickIndex: 3,
            upperPeriod: .m60,
            lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: sampleFees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_200,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: paneState,
            writerVersion: writerVersion,
            replaySessionKey: replaySessionKey
        )
    }

    private static func insertSourceRecord(db: DefaultAppDB, epoch: TrainingEpoch) throws -> Int64 {
        let rec = TrainingRecord(
            id: nil,
            trainingSetFilename: "m1_cas.sqlite",
            trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_050,
            stockCode: "999003",
            stockName: "CAS测试",
            startYear: 2026,
            startMonth: 1,
            totalCapital: 100_000,
            profit: 0,
            returnRate: 0,
            maxDrawdown: 0,
            buyCount: 0,
            sellCount: 0,
            feeSnapshot: sampleFees,
            finalTick: 10,
            closingCash: 100_000,
            writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: epoch.id, revision: epoch.revision)
        return try db.finalizeSession(record: rec, ops: [], drawings: [], sessionKey: "sk-src-\(UUID().uuidString)").id
    }

    @Test("Raw CAS 编码全部 5 种 SQLite 存储类别(NULL/INT64/REAL/TEXT/BLOB，含 TEXT 列注入 BLOB) 与 sidecar，严格区分类型与空值，不误删另一槽")
    func rawCAS_allFiveSqliteStorageClassesAndSidecarIsolation() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawCAS-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let active = try db.activeEpoch()
        let recordId = try Self.insertSourceRecord(db: db, epoch: active)

        let normal = try Self.makeNormalPending(epochId: active.id, epochRevision: active.revision)
        let replay = try Self.makeReplayPending(recordId: recordId)
        try db.savePending(normal)
        try db.saveReplay(replay)

        // 1) Read-only diagnostics expose independent .normal / .replay CAS tokens
        let diagNormal0 = try #require(try db.inspectPendingTrainingDiagnostic())
        let diagReplay0 = try #require(try db.inspectPendingReplayDiagnostic())
        #expect(diagNormal0.casToken.kind == .normal)
        #expect(diagReplay0.casToken.kind == .replay)
        #expect(diagNormal0.casToken != diagReplay0.casToken)
        #expect(diagNormal0.casToken.sha256.count == 64)
        #expect(diagReplay0.casToken.sha256.count == 64)

        // Target kind mismatch cannot clear either slot
        #expect(try db.clearPending(ifCASToken: diagReplay0.casToken) == false)
        #expect(try db.clearReplay(ifCASToken: diagNormal0.casToken) == false)
        #expect(try db.loadPending() != nil)
        #expect(try db.loadReplay() != nil)

        // 2) Sidecar changes (value edit, absent vs present, BLOB in settings.value) change CAS token
        try db.dbQueue.write { raw in
            try raw.execute(
                sql: "UPDATE settings SET value = ? WHERE key = ?",
                arguments: [Data("{\"tampered\":1}".utf8), PendingPeriodStateSidecar.keyTrainingState]
            )
        }
        let diagSidecarBlob = try #require(try db.inspectPendingTrainingDiagnostic())
        #expect(diagSidecarBlob.casToken != diagNormal0.casToken)
        #expect(try db.clearPending(ifCASToken: diagNormal0.casToken) == false)

        try db.dbQueue.write { raw in
            try raw.execute(
                sql: "DELETE FROM settings WHERE key = ?",
                arguments: [PendingPeriodStateSidecar.keyTrainingState]
            )
        }
        let diagSidecarAbsent = try #require(try db.inspectPendingTrainingDiagnostic())
        #expect(diagSidecarAbsent.casToken != diagSidecarBlob.casToken)
        #expect(diagSidecarAbsent.casToken != diagNormal0.casToken)
        #expect(try db.clearPending(ifCASToken: diagSidecarBlob.casToken) == false)

        // 3) Distinguish all 5 SQLite storage classes even for identical apparent value ("1" TEXT vs 1 INT vs 1.0 REAL vs X'31' BLOB vs NULL)
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET writer_version = NULL, drawings = '1', epoch_revision = 1 WHERE id = 1")
        }
        let tokTextOne = try #require(try db.inspectPendingTrainingDiagnostic()).casToken

        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET drawings = ? WHERE id = 1", arguments: [Data("1".utf8)])
        }
        let diagBlobInText = try #require(try db.inspectPendingTrainingDiagnostic())
        #expect(diagBlobInText.casToken != tokTextOne)
        #expect(diagBlobInText.decodedPending == nil)

        // Invalid UTF-8 + embedded NUL BLOB injected into TEXT column must NOT crash inspection or CAS!
        let corruptBytes = Data([0xFF, 0xFE, 0x00, 0x41, 0x00, 0x42])
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET drawings = ? WHERE id = 1", arguments: [corruptBytes])
        }
        let diagInvalidUtf8Blob = try #require(try db.inspectPendingTrainingDiagnostic())
        #expect(diagInvalidUtf8Blob.casToken != diagBlobInText.casToken)
        #expect(diagInvalidUtf8Blob.decodedPending == nil)

        // All 5 SQLite storage classes in the same column (`INTEGER` affinity): REAL 1.5 vs INTEGER 1 vs TEXT '1-tag' vs BLOB vs NULL
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET drawings = '[]', epoch_revision = 1.5 WHERE id = 1")
        }
        let tokReal = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET epoch_revision = 1 WHERE id = 1")
        }
        let tokIntOne = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET epoch_revision = '1-tag' WHERE id = 1")
        }
        let tokTextTag = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET epoch_revision = ? WHERE id = 1", arguments: [Data("1-tag".utf8)])
        }
        let tokBlobTag = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET epoch_revision = NULL WHERE id = 1")
        }
        let tokNull = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        #expect(Set([tokReal, tokIntOne, tokTextTag, tokBlobTag, tokNull]).count == 5)

        // Empty string "" vs empty BLOB X'' vs IEEE -0.0 vs +0.0 bitPattern
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET epoch_revision = 1, drawing_default_style = '' WHERE id = 1")
        }
        let tokEmptyText = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET drawing_default_style = ? WHERE id = 1", arguments: [Data()])
        }
        let tokEmptyBlob = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        #expect(tokEmptyText != tokEmptyBlob)
        #expect(tokEmptyBlob != tokNull)

        let baseReal = 100_000.0
        let nextUlpReal = baseReal.nextUp
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET cash_balance = ? WHERE id = 1", arguments: [baseReal])
        }
        let tokRealBase = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET cash_balance = ? WHERE id = 1", arguments: [nextUlpReal])
        }
        let tokRealNextUlp = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        #expect(tokRealBase != tokRealNextUlp)

        // Embedded NUL inside actual SQLite TEXT value (via CAST(X'610062' AS TEXT)) must hash full UTF-8 bytes != truncated "a"
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET drawing_default_style = CAST(X'610062' AS TEXT) WHERE id = 1")
        }
        let tokNulText = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET drawing_default_style = 'a' WHERE id = 1")
        }
        let tokShortText = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET drawing_default_style = ? WHERE id = 1", arguments: [Data([0x61, 0x00, 0x62])])
        }
        let tokNulBlob = try #require(try db.inspectPendingTrainingDiagnostic()).casToken
        #expect(Set([tokNulText, tokShortText, tokNulBlob]).count == 3)

        // Stale CAS tokens NEVER clear slot
        #expect(try db.clearPending(ifCASToken: tokNulText) == false)
        #expect(try db.clearPending(ifCASToken: tokReal) == false)
        #expect(try db.clearPending(ifCASToken: tokRealBase) == false)
        #expect(try db.inspectPendingTrainingDiagnostic() != nil)

        // 4) Exact CAS clears ONLY target slot + its sidecar, preserving the other slot + sidecar completely
        let diagNormalClear = try #require(try db.inspectPendingTrainingDiagnostic())
        #expect(try db.clearPending(ifCASToken: diagNormalClear.casToken) == true)
        #expect(try db.inspectPendingTrainingDiagnostic() == nil)
        #expect(try db.clearPending(ifCASToken: diagNormalClear.casToken) == false)

        // Replay slot & its sidecar remain intact!
        let remainingReplay = try #require(try db.loadReplay())
        #expect(remainingReplay.replaySessionKey == "rk-cas-1")
        #expect(remainingReplay.periodPaneState == Self.paneStateB)
        #expect(try db.loadPending() == nil)

        // Replay BLOB-in-TEXT column and selective clear
        try db.savePending(try Self.makeNormalPending(epochId: active.id, epochRevision: active.revision))
        let replayBeforeTamper = try #require(try db.inspectPendingReplayDiagnostic())
        try db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_replay SET drawings = ? WHERE id = 1", arguments: [corruptBytes])
        }
        let replayAfterTamper = try #require(try db.inspectPendingReplayDiagnostic())
        #expect(replayAfterTamper.casToken != replayBeforeTamper.casToken)
        #expect(replayAfterTamper.decodedReplay == nil)
        #expect(try db.clearReplay(ifCASToken: replayBeforeTamper.casToken) == false)
        #expect(try db.clearReplay(ifCASToken: replayAfterTamper.casToken) == true)
        #expect(try db.inspectPendingReplayDiagnostic() == nil)

        // Normal slot & sidecar remain completely intact!
        let remainingNormal = try #require(try db.loadPending())
        #expect(remainingNormal.sessionKey == "sk-cas-normal")
        #expect(remainingNormal.periodPaneState == Self.paneStateA)

        // 5) InMemory parity for CAS token isolation & selective single-slot clear
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let memPending = InMemoryPendingTrainingRepository()
        let memReplay = InMemoryPendingReplayRepository()
        ledger.attach(pending: memPending, replay: memReplay)
        let memEp = ledger.activeEpoch()

        try memPending.savePending(try Self.makeNormalPending(epochId: memEp.id, epochRevision: memEp.revision))
        try memReplay.saveReplay(try Self.makeReplayPending(recordId: 1, replaySessionKey: "rk-mem-1"))

        let memNormDiag0 = try #require(try memPending.inspectPendingTrainingDiagnostic())
        let memRepDiag0 = try #require(try memReplay.inspectPendingReplayDiagnostic())
        #expect(memNormDiag0.casToken.kind == .normal)
        #expect(memRepDiag0.casToken.kind == .replay)
        #expect(try memPending.clearPending(ifCASToken: memRepDiag0.casToken) == false)
        #expect(try memReplay.clearReplay(ifCASToken: memNormDiag0.casToken) == false)

        try memPending.savePending(try Self.makeNormalPending(epochId: memEp.id, epochRevision: memEp.revision, paneState: Self.paneStateB))
        let memNormDiag1 = try #require(try memPending.inspectPendingTrainingDiagnostic())
        #expect(memNormDiag1.casToken != memNormDiag0.casToken)
        #expect(try memPending.clearPending(ifCASToken: memNormDiag0.casToken) == false)
        #expect(try memPending.clearPending(ifCASToken: memNormDiag1.casToken) == true)
        #expect(try memPending.loadPending() == nil)
        #expect(try memReplay.loadReplay()?.replaySessionKey == "rk-mem-1")

        #expect(try memReplay.clearReplay(ifCASToken: memRepDiag0.casToken) == true)
        #expect(try memReplay.loadReplay() == nil)
    }
}
