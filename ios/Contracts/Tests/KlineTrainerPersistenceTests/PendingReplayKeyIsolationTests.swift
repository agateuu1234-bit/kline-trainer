import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("PendingReplayKeyIsolationTests (Task 3a Raw Fee Read Isolation)")
struct PendingReplayKeyIsolationTests {

    @Test("GRDB 持久化负费率 pre-0014 .m1 源读隔离：loadRecordBundle/listRecords 照常清洗为 0.0，loadRecordBundleRawFees 同行同事务直返原始负费率 -0.001；v1 畸形费率双双拒收 .dbCorrupted；InMemory 对等")
    func loadRecordBundleRawFees_distinguishesPre0014NegativeFeeFromSanitizedLegacyRead() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawFeeIso-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        let active = try db.activeEpoch()

        // 1) Pre-0014 .m1 (writerVersion == nil, schemaVersion == 3) 持久化负费率 -0.001
        let rawNegativeFeeRec = TrainingRecord(
            id: nil, trainingSetFilename: "m1_hist.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_000, stockCode: "999003", stockName: "历史负费",
            startYear: 2025, startMonth: 12,
            totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: 0,
            buyCount: 0, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: -0.001, minCommissionEnabled: true),
            finalTick: 10
        ).withEpoch(id: active.id, revision: active.revision)
        let histId = try db.insertRecord(rawNegativeFeeRec, ops: [], drawings: [])

        let sanitizedBundle = try db.loadRecordBundle(id: histId)
        #expect(sanitizedBundle.0.feeSnapshot.commissionRate == AppSettings.default.commissionRate)
        #expect(sanitizedBundle.0.feeSnapshot.minCommissionEnabled == true)
        #expect(try db.listRecords(limit: nil).first?.feeSnapshot.commissionRate == AppSettings.default.commissionRate)

        let rawBundle = try db.loadRecordBundleRawFees(id: histId)
        #expect(rawBundle.0.feeSnapshot.commissionRate == -0.001)
        #expect(rawBundle.0.feeSnapshot.minCommissionEnabled == true)
        #expect(rawBundle.0.writerVersion == nil)
        #expect(rawBundle.0.epochRevision == nil)

        // 2) v1 (writerVersion == 1) 若库内底层被污染为负费率，loadRecordBundle 与 loadRecordBundleRawFees 双双拒收 .dbCorrupted
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let activeV1 = try db.activeEpoch()
        let validV1 = TrainingRecord(
            id: nil, trainingSetFilename: "m1_v1.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_100, stockCode: "999003", stockName: "严格V1",
            startYear: 2026, startMonth: 1,
            totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: 0,
            buyCount: 0, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0002, minCommissionEnabled: true),
            finalTick: 10, closingCash: 100_000, writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: activeV1.id, revision: activeV1.revision)
        let v1Id = try db.finalizeSession(record: validV1, ops: [], drawings: [], sessionKey: "sk-v1-raw").id
        let loadedV1 = try db.loadRecordBundleRawFees(id: v1Id)
        #expect(loadedV1.0.writerVersion == 1)
        #expect(loadedV1.0.closingCash == 100_000)
        #expect(loadedV1.0.epochRevision == activeV1.revision)

        try db.dbQueue.write { raw in
            try raw.execute(
                sql: #"UPDATE training_records SET fee_snapshot = '{"commissionRate":-0.001,"minCommissionEnabled":true}' WHERE id = ?"#,
                arguments: [v1Id]
            )
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadRecordBundle(id: v1Id)
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try db.loadRecordBundleRawFees(id: v1Id)
        }

        // 3) InMemory parity
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let memRecs = InMemoryRecordRepository(ledger: ledger)
        let memPending = InMemoryPendingTrainingRepository()
        let memPort = InMemorySessionFinalizationPort(ledger: ledger, records: memRecs, pending: memPending)
        let memActive = ledger.activeEpoch()

        let memHistId = try memRecs.insertRecord(
            rawNegativeFeeRec.withEpoch(id: memActive.id, revision: memActive.revision), ops: [], drawings: []
        )
        #expect(try memRecs.loadRecordBundle(id: memHistId).0.feeSnapshot.commissionRate == AppSettings.default.commissionRate)
        #expect(try memRecs.listRecords(limit: nil).first?.feeSnapshot.commissionRate == AppSettings.default.commissionRate)
        #expect(try memRecs.loadRecordBundleRawFees(id: memHistId).0.feeSnapshot.commissionRate == -0.001)

        let memV1 = try memPort.finalizeSession(
            record: validV1.withEpoch(id: memActive.id, revision: memActive.revision),
            ops: [], drawings: [], sessionKey: "sk-v1-mem"
        )
        let memLoadedV1 = try memRecs.loadRecordBundleRawFees(id: memV1.id)
        #expect(memLoadedV1.0.writerVersion == 1)
        #expect(memLoadedV1.0.closingCash == 100_000)
        #expect(memLoadedV1.0.epochRevision == memActive.revision)

        ledger.injectCorruptRecordFeeForTesting(id: memV1.id, commissionRate: -0.001)
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try memRecs.loadRecordBundle(id: memV1.id)
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try memRecs.loadRecordBundleRawFees(id: memV1.id)
        }
    }
}
