// ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorDiskEvictionRedlineTests.swift
import Testing
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

#if DEBUG
@MainActor
@Suite("V7 物理磁盘 app.sqlite 红线与健康基准隔离验证")
struct CoordinatorDiskEvictionRedlineTests {

    private static let baseTimestamp: Int64 = 1_700_000_000

    private static func makeHealthyTrainingSetFile(
        in cache: DefaultFileSystemCacheManager
    ) throws -> (file: TrainingSetFile, cleanup: () -> Void) {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = TRAINING_SET_SCHEMA_VERSION
        opts.meta = TrainingSetMeta(
            stockCode: "600001",
            stockName: "测试股票",
            startDatetime: baseTimestamp,
            endDatetime: baseTimestamp + 7 * 180
        )
        let m3 = (0..<8).map { i in (baseTimestamp + Int64(i) * 180, Optional(i), i) }
        opts.candles = [
            (.m3, m3),
            (.m60, [(baseTimestamp + 3 * 180, nil, 3), (baseTimestamp + 7 * 180, nil, 7)]),
            (.daily, [(baseTimestamp, nil, 7)]),
        ]
        let (sqliteURL, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        let meta = TrainingSetMetaItem(
            id: 101,
            stockCode: "600001",
            stockName: "测试股票",
            filename: "healthy_v2.zip",
            schemaVersion: TRAINING_SET_SCHEMA_VERSION,
            contentHash: "00000000"
        )
        let storedFile = try cache.store(downloadedZip: sqliteURL, meta: meta)
        return (storedFile, cleanup)
    }

    private static func makeCoordinator(
        appDB: DefaultAppDB,
        cache: DefaultFileSystemCacheManager
    ) -> TrainingSessionCoordinator {
        TrainingSessionCoordinator(
            dbFactory: DefaultTrainingSetDBFactory(),
            recordRepo: appDB,
            pendingRepo: appDB,
            pendingReplayRepo: appDB,
            reviewArchiveRepo: appDB,
            finalization: appDB,
            settingsDAO: appDB,
            cache: cache,
            settings: SettingsStore(settingsDAO: appDB)
        )
    }

    private static func seedRecord(
        appDB: DefaultAppDB,
        filename: String,
        stockCode: String = "600001"
    ) throws -> Int64 {
        try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: filename,
                createdAt: 1,
                stockCode: stockCode,
                stockName: "测试股票",
                startYear: 2023,
                startMonth: 11,
                totalCapital: 100_000,
                profit: 0,
                returnRate: 0,
                maxDrawdown: 0,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                finalTick: 7
            ),
            ops: [],
            drawings: []
        )
    }

    @Test("健康磁盘基准: real DefaultAppDB + real CacheManager 下 resumePending 与 review 均成功")
    func healthyOnDiskBaseline_resumePendingAndReviewSucceed() async throws {
        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }

        let cache = DefaultFileSystemCacheManager(cacheRoot: cacheRoot)
        let (storedFile, cleanupSqlite) = try Self.makeHealthyTrainingSetFile(in: cache)
        defer { cleanupSqlite() }

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let recordId = try Self.seedRecord(appDB: appDB, filename: storedFile.filename)

        let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
        let normalEngine = try await coord.startNewNormalSession()
        normalEngine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: normalEngine)
        await coord.endSession()

        let resumed = try await coord.resumePending()
        #expect(resumed != nil)
        await coord.endSession()

        let reviewed = try await coord.review(recordId: recordId)
        #expect(reviewed.flow.mode == .review)
        await coord.endSession()
    }

    private static func executeRawSQL(at dbURL: URL, sql: String, arguments: StatementArguments) throws {
        let rawDB = try AppDBFixture.openRaw(at: dbURL)
        try rawDB.write { db in
            try db.execute(sql: sql, arguments: arguments)
        }
    }

    @Test("物理红线 Case 1: pending_training.position_data 损坏 → resumePending 抛 .dbCorrupted，健康训练集仍在，重开 app.sqlite 保留原 records")
    func case1_corruptPendingPositionData_preservesTrainingSetAndAppRecordsOnDisk() async throws {
        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }

        let cache = DefaultFileSystemCacheManager(cacheRoot: cacheRoot)
        let (storedFile, cleanupSqlite) = try Self.makeHealthyTrainingSetFile(in: cache)
        defer { cleanupSqlite() }

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let recordId = try Self.seedRecord(appDB: appDB, filename: storedFile.filename, stockCode: "600001")

        let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
        let normalEngine = try await coord.startNewNormalSession()
        normalEngine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: normalEngine)
        await coord.endSession()

        // Valid Base64 encoding invalid PositionManager JSON so PendingTrainingRepositoryImpl.loadPending
        // passes Base64 check and Coordinator fails inside decodePosition AFTER loadAllCandles().
        let badBase64 = Data("{not-json".utf8).base64EncodedString()
        try Self.executeRawSQL(
            at: appDBURL,
            sql: "UPDATE pending_training SET position_data = ? WHERE id = 1",
            arguments: [badBase64]
        )

        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.resumePending()
        }

        #expect(FileManager.default.fileExists(atPath: storedFile.localURL.path))
        let reopenedDB = try DefaultAppDB(dbPath: appDBURL)
        let bundle = try reopenedDB.loadRecordBundle(id: recordId)
        #expect(bundle.0.id == recordId)
        #expect(bundle.0.stockCode == "600001")
    }

    @Test("物理红线 Case 2: records.profit 篡改 → review 抛 .dbCorrupted，健康训练集仍在，重开 app.sqlite 保留原 records")
    func case2_tamperedRecordProfit_preservesTrainingSetAndAppRecordsOnDisk() async throws {
        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }

        let cache = DefaultFileSystemCacheManager(cacheRoot: cacheRoot)
        let (storedFile, cleanupSqlite) = try Self.makeHealthyTrainingSetFile(in: cache)
        defer { cleanupSqlite() }

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let recordId = try Self.seedRecord(appDB: appDB, filename: storedFile.filename, stockCode: "600001")

        // Tamper profit directly in physical app.sqlite beyond tolerance.
        try Self.executeRawSQL(
            at: appDBURL,
            sql: "UPDATE training_records SET profit = profit + 1000.0 WHERE id = ?",
            arguments: [recordId]
        )

        let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await coord.review(recordId: recordId)
        }

        #expect(FileManager.default.fileExists(atPath: storedFile.localURL.path))
        let reopenedDB = try DefaultAppDB(dbPath: appDBURL)
        let bundle = try reopenedDB.loadRecordBundle(id: recordId)
        #expect(bundle.0.id == recordId)
        #expect(bundle.0.stockCode == "600001")
    }

    @Test("AppRouter.continueTraining: 磁盘 v2 坏训练组淘汰并清 pending 后刷新首页使「开始训练」立即可用")
    func routerContinueTraining_corruptV2FileWithHealthySibling_evictsCorruptRefreshesHomeAndAllowsStartTraining() async throws {
        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }

        let cache = DefaultFileSystemCacheManager(cacheRoot: cacheRoot)
        let (healthyFile, cleanupHealthy) = try Self.makeHealthyTrainingSetFile(in: cache)
        defer { cleanupHealthy() }

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
        let seededEngine = try await coord.startNewNormalSession()
        seededEngine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: seededEngine)
        await coord.endSession()

        // Create a second v2 file on disk whose .daily row still carries a stale-formula endGlobalIndex (99 != 7).
        var badOpts = TrainingSetSQLiteFixture.ConfigOptions()
        badOpts.userVersion = TRAINING_SET_SCHEMA_VERSION
        badOpts.meta = TrainingSetMeta(
            stockCode: "600002",
            stockName: "损坏校验股",
            startDatetime: Self.baseTimestamp,
            endDatetime: Self.baseTimestamp + 7 * 180
        )
        let m3 = (0..<8).map { i in (Self.baseTimestamp + Int64(i) * 180, Optional(i), i) }
        badOpts.candles = [
            (.m3, m3),
            (.m60, [(Self.baseTimestamp + 3 * 180, nil, 3), (Self.baseTimestamp + 7 * 180, nil, 7)]),
            (.daily, [(Self.baseTimestamp, nil, 99)]),
        ]
        let (corruptSQLiteURL, cleanupCorrupt) = try TrainingSetSQLiteFixture.make(badOpts)
        defer { cleanupCorrupt() }
        let corruptMeta = TrainingSetMetaItem(
            id: 102,
            stockCode: "600002",
            stockName: "损坏校验股",
            filename: "corrupt_v2.zip",
            schemaVersion: TRAINING_SET_SCHEMA_VERSION,
            contentHash: "11111111"
        )
        let corruptFile = try cache.store(downloadedZip: corruptSQLiteURL, meta: corruptMeta)
        try Self.executeRawSQL(
            at: appDBURL,
            sql: "UPDATE pending_training SET training_set_filename = ? WHERE id = 1",
            arguments: [corruptFile.filename]
        )

        let settings = SettingsStore(settingsDAO: appDB, resetPort: appDB)
        let acceptance = DownloadAcceptanceRunner(
            api: DefaultAPIClient(baseURL: URL(string: "http://127.0.0.1")!),
            cache: cache,
            dbFactory: DefaultTrainingSetDBFactory(),
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: DefaultTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let router = AppRouter(
            coordinator: coord,
            settings: settings,
            acceptance: acceptance,
            recordRepo: appDB,
            pendingRepo: appDB,
            cache: cache
        )

        await router.loadHome()
        #expect(router.homeContent.isResuming == true)
        #expect(router.homeContent.primaryActionLabel == "继续训练")

        await router.continueTraining()
        #expect(router.activeTraining == nil)
        #expect(router.errorMessage == nil)
        #expect(!FileManager.default.fileExists(atPath: corruptFile.localURL.path))
        #expect(FileManager.default.fileExists(atPath: healthyFile.localURL.path))
        #expect(cache.listAvailable().map(\.filename) == [healthyFile.filename])
        #expect(try appDB.loadPending() == nil)
        #expect(router.homeContent.isResuming == false)
        #expect(router.homeContent.hasCachedSets == true)
        #expect(router.homeContent.primaryActionLabel == "开始训练")

        await router.startTraining()
        #expect(router.activeTraining != nil)
        #expect(router.errorMessage == nil)
        await coord.endSession()
    }
}
#endif
