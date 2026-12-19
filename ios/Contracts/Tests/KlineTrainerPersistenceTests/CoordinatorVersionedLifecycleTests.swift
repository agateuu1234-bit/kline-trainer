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
        func clearPending(ifSessionKey sessionKey: String) throws -> Bool {
            try base.clearPending(ifSessionKey: sessionKey)
        }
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

    // MARK: - 5. Pre-PR R1 RED/GREEN Behavior Regressions (Findings 1, 2, 4)

    private final class TamperingReadbackPendingRepo: PendingTrainingRepository, @unchecked Sendable {
        let base: any PendingTrainingRepository
        var onLoad: ((PendingTraining?) throws -> PendingTraining?)?

        init(base: any PendingTrainingRepository) { self.base = base }
        func savePending(_ p: PendingTraining) throws { try base.savePending(p) }
        func loadPending() throws -> PendingTraining? {
            let loaded = try base.loadPending()
            if let onLoad { return try onLoad(loaded) }
            return loaded
        }
        func clearPending() throws { try base.clearPending() }
        func clearPending(ifSessionKey sessionKey: String) throws -> Bool {
            try base.clearPending(ifSessionKey: sessionKey)
        }
        func clearPending(ifCASToken token: PendingSlotCASToken) throws -> Bool {
            try base.clearPending(ifCASToken: token)
        }
    }

    private final class TamperingReadbackReplayRepo: PendingReplayRepository, @unchecked Sendable {
        let base: any PendingReplayRepository
        var onLoadReplay: ((PendingReplay?) throws -> PendingReplay?)?
        var onLoadSlotInfo: ((ReplaySlotInfo?) throws -> ReplaySlotInfo?)?

        init(base: any PendingReplayRepository) { self.base = base }
        func saveReplay(_ p: PendingReplay) throws { try base.saveReplay(p) }
        func loadReplay() throws -> PendingReplay? {
            let loaded = try base.loadReplay()
            if let onLoadReplay { return try onLoadReplay(loaded) }
            return loaded
        }
        func loadReplaySlotInfo() throws -> ReplaySlotInfo? {
            let info = try base.loadReplaySlotInfo()
            if let onLoadSlotInfo { return try onLoadSlotInfo(info) }
            return info
        }
        func clearReplay() throws { try base.clearReplay() }
        func clearReplay(ifRecordId id: Int64) throws { try base.clearReplay(ifRecordId: id) }
        func clearReplay(ifReplaySessionKey key: String) throws -> Bool {
            try base.clearReplay(ifReplaySessionKey: key)
        }
        func clearReplay(ifCASToken token: PendingSlotCASToken) throws -> Bool {
            try base.clearReplay(ifCASToken: token)
        }
    }

    @Test("R1 Finding 1 (GRDB + InMemory parity): Normal discard owns by sessionKey (A->B preserves B+sidecar, matched clears A+sidecar, unowned/nil v2 safe, error keeps autosave)")
    func finding1_normalDiscardConditionalSessionKeyOwnership() async throws {
        // Part A: Real GRDB — A->B replacement preserves B and B's sidecar
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.2, 10.5, 10.8, 11.0, 11.2, 11.5, 11.8]
        _ = try env.installTrainingSet(id: 1, filename: "f1_norm.sqlite", schemaVersion: 3, closes: closes, startTick: 2)

        let coordA = env.makeCoordinator()
        let engineA = try await coordA.startNewNormalSession()
        let keyA = try #require(coordA.activeSessionKey)
        guard case .success = engineA.buy(panel: .upper, shares: 300) else {
            Issue.record("engineA buy failed"); return
        }
        try await coordA.saveProgress(engine: engineA)
        let savedA = try #require(try env.db.loadPending())
        #expect(savedA.sessionKey == keyA)

        // Overwrite DB checkpoint with foreign session B and distinct periodPaneState sidecar
        let paneB = SessionPeriodPaneState(
            periodOrder: [.weekly, .daily],
            paneMode: .single(.lower),
            activePanel: .lower,
            singlePaneReturnSide: .upper
        )
        let foreignB = PendingTraining(
            trainingSetFilename: savedA.trainingSetFilename,
            trainingSetSchemaVersion: 3,
            globalTickIndex: savedA.globalTickIndex,
            upperPeriod: .weekly,
            lowerPeriod: .daily,
            positionData: savedA.positionData,
            cashBalance: savedA.cashBalance,
            feeSnapshot: savedA.feeSnapshot,
            tradeOperations: savedA.tradeOperations,
            lossy: savedA.lossy,
            startedAt: savedA.startedAt,
            accumulatedCapital: savedA.accumulatedCapital,
            drawdown: savedA.drawdown,
            sessionKey: "sk-replacement-B",
            drawingDefaultStyle: savedA.drawingDefaultStyle,
            periodPaneState: paneB,
            writerVersion: 1
        ).withEpoch(id: savedA.epochId, revision: savedA.epochRevision)
        try env.db.savePending(foreignB)

        // Live A discarding must NOT delete foreign B or B's sidecar!
        try await coordA.discardSession()
        #expect(coordA.activeEngine == nil)
        #expect(coordA.activeSessionKey == nil)
        let survivingB = try #require(try env.db.loadPending())
        #expect(survivingB.sessionKey == "sk-replacement-B")
        #expect(survivingB.periodPaneState == paneB)
        let survivingSidecar = try await env.db.dbQueue.read { raw in
            try PendingPeriodStateSidecar.loadTrainingState(raw, sessionKey: "sk-replacement-B")
        }
        #expect(survivingSidecar == paneB)

        // Live unowned C (never saved while B holds DB) discarding also preserves B+sidecar
        let coordC = env.makeCoordinator()
        _ = try await coordC.startNewNormalSession()
        try await coordC.discardSession()
        #expect(coordC.activeEngine == nil)
        #expect(try env.db.loadPending()?.sessionKey == "sk-replacement-B")
        let sidecarStillPresent = try await env.db.dbQueue.read { raw in
            try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM settings WHERE key = ?", arguments: ["pending_training_period_state"])
        }
        #expect(sidecarStillPresent == 1)

        // Part B: Matched resume of B + discard clears B and B's sidecar atomically
        let coordB = env.makeCoordinator()
        _ = try await coordB.resumePending()
        #expect(coordB.activeSessionKey == "sk-replacement-B")
        try await coordB.discardSession()
        #expect(try env.db.loadPending() == nil)
        let sidecarCountAfterMatched = try await env.db.dbQueue.read { raw in
            try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM settings WHERE key = ?", arguments: ["pending_training_period_state"])
        }
        #expect(sidecarCountAfterMatched == 0)

        // Part C: Migrated/v2 writer_version=NULL row owned by live A clears atomically; nil-owner row in DB is untouched by foreign A
        let envV2 = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { envV2.cleanup() }
        _ = try envV2.installTrainingSet(id: 2, filename: "f1_v2.sqlite", schemaVersion: 2, closes: closes, startTick: 1)
        let coordV2 = envV2.makeCoordinator()
        let v2Engine = try await coordV2.startNewNormalSession()
        #expect(v2Engine.ledgerMode == .v2Legacy)
        try await coordV2.saveProgress(engine: v2Engine)
        try await coordV2.discardSession()
        #expect(try envV2.db.loadPending() == nil)

        // Insert v2 row with NULL session_key directly in SQLite (corrupt/unowned) -> live A discarding leaves row untouched
        let coordFresh = env.makeCoordinator()
        let freshE = try await coordFresh.startNewNormalSession()
        try await coordFresh.saveProgress(engine: freshE)
        try await env.db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET writer_version = NULL, training_set_schema_version = 2, session_key = NULL WHERE id = 1")
        }
        try await coordFresh.discardSession()
        let nullOwnerCount = try await env.db.dbQueue.read { raw in
            try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM pending_training WHERE id = 1 AND session_key IS NULL")
        }
        #expect(nullOwnerCount == 1)
        try env.db.clearPending()

        // Part D: InMemoryPendingTrainingRepository parity (A->B preserve + error keeps autosave recovery)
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
            id: 91, filename: "f1_mem.sqlite", localURL: URL(fileURLWithPath: "/tmp/f1_mem.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )
        memCache._seedForTesting([memFile])
        let memFactory = PreviewTrainingSetDBFactory(
            meta: meta, candles: Self.makePeriodCandles(schemaVersion: 3, closes: closes), schemaVersion: 3
        )
        let settingsDAO = InMemorySettingsDAO()
        var memSettings = AppSettings.default
        memSettings.totalCapital = 100_000.0
        try settingsDAO.saveSettings(memSettings)
        let memCoordA = TrainingSessionCoordinator(
            dbFactory: memFactory, recordRepo: memRecs, pendingRepo: memPending,
            pendingReplayRepo: memReplay, reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: memPort, settingsDAO: settingsDAO, cache: memCache,
            settings: SettingsStore(settingsDAO: settingsDAO)
        )
        let memEngineA = try await memCoordA.startNewNormalSession()
        let memKeyA = try #require(memCoordA.activeSessionKey)
        try await memCoordA.saveProgress(engine: memEngineA)
        let memSavedA = try #require(try memPending.loadPending())
        let memB = PendingTraining(
            trainingSetFilename: memSavedA.trainingSetFilename, trainingSetSchemaVersion: 3,
            globalTickIndex: memSavedA.globalTickIndex, upperPeriod: .daily, lowerPeriod: .m1,
            positionData: memSavedA.positionData, cashBalance: memSavedA.cashBalance,
            feeSnapshot: memSavedA.feeSnapshot, tradeOperations: memSavedA.tradeOperations,
            lossy: memSavedA.lossy, startedAt: memSavedA.startedAt,
            accumulatedCapital: memSavedA.accumulatedCapital, drawdown: memSavedA.drawdown,
            sessionKey: "mem-B", drawingDefaultStyle: memSavedA.drawingDefaultStyle,
            periodPaneState: paneB, writerVersion: 1
        ).withEpoch(id: memSavedA.epochId, revision: memSavedA.epochRevision)
        try memPending.savePending(memB)

        // Failure on clear throws and restores autosaves so subsequent save still works
        memPending.failNextClearPending = AppError.persistence(.ioError("clear_io_fail"))
        await #expect(throws: AppError.persistence(.ioError("clear_io_fail"))) {
            try await memCoordA.discardSession()
        }
        #expect(memCoordA.activeSessionKey == memKeyA)
        #expect(memCoordA.activeEngine === memEngineA)
        // Normal discard succeeds cleanly without wiping memB!
        try await memCoordA.discardSession()
        #expect(try memPending.loadPending()?.sessionKey == "mem-B")
        #expect(memB.sessionKey == "mem-B")
    }

    @Test("R1 Finding 2a: Normal & Replay 3-phase save readback compares complete semantic candidate (cash, ops, position, drawdown, capital, fees, drawings, style) without false saved exit")
    func finding2a_completeThreePhaseReadbackParity() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 12.0, 9.0, 11.0, 11.5, 11.5]
        _ = try env.installTrainingSet(id: 1, filename: "f2a.sqlite", schemaVersion: 3, closes: closes, startTick: 2)

        let tamperPending = TamperingReadbackPendingRepo(base: env.db)
        let coord = env.makeCoordinator(pendingRepo: tamperPending)
        let engine = try await coord.startNewNormalSession()
        guard case .success = engine.buy(panel: .upper, shares: 400) else {
            Issue.record("buy failed"); return
        }
        engine.holdOrObserve(panel: .upper) // price 12
        engine.holdOrObserve(panel: .upper) // price 9 (creates non-zero drawdown)
        #expect(engine.appendDrawing(Self.makeDrawing(11.1)))
        var nonDefaultStyle = DrawingDefaultStyle()
        nonDefaultStyle.thickness = 4
        nonDefaultStyle.colorToken = .cyan
        engine.drawingSession.setDefaultStyle(nonDefaultStyle)

        // Valid baseline roundtrip passes cleanly
        try await coord.saveProgress(engine: engine)
        let lifecycle = TrainingSessionLifecycle(engine: engine, coordinator: coord)
        let emptyLossy = try LossyDrawingArray(drawings: [])

        let normMutations: [(String, (PendingTraining) -> PendingTraining)] = [
            ("cash", { p in
                PendingTraining(
                    trainingSetFilename: p.trainingSetFilename, trainingSetSchemaVersion: p.trainingSetSchemaVersion,
                    globalTickIndex: p.globalTickIndex, upperPeriod: p.upperPeriod, lowerPeriod: p.lowerPeriod,
                    positionData: p.positionData, cashBalance: p.cashBalance - 1.0,
                    feeSnapshot: p.feeSnapshot, tradeOperations: p.tradeOperations,
                    lossy: p.lossy, startedAt: p.startedAt,
                    accumulatedCapital: p.accumulatedCapital, drawdown: p.drawdown, sessionKey: p.sessionKey,
                    drawingDefaultStyle: p.drawingDefaultStyle, periodPaneState: p.periodPaneState,
                    writerVersion: p.writerVersion
                ).withEpoch(id: p.epochId, revision: p.epochRevision)
            }),
            ("ops", { p in
                PendingTraining(
                    trainingSetFilename: p.trainingSetFilename, trainingSetSchemaVersion: p.trainingSetSchemaVersion,
                    globalTickIndex: p.globalTickIndex, upperPeriod: p.upperPeriod, lowerPeriod: p.lowerPeriod,
                    positionData: p.positionData, cashBalance: p.cashBalance,
                    feeSnapshot: p.feeSnapshot, tradeOperations: [],
                    lossy: p.lossy, startedAt: p.startedAt,
                    accumulatedCapital: p.accumulatedCapital, drawdown: p.drawdown, sessionKey: p.sessionKey,
                    drawingDefaultStyle: p.drawingDefaultStyle, periodPaneState: p.periodPaneState,
                    writerVersion: p.writerVersion
                ).withEpoch(id: p.epochId, revision: p.epochRevision)
            }),
            ("position", { p in
                let badPos = (try? JSONEncoder().encode(PositionManager())) ?? Data()
                return PendingTraining(
                    trainingSetFilename: p.trainingSetFilename, trainingSetSchemaVersion: p.trainingSetSchemaVersion,
                    globalTickIndex: p.globalTickIndex, upperPeriod: p.upperPeriod, lowerPeriod: p.lowerPeriod,
                    positionData: badPos, cashBalance: p.cashBalance,
                    feeSnapshot: p.feeSnapshot, tradeOperations: p.tradeOperations,
                    lossy: p.lossy, startedAt: p.startedAt,
                    accumulatedCapital: p.accumulatedCapital, drawdown: p.drawdown, sessionKey: p.sessionKey,
                    drawingDefaultStyle: p.drawingDefaultStyle, periodPaneState: p.periodPaneState,
                    writerVersion: p.writerVersion
                ).withEpoch(id: p.epochId, revision: p.epochRevision)
            }),
            ("drawdown", { p in
                PendingTraining(
                    trainingSetFilename: p.trainingSetFilename, trainingSetSchemaVersion: p.trainingSetSchemaVersion,
                    globalTickIndex: p.globalTickIndex, upperPeriod: p.upperPeriod, lowerPeriod: p.lowerPeriod,
                    positionData: p.positionData, cashBalance: p.cashBalance,
                    feeSnapshot: p.feeSnapshot, tradeOperations: p.tradeOperations,
                    lossy: p.lossy, startedAt: p.startedAt,
                    accumulatedCapital: p.accumulatedCapital,
                    drawdown: DrawdownAccumulator(peakCapital: p.drawdown.peakCapital, maxDrawdown: 0),
                    sessionKey: p.sessionKey, drawingDefaultStyle: p.drawingDefaultStyle,
                    periodPaneState: p.periodPaneState, writerVersion: p.writerVersion
                ).withEpoch(id: p.epochId, revision: p.epochRevision)
            }),
            ("drawings", { p in
                PendingTraining(
                    trainingSetFilename: p.trainingSetFilename, trainingSetSchemaVersion: p.trainingSetSchemaVersion,
                    globalTickIndex: p.globalTickIndex, upperPeriod: p.upperPeriod, lowerPeriod: p.lowerPeriod,
                    positionData: p.positionData, cashBalance: p.cashBalance,
                    feeSnapshot: p.feeSnapshot, tradeOperations: p.tradeOperations,
                    lossy: emptyLossy, startedAt: p.startedAt,
                    accumulatedCapital: p.accumulatedCapital, drawdown: p.drawdown, sessionKey: p.sessionKey,
                    drawingDefaultStyle: p.drawingDefaultStyle, periodPaneState: p.periodPaneState,
                    writerVersion: p.writerVersion
                ).withEpoch(id: p.epochId, revision: p.epochRevision)
            }),
            ("style", { p in
                PendingTraining(
                    trainingSetFilename: p.trainingSetFilename, trainingSetSchemaVersion: p.trainingSetSchemaVersion,
                    globalTickIndex: p.globalTickIndex, upperPeriod: p.upperPeriod, lowerPeriod: p.lowerPeriod,
                    positionData: p.positionData, cashBalance: p.cashBalance,
                    feeSnapshot: p.feeSnapshot, tradeOperations: p.tradeOperations,
                    lossy: p.lossy, startedAt: p.startedAt,
                    accumulatedCapital: p.accumulatedCapital, drawdown: p.drawdown, sessionKey: p.sessionKey,
                    drawingDefaultStyle: nil, periodPaneState: p.periodPaneState,
                    writerVersion: p.writerVersion
                ).withEpoch(id: p.epochId, revision: p.epochRevision)
            })
        ]

        for (label, mutate) in normMutations {
            tamperPending.onLoad = { loaded in loaded.map(mutate) }
            await #expect(throws: AppError.persistence(.dbCorrupted), "\(label) readback mismatch must throw dbCorrupted") {
                try await coord.saveProgress(engine: engine)
            }
            #expect(coord.activeEngine === engine, "\(label) save failure must keep live session")
            if label != "drawings" && label != "style" {
                let outcome = await lifecycle.exitPreservingProgress()
                if case .savedCurrentState = outcome {
                    Issue.record("\(label) readback mismatch MUST NOT report .savedCurrentState")
                }
                #expect(outcome == .cannotPreserve(reason: .unreadable))
                #expect(coord.activeEngine === engine, "\(label) failure must keep live session")
            }
        }
        // Dropped readback (DB returns nil) also blocks exitPreservingProgress & keeps live session
        tamperPending.onLoad = { _ in nil }
        #expect(await lifecycle.exitPreservingProgress() == .cannotPreserve(reason: .none))
        #expect(coord.activeEngine === engine)
        tamperPending.onLoad = nil

        // Replay 3-phase readback parity
        while engine.tick.globalTickIndex < engine.tick.maxTick {
            engine.holdOrObserve(panel: .upper)
        }
        let recId = try #require(try await coord.finalize(engine: engine))
        await coord.endSession()

        let tamperReplay = TamperingReadbackReplayRepo(base: env.db)
        let rCoord = env.makeCoordinator(pendingReplayRepo: tamperReplay)
        let rEngine = try await rCoord.replay(recordId: recId)
        guard case .success = rEngine.buy(panel: .upper, shares: 300) else {
            Issue.record("replay buy failed"); return
        }
        rEngine.holdOrObserve(panel: .upper)
        rEngine.holdOrObserve(panel: .upper)
        #expect(rEngine.appendDrawing(Self.makeDrawing(10.9)))
        rEngine.drawingSession.setDefaultStyle(nonDefaultStyle)
        try await rCoord.saveProgress(engine: rEngine)

        let replayMutations: [(String, (PendingReplay) -> PendingReplay)] = [
            ("replay cash", { r in
                PendingReplay(
                    recordId: r.recordId, trainingSetFilename: r.trainingSetFilename, trainingSetSchemaVersion: r.trainingSetSchemaVersion,
                    globalTickIndex: r.globalTickIndex, upperPeriod: r.upperPeriod, lowerPeriod: r.lowerPeriod,
                    positionData: r.positionData, cashBalance: r.cashBalance - 1.0,
                    feeSnapshot: r.feeSnapshot, tradeOperations: r.tradeOperations, lossy: r.lossy,
                    startedAt: r.startedAt, accumulatedCapital: r.accumulatedCapital, drawdown: r.drawdown,
                    drawingDefaultStyle: r.drawingDefaultStyle, periodPaneState: r.periodPaneState,
                    writerVersion: r.writerVersion, replaySessionKey: r.replaySessionKey
                )
            }),
            ("replay ops", { r in
                PendingReplay(
                    recordId: r.recordId, trainingSetFilename: r.trainingSetFilename, trainingSetSchemaVersion: r.trainingSetSchemaVersion,
                    globalTickIndex: r.globalTickIndex, upperPeriod: r.upperPeriod, lowerPeriod: r.lowerPeriod,
                    positionData: r.positionData, cashBalance: r.cashBalance,
                    feeSnapshot: r.feeSnapshot, tradeOperations: [], lossy: r.lossy,
                    startedAt: r.startedAt, accumulatedCapital: r.accumulatedCapital, drawdown: r.drawdown,
                    drawingDefaultStyle: r.drawingDefaultStyle, periodPaneState: r.periodPaneState,
                    writerVersion: r.writerVersion, replaySessionKey: r.replaySessionKey
                )
            }),
            ("replay position", { r in
                let badPos = (try? JSONEncoder().encode(PositionManager())) ?? Data()
                return PendingReplay(
                    recordId: r.recordId, trainingSetFilename: r.trainingSetFilename, trainingSetSchemaVersion: r.trainingSetSchemaVersion,
                    globalTickIndex: r.globalTickIndex, upperPeriod: r.upperPeriod, lowerPeriod: r.lowerPeriod,
                    positionData: badPos, cashBalance: r.cashBalance,
                    feeSnapshot: r.feeSnapshot, tradeOperations: r.tradeOperations, lossy: r.lossy,
                    startedAt: r.startedAt, accumulatedCapital: r.accumulatedCapital, drawdown: r.drawdown,
                    drawingDefaultStyle: r.drawingDefaultStyle, periodPaneState: r.periodPaneState,
                    writerVersion: r.writerVersion, replaySessionKey: r.replaySessionKey
                )
            }),
            ("replay drawdown", { r in
                PendingReplay(
                    recordId: r.recordId, trainingSetFilename: r.trainingSetFilename, trainingSetSchemaVersion: r.trainingSetSchemaVersion,
                    globalTickIndex: r.globalTickIndex, upperPeriod: r.upperPeriod, lowerPeriod: r.lowerPeriod,
                    positionData: r.positionData, cashBalance: r.cashBalance,
                    feeSnapshot: r.feeSnapshot, tradeOperations: r.tradeOperations, lossy: r.lossy,
                    startedAt: r.startedAt, accumulatedCapital: r.accumulatedCapital,
                    drawdown: DrawdownAccumulator(peakCapital: r.drawdown.peakCapital, maxDrawdown: 0),
                    drawingDefaultStyle: r.drawingDefaultStyle, periodPaneState: r.periodPaneState,
                    writerVersion: r.writerVersion, replaySessionKey: r.replaySessionKey
                )
            }),
            ("replay drawings", { r in
                PendingReplay(
                    recordId: r.recordId, trainingSetFilename: r.trainingSetFilename, trainingSetSchemaVersion: r.trainingSetSchemaVersion,
                    globalTickIndex: r.globalTickIndex, upperPeriod: r.upperPeriod, lowerPeriod: r.lowerPeriod,
                    positionData: r.positionData, cashBalance: r.cashBalance,
                    feeSnapshot: r.feeSnapshot, tradeOperations: r.tradeOperations, lossy: emptyLossy,
                    startedAt: r.startedAt, accumulatedCapital: r.accumulatedCapital, drawdown: r.drawdown,
                    drawingDefaultStyle: r.drawingDefaultStyle, periodPaneState: r.periodPaneState,
                    writerVersion: r.writerVersion, replaySessionKey: r.replaySessionKey
                )
            }),
            ("replay style", { r in
                PendingReplay(
                    recordId: r.recordId, trainingSetFilename: r.trainingSetFilename, trainingSetSchemaVersion: r.trainingSetSchemaVersion,
                    globalTickIndex: r.globalTickIndex, upperPeriod: r.upperPeriod, lowerPeriod: r.lowerPeriod,
                    positionData: r.positionData, cashBalance: r.cashBalance,
                    feeSnapshot: r.feeSnapshot, tradeOperations: r.tradeOperations, lossy: r.lossy,
                    startedAt: r.startedAt, accumulatedCapital: r.accumulatedCapital, drawdown: r.drawdown,
                    drawingDefaultStyle: nil, periodPaneState: r.periodPaneState,
                    writerVersion: r.writerVersion, replaySessionKey: r.replaySessionKey
                )
            })
        ]
        for (label, mutate) in replayMutations {
            tamperReplay.onLoadReplay = { loaded in loaded.map(mutate) }
            await #expect(throws: AppError.persistence(.dbCorrupted), "\(label) readback mismatch must throw dbCorrupted") {
                try await rCoord.saveProgress(engine: rEngine)
            }
            #expect(rCoord.activeEngine === rEngine)
        }
        tamperReplay.onLoadReplay = nil
        tamperReplay.onLoadSlotInfo = { info in
            info.map {
                ReplaySlotInfo(
                    recordId: $0.recordId, trainingSetFilename: "wrong.sqlite",
                    trainingSetSchemaVersion: $0.trainingSetSchemaVersion,
                    writerVersion: $0.writerVersion, startedAt: $0.startedAt,
                    replaySessionKey: $0.replaySessionKey
                )
            }
        }
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            try await rCoord.saveProgress(engine: rEngine)
        }
        tamperReplay.onLoadSlotInfo = nil
    }

    @Test("R1 Finding 2b (GRDB): mutated v1 pending_training & pending_replay status/preflight/probe agree with resume (.unreadable/.corrupt/.cannotPreserve, zero auto-delete)")
    func finding2b_mutatedV1CheckpointStatusAndReplayParity() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 12.0, 9.0, 11.0, 11.5, 11.5]
        _ = try env.installTrainingSet(id: 1, filename: "f2b_v1.sqlite", schemaVersion: 3, closes: closes, startTick: 2)

        // Save valid v1 checkpoint A with drawdown + sidecar
        let coordA = env.makeCoordinator()
        let engA = try await coordA.startNewNormalSession()
        guard case .success = engA.buy(panel: .upper, shares: 500) else {
            Issue.record("engA buy failed"); return
        }
        engA.holdOrObserve(panel: .upper)
        engA.holdOrObserve(panel: .upper)
        try await coordA.saveProgress(engine: engA)
        let savedA = try #require(try env.db.loadPending())
        await coordA.endSession()

        // Resume A into coordResumed so activeSessionKey == savedA.sessionKey (evaluating backup status of current session)
        let coordB = env.makeCoordinator()
        let engB = try #require(try await coordB.resumePending())
        // Control: untampered A is usable / resumable
        #expect(coordB.pendingCheckpointStatus(for: engB) == .usable)
        #expect(coordB.probePendingTrainingForHome() == .resumable)

        let mutations: [(String, String, [DatabaseValue], Bool)] = [
            ("cash_balance", "UPDATE pending_training SET cash_balance = cash_balance + 10.0 WHERE id = 1", [], true),
            ("drawdown", "UPDATE pending_training SET drawdown = ? WHERE id = 1", [(String(data: try JSONEncoder().encode(DrawdownAccumulator(peakCapital: 100_000.0, maxDrawdown: 0.0)), encoding: .utf8)!).databaseValue], true),
            ("position_data", "UPDATE pending_training SET position_data = ? WHERE id = 1", [(try JSONEncoder().encode(PositionManager())).base64EncodedString().databaseValue], true),
            ("fee_snapshot", "UPDATE pending_training SET fee_snapshot = ? WHERE id = 1", [(String(data: try JSONEncoder().encode(FeeSnapshot(commissionRate: 0.002, minCommissionEnabled: false)), encoding: .utf8)!).databaseValue], true),
            ("accumulated_capital", "UPDATE pending_training SET accumulated_capital = accumulated_capital + 50.0 WHERE id = 1", [], false),
            ("epoch_revision", "UPDATE pending_training SET epoch_revision = 99 WHERE id = 1", [], false)
        ]

        for (label, sql, args, expectDBCorrupted) in mutations {
            // Reset clean valid slot A each iteration
            try env.db.savePending(savedA)
            try await env.db.dbQueue.write { raw in
                try raw.execute(sql: sql, arguments: StatementArguments(args))
            }

            let status = coordB.pendingCheckpointStatus(for: engB)
            #expect(status == .unreadable, "\(label): status MUST be .unreadable (got \(status))")
            if case .corrupt = coordB.probePendingTrainingForHome() {
                // expected
            } else {
                Issue.record("\(label): probePendingTrainingForHome MUST be .corrupt")
            }
            if expectDBCorrupted {
                await #expect(throws: AppError.persistence(.dbCorrupted), "\(label): resumePending MUST reject") {
                    _ = try await coordB.resumePending()
                }
            } else {
                await #expect(throws: AppError.self, "\(label): resumePending MUST reject epoch mismatch") {
                    _ = try await coordB.resumePending()
                }
            }
            // Sidecar + row MUST be preserved (no auto-destructive cleanup!)
            let rowAndSidecar = try await env.db.dbQueue.read { raw in
                let rowCount = try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM pending_training WHERE id = 1") ?? 0
                let sidecarCount = try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM settings WHERE key = ?", arguments: ["pending_training_period_state"]) ?? 0
                return (rowCount, sidecarCount)
            }
            #expect(rowAndSidecar == (1, 1), "\(label): row and sidecar must be preserved without auto-cleanup")
        }

        // Also verify exitPreservingProgress when save fails and DB holds mutated v1 row -> .cannotPreserve(.unreadable)
        try env.db.savePending(savedA)
        final class FailSaveLoadGRDBRepo: PendingTrainingRepository, @unchecked Sendable {
            let db: DefaultAppDB
            var allowSave = true
            init(_ db: DefaultAppDB) { self.db = db }
            func savePending(_ p: PendingTraining) throws {
                guard allowSave else { throw AppError.persistence(.ioError("disk_full")) }
                try db.savePending(p)
            }
            func loadPending() throws -> PendingTraining? { try db.loadPending() }
            func clearPending() throws { try db.clearPending() }
            func clearPending(ifSessionKey sessionKey: String) throws -> Bool { try db.clearPending(ifSessionKey: sessionKey) }
            func clearPending(ifCASToken t: PendingSlotCASToken) throws -> Bool { try db.clearPending(ifCASToken: t) }
        }
        let failRepo = FailSaveLoadGRDBRepo(env.db)
        let coordExit = env.makeCoordinator(pendingRepo: failRepo)
        let engExit = try #require(try await coordExit.resumePending())
        failRepo.allowSave = false
        try await env.db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE pending_training SET cash_balance = cash_balance + 10.0 WHERE id = 1")
        }
        let outcome = await TrainingSessionLifecycle(engine: engExit, coordinator: coordExit).exitPreservingProgress()
        #expect(outcome == .cannotPreserve(reason: .unreadable))
        await coordExit.endSession()
        await coordB.endSession()

        // Replay v1 mutated pending_replay parity: settle authentic v1 record, save replay with sidecar, then tamper SQLite
        let settleCoord = env.makeCoordinator()
        let sEng = try await settleCoord.startNewNormalSession()
        guard case .success = sEng.buy(panel: .upper, shares: 500) else {
            Issue.record("sEng buy failed"); return
        }
        while sEng.tick.globalTickIndex < sEng.tick.maxTick {
            sEng.holdOrObserve(panel: .upper)
        }
        let srcId = try #require(try await settleCoord.finalize(engine: sEng))
        await settleCoord.endSession()

        let repCoord = env.makeCoordinator()
        let repEng = try await repCoord.replay(recordId: srcId)
        guard case .success = repEng.buy(panel: .upper, shares: 400) else {
            Issue.record("repEng buy failed"); return
        }
        repEng.holdOrObserve(panel: .upper)
        repEng.holdOrObserve(panel: .upper)
        try await repCoord.saveProgress(engine: repEng)
        let savedReplay = try #require(try env.db.loadReplay())
        await repCoord.endSession()

        #expect(repCoord.hasResumableReplay(recordId: srcId) == true)

        let replayMutations: [(String, String, [DatabaseValue])] = [
            ("replay cash_balance", "UPDATE pending_replay SET cash_balance = cash_balance + 10.0 WHERE id = 1", []),
            ("replay drawdown", "UPDATE pending_replay SET drawdown = ? WHERE id = 1", [(String(data: try JSONEncoder().encode(DrawdownAccumulator(peakCapital: 100_000.0, maxDrawdown: 0.0)), encoding: .utf8)!).databaseValue]),
            ("replay position_data", "UPDATE pending_replay SET position_data = ? WHERE id = 1", [(try JSONEncoder().encode(PositionManager())).base64EncodedString().databaseValue]),
            ("replay writer_version nil on v1", "UPDATE pending_replay SET writer_version = NULL WHERE id = 1", [])
        ]
        for (label, sql, args) in replayMutations {
            try env.db.saveReplay(savedReplay)
            try await env.db.dbQueue.write { raw in
                try raw.execute(sql: sql, arguments: StatementArguments(args))
            }
            #expect(repCoord.hasResumableReplay(recordId: srcId) == false, "\(label): hasResumableReplay MUST be false")
            if case .corrupt = repCoord.probePendingReplayForHome() {
                // expected
            } else {
                Issue.record("\(label): probePendingReplayForHome MUST be .corrupt")
            }
            await #expect(throws: AppError.persistence(.dbCorrupted), "\(label): resumePendingReplay MUST throw dbCorrupted") {
                _ = try await repCoord.resumePendingReplay(recordId: srcId)
            }
            let counts = try await env.db.dbQueue.read { raw in
                let rows = try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM pending_replay WHERE id = 1") ?? 0
                let sidecar = try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM settings WHERE key = ?", arguments: ["pending_replay_period_state"]) ?? 0
                return (rows, sidecar)
            }
            #expect(counts == (1, 1), "\(label): replay row and sidecar must stay intact")
        }

        // Pre-0014 nil-writer Path C Replay (writer_version=NULL, replay_session_key=NULL, bad drawdown/cash) also agrees with resume
        try env.db.saveReplay(savedReplay)
        try await env.db.dbQueue.write { raw in
            try raw.execute(
                sql: "UPDATE pending_replay SET writer_version = NULL, replay_session_key = NULL, cash_balance = cash_balance + 25.0 WHERE id = 1"
            )
        }
        #expect(repCoord.hasResumableReplay(recordId: srcId) == false)
        if case .corrupt = repCoord.probePendingReplayForHome() {
            // expected
        } else {
            Issue.record("pre-0014 nil-writer Path C replay MUST probe .corrupt")
        }
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await repCoord.resumePendingReplay(recordId: srcId)
        }
        let pathCRowCount = try await env.db.dbQueue.read { raw in
            try Int.fetchOne(raw, sql: "SELECT COUNT(*) FROM pending_replay WHERE id = 1") ?? 0
        }
        #expect(pathCRowCount == 1)

        // Legacy v2 save readback preserves sanitized historical fee + known drawings + nil sidecar
        let envV2 = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { envV2.cleanup() }
        _ = try envV2.installTrainingSet(id: 2, filename: "f2b_v2_norm.sqlite", schemaVersion: 2, closes: closes, startTick: 1)
        let badHistPending = try PendingTraining(
            trainingSetFilename: "f2b_v2_norm.sqlite",
            trainingSetSchemaVersion: 2,
            globalTickIndex: 2,
            upperPeriod: .m3,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000.0,
            feeSnapshot: FeeSnapshot(commissionRate: -0.001, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [Self.makeDrawing(10.4)],
            startedAt: 1_700_000_700,
            accumulatedCapital: 100_000.0,
            drawdown: DrawdownAccumulator(peakCapital: 100_000.0, maxDrawdown: 0),
            sessionKey: "sk-v2-legacy-fee",
            drawingDefaultStyle: nil,
            periodPaneState: nil,
            writerVersion: nil
        ).withEpoch(id: try envV2.db.activeEpoch().id, revision: try envV2.db.activeEpoch().revision)
        try envV2.db.savePending(badHistPending)
        let coordV2 = envV2.makeCoordinator()
        let v2Resumed = try #require(try await coordV2.resumePending())
        #expect(v2Resumed.ledgerMode == .v2Legacy)
        v2Resumed.holdOrObserve(panel: .upper)
        try await coordV2.saveProgress(engine: v2Resumed)
        #expect(coordV2.pendingCheckpointStatus(for: v2Resumed) == .usable)
        await coordV2.endSession()
    }

    @Test("R1 Finding 4 (GRDB): v1 Review enforces flat terminal position, exact buyCount/sellCount, and deterministic maxDrawdown ratio alongside cash/profit/return")
    func finding4_v1ReviewVerifiesFlatPositionCountsAndDrawdown() async throws {
        let env = try GRDBEnv.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        // Price sequence creates genuine drawdown between tick 3 (12.0) and tick 4 (8.0) before flat sell at tick 5 (10.0)
        let closes = [10.0, 10.0, 10.0, 12.0, 8.0, 10.0, 10.0, 10.0]
        _ = try env.installTrainingSet(id: 1, filename: "f4_rev.sqlite", schemaVersion: 3, closes: closes, startTick: 2)
        let coord = env.makeCoordinator()

        func makeSettledRecord(atEndKeepFlat: Bool = true) async throws -> Int64 {
            let eng = try await coord.startNewNormalSession()
            guard case .success = eng.buy(panel: .upper, shares: 500) else {
                Issue.record("buy failed"); throw AppError.internalError(module: "test", detail: "buy")
            }
            eng.holdOrObserve(panel: .upper) // tick 3: 12.0 (peak)
            eng.holdOrObserve(panel: .upper) // tick 4: 8.0 (drawdown!)
            if atEndKeepFlat {
                guard case .success = eng.sell(panel: .upper, shares: 500) else {
                    Issue.record("sell failed"); throw AppError.internalError(module: "test", detail: "sell")
                }
            }
            while eng.tick.globalTickIndex < eng.tick.maxTick {
                eng.holdOrObserve(panel: .upper)
            }
            let recId = try #require(try await coord.finalize(engine: eng))
            await coord.endSession()
            return recId
        }

        // Control: valid multi-trade v1 record with real drawdown opens cleanly
        let validId = try await makeSettledRecord()
        let revOk = try await coord.review(recordId: validId)
        #expect(revOk.ledgerMode == .v3Versioned)
        await coord.endSession()

        // 1) Tampered buy_count (cash/profit/return/drawdown untouched) -> MUST reject!
        try await env.db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE training_records SET buy_count = 2 WHERE id = ?", arguments: [validId])
        }
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.review(recordId: validId)
        }

        // 2) Tampered sell_count -> MUST reject!
        try await env.db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE training_records SET buy_count = 1, sell_count = 0 WHERE id = ?", arguments: [validId])
        }
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.review(recordId: validId)
        }

        // 3) Tampered max_drawdown within valid [-1, 0] range (0.0 instead of real negative drawdown) -> MUST reject!
        try await env.db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE training_records SET buy_count = 1, sell_count = 1, max_drawdown = 0.0 WHERE id = ?", arguments: [validId])
        }
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.review(recordId: validId)
        }

        // 4) Non-flat terminal position (buy 500 without sell, closing_cash & equity-based profit/returnRate matching open state!)
        let openId = try await makeSettledRecord()
        let openingCap = try #require(try await env.db.dbQueue.read { raw in
            try Double.fetchOne(raw, sql: "SELECT total_capital FROM training_records WHERE id = ?", arguments: [openId])
        })
        let buyCost = try #require(try await env.db.dbQueue.read { raw in
            try Double.fetchOne(raw, sql: "SELECT total_cost FROM trade_operations WHERE record_id = ? AND direction = 'buy'", arguments: [openId])
        })
        let openCash = openingCap - buyCost
        let openEquity = openCash + 500.0 * closes.last!
        let openProfit = LedgerNumericBounds.normalizedZero(openEquity - openingCap)
        let openRet = LedgerNumericBounds.normalizedZero(openProfit / openingCap)
        try await env.db.dbQueue.write { raw in
            try raw.execute(sql: "DELETE FROM trade_operations WHERE record_id = ? AND direction = 'sell'", arguments: [openId])
            try raw.execute(
                sql: "UPDATE training_records SET closing_cash = ?, profit = ?, return_rate = ?, buy_count = 1, sell_count = 0 WHERE id = ?",
                arguments: [openCash, openProfit, openRet, openId]
            )
        }
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.review(recordId: openId)
        }

        // Control & tampered max_drawdown via resumePendingReview(recordId:) path
        let resumeCtrlId = try await makeSettledRecord()
        let revOpen = try await coord.review(recordId: resumeCtrlId)
        revOpen.setReviewDrawingsForTesting([Self.makeDrawing(10.5)])
        try coord.persistReviewWorkingIfChanged(engine: revOpen)
        await coord.endSession()

        let resumedRev = try #require(try await coord.resumePendingReview(recordId: resumeCtrlId))
        #expect(resumedRev.ledgerMode == .v3Versioned)
        await coord.endSession()

        try await env.db.dbQueue.write { raw in
            try raw.execute(sql: "UPDATE training_records SET max_drawdown = 0.0 WHERE id = ?", arguments: [resumeCtrlId])
        }
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.resumePendingReview(recordId: resumeCtrlId)
        }
    }

    // MARK: - 6. Pre-PR R1 Residual Regressions (Exact Position Readback & Path A Diagnostic Parity)

    @Test("R1 Finding 2 residual: PositionManager readback requires exact equality (rejects in-range 1e-9 avgCost+invested tamper in Normal & Replay; keeps reordered JSON/GRDB green)")
    func finding2Residual_exactPositionManagerReadbackAndJsonOrdering() async throws {
        // Need 1e14 opening capital and zero commission so buying 100 @ 1e9 yields exact PositionManager(100, 1e9, 1e11).
        let env = try GRDBEnv.make(initialCapital: 1e14)
        defer { env.cleanup() }
        try await env.settings.update {
            $0.commissionRate = 0.0
            $0.minCommissionEnabled = false
        }

        let closes = [1e9, 1e9, 1e9, 1e9, 1e9, 1e9, 1e9, 1e9]
        _ = try env.installTrainingSet(id: 1, filename: "f2res_pos.sqlite", schemaVersion: 3, closes: closes, startTick: 2)

        let tamperPending = TamperingReadbackPendingRepo(base: env.db)
        let coord = env.makeCoordinator(pendingRepo: tamperPending)
        let engine = try await coord.startNewNormalSession()
        guard case .success = engine.buy(panel: .upper, shares: 100) else {
            Issue.record("buy failed"); return
        }
        #expect(engine.position == PositionManager(shares: 100, averageCost: 1e9, totalInvested: 1e11))

        // 1) Control: genuine GRDB Base64 roundtrip passes cleanly
        try await coord.saveProgress(engine: engine)

        // 2) Control: valid JSON with reordered keys decoding to exact same PositionManager passes cleanly
        let reorderedJSON = Data(#"{"totalInvested":100000000000,"shares":100,"averageCost":1000000000}"#.utf8)
        tamperPending.onLoad = { loaded in
            loaded.map { p in
                PendingTraining(
                    trainingSetFilename: p.trainingSetFilename, trainingSetSchemaVersion: p.trainingSetSchemaVersion,
                    globalTickIndex: p.globalTickIndex, upperPeriod: p.upperPeriod, lowerPeriod: p.lowerPeriod,
                    positionData: reorderedJSON, cashBalance: p.cashBalance,
                    feeSnapshot: p.feeSnapshot, tradeOperations: p.tradeOperations, lossy: p.lossy,
                    startedAt: p.startedAt, accumulatedCapital: p.accumulatedCapital,
                    drawdown: p.drawdown, sessionKey: p.sessionKey,
                    drawingDefaultStyle: p.drawingDefaultStyle, periodPaneState: p.periodPaneState,
                    writerVersion: p.writerVersion
                ).withEpoch(id: p.epochId, revision: p.epochRevision)
            }
        }
        try await coord.saveProgress(engine: engine)

        // 3) In-range tampered avgCost + totalInvested within 1e-9 relative tolerance:
        //    exp = (100, 1e9, 1e11); act = (100, 1e9 + 0.5, 1e11 + 50.0) -> invariantsHold==true & diff/exp = 5e-10 <= 1e-9!
        //    Exact readback equality MUST reject in Normal save & exitPreservingProgress must NOT report .savedCurrentState!
        let inRangeTamperedPos = PositionManager(
            shares: 100,
            averageCost: 1_000_000_000.5,
            totalInvested: 100_000_000_050.0
        )
        let inRangeTamperedData = try JSONEncoder().encode(inRangeTamperedPos)
        tamperPending.onLoad = { loaded in
            loaded.map { p in
                PendingTraining(
                    trainingSetFilename: p.trainingSetFilename, trainingSetSchemaVersion: p.trainingSetSchemaVersion,
                    globalTickIndex: p.globalTickIndex, upperPeriod: p.upperPeriod, lowerPeriod: p.lowerPeriod,
                    positionData: inRangeTamperedData, cashBalance: p.cashBalance,
                    feeSnapshot: p.feeSnapshot, tradeOperations: p.tradeOperations, lossy: p.lossy,
                    startedAt: p.startedAt, accumulatedCapital: p.accumulatedCapital,
                    drawdown: p.drawdown, sessionKey: p.sessionKey,
                    drawingDefaultStyle: p.drawingDefaultStyle, periodPaneState: p.periodPaneState,
                    writerVersion: p.writerVersion
                ).withEpoch(id: p.epochId, revision: p.epochRevision)
            }
        }
        await #expect(throws: AppError.persistence(.dbCorrupted), "Normal readback MUST reject in-range tampered avgCost+invested") {
            try await coord.saveProgress(engine: engine)
        }
        #expect(coord.activeEngine === engine)
        // Clear earlier clean disk checkpoint before testing exitPreservingProgress so failure cannot mask behind .keptEarlierCheckpoint
        try env.db.clearPending()
        let normalExit = await TrainingSessionLifecycle(engine: engine, coordinator: coord).exitPreservingProgress()
        #expect(normalExit == .cannotPreserve(reason: .unreadable))
        #expect(coord.activeEngine === engine)
        tamperPending.onLoad = nil

        // Settle Normal record, then verify exact same controls & in-range tamper on Replay save readback
        guard case .success = engine.sell(panel: .upper, shares: 100) else {
            Issue.record("sell failed"); return
        }
        while engine.tick.globalTickIndex < engine.tick.maxTick {
            engine.holdOrObserve(panel: .upper)
        }
        let recId = try #require(try await coord.finalize(engine: engine))
        await coord.endSession()

        let tamperReplay = TamperingReadbackReplayRepo(base: env.db)
        let rCoord = env.makeCoordinator(pendingReplayRepo: tamperReplay)
        let rEngine = try await rCoord.replay(recordId: recId)
        guard case .success = rEngine.buy(panel: .upper, shares: 100) else {
            Issue.record("replay buy failed"); return
        }
        #expect(rEngine.position == PositionManager(shares: 100, averageCost: 1e9, totalInvested: 1e11))

        // Control 1: GRDB Base64 roundtrip passes
        try await rCoord.saveProgress(engine: rEngine)

        // Control 2: reordered JSON keys pass cleanly
        rEngine.holdOrObserve(panel: .upper)
        tamperReplay.onLoadReplay = { loaded in
            loaded.map { r in
                PendingReplay(
                    recordId: r.recordId, trainingSetFilename: r.trainingSetFilename, trainingSetSchemaVersion: r.trainingSetSchemaVersion,
                    globalTickIndex: r.globalTickIndex, upperPeriod: r.upperPeriod, lowerPeriod: r.lowerPeriod,
                    positionData: reorderedJSON, cashBalance: r.cashBalance,
                    feeSnapshot: r.feeSnapshot, tradeOperations: r.tradeOperations, lossy: r.lossy,
                    startedAt: r.startedAt, accumulatedCapital: r.accumulatedCapital,
                    drawdown: r.drawdown, drawingDefaultStyle: r.drawingDefaultStyle,
                    periodPaneState: r.periodPaneState, writerVersion: r.writerVersion,
                    replaySessionKey: r.replaySessionKey
                )
            }
        }
        try await rCoord.saveProgress(engine: rEngine)

        // 4) In-range tampered avgCost + totalInvested in Replay save readback MUST throw dbCorrupted!
        tamperReplay.onLoadReplay = { loaded in
            loaded.map { r in
                PendingReplay(
                    recordId: r.recordId, trainingSetFilename: r.trainingSetFilename, trainingSetSchemaVersion: r.trainingSetSchemaVersion,
                    globalTickIndex: r.globalTickIndex, upperPeriod: r.upperPeriod, lowerPeriod: r.lowerPeriod,
                    positionData: inRangeTamperedData, cashBalance: r.cashBalance,
                    feeSnapshot: r.feeSnapshot, tradeOperations: r.tradeOperations, lossy: r.lossy,
                    startedAt: r.startedAt, accumulatedCapital: r.accumulatedCapital,
                    drawdown: r.drawdown, drawingDefaultStyle: r.drawingDefaultStyle,
                    periodPaneState: r.periodPaneState, writerVersion: r.writerVersion,
                    replaySessionKey: r.replaySessionKey
                )
            }
        }
        await #expect(throws: AppError.persistence(.dbCorrupted), "Replay readback MUST reject in-range tampered avgCost+invested") {
            try await rCoord.saveProgress(engine: rEngine)
        }
        #expect(rCoord.activeEngine === rEngine)
        tamperReplay.onLoadReplay = nil
    }

    @Test("R1 Finding 2 residual: Read-only Path A status matches actual upgrade when CAS diagnostic is missing, throws, or mismatches")
    func finding2Residual_pre0014PathAReadOnlyStatusMatchesUpgradeOnMissingOrMismatchedDiag() async throws {
        // Non-diagnostic wrapper repos (mirrors container lacking PendingSlotDiagnosticsPort)
        final class NonDiagPendingRepo: PendingTrainingRepository, @unchecked Sendable {
            let base: DefaultAppDB
            init(_ base: DefaultAppDB) { self.base = base }
            func savePending(_ p: PendingTraining) throws { try base.savePending(p) }
            func loadPending() throws -> PendingTraining? { try base.loadPending() }
            func clearPending() throws { try base.clearPending() }
            func clearPending(ifSessionKey k: String) throws -> Bool { try base.clearPending(ifSessionKey: k) }
            func clearPending(ifCASToken t: PendingSlotCASToken) throws -> Bool { try base.clearPending(ifCASToken: t) }
        }
        final class NonDiagReplayRepo: PendingReplayRepository, @unchecked Sendable {
            let base: DefaultAppDB
            init(_ base: DefaultAppDB) { self.base = base }
            func saveReplay(_ p: PendingReplay) throws { try base.saveReplay(p) }
            func loadReplay() throws -> PendingReplay? { try base.loadReplay() }
            func loadReplaySlotInfo() throws -> ReplaySlotInfo? { try base.loadReplaySlotInfo() }
            func clearReplay() throws { try base.clearReplay() }
            func clearReplay(ifRecordId id: Int64) throws { try base.clearReplay(ifRecordId: id) }
            func clearReplay(ifReplaySessionKey key: String) throws -> Bool { try base.clearReplay(ifReplaySessionKey: key) }
            func clearReplay(ifCASToken token: PendingSlotCASToken) throws -> Bool { try base.clearReplay(ifCASToken: token) }
        }
        final class NonDiagFinalizationPort: SessionFinalizationPort, @unchecked Sendable {
            let base: DefaultAppDB
            init(_ base: DefaultAppDB) { self.base = base }
            func finalizeSession(record: TrainingRecord, ops: [TradeOperation], drawings: [DrawingObject], sessionKey: String) throws -> (id: Int64, totalCapital: Double) {
                try base.finalizeSession(record: record, ops: ops, drawings: drawings, sessionKey: sessionKey)
            }
            func reconcileFinalizationReceipt(record: TrainingRecord, ops: [TradeOperation], drawings: [DrawingObject], sessionKey: String) throws -> FinalizationReceiptStatus {
                try base.reconcileFinalizationReceipt(record: record, ops: ops, drawings: drawings, sessionKey: sessionKey)
            }
        }
        final class InterceptDiagPendingRepo: PendingTrainingRepository, PendingSlotDiagnosticsPort, @unchecked Sendable {
            let base: DefaultAppDB
            var inspectNormalOverride: ((DefaultAppDB) throws -> PendingTrainingDiagnostic?)?
            var inspectReplayOverride: ((DefaultAppDB) throws -> PendingReplayDiagnostic?)?
            init(_ base: DefaultAppDB) { self.base = base }
            func savePending(_ p: PendingTraining) throws { try base.savePending(p) }
            func loadPending() throws -> PendingTraining? { try base.loadPending() }
            func clearPending() throws { try base.clearPending() }
            func clearPending(ifSessionKey k: String) throws -> Bool { try base.clearPending(ifSessionKey: k) }
            func clearPending(ifCASToken t: PendingSlotCASToken) throws -> Bool { try base.clearPending(ifCASToken: t) }
            func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic? {
                if let inspectNormalOverride { return try inspectNormalOverride(base) }
                return try base.inspectPendingTrainingDiagnostic()
            }
            func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic? {
                if let inspectReplayOverride { return try inspectReplayOverride(base) }
                return try base.inspectPendingReplayDiagnostic()
            }
            func upgradePre0014V3PendingAtomically(expectedCasToken: PendingSlotCASToken, upgradedDrawdown: DrawdownAccumulator) throws -> PendingTraining {
                try base.upgradePre0014V3PendingAtomically(expectedCasToken: expectedCasToken, upgradedDrawdown: upgradedDrawdown)
            }
            func upgradePre0014V3ReplayAtomically(expectedCasToken: PendingSlotCASToken, upgradedDrawdown: DrawdownAccumulator, newReplaySessionKey: String) throws -> PendingReplay {
                try base.upgradePre0014V3ReplayAtomically(expectedCasToken: expectedCasToken, upgradedDrawdown: upgradedDrawdown, newReplaySessionKey: newReplaySessionKey)
            }
        }

        // Authentic pre-0014 Path A Normal row (opening=100, buy 100 @ 1.0, coarse-skipped 2e20 spike, writerVersion=nil)
        let closes = [1.0, 1.0, 1.0, 2e20, 1.0, 1.0, 1.0, 1.0]
        let env = try GRDBEnv.make(initialCapital: 100.0)
        defer { env.cleanup() }
        _ = try env.installTrainingSet(id: 1, filename: "patha_diag_parity.sqlite", schemaVersion: 3, closes: closes, startTick: 2)

        let ep = try env.db.activeEpoch()
        let buyOp = TradeOperation(
            globalTick: 2, period: .m1, direction: .buy, price: 1.0, shares: 100,
            positionTier: .tier5, commission: 0.0, stampDuty: 0.0, totalCost: 100.0, createdAt: 10
        )
        let pathARow = try PendingTraining(
            trainingSetFilename: "patha_diag_parity.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 4,
            upperPeriod: .m1,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager(shares: 100, averageCost: 1.0, totalInvested: 100.0)),
            cashBalance: 0.0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false),
            tradeOperations: [buyOp],
            drawings: [],
            startedAt: 1_700_000_010,
            accumulatedCapital: 100.0,
            drawdown: DrawdownAccumulator(peakCapital: 100.0, maxDrawdown: 0.0),
            sessionKey: "sk-patha-diag",
            drawingDefaultStyle: nil,
            periodPaneState: nil,
            writerVersion: nil
        ).withEpoch(id: ep.id, revision: ep.revision)

        // Attach a live coordinator session matching sessionKey = "sk-patha-diag" so pendingCheckpointStatus inspects pathARow
        let realCoord = env.makeCoordinator()
        let liveEng = try await realCoord.startNewNormalSession()
        realCoord.setActiveSessionKey("sk-patha-diag")
        try env.db.savePending(pathARow)

        // Control: real production DB (has PendingSlotDiagnosticsPort) reports .usable & .resumable WITHOUT mutating DB
        #expect(realCoord.pendingCheckpointStatus(for: liveEng) == .usable)
        #expect(realCoord.probePendingTrainingForHome() == .resumable)
        #expect(try env.db.loadPending()?.writerVersion == nil)

        // 1) Missing diagnostics port (`pendingTrainingDiagnosticsPort == nil`): actual resume MUST fail & status MUST NOT report .usable!
        let noDiagCoord = env.makeCoordinator(
            pendingRepo: NonDiagPendingRepo(env.db),
            finalization: NonDiagFinalizationPort(env.db)
        )
        let noDiagEng = try await noDiagCoord.startNewNormalSession()
        noDiagCoord.setActiveSessionKey("sk-patha-diag")
        try env.db.savePending(pathARow)
        #expect(noDiagCoord.pendingCheckpointStatus(for: noDiagEng) == .unreadable,
                "Path A status MUST NOT report .usable when CAS diagnostics port is unavailable")
        await #expect(throws: AppError.self) {
            _ = try await noDiagCoord.resumePending()
        }
        #expect(noDiagCoord.probePendingTrainingForHome() == .legacyUnreadableFallback,
                "Home probe without CAS diagnostics port MUST NOT report schema3 slot .resumable")

        // 2) Diagnostics port inspect throws OR returns nil -> Path A status MUST be .unreadable (matching resume failure)
        let throwingDiagRepo = InterceptDiagPendingRepo(env.db)
        let throwCoord = env.makeCoordinator(pendingRepo: throwingDiagRepo, finalization: NonDiagFinalizationPort(env.db))
        let throwEng = try await throwCoord.startNewNormalSession()
        throwCoord.setActiveSessionKey("sk-patha-diag")
        throwingDiagRepo.inspectNormalOverride = { _ in throw AppError.persistence(.ioError("cas_read_failed")) }
        #expect(throwCoord.pendingCheckpointStatus(for: throwEng) == .unreadable)

        throwingDiagRepo.inspectNormalOverride = { _ in nil }
        #expect(throwCoord.pendingCheckpointStatus(for: throwEng) == .unreadable)
        await #expect(throws: AppError.self) {
            _ = try await throwCoord.resumePending()
        }

        // 3) Mismatched PendingTrainingDiagnostic (different sessionKey / wrong CAS kind / mutated decodedPending) -> MUST be .unreadable / .corrupt
        let validDiag = try #require(try env.db.inspectPendingTrainingDiagnostic())
        let mismatchedByKey = PendingTrainingDiagnostic(
            trainingSetFilename: validDiag.trainingSetFilename,
            trainingSetSchemaVersion: validDiag.trainingSetSchemaVersion,
            globalTickIndex: validDiag.globalTickIndex,
            startedAt: validDiag.startedAt,
            accumulatedCapital: validDiag.accumulatedCapital,
            cashBalance: validDiag.cashBalance,
            sessionKey: "sk-wrong-owner",
            epochId: validDiag.epochId,
            epochRevision: validDiag.epochRevision,
            writerVersion: validDiag.writerVersion,
            casToken: validDiag.casToken,
            decodedPending: validDiag.decodedPending,
            rawFeeSnapshot: validDiag.rawFeeSnapshot,
            rawCheckpoint: validDiag.rawCheckpoint
        )
        let mismatchedByKind = PendingTrainingDiagnostic(
            trainingSetFilename: validDiag.trainingSetFilename,
            trainingSetSchemaVersion: validDiag.trainingSetSchemaVersion,
            globalTickIndex: validDiag.globalTickIndex,
            startedAt: validDiag.startedAt,
            accumulatedCapital: validDiag.accumulatedCapital,
            cashBalance: validDiag.cashBalance,
            sessionKey: validDiag.sessionKey,
            epochId: validDiag.epochId,
            epochRevision: validDiag.epochRevision,
            writerVersion: validDiag.writerVersion,
            casToken: PendingSlotCASToken(kind: .replay, sha256: validDiag.casToken.sha256),
            decodedPending: validDiag.decodedPending,
            rawFeeSnapshot: validDiag.rawFeeSnapshot,
            rawCheckpoint: validDiag.rawCheckpoint
        )
        for mismatch in [mismatchedByKey, mismatchedByKind] {
            throwingDiagRepo.inspectNormalOverride = { _ in mismatch }
            #expect(throwCoord.pendingCheckpointStatus(for: throwEng) == .unreadable)
            if case .corrupt = throwCoord.probePendingTrainingForHome() {
                // expected
            } else {
                Issue.record("mismatched diagnostic MUST probe .corrupt")
            }
            await #expect(throws: AppError.self) {
                _ = try await throwCoord.resumePending()
            }
            #expect(try env.db.loadPending()?.writerVersion == nil)
        }
        await throwCoord.endSession()
        await noDiagCoord.endSession()
        await realCoord.endSession()

        // 4) Replay Path A parity: missing diagnostics port / nil diagnostic / mismatched diagnostic MUST reject read-only probe & resume
        let replaySetup = env.makeCoordinator()
        let repSeed = try await replaySetup.startNewNormalSession()
        guard case .success = repSeed.buy(panel: .upper, shares: 100) else {
            Issue.record("replay source buy failed"); return
        }
        guard case .success = repSeed.sell(panel: .upper, shares: 100) else {
            Issue.record("replay source sell failed"); return
        }
        while repSeed.tick.globalTickIndex < repSeed.tick.maxTick {
            repSeed.holdOrObserve(panel: .upper)
        }
        let srcRecId = try #require(try await replaySetup.finalize(engine: repSeed))
        await replaySetup.endSession()

        let pathAReplay = PendingReplay(
            recordId: srcRecId,
            trainingSetFilename: "patha_diag_parity.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 4,
            upperPeriod: .m1,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager(shares: 100, averageCost: 1.0, totalInvested: 100.0)),
            cashBalance: 0.0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false),
            tradeOperations: [buyOp],
            lossy: try LossyDrawingArray(drawings: []),
            startedAt: 1_700_000_020,
            accumulatedCapital: 100.0,
            drawdown: DrawdownAccumulator(peakCapital: 100.0, maxDrawdown: 0.0),
            drawingDefaultStyle: nil,
            periodPaneState: nil,
            writerVersion: nil,
            replaySessionKey: nil
        )
        try env.db.saveReplay(pathAReplay)

        let noDiagReplayCoord = env.makeCoordinator(
            pendingRepo: NonDiagPendingRepo(env.db),
            pendingReplayRepo: NonDiagReplayRepo(env.db),
            finalization: NonDiagFinalizationPort(env.db)
        )
        #expect(noDiagReplayCoord.hasResumableReplay(recordId: srcRecId) == false,
                "Replay Path A MUST NOT report resumable without CAS diagnostics port")
        await #expect(throws: AppError.self) {
            _ = try await noDiagReplayCoord.resumePendingReplay(recordId: srcRecId)
        }

        final class InterceptDiagReplayRepo: PendingReplayRepository, PendingSlotDiagnosticsPort, @unchecked Sendable {
            let base: DefaultAppDB
            var inspectReplayOverride: ((DefaultAppDB) throws -> PendingReplayDiagnostic?)?
            init(_ base: DefaultAppDB) { self.base = base }
            func saveReplay(_ p: PendingReplay) throws { try base.saveReplay(p) }
            func loadReplay() throws -> PendingReplay? { try base.loadReplay() }
            func loadReplaySlotInfo() throws -> ReplaySlotInfo? { try base.loadReplaySlotInfo() }
            func clearReplay() throws { try base.clearReplay() }
            func clearReplay(ifRecordId id: Int64) throws { try base.clearReplay(ifRecordId: id) }
            func clearReplay(ifReplaySessionKey key: String) throws -> Bool { try base.clearReplay(ifReplaySessionKey: key) }
            func clearReplay(ifCASToken token: PendingSlotCASToken) throws -> Bool { try base.clearReplay(ifCASToken: token) }
            func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic? { try base.inspectPendingTrainingDiagnostic() }
            func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic? {
                if let inspectReplayOverride { return try inspectReplayOverride(base) }
                return try base.inspectPendingReplayDiagnostic()
            }
            func upgradePre0014V3PendingAtomically(expectedCasToken: PendingSlotCASToken, upgradedDrawdown: DrawdownAccumulator) throws -> PendingTraining {
                try base.upgradePre0014V3PendingAtomically(expectedCasToken: expectedCasToken, upgradedDrawdown: upgradedDrawdown)
            }
            func upgradePre0014V3ReplayAtomically(expectedCasToken: PendingSlotCASToken, upgradedDrawdown: DrawdownAccumulator, newReplaySessionKey: String) throws -> PendingReplay {
                try base.upgradePre0014V3ReplayAtomically(expectedCasToken: expectedCasToken, upgradedDrawdown: upgradedDrawdown, newReplaySessionKey: newReplaySessionKey)
            }
        }
        let interceptReplayDiag = InterceptDiagReplayRepo(env.db)
        let mismatchReplayCoord = env.makeCoordinator(
            pendingReplayRepo: interceptReplayDiag,
            finalization: NonDiagFinalizationPort(env.db)
        )
        let validReplayDiag = try #require(try env.db.inspectPendingReplayDiagnostic())
        interceptReplayDiag.inspectReplayOverride = { _ in
            PendingReplayDiagnostic(
                recordId: validReplayDiag.recordId,
                startedAt: validReplayDiag.startedAt,
                replaySessionKey: validReplayDiag.replaySessionKey,
                writerVersion: validReplayDiag.writerVersion,
                trainingSetFilename: validReplayDiag.trainingSetFilename,
                trainingSetSchemaVersion: validReplayDiag.trainingSetSchemaVersion,
                casToken: PendingSlotCASToken(kind: .normal, sha256: validReplayDiag.casToken.sha256),
                decodedReplay: validReplayDiag.decodedReplay,
                rawFeeSnapshot: validReplayDiag.rawFeeSnapshot
            )
        }
        #expect(mismatchReplayCoord.hasResumableReplay(recordId: srcRecId) == false)
        if case .corrupt = mismatchReplayCoord.probePendingReplayForHome() {
            // expected
        } else {
            Issue.record("mismatched replay diagnostic MUST probe .corrupt")
        }
        await #expect(throws: AppError.self) {
            _ = try await mismatchReplayCoord.resumePendingReplay(recordId: srcRecId)
        }
    }
}
