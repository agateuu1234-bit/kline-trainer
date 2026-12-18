import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@MainActor
@Suite("CoordinatorVersionedLifecycleTests (Task 5a Core Lifecycle & Mode Parity)", .serialized)
struct CoordinatorVersionedLifecycleTests {

    // MARK: - Local SQLite + GRDB + InMemory Harness

    @MainActor
    private struct GRDBEnv {
        let rootDir: URL
        let cacheRoot: URL
        let db: DefaultAppDB
        let cache: DefaultFileSystemCacheManager
        let factory: DefaultTrainingSetDBFactory
        let settings: SettingsStore

        func makeCoordinator(
            recordRepo: (any RecordRepository)? = nil,
            pendingRepo: (any PendingTrainingRepository)? = nil,
            pendingReplayRepo: (any PendingReplayRepository)? = nil,
            finalization: (any SessionFinalizationPort)? = nil,
            dbFactory: (any TrainingSetDBFactory)? = nil,
            cacheManager: (any CacheManager)? = nil
        ) -> TrainingSessionCoordinator {
            TrainingSessionCoordinator(
                dbFactory: dbFactory ?? factory,
                recordRepo: recordRepo ?? db,
                pendingRepo: pendingRepo ?? db,
                pendingReplayRepo: pendingReplayRepo ?? db,
                reviewArchiveRepo: db,
                finalization: finalization ?? db,
                settingsDAO: db,
                cache: cacheManager ?? cache,
                settings: settings
            )
        }

        func installTrainingSet(
            id: Int,
            filename: String,
            schemaVersion: Int,
            stockCode: String = "600001",
            closes: [Double],
            startTick: Int = 2
        ) throws -> TrainingSetFile {
            let srcURL = try Self.writeSQLite(
                in: rootDir,
                filename: "src-\(UUID().uuidString)-\(filename)",
                schemaVersion: schemaVersion,
                stockCode: stockCode,
                closes: closes,
                startTick: startTick
            )
            let meta = TrainingSetMetaItem(
                id: id,
                stockCode: stockCode,
                stockName: "测试\(stockCode)",
                filename: filename,
                schemaVersion: schemaVersion,
                contentHash: "hash-\(filename)-\(UUID().uuidString)"
            )
            return try cache.store(downloadedZip: srcURL, meta: meta)
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: rootDir)
        }

        static func make(initialCapital: Double = 100_000.0) throws -> GRDBEnv {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("Task5aLife-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let cacheRoot = root.appendingPathComponent("cache", isDirectory: true)
            try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            let db = try DefaultAppDB(dbPath: root.appendingPathComponent("app.sqlite"))
            try db.resetAllTrainingProgress(toCapital: initialCapital)
            let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: db)
            let settings = SettingsStore(settingsDAO: db, resetPort: db)
            return GRDBEnv(
                rootDir: root,
                cacheRoot: cacheRoot,
                db: db,
                cache: cache,
                factory: DefaultTrainingSetDBFactory(),
                settings: settings
            )
        }

        static func makeCandlesMap(
            schemaVersion: Int,
            closes: [Double],
            baseDt: Int64 = 1_700_000_000
        ) -> (meta: TrainingSetMeta, rows: [(Period, [(Int64, Int?, Int, Double)])]) {
            let step: Int64 = schemaVersion == 3 ? 60 : 180
            let last = closes.count - 1
            let startDt = baseDt + Int64(2) * step
            let endDt = baseDt + Int64(last) * step
            let meta = TrainingSetMeta(
                stockCode: "600001",
                stockName: "测试600001",
                startDatetime: startDt,
                endDatetime: endDt
            )
            if schemaVersion == 3 {
                let m1Rows = closes.enumerated().map { idx, close in
                    (baseDt + Int64(idx) * 60, Optional(idx), idx, close)
                }
                let closeLabelledRows: [(Int64, Int?, Int, Double)] = closes.enumerated().map { idx, close in
                    (baseDt + Int64(idx) * 60, nil, idx, close)
                }
                let lastClose = closes[last]
                let rows: [(Period, [(Int64, Int?, Int, Double)])] = [
                    (.m1, m1Rows),
                    (.m3, closeLabelledRows),
                    (.m5, closeLabelledRows),
                    (.m15, closeLabelledRows),
                    (.m30, closeLabelledRows),
                    (.m60, closeLabelledRows),
                    (.daily, [(1_699_977_600, nil, last, lastClose)]),
                    (.weekly, [(1_699_804_800, nil, last, lastClose)]),
                    (.monthly, [(1_698_768_000, nil, last, lastClose)]),
                ]
                return (meta, rows)
            } else {
                let m3Rows = closes.enumerated().map { idx, close in
                    (baseDt + Int64(idx) * 180, Optional(idx), idx, close)
                }
                let closeLabelledRows: [(Int64, Int?, Int, Double)] = closes.enumerated().map { idx, close in
                    (baseDt + Int64(idx) * 180, nil, idx, close)
                }
                let lastClose = closes[last]
                let rows: [(Period, [(Int64, Int?, Int, Double)])] = [
                    (.m3, m3Rows),
                    (.m15, closeLabelledRows),
                    (.m60, closeLabelledRows),
                    (.daily, [(1_699_977_600, nil, last, lastClose)]),
                    (.weekly, [(1_699_804_800, nil, last, lastClose)]),
                    (.monthly, [(1_698_768_000, nil, last, lastClose)]),
                ]
                return (meta, rows)
            }
        }

