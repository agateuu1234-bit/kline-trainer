import Testing
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

#if DEBUG
@Suite("EpochLedgerIntegrationTests（真实 SQLite + DebugSeed + 并发读删隔离）")
struct EpochLedgerIntegrationTests {

    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = false

        var value: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }

        func setTrue() {
            lock.lock()
            defer { lock.unlock() }
            _value = true
        }
    }

    @MainActor
    @Test("DebugSeed -> resumePending -> finalize -> resetAllTrainingProgress -> deleteArchivedEpoch 全链路对齐")
    func debugSeed_fullEpochLifecycle_endToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EpochInteg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cfg = AppConfig(
            dbPath: dir.appendingPathComponent("app.sqlite"),
            cacheRootDir: dir.appendingPathComponent("cache"),
            backendBaseURL: URL(string: "http://debug.local")!)
        let c = try AppContainer(config: cfg, debugSeedFixtures: true)

        let ep1 = try c.db.activeEpoch()
        let recs1 = try c.db.listRecords(epochId: ep1.id, limit: nil)
        #expect(recs1.count == 2)
        for rec in recs1 {
            #expect(rec.epochId == ep1.id)
            #expect(rec.createdAt >= ep1.startedAt)
        }

        let engine = try #require(try await c.coordinator.resumePending())
        engine.holdOrObserve(panel: .upper)
        let finalizedId = try #require(try await c.coordinator.finalize(engine: engine))
        #expect(finalizedId > 0)
        await c.coordinator.endSession()
        #expect(try c.db.listRecords(epochId: ep1.id, limit: nil).count == 3)

        try await c.settings.updateInitialCapitalAndReset(to: 500_000)
        let ep2 = try c.db.activeEpoch()
        #expect(ep2.epochNumber == 2)
        #expect(ep2.initialCapital == 500_000)
        #expect(try c.db.listRecords(epochId: ep2.id, limit: nil).isEmpty)
        #expect(try c.db.listRecords(epochId: ep1.id, limit: nil).count == 3)

        try c.db.deleteArchivedEpoch(id: ep1.id)
        #expect(try c.db.listEpochs().count == 1)
        #expect(try c.db.listRecords(epochId: ep1.id, limit: nil).isEmpty)
    }

    @Test("[R6 #1/#2] real SQLite concurrent loadLedgerSnapshot() + deleteArchivedEpoch() proves non-torn isolation")
    func test_realSQLite_concurrentSnapshotReadAndArchiveDeleteIsolation() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EpochConc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("app.sqlite")
        let setupDB = try DefaultAppDB(dbPath: dbURL)
        let ep1 = try setupDB.activeEpoch()
        let rec1Id = try setupDB.insertRecord(
            TrainingRecord(
                id: nil, trainingSetFilename: "s.sqlite", createdAt: ep1.startedAt,
                stockCode: "600001", stockName: "测试股", startYear: 2024, startMonth: 1,
                totalCapital: AppSettings.defaultTotalCapital, profit: 10_000,
                returnRate: 0.01, maxDrawdown: -0.02, buyCount: 1, sellCount: 1,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                finalTick: 10).withEpoch(id: ep1.id, revision: ep1.revision),
            ops: [TradeOperation(
                globalTick: 1, period: .m3, direction: .buy, price: 10,
                shares: 100, positionTier: .tier1, commission: 1, stampDuty: 0,
                totalCost: 1001, createdAt: ep1.startedAt)],
            drawings: [DrawingObject(
                id: "d1", toolType: .horizontal,
                anchors: [DrawingAnchor(period: .m3, candleIndex: 0, price: 10)],
                isExtended: false, panelPosition: 0)])
        try setupDB.saveReplay(try PendingReplay(
            recordId: rec1Id, trainingSetFilename: "s.sqlite", globalTickIndex: 3,
            upperPeriod: .m60, lowerPeriod: .daily,
            positionData: JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [], drawings: [], startedAt: ep1.startedAt,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)))
        try setupDB.commitSaved(
            recordId: rec1Id,
            lossy: LossyDrawingArray(elements: []),
            hiddenOriginalIds: [], unknownTopLevel: [])

        // Archive Epoch 1 -> active Epoch 2 with 1 record
        try setupDB.resetAllTrainingProgress(toCapital: 600_000)
        let ep2 = try setupDB.activeEpoch()
        _ = try setupDB.insertRecord(
            TrainingRecord(
                id: nil, trainingSetFilename: "s.sqlite", createdAt: ep2.startedAt,
                stockCode: "600002", stockName: "活跃股", startYear: 2024, startMonth: 2,
                totalCapital: 600_000, profit: 5_000, returnRate: 5_000 / 600_000,
                maxDrawdown: 0, buyCount: 1, sellCount: 1,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                finalTick: 10).withEpoch(id: ep2.id, revision: ep2.revision),
            ops: [], drawings: [])

        let readMidSnapshot = DispatchSemaphore(value: 0)
        let writerContended = DispatchSemaphore(value: 0)
        let busyInvoked = AtomicFlag()

        let readerDB = try DefaultAppDB(
            dbPath: dbURL,
            onLedgerSnapshotAfterFirstQuery: {
                readMidSnapshot.signal()
                _ = writerContended.wait(timeout: .now() + .seconds(5))
            })
        let writerDB = try DefaultAppDB(
            dbPath: dbURL,
            busyCallback: { attempt in
                if attempt == 0 {
                    busyInvoked.setTrue()
                    writerContended.signal()
                }
                Thread.sleep(forTimeInterval: 0.005)
                return attempt < 400
            })

        let readerDone = DispatchSemaphore(value: 0)
        let writerDone = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var readerResult: Result<EpochLedgerSnapshot, Error>?
        nonisolated(unsafe) var writerResult: Result<Void, Error>?

        DispatchQueue.global(qos: .userInitiated).async {
            readerResult = Result { try readerDB.loadLedgerSnapshot() }
            readerDone.signal()
        }

        let midWait = readMidSnapshot.wait(timeout: .now() + .seconds(5))
        #expect(midWait == .success)

        DispatchQueue.global(qos: .userInitiated).async {
            writerResult = Result { try writerDB.deleteArchivedEpoch(id: ep1.id) }
            writerDone.signal()
        }

        #expect(readerDone.wait(timeout: .now() + .seconds(5)) == .success)
        #expect(writerDone.wait(timeout: .now() + .seconds(5)) == .success)
        #expect(busyInvoked.value == true)

        let snapPreDelete = try #require(readerResult).get()
        try #require(writerResult).get()

        #expect(snapPreDelete.epochs.count == 2)
        #expect(snapPreDelete.allRecords.contains { $0.id == rec1Id })

        let verifyDB = try DefaultAppDB(dbPath: dbURL)
        let snapPostDelete = try verifyDB.loadLedgerSnapshot()
        #expect(snapPostDelete.epochs.count == 1)
        #expect(snapPostDelete.activeEpoch.id == ep2.id)
        #expect(snapPostDelete.activeRecords.count == 1)
        let orphanCounts = try verifyDB.dbQueue.read { raw in
            (
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM pending_replay WHERE record_id = ?", arguments: [rec1Id]) ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM review_archive WHERE record_id = ?", arguments: [rec1Id]) ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM drawings WHERE record_id = ?", arguments: [rec1Id]) ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM trade_operations WHERE record_id = ?", arguments: [rec1Id]) ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM training_records WHERE epoch_id = ?", arguments: [ep1.id]) ?? -1,
                try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM training_epochs WHERE id = ?", arguments: [ep1.id]) ?? -1
            )
        }
        #expect(orphanCounts == (0, 0, 0, 0, 0, 0))
    }
}
#endif
