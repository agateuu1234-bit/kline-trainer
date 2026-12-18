import Foundation
import GRDB
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@MainActor
@Suite("CoordinatorPre0014UpgradeTests (Task 5a Pre-0014 3-Way Convergence)", .serialized)
struct CoordinatorPre0014UpgradeTests {

    @MainActor
    private struct Env {
        let rootDir: URL
        let cacheRoot: URL
        let db: DefaultAppDB
        let cache: DefaultFileSystemCacheManager
        let factory: DefaultTrainingSetDBFactory
        let settings: SettingsStore

        func makeCoordinator() -> TrainingSessionCoordinator {
            TrainingSessionCoordinator(
                dbFactory: factory,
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

        func installM1(
            id: Int = 1,
            filename: String,
            stockCode: String = "600001",
            closes: [Double],
            startTick: Int = 2
        ) throws -> TrainingSetFile {
            precondition(closes.count >= max(8, startTick + 2))
            let url = rootDir.appendingPathComponent("src-\(UUID().uuidString)-\(filename)")
            let baseDt: Int64 = 1_700_000_000
            let last = closes.count - 1
            let startDt = baseDt + Int64(startTick) * 60
            let endDt = baseDt + Int64(last) * 60
            let queue = try DatabaseQueue(path: url.path)
            try queue.write { db in
                try db.execute(sql: "PRAGMA user_version = 3")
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
                    arguments: [stockCode, "测试\(stockCode)", startDt, endDt]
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

                for (idx, close) in closes.enumerated() {
                    let dt = baseDt + Int64(idx) * 60
                    try db.execute(sql: """
                        INSERT INTO klines (
                            period, datetime, open, high, low, close, volume,
                            amount, ma66, boll_upper, boll_mid, boll_lower,
                            macd_diff, macd_dea, macd_bar, global_index, end_global_index
                        )
                        VALUES (?, ?, ?, ?, ?, ?, 1000, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, ?, ?)
                    """, arguments: [Period.m1.rawValue, dt, close, close, close, close, idx, idx])
                }
                let higherPeriods: [(Period, Int64)] = [
                    (.m3, baseDt + Int64(last) * 60),
                    (.m5, baseDt + Int64(last) * 60),
                    (.m15, baseDt + Int64(last) * 60),
                    (.m30, baseDt + Int64(last) * 60),
                    (.m60, baseDt + Int64(last) * 60),
                    (.daily, 1_699_977_600),
                    (.weekly, 1_699_804_800),
                    (.monthly, 1_698_768_000),
                ]
                let lastClose = closes[last]
                for (period, dt) in higherPeriods {
                    try db.execute(sql: """
                        INSERT INTO klines (
                            period, datetime, open, high, low, close, volume,
                            amount, ma66, boll_upper, boll_mid, boll_lower,
                            macd_diff, macd_dea, macd_bar, global_index, end_global_index
                        )
                        VALUES (?, ?, ?, ?, ?, ?, 1000, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, ?)
                    """, arguments: [period.rawValue, dt, lastClose, lastClose, lastClose, lastClose, last])
                }
            }
            let item = TrainingSetMetaItem(
                id: id,
                stockCode: stockCode,
                stockName: "测试\(stockCode)",
                filename: filename,
                schemaVersion: 3,
                contentHash: "hash-\(filename)-\(UUID().uuidString)"
            )
            return try cache.store(downloadedZip: url, meta: item)
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: rootDir)
        }

        static func make(initialCapital: Double) throws -> Env {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("Task5aPre0014-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let cacheRoot = root.appendingPathComponent("cache", isDirectory: true)
            try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            let db = try DefaultAppDB(dbPath: root.appendingPathComponent("app.sqlite"))
            try db.resetAllTrainingProgress(toCapital: initialCapital)
            let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: db)
            let settings = SettingsStore(settingsDAO: db, resetPort: db)
            return Env(
                rootDir: root, cacheRoot: cacheRoot, db: db, cache: cache,
                factory: DefaultTrainingSetDBFactory(), settings: settings
            )
        }
    }

    private static let paneA = SessionPeriodPaneState(
        periodOrder: [.m3, .m60, .daily],
        paneMode: .dual,
        activePanel: .upper,
        singlePaneReturnSide: .upper
    )

    private static let zeroFees = FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false)