        private static func writeSQLite(
            in dir: URL,
            filename: String,
            schemaVersion: Int,
            stockCode: String,
            closes: [Double],
            startTick: Int
        ) throws -> URL {
            precondition(closes.count >= max(8, startTick + 2))
            let url = dir.appendingPathComponent(filename)
            let baseDt: Int64 = 1_700_000_000
            let step: Int64 = schemaVersion == 3 ? 60 : 180
            let built = makeCandlesMap(schemaVersion: schemaVersion, closes: closes, baseDt: baseDt)
            let adjustedMeta = TrainingSetMeta(
                stockCode: stockCode,
                stockName: "测试\(stockCode)",
                startDatetime: baseDt + Int64(startTick) * step,
                endDatetime: baseDt + Int64(closes.count - 1) * step
            )
            let queue = try DatabaseQueue(path: url.path)
            try queue.write { db in
                try db.execute(sql: "PRAGMA user_version = \(schemaVersion)")
                try db.execute(sql: """
                    CREATE TABLE meta (
                        stock_code TEXT NOT NULL,
                        stock_name TEXT NOT NULL,
                        start_datetime INTEGER NOT NULL,
                        end_datetime INTEGER NOT NULL
                    )
                """)
                try db.execute(
                    sql: "INSERT INTO meta (stock_code, stock_name, start_datetime, end_datetime) VALUES (?, ?, ?, ?)",
                    arguments: [adjustedMeta.stockCode, adjustedMeta.stockName, adjustedMeta.startDatetime, adjustedMeta.endDatetime]
                )
                try db.execute(sql: """
                    CREATE TABLE klines (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        period TEXT NOT NULL,
                        datetime INTEGER NOT NULL,
                        open REAL NOT NULL,
                        high REAL NOT NULL,
                        low REAL NOT NULL,
                        close REAL NOT NULL,
                        volume INTEGER NOT NULL,
                        amount REAL,
                        ma66 REAL,
                        boll_upper REAL,
                        boll_mid REAL,
                        boll_lower REAL,
                        macd_diff REAL,
                        macd_dea REAL,
                        macd_bar REAL,
                        global_index INTEGER,
                        end_global_index INTEGER NOT NULL
                    )
                """)
                try db.execute(sql: "CREATE INDEX idx_period_endidx ON klines(period, end_global_index)")
                try db.execute(sql: "CREATE INDEX idx_period_datetime ON klines(period, datetime)")
                for (period, items) in built.rows {
                    for item in items {
                        try db.execute(sql: """
                            INSERT INTO klines (
                                period, datetime, open, high, low, close, volume,
                                amount, ma66, boll_upper, boll_mid, boll_lower,
                                macd_diff, macd_dea, macd_bar, global_index, end_global_index
                            )
                            VALUES (?, ?, ?, ?, ?, ?, 1000, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, ?, ?)
                        """, arguments: [period.rawValue, item.0, item.3, item.3, item.3, item.3, item.1, item.2])
                    }
                }
            }
            return url
        }
    }

    private final class StubFinalizationPort: SessionFinalizationPort, EpochRepository, @unchecked Sendable {
        let base: DefaultAppDB
        var finalizeHandler: ((TrainingRecord, [TradeOperation], [DrawingObject], String) throws -> (id: Int64, totalCapital: Double))?
        var reconcileHandler: ((TrainingRecord, [TradeOperation], [DrawingObject], String) throws -> FinalizationReceiptStatus)?
        private(set) var reconcileCallCount = 0
        private(set) var finalizeCallCount = 0
        private(set) var capturedRecords: [TrainingRecord] = []

        init(base: DefaultAppDB) {
            self.base = base
        }

        func finalizeSession(
            record: TrainingRecord,
            ops: [TradeOperation],
            drawings: [DrawingObject],
            sessionKey: String
        ) throws -> (id: Int64, totalCapital: Double) {
            finalizeCallCount += 1
            capturedRecords.append(record)
            if let finalizeHandler {
                return try finalizeHandler(record, ops, drawings, sessionKey)
            }
            return try base.finalizeSession(record: record, ops: ops, drawings: drawings, sessionKey: sessionKey)
        }

        func reconcileFinalizationReceipt(
            record: TrainingRecord,
            ops: [TradeOperation],
            drawings: [DrawingObject],
            sessionKey: String
        ) throws -> FinalizationReceiptStatus {
            reconcileCallCount += 1
            if let reconcileHandler {
                return try reconcileHandler(record, ops, drawings, sessionKey)
            }
            return try base.reconcileFinalizationReceipt(
                record: record, ops: ops, drawings: drawings, sessionKey: sessionKey
            )
        }

        func listEpochs() throws -> [TrainingEpoch] { try base.listEpochs() }
        func activeEpoch() throws -> TrainingEpoch { try base.activeEpoch() }
        func activeBalance() throws -> Double { try base.activeBalance() }
        func listRecords(epochId: Int64, limit: Int?) throws -> [TrainingRecord] {
            try base.listRecords(epochId: epochId, limit: limit)
        }
        func statistics(epochId: Int64) throws -> EpochStatistics {
            try base.statistics(epochId: epochId)
        }
        func loadLedgerSnapshot() throws -> EpochLedgerSnapshot {
            try base.loadLedgerSnapshot()
        }
        func loadLedgerSnapshotIgnoringPending() throws -> EpochLedgerSnapshot {
            try base.loadLedgerSnapshotIgnoringPending()
        }
        func updateEpochMetadata(id: Int64, customName: String?, note: String?) throws -> TrainingEpoch {
            try base.updateEpochMetadata(id: id, customName: customName, note: note)
        }
        func deleteArchivedEpoch(id: Int64) throws {
            try base.deleteArchivedEpoch(id: id)
        }
        func repairActiveEpochPreservingSettings() throws {
            try base.repairActiveEpochPreservingSettings()
        }
    }

    private final class StubPendingRepo: PendingTrainingRepository, @unchecked Sendable {
        let base: DefaultAppDB
        var onSave: ((PendingTraining) throws -> Void)?
        var onLoad: ((PendingTraining?) throws -> PendingTraining?)?

        init(base: DefaultAppDB) { self.base = base }
        func savePending(_ p: PendingTraining) throws {
            if let onSave { try onSave(p) } else { try base.savePending(p) }
        }
        func loadPending() throws -> PendingTraining? {
            let actual = try base.loadPending()
            if let onLoad { return try onLoad(actual) }
            return actual
        }
        func clearPending() throws { try base.clearPending() }
        func clearPending(ifCASToken token: PendingSlotCASToken) throws -> Bool {
            try base.clearPending(ifCASToken: token)
        }
        func clearPendingSlots(matchingFilename filename: String) throws {
            try base.clearPendingSlots(matchingFilename: filename)
        }
        func clearPendingSlots(matchingFilename filename: String, schemaVersion: Int) throws {
            try base.clearPendingSlots(matchingFilename: filename, schemaVersion: schemaVersion)
        }
    }

    private final class StubPendingReplayRepo: PendingReplayRepository, @unchecked Sendable {
        let base: DefaultAppDB
        var onLoadReplay: ((PendingReplay?) throws -> PendingReplay?)?

        init(base: DefaultAppDB) { self.base = base }
        func saveReplay(_ p: PendingReplay) throws { try base.saveReplay(p) }
        func loadReplay() throws -> PendingReplay? {
            let actual = try base.loadReplay()
            if let onLoadReplay { return try onLoadReplay(actual) }
            return actual
        }
        func loadReplaySlotInfo() throws -> ReplaySlotInfo? { try base.loadReplaySlotInfo() }
        func clearReplay() throws { try base.clearReplay() }
        func clearReplay(ifRecordId id: Int64) throws { try base.clearReplay(ifRecordId: id) }
        func clearReplay(ifReplaySessionKey key: String) throws -> Bool {
            try base.clearReplay(ifReplaySessionKey: key)
        }
        func clearReplay(ifCASToken token: PendingSlotCASToken) throws -> Bool {
            try base.clearReplay(ifCASToken: token)
        }
    }

    private static let paneA = SessionPeriodPaneState(
        periodOrder: [.m5, .m60, .daily],
        paneMode: .dual,
        activePanel: .upper,
        singlePaneReturnSide: .upper
    )

    private static func makePeriodCandles(schemaVersion: Int, closes: [Double]) -> [Period: [KLineCandle]] {
        let built = GRDBEnv.makeCandlesMap(schemaVersion: schemaVersion, closes: closes)
        var out: [Period: [KLineCandle]] = [:]
        for (p, rows) in built.rows {
            out[p] = rows.map { dt, gi, egi, c in
                KLineCandle(
                    period: p, datetime: dt, open: c, high: c, low: c, close: c,
                    volume: 1000, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                    macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: gi, endGlobalIndex: egi
                )
            }
        }
        return out
    }

    private static func makeDrawing(_ price: Double = 10.2) -> DrawingObject {
        DrawingObject(
            toolType: .horizontal,
            anchors: [DrawingAnchor(period: .m1, candleIndex: 2, price: price)],
            isExtended: false,
            panelPosition: 0
        )
    }

    // MARK: - 1. Fresh Normal v3 & v2, Zero Ops, Playable startTick Bounds

    @Test("GRDB+InMemory: genuine fresh .m1 normal save/resume/finalize uses .v3Versioned writerVersion=1 closingCash startTick, zero-ops without prior checkpoint succeeds, and .m3 stays .v2Legacy")
    func freshNormal_v3AndV2_zeroOpsAndStartTickBounds() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 11.0, 10.5, 12.0, 11.5, 12.5, 13.0, 12.0]
        _ = try env.installTrainingSet(id: 1, filename: "v3_a.sqlite", schemaVersion: 3, closes: closes, startTick: 2)
        let initialEpochRev = try env.db.activeEpoch().revision

        let coord = env.makeCoordinator()
        coord.now = { 1_700_000_500 }

        // 1) Genuine fresh normal session starts at meta startTick == 2 in .v3Versioned
        let engine = try await coord.startNewNormalSession()
        #expect(engine.ledgerMode == .v3Versioned)
        #expect(engine.playableStartTick == 2)
        #expect(engine.tick.globalTickIndex == 2)

        let buyRes = engine.buy(panel: .upper, shares: 1_000)
        guard case .success = buyRes else {
            Issue.record("expected buy at startTick to succeed")
            return
        }
        #expect(engine.appendDrawing(Self.makeDrawing(10.8)))
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)

        // 2) saveProgress persists writerVersion=1, epochRevision, readback matches
        try await coord.saveProgress(engine: engine)
        let pending = try #require(try env.db.loadPending())
        #expect(pending.writerVersion == LedgerWriterVersion.v1ExactCash)
        #expect(pending.trainingSetSchemaVersion == 3)
        #expect(pending.epochRevision == initialEpochRev)
        #expect(pending.globalTickIndex == 5)

        await coord.endSession()
        #expect(coord.activeEngine == nil)

        // 3) Resume restores .v3Versioned, playableStartTick == 2, cash/position/drawings
        let resumed = try #require(try await coord.resumePending())
        #expect(resumed.ledgerMode == .v3Versioned)
        #expect(resumed.playableStartTick == 2)
        #expect(resumed.tick.globalTickIndex == 5)
        #expect(resumed.position.shares == 1_000)
        #expect(resumed.cashBalance == engine.cashBalance)
        #expect(resumed.drawings.count == 1)

        while resumed.tick.globalTickIndex < resumed.tick.maxTick {
            resumed.holdOrObserve(panel: .upper)
        }

        // 4) Finalize persists writerVersion=1, closingCash, digest, updates active capital
        let recId = try #require(try await coord.finalize(engine: resumed))
        await coord.endSession()

        let (rec, ops, drawings) = try env.db.loadRecordBundleRawFees(id: recId)
        let dbDigest = try await env.db.dbQueue.read { raw in
            try String.fetchOne(
                raw,
                sql: "SELECT settlement_request_digest FROM training_records WHERE id = ?",
                arguments: [recId]
            )
        }
        #expect(rec.writerVersion == LedgerWriterVersion.v1ExactCash)
        #expect(rec.closingCash == resumed.cashBalance)
        #expect(rec.epochRevision == initialEpochRev)
        #expect(dbDigest?.count == 64)
        #expect(ops.count == 2) // buy + terminal forceClose
        #expect(drawings.count == 1)
        #expect(try env.db.loadPending() == nil)
        #expect(env.settings.settings.totalCapital == resumed.cashBalance)

        // 5) Zero ops with NO prior saveProgress settles cleanly in .v3Versioned
        let zeroEngine = try await coord.startNewNormalSession()
        #expect(try env.db.loadPending() == nil)
        while zeroEngine.tick.globalTickIndex < zeroEngine.tick.maxTick {
            zeroEngine.holdOrObserve(panel: .upper)
        }
        let zeroId = try #require(try await coord.finalize(engine: zeroEngine))
        await coord.endSession()
        let (zeroRec, zeroOps, _) = try env.db.loadRecordBundleRawFees(id: zeroId)
        #expect(zeroRec.writerVersion == 1)
        #expect(zeroRec.closingCash == resumed.cashBalance)
        #expect(zeroOps.isEmpty)

        // 6) Playable startTick lower bound violation in pending slot rejects without clearing raw slot
        let defaultFees = FeeSnapshot(
            commissionRate: AppSettings.default.commissionRate,
            minCommissionEnabled: AppSettings.default.minCommissionEnabled
        )
        let badPending = try PendingTraining(
            trainingSetFilename: "v3_a.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 1, // < startTick (2)!
            upperPeriod: .m3,
            lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: resumed.cashBalance,
            feeSnapshot: defaultFees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_600,
            accumulatedCapital: resumed.cashBalance,
            drawdown: DrawdownAccumulator(peakCapital: resumed.cashBalance, maxDrawdown: 0),
            sessionKey: "sk-bad-start-tick",
            periodPaneState: Self.paneA,
            writerVersion: 1
        ).withEpoch(id: try env.db.activeEpoch().id, revision: try env.db.activeEpoch().revision)
        try env.db.savePending(badPending)
        let diagBefore = try #require(try env.db.inspectPendingTrainingDiagnostic())

        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(coord.activeEngine == nil)
        #expect(coord.lastPendingTrainingDiagnostic?.casToken == diagBefore.casToken)
        #expect(try env.db.inspectPendingTrainingDiagnostic()?.casToken == diagBefore.casToken)
        try env.db.clearPending()

        // 7) SchemaVersion == 2 (.m3) remains .v2Legacy untouched
        let env2 = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env2.cleanup() }
        _ = try env2.installTrainingSet(id: 2, filename: "v2_a.sqlite", schemaVersion: 2, closes: closes, startTick: 2)
        let coord2 = env2.makeCoordinator()
        let v2Engine = try await coord2.startNewNormalSession()
        #expect(v2Engine.ledgerMode == .v2Legacy)
        try await coord2.saveProgress(engine: v2Engine)
        #expect(try env2.db.loadPending()?.writerVersion == nil)
        while v2Engine.tick.globalTickIndex < v2Engine.tick.maxTick {
            v2Engine.holdOrObserve(panel: .upper)
        }
        let v2Id = try #require(try await coord2.finalize(engine: v2Engine))
        let (v2Rec, _, _) = try env2.db.loadRecordBundleRawFees(id: v2Id)
        #expect(v2Rec.writerVersion == nil)
        #expect(v2Rec.closingCash == nil)
        await coord2.endSession()

        // 8) InMemory parity for genuine fresh v3 save/resume/finalize
        let memLedger = InMemoryAppLedger(initialCapital: 100_000.0)
        let memRecs = InMemoryRecordRepository(ledger: memLedger)
        let memPending = InMemoryPendingTrainingRepository()
        let memReplay = InMemoryPendingReplayRepository()
        let memPort = InMemorySessionFinalizationPort(ledger: memLedger, records: memRecs, pending: memPending)
        let memCache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: memPending, pendingReplay: memReplay)
        )
        let meta = GRDBEnv.makeCandlesMap(schemaVersion: 3, closes: closes).meta
        let memFile = TrainingSetFile(
            id: 9, filename: "v3_mem.sqlite", localURL: URL(fileURLWithPath: "/tmp/v3_mem.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )
        memCache._seedForTesting([memFile])
        let memFactory = PreviewTrainingSetDBFactory(
            meta: meta,
            candles: Self.makePeriodCandles(schemaVersion: 3, closes: closes),
            schemaVersion: 3
        )
        let settingsDAO = InMemorySettingsDAO()
        var memSettings = AppSettings.default
        memSettings.totalCapital = 100_000.0
        try settingsDAO.saveSettings(memSettings)
        let memCoord = TrainingSessionCoordinator(
            dbFactory: memFactory, recordRepo: memRecs, pendingRepo: memPending,
            pendingReplayRepo: memReplay, reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: memPort, settingsDAO: settingsDAO, cache: memCache,
            settings: SettingsStore(settingsDAO: settingsDAO)
        )
        let memEngine = try await memCoord.startNewNormalSession()
        #expect(memEngine.ledgerMode == .v3Versioned)
        #expect(memEngine.playableStartTick == 2)
        try await memCoord.saveProgress(engine: memEngine)
        #expect(try memPending.loadPending()?.writerVersion == 1)
        while memEngine.tick.globalTickIndex < memEngine.tick.maxTick {
            memEngine.holdOrObserve(panel: .upper)
        }
        let memRecId = try #require(try await memCoord.finalize(engine: memEngine))
        let (memRec, _, _) = try memRecs.loadRecordBundleRawFees(id: memRecId)
        #expect(memRec.writerVersion == 1)
        #expect(memRec.closingCash == 100_000.0)
    }

    // MARK: - 2. Replay Valid Raw Nil & V1 Sources + Key Isolation + #303 Lease

    @Test("GRDB+InMemory: valid raw nil and v1 .m1 sources replay in .v3Versioned without mutating source row, persist v1 + key + #303 owner, and isolate same-second clear")
    func replay_validRawNilAndV1Sources_sourceUnmodifiedAndKeyIsolated() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 11.0, 10.8, 11.4, 11.9, 12.2, 12.5, 13.0]
        let fileA = try env.installTrainingSet(id: 1, filename: "m1_r.sqlite", schemaVersion: 3, closes: closes, startTick: 2)
        // Install a second set so cache eviction tests work
        _ = try env.installTrainingSet(id: 2, filename: "m1_other.sqlite", schemaVersion: 3, closes: closes, startTick: 2)

        let ep = try env.db.activeEpoch()
        let srcFeeNil = FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: false)
        let nilSource = TrainingRecord(
            id: nil, trainingSetFilename: "m1_r.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_000, stockCode: "600001", stockName: "历史有效Nil",
            startYear: 2023, startMonth: 11, totalCapital: 100_000.0,
            profit: 0, returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
            feeSnapshot: srcFeeNil, finalTick: 9, closingCash: nil, writerVersion: nil
        ).withEpoch(id: ep.id, revision: ep.revision)
        let nilSourceId = try env.db.insertRecord(nilSource, ops: [], drawings: [])

        let srcFeeV1 = FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true)
        let v1Source = TrainingRecord(
            id: nil, trainingSetFilename: "m1_r.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_010, stockCode: "600001", stockName: "严格V1",
            startYear: 2023, startMonth: 11, totalCapital: 100_000.0,
            profit: 0, returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
            feeSnapshot: srcFeeV1, finalTick: 9, closingCash: 100_000.0, writerVersion: 1
        ).withEpoch(id: ep.id, revision: ep.revision)
        let v1SourceId = try env.db.finalizeSession(record: v1Source, ops: [], drawings: [], sessionKey: "sk-v1-src").id

        let coord = env.makeCoordinator()
        coord.now = { 1_700_001_000 }
        var generatedKeyIdx = 0
        coord.makeSessionKey = {
            generatedKeyIdx += 1
            return "rk-gen-\(generatedKeyIdx)"
        }

        // Case A: valid raw nil source -> fresh replay uses .v3Versioned + raw source fee + writerVersion=1 on save
        let nilReplayEngine = try await coord.replay(recordId: nilSourceId)
        #expect(nilReplayEngine.ledgerMode == .v3Versioned)
        #expect(nilReplayEngine.playableStartTick == 2)
        #expect(nilReplayEngine.fees == srcFeeNil)
        // Source DB row MUST remain untouched!
        let srcAfterFreshNil = try env.db.loadRecordBundleRawFees(id: nilSourceId).0
        #expect(srcAfterFreshNil.writerVersion == nil)
        #expect(srcAfterFreshNil.closingCash == nil)
        #expect(srcAfterFreshNil.feeSnapshot == srcFeeNil)

        nilReplayEngine.switchPeriodCombo(direction: .toSmaller)
        let mutatedPane = nilReplayEngine.sessionPeriodPaneState
        guard case .success = nilReplayEngine.buy(panel: .upper, shares: 500) else {
            Issue.record("expected buy in replay")
            return
        }
        nilReplayEngine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: nilReplayEngine)

        let savedNilReplay = try #require(try env.db.loadReplay())
        #expect(savedNilReplay.writerVersion == 1)
        #expect(savedNilReplay.replaySessionKey == "rk-gen-1")
        #expect(savedNilReplay.feeSnapshot == srcFeeNil)
        #expect(savedNilReplay.periodPaneState == mutatedPane)
        // #303 owner binding refuses deleting cached file referenced by replay slot
        #expect(throws: AppError.self) {
            try env.cache.delete(fileA)
        }

        await coord.endSession()

        // Resume nil-source v1 replay
        let resumedNilReplay = try #require(try await coord.resumePendingReplay(recordId: nilSourceId))
        #expect(resumedNilReplay.ledgerMode == .v3Versioned)
        #expect(resumedNilReplay.playableStartTick == 2)
        #expect(resumedNilReplay.fees == srcFeeNil)
        #expect(resumedNilReplay.position.shares == 500)

        // Same-second same-recordId key isolation: overwrite slot with newer replaySessionKey
        let foreignKeySlot = try PendingReplay(
            recordId: nilSourceId,
            trainingSetFilename: savedNilReplay.trainingSetFilename,
            trainingSetSchemaVersion: 3,
            globalTickIndex: savedNilReplay.globalTickIndex,
            upperPeriod: savedNilReplay.upperPeriod,
            lowerPeriod: savedNilReplay.lowerPeriod,
            positionData: savedNilReplay.positionData,
            cashBalance: savedNilReplay.cashBalance,
            feeSnapshot: savedNilReplay.feeSnapshot,
            tradeOperations: savedNilReplay.tradeOperations,
            drawings: savedNilReplay.drawings,
            startedAt: savedNilReplay.startedAt, // SAME startedAt second!
            accumulatedCapital: savedNilReplay.accumulatedCapital,
            drawdown: savedNilReplay.drawdown,
            periodPaneState: savedNilReplay.periodPaneState,
            writerVersion: 1,
            replaySessionKey: "rk-newer-concurrent"
        )
        try env.db.saveReplay(foreignKeySlot)

        // Active session with old key calling discardSession() MUST NOT delete "rk-newer-concurrent"!
        try await coord.discardSession()
        let surviving = try #require(try env.db.loadReplay())
        #expect(surviving.replaySessionKey == "rk-newer-concurrent")

        try env.db.clearReplay()

        // Case B: valid v1 source -> fresh replay & save/resume & key-matching clear
        let v1ReplayEngine = try await coord.replay(recordId: v1SourceId)
        #expect(v1ReplayEngine.ledgerMode == .v3Versioned)
        #expect(v1ReplayEngine.fees == srcFeeV1)
        v1ReplayEngine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: v1ReplayEngine)
        #expect(try env.db.loadReplay()?.replaySessionKey == "rk-gen-2")
        while v1ReplayEngine.tick.globalTickIndex < v1ReplayEngine.tick.maxTick {
            v1ReplayEngine.holdOrObserve(panel: .upper)
        }
        let settledPayload = try await coord.replaySettlementPayload(engine: v1ReplayEngine)
        #expect(settledPayload.feeSnapshot == srcFeeV1)
        #expect(try env.db.loadReplay() == nil)
        await coord.endSession()
    }

    // MARK: - 3. Dirty Historical Nil Source Replay Uses Clean Source-Effective Fee

    @Test("GRDB+InMemory: dirty negative-fee pre-0014 nil .m1 source replays in .m1HistoricalRead with sanitized commissionRate without modifying source; dirty v1 source rejected")
    func replay_dirtyHistoricalNilSource_usesCleanEffectiveFeeWithoutMutatingSource() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 11.0, 11.2, 11.4, 11.6, 11.8]
        _ = try env.installTrainingSet(id: 1, filename: "m1_dirty.sqlite", schemaVersion: 3, closes: closes, startTick: 2)
        let ep = try env.db.activeEpoch()

        let dirtyNilSource = TrainingRecord(
            id: nil, trainingSetFilename: "m1_dirty.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_700_000_000, stockCode: "600001", stockName: "历史负费",
            startYear: 2023, startMonth: 11, totalCapital: 100_000.0,
            profit: 0, returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: -0.002, minCommissionEnabled: false),
            finalTick: 7, closingCash: nil, writerVersion: nil
        ).withEpoch(id: ep.id, revision: ep.revision)
        let dirtyNilId = try env.db.insertRecord(dirtyNilSource, ops: [], drawings: [])

        let coord = env.makeCoordinator()
        let replayEngine = try await coord.replay(recordId: dirtyNilId)
        #expect(replayEngine.ledgerMode == .m1HistoricalRead)
        #expect(replayEngine.playableStartTick == 2)
        let expectedSanitizedFee = FeeSnapshot(
            commissionRate: AppSettings.default.commissionRate,
            minCommissionEnabled: false
        )
        #expect(replayEngine.fees == expectedSanitizedFee)

        // Source DB row raw fee stays untouched!
        let rawSrcAfter = try env.db.loadRecordBundleRawFees(id: dirtyNilId).0
        #expect(rawSrcAfter.feeSnapshot.commissionRate == -0.002)
        #expect(rawSrcAfter.writerVersion == nil)

        replayEngine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: replayEngine)
        let savedPending = try #require(try env.db.loadReplay())
        #expect(savedPending.writerVersion == nil)
        #expect(savedPending.replaySessionKey == nil)
        #expect(savedPending.feeSnapshot == expectedSanitizedFee)

        await coord.endSession()
        let resumed = try #require(try await coord.resumePendingReplay(recordId: dirtyNilId))
        #expect(resumed.ledgerMode == .m1HistoricalRead)
        #expect(resumed.fees.commissionRate == AppSettings.default.commissionRate)
        try await coord.discardSession()

        // Contrast: v1 record with corrupt raw negative fee is rejected fail-closed
        let badV1Id = try env.db.finalizeSession(
            record: TrainingRecord(
                id: nil, trainingSetFilename: "m1_dirty.sqlite", trainingSetSchemaVersion: 3,
                createdAt: 1_700_000_020, stockCode: "600001", stockName: "坏V1",
                startYear: 2023, startMonth: 11, totalCapital: 100_000.0,
                profit: 0, returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true),
                finalTick: 7, closingCash: 100_000.0, writerVersion: 1
            ).withEpoch(id: ep.id, revision: ep.revision),
            ops: [], drawings: [], sessionKey: "sk-bad-v1-replay"
        ).id
        try await env.db.dbQueue.write { raw in
            try raw.execute(
                sql: #"UPDATE training_records SET fee_snapshot = '{"commissionRate":-0.001,"minCommissionEnabled":true}' WHERE id = ?"#,
                arguments: [badV1Id]
            )
        }
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.replay(recordId: badV1Id)
        }
    }

    // MARK: - 4. Schema 3 Pending Invalid/Fee-Mismatch Path C vs Schema 2 Old Fallback

    @Test("GRDB: schema3 replay pending with invalid fee, rate mismatch, or minCommissionEnabled mismatch takes Path C (preserves raw slot+sidecar, no engine, no silent fallback) while schema2 preserves old clear+nil")
    func schema3ReplayPendingInvalidOrFeeMismatch_pathCPreservesSlotAndSidecar() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 11.0, 11.5, 12.0, 12.5, 13.0]
        _ = try env.installTrainingSet(id: 1, filename: "m1_pc.sqlite", schemaVersion: 3, closes: closes, startTick: 2)
        _ = try env.installTrainingSet(id: 2, filename: "m3_old.sqlite", schemaVersion: 2, closes: closes, startTick: 2)
        let ep = try env.db.activeEpoch()

        let srcFee = FeeSnapshot(commissionRate: 0.0002, minCommissionEnabled: true)
        let srcId = try env.db.finalizeSession(
            record: TrainingRecord(
                id: nil, trainingSetFilename: "m1_pc.sqlite", trainingSetSchemaVersion: 3,
                createdAt: 1_700_000_000, stockCode: "600001", stockName: "PathC源",
                startYear: 2023, startMonth: 11, totalCapital: 100_000.0,
                profit: 0, returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: srcFee, finalTick: 7, closingCash: 100_000.0, writerVersion: 1
            ).withEpoch(id: ep.id, revision: ep.revision),
            ops: [], drawings: [], sessionKey: "sk-pathc-src"
        ).id

        let coord = env.makeCoordinator()
        let emptyPos = try JSONEncoder().encode(PositionManager())

        // Subcase A: minCommissionEnabled mismatch (same commissionRate, false != true)
        let minFlagMismatch = try PendingReplay(
            recordId: srcId, trainingSetFilename: "m1_pc.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 3, upperPeriod: .m3, lowerPeriod: .m1, positionData: emptyPos,
            cashBalance: 100_000.0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0002, minCommissionEnabled: false),
            tradeOperations: [], drawings: [], startedAt: 1_700_000_100, accumulatedCapital: 100_000.0,
            drawdown: DrawdownAccumulator(peakCapital: 100_000.0, maxDrawdown: 0),
            periodPaneState: Self.paneA, writerVersion: 1, replaySessionKey: "rk-min-mismatch"
        )
        try env.db.saveReplay(minFlagMismatch)
        let tokMin = try #require(try env.db.inspectPendingReplayDiagnostic()).casToken
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.resumePendingReplay(recordId: srcId)
        }
        #expect(coord.activeEngine == nil)
        #expect(coord.lastPendingReplayDiagnostic?.casToken == tokMin)
        #expect(try env.db.inspectPendingReplayDiagnostic()?.casToken == tokMin)

        // Subcase B: dirty negative raw fee in pending_replay + preserved sidecar
        let cleanBaseline = try PendingReplay(
            recordId: srcId, trainingSetFilename: "m1_pc.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 3, upperPeriod: .m3, lowerPeriod: .m1, positionData: emptyPos,
            cashBalance: 100_000.0, feeSnapshot: srcFee,
            tradeOperations: [], drawings: [], startedAt: 1_700_000_100, accumulatedCapital: 100_000.0,
            drawdown: DrawdownAccumulator(peakCapital: 100_000.0, maxDrawdown: 0),
            periodPaneState: Self.paneA, writerVersion: 1, replaySessionKey: "rk-raw-neg"
        )
        try env.db.saveReplay(cleanBaseline)
        try await env.db.dbQueue.write { raw in
            try raw.execute(
                sql: #"UPDATE pending_replay SET fee_snapshot = '{"commissionRate":-0.001,"minCommissionEnabled":true}' WHERE id = 1"#
            )
        }
        let tokNeg = try #require(try env.db.inspectPendingReplayDiagnostic()).casToken
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.resumePendingReplay(recordId: srcId)
        }
        #expect(coord.activeEngine == nil)
        #expect(coord.lastPendingReplayDiagnostic?.casToken == tokNeg)
        #expect(try env.db.inspectPendingReplayDiagnostic()?.casToken == tokNeg)

        try env.db.clearReplay()

        // Subcase C: schema2 corrupt replay retains old clear+nil fallback behavior
        let srcV2Id = try env.db.insertRecord(
            TrainingRecord(
                id: nil, trainingSetFilename: "m3_old.sqlite", trainingSetSchemaVersion: 2,
                createdAt: 1_700_000_010, stockCode: "600001", stockName: "V2旧源",
                startYear: 2023, startMonth: 11, totalCapital: 100_000.0,
                profit: 0, returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: srcFee, finalTick: 7
            ),
            ops: [], drawings: []
        )
        let badV2Replay = try PendingReplay(
            recordId: srcV2Id, trainingSetFilename: "m3_old.sqlite", trainingSetSchemaVersion: 2,
            globalTickIndex: 999, // out of range (> maxTick)
            upperPeriod: .m15, lowerPeriod: .m3, positionData: emptyPos,
            cashBalance: 100_000.0, feeSnapshot: srcFee, tradeOperations: [], drawings: [],
            startedAt: 1_700_000_100, accumulatedCapital: 100_000.0,
            drawdown: DrawdownAccumulator(peakCapital: 100_000.0, maxDrawdown: 0)
        )
        try env.db.saveReplay(badV2Replay)
        let v2Resumed = try await coord.resumePendingReplay(recordId: srcV2Id)
        #expect(v2Resumed == nil)
        #expect(try env.db.loadReplay() == nil)
    }

    // MARK: - 5. Autosave, Flush, Boundaries, Stale Generation, 3-Phase Readback

    @Test("Lifecycle: flushAutosave leaves terminating=false, generation isolates stale writes, 3-phase readback rejects false save, failed exit preserves live session")
    func autosaveLifecycle_boundariesGenerationAndReadback() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 10.5, 11.0, 11.5, 12.0, 12.5]
        _ = try env.installTrainingSet(id: 1, filename: "v3_auto.sqlite", schemaVersion: 3, closes: closes, startTick: 2)

        let stubPending = StubPendingRepo(base: env.db)
        let coord = env.makeCoordinator(pendingRepo: stubPending)
        let engine = try await coord.startNewNormalSession()
        engine.holdOrObserve(panel: .upper)

        // flushAutosave must NOT set terminating = true
        await coord.flushAutosave(engine: engine)
        #expect(coord.terminating == false)
        #expect(try env.db.loadPending()?.globalTickIndex == engine.tick.globalTickIndex)

        // Subsequent autosaves continue working
        engine.holdOrObserve(panel: .upper)
        coord.requestAutosave(engine: engine, immediate: true)
        await coord.drainAutosaveForTesting()
        #expect(try env.db.loadPending()?.globalTickIndex == engine.tick.globalTickIndex)

        // 3-phase readback verification: if DB drops or corrupts readback, saveProgress throws & back() keeps live session
        stubPending.onLoad = { _ in nil }
        await #expect(throws: AppError.self) {
            try await coord.saveProgress(engine: engine)
        }
        let lifecycle = TrainingSessionLifecycle(engine: engine, coordinator: coord)
        await #expect(throws: AppError.self) {
            try await lifecycle.back()
        }
        #expect(coord.activeEngine === engine)
        #expect(coord.terminating == false)

        // Replay 3-phase readback failure leaves replayHasPersisted = false
        let stubReplay = StubPendingReplayRepo(base: env.db)
        let ep = try env.db.activeEpoch()
        let srcId = try env.db.finalizeSession(
            record: TrainingRecord(
                id: nil, trainingSetFilename: "v3_auto.sqlite", trainingSetSchemaVersion: 3,
                createdAt: 1_700_000_000, stockCode: "600001", stockName: "回放读回",
                startYear: 2023, startMonth: 11, totalCapital: 100_000.0,
                profit: 0, returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: FeeSnapshot(
                    commissionRate: AppSettings.default.commissionRate,
                    minCommissionEnabled: AppSettings.default.minCommissionEnabled
                ),
                finalTick: 7, closingCash: 100_000.0, writerVersion: 1
            ).withEpoch(id: ep.id, revision: ep.revision),
            ops: [], drawings: [], sessionKey: "sk-rb-replay"
        ).id
        let rCoord = env.makeCoordinator(pendingReplayRepo: stubReplay)
        let rEngine = try await rCoord.replay(recordId: srcId)
        rEngine.holdOrObserve(panel: .upper)
        stubReplay.onLoadReplay = { _ in nil }
        await #expect(throws: AppError.self) {
            try await rCoord.saveProgress(engine: rEngine)
        }
        #expect(rCoord.replayHasPersisted == false)

        // Normal session generation increment protects against stale error/write across endSession -> new session
        stubPending.onLoad = nil
        let genBefore = coord.autosaveGeneration
        await coord.endSession()
        #expect(coord.autosaveGeneration > genBefore)
        try await rCoord.discardSession()
    }

    // MARK: - 6. Frozen Settlement Request & 4-Outcome Receipt Reconciliation

    @Test("Finalize: preflight never fakes receipt; .absent unchanged retry reuses createdAt while mutation invalidates; .matched closes with closingCash & epoch capital; .mismatched/.readFailure block safely")
    func frozenSettlementRequest_preflightAbsentMatchedMismatchedReadFailure() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 10.5, 11.0, 11.5, 12.0, 12.5]
        _ = try env.installTrainingSet(id: 1, filename: "v3_fin.sqlite", schemaVersion: 3, closes: closes, startTick: 2)

        let port = StubFinalizationPort(base: env.db)
        let coord = env.makeCoordinator(finalization: port)
        var currentTime: Int64 = 1_700_002_000
        coord.now = { currentTime }

        let engine = try await coord.startNewNormalSession()
        // Preflight failure BEFORE frozen candidate: calling finalize with open unclosed shares before maxTick
        // fails preflight cleanly without freezing or calling reconcileFinalizationReceipt.
        guard case .success = engine.buy(panel: .upper, shares: 500) else {
            Issue.record("buy failed")
            return
        }
        await #expect(throws: AppError.self) {
            _ = try await coord.finalize(engine: engine)
        }
        #expect(port.reconcileCallCount == 0)
        #expect(port.finalizeCallCount == 0)
        #expect(coord.hasFrozenSettlementRequest == false)
        #expect(coord.finalizeReconciliationOutcome == .idle)
        #expect(coord.terminating == false)

        #expect(engine.appendDrawing(Self.makeDrawing(10.5)))
        while engine.tick.globalTickIndex < engine.tick.maxTick {
            engine.holdOrObserve(panel: .upper)
        }

        // Case A: finalizeSession throws + receipt confirmed .absent -> returns live, retains frozen candidate
        port.finalizeHandler = { _, _, _, _ in throw AppError.persistence(.ioError("network-timeout")) }
        port.reconcileHandler = { _, _, _, _ in .absent }
        await #expect(throws: AppError.persistence(.ioError("network-timeout"))) {
            _ = try await coord.finalize(engine: engine)
        }
        #expect(coord.terminating == false)
        #expect(coord.finalizeReconciliationOutcome == .idle)
        #expect(coord.hasFrozenSettlementRequest == true)
        let firstCreatedAt = try #require(coord.frozenSettlementCreatedAt)
        #expect(port.capturedRecords.last?.createdAt == firstCreatedAt)

        // Advance wall clock (+100s) and retry WITHOUT mutation -> reuses exact createdAt & digest
        currentTime += 100
        await #expect(throws: AppError.persistence(.ioError("network-timeout"))) {
            _ = try await coord.finalize(engine: engine)
        }
        #expect(coord.frozenSettlementCreatedAt == firstCreatedAt)
        #expect(port.capturedRecords.last?.createdAt == firstCreatedAt)
        let firstDigest = try SettlementRequestFingerprint.digest(
            record: try #require(port.capturedRecords.last),
            ops: engine.tradeOperations,
            drawings: engine.drawings,
            sessionKey: try #require(coord.activeSessionKey)
        )

        // Mutate live state (add another drawing) -> invalidates frozen candidate to new createdAt + new digest
        #expect(engine.appendDrawing(Self.makeDrawing(11.1)))
        currentTime += 50
        await #expect(throws: AppError.persistence(.ioError("network-timeout"))) {
            _ = try await coord.finalize(engine: engine)
        }
        let secondCreatedAt = try #require(coord.frozenSettlementCreatedAt)
        #expect(secondCreatedAt == firstCreatedAt + 150)
        let secondDigest = try SettlementRequestFingerprint.digest(
            record: try #require(port.capturedRecords.last),
            ops: engine.tradeOperations,
            drawings: engine.drawings,
            sessionKey: try #require(coord.activeSessionKey)
        )
        #expect(secondDigest != firstDigest)

        // Case B: commit-then-throw -> reconcile returns .matched with authoritative capital -> true close!
        var committedRecordId: Int64 = 0
        port.finalizeHandler = { rec, ops, drawings, key in
            let res = try env.db.finalizeSession(record: rec, ops: ops, drawings: drawings, sessionKey: key)
            committedRecordId = res.id
            throw AppError.persistence(.ioError("post-commit-drop"))
        }
        port.reconcileHandler = { rec, ops, drawings, key in
            // Verify original identity & simulate external epoch capital reading
            let status = try env.db.reconcileFinalizationReceipt(record: rec, ops: ops, drawings: drawings, sessionKey: key)
            guard case .matched(let id, let cash, let total) = status else { return status }
            return .matched(recordId: id, closingCash: cash, authoritativeTotalCapital: total)
        }
        let settledId = try #require(try await coord.finalize(engine: engine))
        #expect(settledId == committedRecordId)
        #expect(coord.hasFrozenSettlementRequest == false)
        #expect(coord.terminating == true)
        let settledClosing = try #require(try env.db.loadRecordBundleRawFees(id: settledId).0.closingCash)
        if case .matched(let mId, let mCash, let mCap) = coord.finalizeReconciliationOutcome {
            #expect(mId == settledId)
            #expect(mCash == settledClosing)
            #expect(env.settings.settings.totalCapital == mCap)
        } else {
            Issue.record("expected .matched outcome")
        }
        await coord.endSession()

        // Case C: same-key .mismatched stays failed/blocked, blocks autosave/resubmit, discard cleans safely
        let portM = StubFinalizationPort(base: env.db)
        let coordM = env.makeCoordinator(finalization: portM)
        let engineM = try await coordM.startNewNormalSession()
        while engineM.tick.globalTickIndex < engineM.tick.maxTick {
            engineM.holdOrObserve(panel: .upper)
        }
        portM.finalizeHandler = { _, _, _, _ in throw AppError.persistence(.ioError("ambiguous")) }
        portM.reconcileHandler = { _, _, _, _ in .mismatched }

        await #expect(throws: AppError.self) {
            _ = try await coordM.finalize(engine: engineM)
        }
        #expect(coordM.finalizeReconciliationOutcome == .mismatched)
        #expect(coordM.isFinalizeBlockedPendingReconciliation == true)
        #expect(coordM.hasFrozenSettlementRequest == true)
        #expect(coordM.terminating == true)

        // Edits/autosave and blind finalize resubmit are blocked (finalizeSession not called again)
        let finalizeCountBefore = portM.finalizeCallCount
        coordM.requestAutosave(engine: engineM, immediate: true)
        await coordM.drainAutosaveForTesting()
        #expect(try env.db.loadPending() == nil)
        await #expect(throws: AppError.self) {
            try await coordM.saveProgress(engine: engineM)
        }
        await #expect(throws: AppError.self) {
            _ = try await coordM.finalize(engine: engineM)
        }
        #expect(portM.finalizeCallCount == finalizeCountBefore)
        try await coordM.discardSession()
        #expect(coordM.activeEngine == nil)

        // Case D: receipt query failure blocks & recovers cleanly via recheckPendingFinalizeReceipt
        let portR = StubFinalizationPort(base: env.db)
        let coordR = env.makeCoordinator(finalization: portR)
        let engineR = try await coordR.startNewNormalSession()
        while engineR.tick.globalTickIndex < engineR.tick.maxTick {
            engineR.holdOrObserve(panel: .upper)
        }
        var committedR: (id: Int64, totalCapital: Double)?
        portR.finalizeHandler = { rec, ops, drawings, key in
            committedR = try env.db.finalizeSession(record: rec, ops: ops, drawings: drawings, sessionKey: key)
            throw AppError.persistence(.ioError("commit-then-hang"))
        }
        portR.reconcileHandler = { _, _, _, _ in
            throw AppError.persistence(.ioError("receipt-read-timeout"))
        }
        await #expect(throws: AppError.self) {
            _ = try await coordR.finalize(engine: engineR)
        }
        if case .readFailure = coordR.finalizeReconciliationOutcome {} else {
            Issue.record("expected .readFailure")
        }
        #expect(coordR.isFinalizeBlockedPendingReconciliation == true)
        #expect(coordR.terminating == true)
        #expect(coordR.hasFrozenSettlementRequest == true)

        // Recheck succeeds once receipt DB read recovers
        portR.reconcileHandler = { rec, ops, drawings, key in
            try env.db.reconcileFinalizationReceipt(record: rec, ops: ops, drawings: drawings, sessionKey: key)
        }
        let recheckedId = try #require(try await coordR.recheckPendingFinalizeReceipt())
        #expect(recheckedId == committedR?.id)
        #expect(coordR.isFinalizeBlockedPendingReconciliation == false)
        await coordR.endSession()
    }

    // MARK: - 7. Review Mode Upfront Op/Bounds & Exact V1 vs Legacy Verification

    @Test("GRDB: review mode validates all ops upfront against startTick...finalTick and enforces exact v1 closing/fees vs historical tolerance")
    func reviewMode_upfrontOpBoundsAndExactV1VsHistorical() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 12.0, 11.0, 12.5, 13.0, 12.0]
        _ = try env.installTrainingSet(id: 1, filename: "v3_rev.sqlite", schemaVersion: 3, closes: closes, startTick: 2)
        let coord = env.makeCoordinator()
        // Finalize authentic v1 session, then tamper SQLite trade_operations to out-of-bounds global_tick = 1 (< startTick 2)
        let tamperEngine = try await coord.startNewNormalSession()
        guard case .success = tamperEngine.buy(panel: .upper, shares: 100) else {
            Issue.record("tamperEngine buy failed")
            return
        }
        while tamperEngine.tick.globalTickIndex < tamperEngine.tick.maxTick {
            tamperEngine.holdOrObserve(panel: .upper)
        }
        let badId = try #require(try await coord.finalize(engine: tamperEngine))
        await coord.endSession()

        try await env.db.dbQueue.write { raw in
            try raw.execute(
                sql: "UPDATE trade_operations SET global_tick = 1 WHERE record_id = ? AND direction = 'buy'",
                arguments: [badId]
            )
        }

        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.review(recordId: badId)
        }

        // Valid v1 session opens at startTick=2 and verifies exact ledger without error
        let validEngine = try await coord.startNewNormalSession()
        guard case .success = validEngine.buy(panel: .upper, shares: 500) else {
            Issue.record("buy failed")
            return
        }
        while validEngine.tick.globalTickIndex < validEngine.tick.maxTick {
            validEngine.holdOrObserve(panel: .upper)
        }
        let validId = try #require(try await coord.finalize(engine: validEngine))
        await coord.endSession()

        let revEngine = try await coord.review(recordId: validId)
        #expect(revEngine.ledgerMode == .v3Versioned)
        #expect(revEngine.tick.globalTickIndex == 2)
        await coord.endSession()
    }
}