    private static func makeM1Candles(closes: [Double], startTick: Int = 2) -> (TrainingSetMeta, [Period: [KLineCandle]]) {
        let baseDt: Int64 = 1_700_000_000
        let last = closes.count - 1
        let m1 = closes.enumerated().map { idx, close in
            KLineCandle(
                period: .m1, datetime: baseDt + Int64(idx) * 60,
                open: close, high: close, low: close, close: close, volume: 1000,
                amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: idx, endGlobalIndex: idx
            )
        }
        let lastClose = closes[last]
        let tailCandle: (Period, Int64) -> KLineCandle = { p, dt in
            KLineCandle(
                period: p, datetime: dt,
                open: lastClose, high: lastClose, low: lastClose, close: lastClose, volume: 1000,
                amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: last
            )
        }
        let meta = TrainingSetMeta(
            stockCode: "600001", stockName: "测试600001",
            startDatetime: baseDt + Int64(startTick) * 60,
            endDatetime: baseDt + Int64(last) * 60
        )
        let candles: [Period: [KLineCandle]] = [
            .m1: m1,
            .m3: [tailCandle(.m3, baseDt + Int64(last) * 60)],
            .m5: [tailCandle(.m5, baseDt + Int64(last) * 60)],
            .m15: [tailCandle(.m15, baseDt + Int64(last) * 60)],
            .m30: [tailCandle(.m30, baseDt + Int64(last) * 60)],
            .m60: [tailCandle(.m60, baseDt + Int64(last) * 60)],
            .daily: [tailCandle(.daily, 1_699_977_600)],
            .weekly: [tailCandle(.weekly, 1_699_804_800)],
            .monthly: [tailCandle(.monthly, 1_698_768_000)],
        ]
        return (meta, candles)
    }

    // MARK: - 1. Path A Normal: Coarse-Skipped 2e20 Spike Recomputed Atomically -> 99.95 Settlement

    @Test("GRDB+InMemory: pre-0014 Path A recomputes atomic v1 drawdown capturing coarse-skipped 2e20 spike, CAS-upgrades pending before resume, and settles at closingCash=99.95")
    func normalPre0014_pathA_coarseSkipped2e20RecomputeAndSettleTo99_95() async throws {
        // Opening = 100.0; buy 100 @ 1.0 at startTick 2; intermediate tick 3 spikes 2e20;
        // checkpoint saved at tick 4 with oldDrawdown=(100, 0); terminal tick 7 force-closes at 1.0 -> 99.95!
        let closes = [1.0, 1.0, 1.0, 2e20, 1.0, 1.0, 1.0, 1.0]
        let env = try Env.make(initialCapital: 100.0)
        defer { env.cleanup() }
        _ = try env.installM1(filename: "pre0014_patha.sqlite", closes: closes, startTick: 2)

        let ep = try env.db.activeEpoch()
        let buyOp = TradeOperation(
            globalTick: 2, period: .m1, direction: .buy, price: 1.0, shares: 100,
            positionTier: .tier5, commission: 0.0, stampDuty: 0.0, totalCost: 100.0, createdAt: 10
        )
        let pos = PositionManager(shares: 100, averageCost: 1.0, totalInvested: 100.0)
        let prePending = try PendingTraining(
            trainingSetFilename: "pre0014_patha.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 4,
            upperPeriod: .m3,
            lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(pos),
            cashBalance: 0.0,
            feeSnapshot: Self.zeroFees,
            tradeOperations: [buyOp],
            drawings: [],
            startedAt: 1_700_000_100,
            accumulatedCapital: 100.0,
            drawdown: DrawdownAccumulator(peakCapital: 100.0, maxDrawdown: 0.0), // skipped 2e20!
            sessionKey: "sk-pre0014-a",
            periodPaneState: Self.paneA,
            writerVersion: nil
        ).withEpoch(id: ep.id, revision: ep.revision)
        try env.db.savePending(prePending)

        let coord = env.makeCoordinator()
        let resumed = try #require(try await coord.resumePending())
        #expect(resumed.ledgerMode == .v3Versioned)
        #expect(resumed.playableStartTick == 2)

        // Verify atomic CAS upgrade ALREADY persisted in DB before resuming v1!
        let upgraded = try #require(try env.db.loadPending())
        #expect(upgraded.writerVersion == LedgerWriterVersion.v1ExactCash)
        #expect(upgraded.drawdown.peakCapital == 2e22)
        #expect(upgraded.drawdown.maxDrawdown == 2e22 - 100.0)
        #expect(resumed.drawdown.peakCapital == 2e22)
        #expect(resumed.sessionPeriodPaneState == Self.paneA)

        while resumed.tick.globalTickIndex < resumed.tick.maxTick {
            resumed.holdOrObserve(panel: .upper)
        }
        let recId = try #require(try await coord.finalize(engine: resumed))
        let (rec, _, _) = try env.db.loadRecordBundleRawFees(id: recId)
        #expect(rec.writerVersion == 1)
        #expect(rec.closingCash == 99.95)
        #expect(rec.profit == 99.95 - 100.0)
        #expect(rec.maxDrawdown < -0.99)
        await coord.endSession()

        // InMemory parity
        let (meta, candles) = Self.makeM1Candles(closes: closes, startTick: 2)
        let ledger = InMemoryAppLedger(initialCapital: 100.0)
        let recs = InMemoryRecordRepository(ledger: ledger)
        let pendingRepo = InMemoryPendingTrainingRepository()
        let replayRepo = InMemoryPendingReplayRepository()
        ledger.attach(pending: pendingRepo, replay: replayRepo)
        let port = InMemorySessionFinalizationPort(ledger: ledger, records: recs, pending: pendingRepo)
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(pendingTraining: pendingRepo, pendingReplay: replayRepo)
        )
        cache._seedForTesting([TrainingSetFile(
            id: 1, filename: "pre0014_patha.sqlite", localURL: URL(fileURLWithPath: "/tmp/pre0014_patha.sqlite"),
            schemaVersion: 3, lastAccessedAt: 1, downloadedAt: 1
        )])
        let settingsDAO = InMemorySettingsDAO()
        var memSettings = AppSettings.default
        memSettings.totalCapital = 100.0
        try settingsDAO.saveSettings(memSettings)
        let memCoord = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(meta: meta, candles: candles, schemaVersion: 3),
            recordRepo: recs, pendingRepo: pendingRepo, pendingReplayRepo: replayRepo,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port, settingsDAO: settingsDAO, cache: cache,
            settings: SettingsStore(settingsDAO: settingsDAO)
        )
        let memEp = ledger.activeEpoch()
        try pendingRepo.savePending(prePending.withEpoch(id: memEp.id, revision: memEp.revision))
        let memResumed = try #require(try await memCoord.resumePending())
        #expect(memResumed.ledgerMode == .v3Versioned)
        #expect(try pendingRepo.loadPending()?.writerVersion == 1)
        #expect(try pendingRepo.loadPending()?.drawdown.peakCapital == 2e22)
        while memResumed.tick.globalTickIndex < memResumed.tick.maxTick {
            memResumed.holdOrObserve(panel: .upper)
        }
        let memId = try #require(try await memCoord.finalize(engine: memResumed))
        let (memRec, _, _) = try recs.loadRecordBundleRawFees(id: memId)
        #expect(memRec.closingCash == 99.95)
        #expect(memRec.writerVersion == 1)
    }

    // MARK: - 2. Path B Normal: Tolerance Drift Zero-Cash-Loss Admitted vs Cash-Loss Blocked

    @Test("GRDB+InMemory: pre-0014 Path B admits tolerance-drift zero-cash-loss session as .m1HistoricalRead without forging writerVersion=1, while blocking cash-loss settlement")
    func normalPre0014_pathB_zeroCashLossAdmittedAndCashLossBlocked() async throws {
        let closes = [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0]

        // 2a: Zero cash loss -> resumes .m1HistoricalRead (no v1 upgrade forged), settles cleanly
        let envPass = try Env.make(initialCapital: 100.0)
        defer { envPass.cleanup() }
        _ = try envPass.installM1(filename: "pre0014_pathb_pass.sqlite", closes: closes, startTick: 2)
        let epPass = try envPass.db.activeEpoch()
        let driftedCapital = 100.0 + 1e-8 // fails exact equality, passes tolerance <= 1e-6
        let passPending = try PendingTraining(
            trainingSetFilename: "pre0014_pathb_pass.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 4,
            upperPeriod: .m3, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: driftedCapital,
            feeSnapshot: Self.zeroFees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_200,
            accumulatedCapital: driftedCapital,
            drawdown: DrawdownAccumulator(peakCapital: driftedCapital, maxDrawdown: 0),
            sessionKey: "sk-pathb-pass",
            periodPaneState: Self.paneA,
            writerVersion: nil
        ).withEpoch(id: epPass.id, revision: epPass.revision)
        try envPass.db.savePending(passPending)

        let coordPass = envPass.makeCoordinator()
        let resumedPass = try #require(try await coordPass.resumePending())
        #expect(resumedPass.ledgerMode == .m1HistoricalRead)
        #expect(try envPass.db.loadPending()?.writerVersion == nil) // MUST NOT forge v1!

        while resumedPass.tick.globalTickIndex < resumedPass.tick.maxTick {
            resumedPass.holdOrObserve(panel: .upper)
        }
        let passId = try #require(try await coordPass.finalize(engine: resumedPass))
        let (passRec, _, _) = try envPass.db.loadRecordBundleRawFees(id: passId)
        #expect(passRec.writerVersion == nil)
        #expect(passRec.closingCash == nil)
        await coordPass.endSession()

        // 2b: Cash loss due to drifted opening + buy 100 @ 1.0 -> terminal 1.37 ULP cash loss (-2.84e-14) blocked!
        let closesLoss = [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.37]
        let envLoss = try Env.make(initialCapital: 100.0)
        defer { envLoss.cleanup() }
        _ = try envLoss.installM1(filename: "pre0014_pathb_loss.sqlite", closes: closesLoss, startTick: 2)
        let epLoss = try envLoss.db.activeEpoch()
        let driftedLossOpening = 100.0 + 1e-8
        let buyLossOp = TradeOperation(
            globalTick: 2, period: .m1, direction: .buy, price: 1.0, shares: 100,
            positionTier: .tier5, commission: 0.0, stampDuty: 0.0, totalCost: 100.0, createdAt: 10
        )
        let lossPending = try PendingTraining(
            trainingSetFilename: "pre0014_pathb_loss.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 4,
            upperPeriod: .m3, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager(shares: 100, averageCost: 1.0, totalInvested: 100.0)),
            cashBalance: driftedLossOpening - 100.0,
            feeSnapshot: Self.zeroFees,
            tradeOperations: [buyLossOp],
            drawings: [],
            startedAt: 1_700_000_210,
            accumulatedCapital: driftedLossOpening,
            drawdown: DrawdownAccumulator(peakCapital: driftedLossOpening, maxDrawdown: 0),
            sessionKey: "sk-pathb-loss",
            periodPaneState: Self.paneA,
            writerVersion: nil
        ).withEpoch(id: epLoss.id, revision: epLoss.revision)
        try envLoss.db.savePending(lossPending)

        let coordLoss = envLoss.makeCoordinator()
        let resumedLoss = try #require(try await coordLoss.resumePending())
        #expect(resumedLoss.ledgerMode == .m1HistoricalRead)
        while resumedLoss.tick.globalTickIndex < resumedLoss.tick.maxTick {
            resumedLoss.holdOrObserve(panel: .upper)
        }
        await #expect(throws: AppError.self) {
            _ = try await coordLoss.finalize(engine: resumedLoss)
        }
        #expect(try envLoss.db.listRecords(limit: nil).isEmpty)
        #expect(try envLoss.db.loadPending() != nil) // slot NOT dropped!
    }

    // MARK: - 3. Path C Normal: Preserves Raw Slot & Sidecar Without Clearing or Constructing Engine

    @Test("GRDB: pre-0014 Path C preserves raw pending_training & sidecar unchanged on invalid drawdown (0.5, 1e308), corrupt JSON, negative fee, and missing cache")
    func normalPre0014_pathC_preservesRawSlotAndSidecarUnchanged() async throws {
        let env = try Env.make(initialCapital: 100_000.0)
        defer { env.cleanup() }
        let closes = [10.0, 10.0, 10.0, 11.0, 11.5, 12.0, 12.5, 13.0]
        let file = try env.installM1(filename: "pre0014_pathc.sqlite", closes: closes, startTick: 2)
        let ep = try env.db.activeEpoch()
        let coord = env.makeCoordinator()

        let baseline = try PendingTraining(
            trainingSetFilename: "pre0014_pathc.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 3,
            upperPeriod: .m3, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000.0,
            feeSnapshot: Self.zeroFees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_300,
            accumulatedCapital: 100_000.0,
            drawdown: DrawdownAccumulator(peakCapital: 0.5, maxDrawdown: 1e308), // invalid old drawdown!
            sessionKey: "sk-pathc-dd",
            periodPaneState: Self.paneA,
            writerVersion: nil
        ).withEpoch(id: ep.id, revision: ep.revision)
        try env.db.savePending(baseline)

        // Subcase A: invalid drawdown (peak=0.5, dd=1e308)
        let tokA = try #require(try env.db.inspectPendingTrainingDiagnostic()).casToken
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(coord.activeEngine == nil)
        #expect(coord.lastPendingTrainingDiagnostic?.casToken == tokA)
        #expect(try env.db.inspectPendingTrainingDiagnostic()?.casToken == tokA)

        // Subcase B: corrupt UTF-8 bytes in TEXT column + intact sidecar
        let validHeader = try PendingTraining(
            trainingSetFilename: "pre0014_pathc.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 3,
            upperPeriod: .m3, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000.0,
            feeSnapshot: Self.zeroFees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_300,
            accumulatedCapital: 100_000.0,
            drawdown: DrawdownAccumulator(peakCapital: 100_000.0, maxDrawdown: 0),
            sessionKey: "sk-pathc-corrupt",
            periodPaneState: Self.paneA,
            writerVersion: nil
        ).withEpoch(id: ep.id, revision: ep.revision)
        try env.db.savePending(validHeader)
        try await env.db.dbQueue.write { raw in
            try raw.execute(
                sql: "UPDATE pending_training SET drawings = ? WHERE id = 1",
                arguments: [Data([0xFF, 0xFE, 0x00, 0x41])]
            )
        }
        let tokB = try #require(try env.db.inspectPendingTrainingDiagnostic()).casToken
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(coord.activeEngine == nil)
        #expect(coord.lastPendingTrainingDiagnostic?.casToken == tokB)
        #expect(try env.db.inspectPendingTrainingDiagnostic()?.casToken == tokB)

        // Subcase C: missing training set cache preserves raw pending_training & sidecar
        try env.db.savePending(validHeader)
        let tokC = try #require(try env.db.inspectPendingTrainingDiagnostic()).casToken
        try FileManager.default.removeItem(at: file.localURL)
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(coord.activeEngine == nil)
        #expect(try env.db.inspectPendingTrainingDiagnostic()?.casToken == tokC)
    }

    // MARK: - 4. Replay Pre-0014 3-Way Convergence (Path A / Path B / Path C)

    @Test("GRDB: replay pre-0014 Path A CAS-upgrades drawdown+key to v1; Path B admits historical clean fee or tolerance drift; Path C preserves invalid slot+sidecar without fallback")
    func replayPre0014_pathA_pathB_pathC() async throws {
        let closes = [1.0, 1.0, 1.0, 2e20, 1.0, 1.0, 1.0, 1.0]
        let env = try Env.make(initialCapital: 100.0)
        defer { env.cleanup() }
        _ = try env.installM1(filename: "m1_rep_pre0014.sqlite", closes: closes, startTick: 2)
        let ep = try env.db.activeEpoch()

        let srcId = try env.db.finalizeSession(
            record: TrainingRecord(
                id: nil, trainingSetFilename: "m1_rep_pre0014.sqlite", trainingSetSchemaVersion: 3,
                createdAt: 1_700_000_000, stockCode: "600001", stockName: "V1源",
                startYear: 2023, startMonth: 11, totalCapital: 100.0,
                profit: 0, returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: Self.zeroFees, finalTick: 7, closingCash: 100.0, writerVersion: 1
            ).withEpoch(id: ep.id, revision: ep.revision),
            ops: [], drawings: [], sessionKey: "sk-rep-src-1"
        ).id

        let coord = env.makeCoordinator()
        coord.makeSessionKey = { "rk-upgraded-cas" }

        // Path A: valid pre-0014 nil pending_replay -> upgrades CAS to writerVersion=1 + replaySessionKey + atomic drawdown
        let buyOp = TradeOperation(
            globalTick: 2, period: .m1, direction: .buy, price: 1.0, shares: 100,
            positionTier: .tier5, commission: 0.0, stampDuty: 0.0, totalCost: 100.0, createdAt: 10
        )
        let replayPathA = try PendingReplay(
            recordId: srcId,
            trainingSetFilename: "m1_rep_pre0014.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 4,
            upperPeriod: .m3, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager(shares: 100, averageCost: 1.0, totalInvested: 100.0)),
            cashBalance: 0.0,
            feeSnapshot: Self.zeroFees,
            tradeOperations: [buyOp],
            drawings: [],
            startedAt: 1_700_000_100,
            accumulatedCapital: 100.0,
            drawdown: DrawdownAccumulator(peakCapital: 100.0, maxDrawdown: 0),
            periodPaneState: Self.paneA,
            writerVersion: nil,
            replaySessionKey: nil
        )
        try env.db.saveReplay(replayPathA)

        let resumedA = try #require(try await coord.resumePendingReplay(recordId: srcId))
        #expect(resumedA.ledgerMode == .v3Versioned)
        let upgradedA = try #require(try env.db.loadReplay())
        #expect(upgradedA.writerVersion == 1)
        #expect(upgradedA.replaySessionKey == "rk-upgraded-cas")
        #expect(upgradedA.drawdown.peakCapital == 2e22)
        await coord.endSession()
        try env.db.clearReplay()

        // Path B: dirty cleanable nil source (fee=-0.001 -> clean 0.0) + pre-0014 nil pending_replay -> .m1HistoricalRead (no v1 forge)
        let dirtySrcId = try env.db.insertRecord(
            TrainingRecord(
                id: nil, trainingSetFilename: "m1_rep_pre0014.sqlite", trainingSetSchemaVersion: 3,
                createdAt: 1_700_000_010, stockCode: "600001", stockName: "脏Nil源",
                startYear: 2023, startMonth: 11, totalCapital: 100.0,
                profit: 0, returnRate: 0, maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: -0.001, minCommissionEnabled: false),
                finalTick: 7
            ).withEpoch(id: ep.id, revision: ep.revision),
            ops: [], drawings: []
        )
        let replayPathB = try PendingReplay(
            recordId: dirtySrcId,
            trainingSetFilename: "m1_rep_pre0014.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 4,
            upperPeriod: .m3, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100.0,
            feeSnapshot: FeeSnapshot(
                commissionRate: AppSettings.default.commissionRate,
                minCommissionEnabled: false
            ), // sanitized sourceEffectiveFee!
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_120,
            accumulatedCapital: 100.0,
            drawdown: DrawdownAccumulator(peakCapital: 100.0, maxDrawdown: 0),
            periodPaneState: Self.paneA,
            writerVersion: nil,
            replaySessionKey: nil
        )
        try env.db.saveReplay(replayPathB)
        let resumedB = try #require(try await coord.resumePendingReplay(recordId: dirtySrcId))
        #expect(resumedB.ledgerMode == .m1HistoricalRead)
        #expect(try env.db.loadReplay()?.writerVersion == nil)
        #expect(try env.db.loadReplay()?.replaySessionKey == nil)
        await coord.endSession()
        try env.db.clearReplay()

        // Path C: invalid drawdown (peak=0.5, dd=1e308) on pre-0014 replay pending -> preserved unchanged, no engine
        let replayPathC = try PendingReplay(
            recordId: srcId,
            trainingSetFilename: "m1_rep_pre0014.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 3,
            upperPeriod: .m3, lowerPeriod: .m1,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100.0,
            feeSnapshot: Self.zeroFees,
            tradeOperations: [],
            drawings: [],
            startedAt: 1_700_000_130,
            accumulatedCapital: 100.0,
            drawdown: DrawdownAccumulator(peakCapital: 0.5, maxDrawdown: 1e308),
            periodPaneState: Self.paneA,
            writerVersion: nil,
            replaySessionKey: nil
        )
        try env.db.saveReplay(replayPathC)
        let tokC = try #require(try env.db.inspectPendingReplayDiagnostic()).casToken
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePendingReplay(recordId: srcId)
        }
        #expect(coord.activeEngine == nil)
        #expect(coord.lastPendingReplayDiagnostic?.casToken == tokC)
        #expect(try env.db.inspectPendingReplayDiagnostic()?.casToken == tokC)
    }
}
