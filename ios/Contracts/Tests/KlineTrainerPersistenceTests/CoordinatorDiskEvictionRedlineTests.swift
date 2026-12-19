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
        opts.userVersion = 2
        opts.meta = TrainingSetMeta(
            stockCode: "600001",
            stockName: "测试股票",
            startDatetime: baseTimestamp,
            endDatetime: baseTimestamp + 7 * 180
        )
        let m3 = (0..<8).map { i in (baseTimestamp + Int64(i) * 180, Optional(i), i) }
        opts.candles = [
            (.m3, m3),
            (.m15, [(baseTimestamp + 7 * 180, nil, 7)]),
            (.m60, [(baseTimestamp + 3 * 180, nil, 3), (baseTimestamp + 7 * 180, nil, 7)]),
            (.daily, [(1_699_977_600, nil, 7)]),
            (.weekly, [(1_699_804_800, nil, 7)]),
            (.monthly, [(1_698_768_000, nil, 7)]),
        ]
        let (sqliteURL, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        let meta = TrainingSetMetaItem(
            id: 101,
            stockCode: "600001",
            stockName: "测试股票",
            filename: "healthy_v2.zip",
            schemaVersion: 2,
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

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let (storedFile, cleanupSqlite) = try Self.makeHealthyTrainingSetFile(in: cache)
        defer { cleanupSqlite() }

        try appDB.resetAllTrainingProgress(toCapital: 100_000)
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

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let (storedFile, cleanupSqlite) = try Self.makeHealthyTrainingSetFile(in: cache)
        defer { cleanupSqlite() }

        try appDB.resetAllTrainingProgress(toCapital: 100_000)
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

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let (storedFile, cleanupSqlite) = try Self.makeHealthyTrainingSetFile(in: cache)
        defer { cleanupSqlite() }

        try appDB.resetAllTrainingProgress(toCapital: 100_000)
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

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let (healthyFile, cleanupHealthy) = try Self.makeHealthyTrainingSetFile(in: cache)
        defer { cleanupHealthy() }

        try appDB.resetAllTrainingProgress(toCapital: 100_000)
        let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
        let seededEngine = try await coord.startNewNormalSession()
        seededEngine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: seededEngine)
        await coord.endSession()

        // Create a second v2 file on disk whose .daily row still carries a stale-formula endGlobalIndex (99 != 7).
        var badOpts = TrainingSetSQLiteFixture.ConfigOptions()
        badOpts.userVersion = 2
        badOpts.meta = TrainingSetMeta(
            stockCode: "600002",
            stockName: "损坏校验股",
            startDatetime: Self.baseTimestamp,
            endDatetime: Self.baseTimestamp + 7 * 180
        )
        let m3 = (0..<8).map { i in (Self.baseTimestamp + Int64(i) * 180, Optional(i), i) }
        badOpts.candles = [
            (.m3, m3),
            (.m15, [(Self.baseTimestamp + 7 * 180, nil, 7)]),
            (.m60, [(Self.baseTimestamp + 3 * 180, nil, 3), (Self.baseTimestamp + 7 * 180, nil, 7)]),
            (.daily, [(1_699_977_600, nil, 99)]),
            (.weekly, [(1_699_804_800, nil, 7)]),
            (.monthly, [(1_698_768_000, nil, 7)]),
        ]
        let (corruptSQLiteURL, cleanupCorrupt) = try TrainingSetSQLiteFixture.make(badOpts)
        defer { cleanupCorrupt() }
        let corruptMeta = TrainingSetMetaItem(
            id: 102,
            stockCode: "600002",
            stockName: "损坏校验股",
            filename: "corrupt_v2.zip",
            schemaVersion: 2,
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

    @Test("跨路由淘汰：review 先撞坏文件时清除同文件 pending 并刷新首页；clearPending 瞬态失败时保留文件与槽待续训重试")
    func crossRouteReviewFirstEviction_clearsMatchingPendingAndPreservesOnTransientIO() async throws {
        // Phase A: Physical on-disk review-first eviction clears shared corrupt file + pending slot and refreshes Home.
        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let (healthyFile, cleanupHealthy) = try Self.makeHealthyTrainingSetFile(in: cache)
        defer { cleanupHealthy() }

        try appDB.resetAllTrainingProgress(toCapital: 100_000)
        let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
        let seededEngine = try await coord.startNewNormalSession()
        seededEngine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: seededEngine)
        await coord.endSession()

        var badOpts = TrainingSetSQLiteFixture.ConfigOptions()
        badOpts.userVersion = 2
        badOpts.meta = TrainingSetMeta(
            stockCode: "600003",
            stockName: "复盘先撞坏股",
            startDatetime: Self.baseTimestamp,
            endDatetime: Self.baseTimestamp + 7 * 180
        )
        let m3 = (0..<8).map { i in (Self.baseTimestamp + Int64(i) * 180, Optional(i), i) }
        badOpts.candles = [
            (.m3, m3),
            (.m15, [(Self.baseTimestamp + 7 * 180, nil, 7)]),
            (.m60, [(Self.baseTimestamp + 3 * 180, nil, 3), (Self.baseTimestamp + 7 * 180, nil, 7)]),
            (.daily, [(1_699_977_600, nil, 99)]),
            (.weekly, [(1_699_804_800, nil, 7)]),
            (.monthly, [(1_698_768_000, nil, 7)]),
        ]
        let (corruptSQLiteURL, cleanupCorrupt) = try TrainingSetSQLiteFixture.make(badOpts)
        defer { cleanupCorrupt() }
        let corruptFile = try cache.store(
            downloadedZip: corruptSQLiteURL,
            meta: TrainingSetMetaItem(
                id: 103,
                stockCode: "600003",
                stockName: "复盘先撞坏股",
                filename: "corrupt_shared_v2.zip",
                schemaVersion: 2,
                contentHash: "22222222"
            )
        )
        let recordId = try Self.seedRecord(appDB: appDB, filename: corruptFile.filename, stockCode: "600003")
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

        await router.review(id: recordId)
        #expect(router.activeTraining == nil)
        #expect(router.errorMessage != nil)
        #expect(!FileManager.default.fileExists(atPath: corruptFile.localURL.path))
        #expect(FileManager.default.fileExists(atPath: healthyFile.localURL.path))
        #expect(cache.listAvailable().map(\.filename) == [healthyFile.filename])
        #expect(try appDB.loadPending() == nil)
        let bundle = try appDB.loadRecordBundle(id: recordId)
        #expect(bundle.0.id == recordId)
        #expect(router.homeContent.isResuming == false)
        #expect(router.homeContent.hasCachedSets == true)
        #expect(router.homeContent.primaryActionLabel == "开始训练")

        await router.startTraining()
        #expect(router.activeTraining != nil)
        await coord.endSession()

        // Phase B: Transient clearPending failure during review-first eviction preserves both file & slot until retry.
        struct MixedStubFactory: TrainingSetDBFactory {
            let corruptFilename: String
            let startTimestamp: Int64
            let healthyCandles: [Period: [KLineCandle]]
            func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader {
                if file.lastPathComponent.contains(corruptFilename) {
                    throw AppError.persistence(.dbCorrupted)
                }
                return PreviewTrainingSetReader(
                    meta: TrainingSetMeta(
                        stockCode: "600001", stockName: "健康股",
                        startDatetime: startTimestamp,
                        endDatetime: startTimestamp + 7 * 180
                    ),
                    candles: healthyCandles
                )
            }
        }

        let healthyCandles: [Period: [KLineCandle]] = [
            .m3: (0..<8).map { i in
                KLineCandle(period: .m3, datetime: Self.baseTimestamp + Int64(i) * 180,
                            open: 10, high: 11, low: 9, close: 10.5, volume: 100,
                            amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                            macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i)
            },
            .m60: [
                KLineCandle(period: .m60, datetime: Self.baseTimestamp + 3 * 180,
                            open: 10, high: 11, low: 9, close: 10.5, volume: 400,
                            amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                            macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 3),
                KLineCandle(period: .m60, datetime: Self.baseTimestamp + 7 * 180,
                            open: 10, high: 11, low: 9, close: 10.5, volume: 400,
                            amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                            macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 7),
            ],
            .daily: [
                KLineCandle(period: .daily, datetime: Self.baseTimestamp,
                            open: 10, high: 11, low: 9, close: 10.5, volume: 800,
                            amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                            macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: nil, endGlobalIndex: 7),
            ],
        ]
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let memRecords = InMemoryRecordRepository(ledger: ledger)
        let sharedRecId = try memRecords.insertRecord(
            TrainingRecord(
                id: nil, trainingSetFilename: "shared_corrupt.sqlite", createdAt: 1,
                stockCode: "600003", stockName: "瞬态股", startYear: 2023, startMonth: 11,
                totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: 0,
                buyCount: 0, sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                finalTick: 7
            ),
            ops: [], drawings: []
        )
        let memPending = InMemoryPendingTrainingRepository()
        try memPending.savePending(PendingTraining(
            trainingSetFilename: "shared_corrupt.sqlite",
            globalTickIndex: 1, upperPeriod: .m60, lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [], lossy: LossyDrawingArray(elements: []), startedAt: 1,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "shared-corrupt-session"
        ).withEpoch(id: 1, revision: 1))
        let memReplay = InMemoryPendingReplayRepository()
        let memCache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: memPending,
                pendingReplay: memReplay
            )
        )
        memCache._seedForTesting([
            TrainingSetFile(id: 1, filename: "shared_corrupt.sqlite",
                            localURL: URL(fileURLWithPath: "/tmp/shared_corrupt.sqlite"),
                            schemaVersion: 2, lastAccessedAt: 10, downloadedAt: 10),
            TrainingSetFile(id: 2, filename: "healthy_sibling.sqlite",
                            localURL: URL(fileURLWithPath: "/tmp/healthy_sibling.sqlite"),
                            schemaVersion: 2, lastAccessedAt: 1, downloadedAt: 1),
        ])
        let memReviewArchive = InMemoryReviewArchiveRepository()
        let memSettingsDAO = InMemorySettingsDAO()
        ledger.attach(
            pending: memPending,
            replay: memReplay,
            review: memReviewArchive,
            settingsDAO: memSettingsDAO
        )
        let memSettings = SettingsStore(settingsDAO: memSettingsDAO, resetPort: nil)
        let factory = MixedStubFactory(
            corruptFilename: "shared_corrupt.sqlite",
            startTimestamp: Self.baseTimestamp,
            healthyCandles: healthyCandles
        )
        let memCoord = TrainingSessionCoordinator(
            dbFactory: factory,
            recordRepo: memRecords,
            pendingRepo: memPending,
            pendingReplayRepo: memReplay,
            reviewArchiveRepo: memReviewArchive,
            finalization: InMemorySessionFinalizationPort(ledger: ledger, records: memRecords, pending: memPending),
            settingsDAO: memSettingsDAO,
            cache: memCache,
            settings: memSettings
        )
        let memAcceptance = DownloadAcceptanceRunner(
            api: DefaultAPIClient(baseURL: URL(string: "http://127.0.0.1")!),
            cache: memCache,
            dbFactory: factory,
            journal: InMemoryAcceptanceJournalDAO(),
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: DefaultTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let memRouter = AppRouter(
            coordinator: memCoord,
            settings: memSettings,
            acceptance: memAcceptance,
            recordRepo: memRecords,
            pendingRepo: memPending,
            cache: memCache
        )

        await memRouter.loadHome()
        #expect(memRouter.homeContent.isResuming == true)

        memPending.failNextClearPending = .persistence(.ioError("transient"))
        await memRouter.review(id: sharedRecId)
        #expect(memRouter.errorMessage != nil)
        #expect(memCache.listAvailable().map(\.filename).contains("shared_corrupt.sqlite"))
        #expect(try memPending.loadPending() != nil)
        #expect(memRouter.homeContent.isResuming == true)

        // Retry via Continue Training after transient DB error clears: cleans pending, evicts corrupt file, and refreshes Home.
        await memRouter.continueTraining()
        #expect(memRouter.activeTraining == nil)
        #expect(memCache.listAvailable().map(\.filename) == ["healthy_sibling.sqlite"])
        #expect(try memPending.loadPending() == nil)
        #expect(memRouter.homeContent.isResuming == false)
        #expect(memRouter.homeContent.hasCachedSets == true)
        #expect(memRouter.homeContent.primaryActionLabel == "开始训练")

        await memRouter.startTraining()
        #expect(memRouter.activeTraining != nil)
        await memCoord.endSession()
    }

    @Test("双槽原子淘汰：replay/continue 任一路撞坏共享文件均原子清双槽；第二仓失败时回滚；刷新失败保留首页快照")
    func dualSlotAtomicEviction_replayAndContinueFirst_andSnapshotPreservingRefresh() async throws {
        func makeCorruptSharedFile(
            in cache: DefaultFileSystemCacheManager,
            stockCode: String,
            filename: String
        ) throws -> (file: TrainingSetFile, cleanup: () -> Void) {
            var badOpts = TrainingSetSQLiteFixture.ConfigOptions()
            badOpts.userVersion = 2
            badOpts.meta = TrainingSetMeta(
                stockCode: stockCode,
                stockName: "双槽共享坏股",
                startDatetime: Self.baseTimestamp,
                endDatetime: Self.baseTimestamp + 7 * 180
            )
            let m3 = (0..<8).map { i in (Self.baseTimestamp + Int64(i) * 180, Optional(i), i) }
            badOpts.candles = [
                (.m3, m3),
                (.m15, [(Self.baseTimestamp + 7 * 180, nil, 7)]),
                (.m60, [(Self.baseTimestamp + 3 * 180, nil, 3), (Self.baseTimestamp + 7 * 180, nil, 7)]),
                (.daily, [(1_699_977_600, nil, 99)]),
                (.weekly, [(1_699_804_800, nil, 7)]),
                (.monthly, [(1_698_768_000, nil, 7)]),
            ]
            let (corruptSQLiteURL, cleanupCorrupt) = try TrainingSetSQLiteFixture.make(badOpts)
            let corruptFile = try cache.store(
                downloadedZip: corruptSQLiteURL,
                meta: TrainingSetMetaItem(
                    id: 104,
                    stockCode: stockCode,
                    stockName: "双槽共享坏股",
                    filename: filename,
                    schemaVersion: 2,
                    contentHash: "33333333"
                )
            )
            return (corruptFile, cleanupCorrupt)
        }

        func makeRouterForDisk(
            appDB: DefaultAppDB,
            cache: DefaultFileSystemCacheManager,
            coord: TrainingSessionCoordinator
        ) -> AppRouter {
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
            return AppRouter(
                coordinator: coord,
                settings: settings,
                acceptance: acceptance,
                recordRepo: appDB,
                pendingRepo: appDB,
                cache: cache
            )
        }

        func seedNormalPendingOnly(
            coord: TrainingSessionCoordinator
        ) async throws {
            let seededEngine = try await coord.startNewNormalSession()
            seededEngine.holdOrObserve(panel: .upper)
            try await coord.saveProgress(engine: seededEngine)
            await coord.endSession()
        }

        func pointBothSlotsToCorrupt(
            appDB: DefaultAppDB,
            appDBURL: URL,
            recordId: Int64,
            corruptFilename: String
        ) throws {
            try Self.executeRawSQL(
                at: appDBURL,
                sql: "UPDATE pending_training SET training_set_filename = ? WHERE id = 1",
                arguments: [corruptFilename]
            )
            let posData = try JSONEncoder().encode(PositionManager())
            try appDB.saveReplay(PendingReplay(
                recordId: recordId,
                trainingSetFilename: corruptFilename,
                globalTickIndex: 1,
                upperPeriod: .m60,
                lowerPeriod: .daily,
                positionData: posData,
                cashBalance: 100_000,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                tradeOperations: [],
                lossy: LossyDrawingArray(elements: []),
                startedAt: 1,
                accumulatedCapital: 100_000,
                drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
            ))
        }

        // Sub-case A1: Replay-first when BOTH pending_training & pending_replay share corrupt_dual_a.zip.
        do {
            let appDBURL = try AppDBFixture.makeFreshDB()
            defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
            let cacheRoot = CacheFixture.makeTempCacheRoot()
            defer { CacheFixture.cleanup(cacheRoot) }

            let appDB = try DefaultAppDB(dbPath: appDBURL)
            let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let (healthyFile, cleanupHealthy) = try Self.makeHealthyTrainingSetFile(in: cache)
            defer { cleanupHealthy() }
            try appDB.resetAllTrainingProgress(toCapital: 100_000)
            let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
            try await seedNormalPendingOnly(coord: coord)

            let (corruptFile, cleanupCorrupt) = try makeCorruptSharedFile(
                in: cache, stockCode: "600004", filename: "corrupt_dual_a.zip")
            defer { cleanupCorrupt() }
            let recordId = try Self.seedRecord(appDB: appDB, filename: corruptFile.filename, stockCode: "600004")
            try pointBothSlotsToCorrupt(
                appDB: appDB, appDBURL: appDBURL,
                recordId: recordId, corruptFilename: corruptFile.filename
            )
            let router = makeRouterForDisk(appDB: appDB, cache: cache, coord: coord)
            await router.loadHome()
            #expect(router.homeContent.isResuming == true)
            #expect(coord.replaySlotRecordId() == recordId)

            await router.replay(id: recordId)
            #expect(router.activeTraining == nil)
            #expect(router.errorMessage != nil)
            #expect(!FileManager.default.fileExists(atPath: corruptFile.localURL.path))
            #expect(FileManager.default.fileExists(atPath: healthyFile.localURL.path))
            #expect(cache.listAvailable().map(\.filename) == [healthyFile.filename])
            let remainingPendingA1 = try appDB.loadPending()
            let remainingReplayA1 = try appDB.loadReplay()
            #expect(remainingPendingA1 == nil)
            #expect(remainingReplayA1 == nil)
            #expect(coord.replaySlotRecordId() == nil)
            #expect(router.homeContent.isResuming == false)
            #expect(router.homeContent.hasCachedSets == true)
            #expect(router.homeContent.primaryActionLabel == "开始训练")

            await router.startTraining()
            #expect(router.activeTraining != nil)
            await coord.endSession()
        }

        // Sub-case A2: Continue-first inverse when BOTH slots share corrupt_dual_b.zip + SQLite rollback proof.
        do {
            let appDBURL = try AppDBFixture.makeFreshDB()
            defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
            let cacheRoot = CacheFixture.makeTempCacheRoot()
            defer { CacheFixture.cleanup(cacheRoot) }

            let appDB = try DefaultAppDB(dbPath: appDBURL)
            let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let (healthyFile, cleanupHealthy) = try Self.makeHealthyTrainingSetFile(in: cache)
            defer { cleanupHealthy() }
            try appDB.resetAllTrainingProgress(toCapital: 100_000)
            let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
            try await seedNormalPendingOnly(coord: coord)

            let (corruptFile, cleanupCorrupt) = try makeCorruptSharedFile(
                in: cache, stockCode: "600005", filename: "corrupt_dual_b.zip")
            defer { cleanupCorrupt() }
            let recordId = try Self.seedRecord(appDB: appDB, filename: corruptFile.filename, stockCode: "600005")
            try pointBothSlotsToCorrupt(
                appDB: appDB, appDBURL: appDBURL,
                recordId: recordId, corruptFilename: corruptFile.filename
            )

            // Verify DefaultAppDB.clearPendingSlots rolls back BOTH tables atomically if second DELETE fails.
            try Self.executeRawSQL(
                at: appDBURL,
                sql: """
                CREATE TRIGGER abort_replay_delete BEFORE DELETE ON pending_replay
                BEGIN
                    SELECT RAISE(ABORT, 'simulated replay delete failure');
                END;
                """,
                arguments: []
            )
            #expect(throws: (any Error).self) {
                try appDB.clearPendingSlots(matchingFilename: corruptFile.filename)
            }
            #expect(try appDB.loadPending()?.trainingSetFilename == corruptFile.filename)
            #expect(try appDB.loadReplay()?.trainingSetFilename == corruptFile.filename)
            try Self.executeRawSQL(at: appDBURL, sql: "DROP TRIGGER abort_replay_delete", arguments: [])

            let router = makeRouterForDisk(appDB: appDB, cache: cache, coord: coord)
            await router.loadHome()
            #expect(router.homeContent.isResuming == true)

            await router.continueTraining()
            #expect(router.activeTraining == nil)
            #expect(router.errorMessage == nil)
            #expect(!FileManager.default.fileExists(atPath: corruptFile.localURL.path))
            #expect(cache.listAvailable().map(\.filename) == [healthyFile.filename])
            let remainingPendingA2 = try appDB.loadPending()
            let remainingReplayA2 = try appDB.loadReplay()
            #expect(remainingPendingA2 == nil)
            #expect(remainingReplayA2 == nil)
            #expect(coord.replaySlotRecordId() == nil)
            #expect(router.homeContent.isResuming == false)
            #expect(router.homeContent.hasCachedSets == true)
            #expect(router.homeContent.primaryActionLabel == "开始训练")

            await router.startTraining()
            #expect(router.activeTraining != nil)
            await coord.endSession()
        }

        // Sub-case B & C: Compensating rollback when second separate repo fails + Home snapshot preservation.
        struct DualStubFactory: TrainingSetDBFactory {
            let corruptFilename: String
            func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader {
                if file.lastPathComponent.contains(corruptFilename) {
                    throw AppError.persistence(.dbCorrupted)
                }
                throw AppError.trainingSet(.fileNotFound)
            }
        }
        let ledger2 = InMemoryAppLedger(initialCapital: 100_000)
        let memRecords = InMemoryRecordRepository(ledger: ledger2)
        let sharedRecId = try memRecords.insertRecord(
            TrainingRecord(
                id: nil, trainingSetFilename: "shared_corrupt.sqlite", createdAt: 1,
                stockCode: "600006", stockName: "回滚测试股", startYear: 2023, startMonth: 11,
                totalCapital: 100_000, profit: 0, returnRate: 0, maxDrawdown: 0,
                buyCount: 0, sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                finalTick: 7
            ),
            ops: [], drawings: []
        )
        let memPending = InMemoryPendingTrainingRepository()
        let savedPending = PendingTraining(
            trainingSetFilename: "shared_corrupt.sqlite",
            globalTickIndex: 1, upperPeriod: .m60, lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [], lossy: LossyDrawingArray(elements: []), startedAt: 1,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "dual-rollback-session"
        ).withEpoch(id: 1, revision: 1)
        try memPending.savePending(savedPending)
        let memReplay = InMemoryPendingReplayRepository()
        try memReplay.saveReplay(PendingReplay(
            recordId: sharedRecId,
            trainingSetFilename: "shared_corrupt.sqlite",
            globalTickIndex: 1, upperPeriod: .m60, lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [], lossy: LossyDrawingArray(elements: []), startedAt: 1,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        ))
        let memCache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: memPending,
                pendingReplay: memReplay
            )
        )
        memCache._seedForTesting([
            TrainingSetFile(id: 1, filename: "shared_corrupt.sqlite",
                            localURL: URL(fileURLWithPath: "/tmp/shared_corrupt.sqlite"),
                            schemaVersion: 2, lastAccessedAt: 10, downloadedAt: 10),
        ])
        final class ThrowingMarkersArchiveProxy: ReviewArchiveRepository, @unchecked Sendable {
            let base: InMemoryReviewArchiveRepository
            var failNextLoadMarkers: AppError?
            init(base: InMemoryReviewArchiveRepository) { self.base = base }
            func loadArchive(recordId: Int64) throws -> ReviewArchive? { try base.loadArchive(recordId: recordId) }
            func loadWorking(recordId: Int64) throws -> ReviewWorking? { try base.loadWorking(recordId: recordId) }
            func loadSaved(recordId: Int64) throws -> [DrawingObject]? { try base.loadSaved(recordId: recordId) }
            func loadSavedLossy(recordId: Int64) throws -> (lossy: LossyDrawingArray, hiddenIds: [DrawingID], unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry])? {
                try base.loadSavedLossy(recordId: recordId)
            }
            func saveWorking(recordId: Int64, stepTick: Int, lossy: LossyDrawingArray, hiddenOriginalIds: [DrawingID], unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]) throws {
                try base.saveWorking(recordId: recordId, stepTick: stepTick, lossy: lossy, hiddenOriginalIds: hiddenOriginalIds, unknownTopLevel: unknownTopLevel)
            }
            func commitSaved(recordId: Int64, lossy: LossyDrawingArray, hiddenOriginalIds: [DrawingID], unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]) throws {
                try base.commitSaved(recordId: recordId, lossy: lossy, hiddenOriginalIds: hiddenOriginalIds, unknownTopLevel: unknownTopLevel)
            }
            func clearWorking(recordId: Int64) throws { try base.clearWorking(recordId: recordId) }
            func clearSaved(recordId: Int64) throws { try base.clearSaved(recordId: recordId) }
            func clearArchive(recordId: Int64) throws { try base.clearArchive(recordId: recordId) }
            func loadMarkers() throws -> [Int64: ReviewMarker] {
                if let e = failNextLoadMarkers { failNextLoadMarkers = nil; throw e }
                return try base.loadMarkers()
            }
            func reviewMarker(recordId: Int64) throws -> ReviewMarker { try base.reviewMarker(recordId: recordId) }
        }

        let memReviewArchive = InMemoryReviewArchiveRepository()
        try memReviewArchive.commitSaved(
            recordId: sharedRecId,
            lossy: LossyDrawingArray(elements: []),
            hiddenOriginalIds: [],
            unknownTopLevel: []
        )
        let archiveProxy = ThrowingMarkersArchiveProxy(base: memReviewArchive)
        let memSettingsDAO = InMemorySettingsDAO()
        ledger2.attach(
            pending: memPending,
            replay: memReplay,
            review: memReviewArchive,
            settingsDAO: memSettingsDAO
        )
        let memSettings = SettingsStore(settingsDAO: memSettingsDAO, resetPort: nil)
        let stubFactory = DualStubFactory(corruptFilename: "shared_corrupt.sqlite")
        let memCoord = TrainingSessionCoordinator(
            dbFactory: stubFactory,
            recordRepo: memRecords,
            pendingRepo: memPending,
            pendingReplayRepo: memReplay,
            reviewArchiveRepo: archiveProxy,
            finalization: InMemorySessionFinalizationPort(records: memRecords, pending: memPending),
            settingsDAO: memSettingsDAO,
            cache: memCache,
            settings: memSettings
        )
        let memAcceptance = DownloadAcceptanceRunner(
            api: DefaultAPIClient(baseURL: URL(string: "http://127.0.0.1")!),
            cache: memCache,
            dbFactory: stubFactory,
            journal: InMemoryAcceptanceJournalDAO(),
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: DefaultTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let memRouter = AppRouter(
            coordinator: memCoord,
            settings: memSettings,
            acceptance: memAcceptance,
            recordRepo: memRecords,
            pendingRepo: memPending,
            cache: memCache
        )

        await memRouter.loadHome()
        let snapshotBefore = memRouter.homeContent
        #expect(snapshotBefore.isResuming == true)
        #expect(snapshotBefore.rows.count == 1)
        #expect(snapshotBefore.rows.first?.reviewMarker == .saved)

        // Sub-case B: split non-atomic repos matching BOTH slots fail BEFORE clearing either slot (zero partial mutations).
        await #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try await memCoord.review(recordId: sharedRecId)
        }
        #expect(memCache.listAvailable().map(\.filename) == ["shared_corrupt.sqlite"])
        #expect(try memPending.loadPending() == savedPending)
        #expect(try memReplay.loadReplay() != nil)

        // Sub-case C: error-path refresh failure (both pendingRepo and badge read errors) preserves full Home snapshot & exact route error!
        var expectedRouteMessage = ""
        do {
            _ = try memRecords.loadRecordBundle(id: 9999)
        } catch {
            expectedRouteMessage = (error as? AppError)?.userMessage ?? "操作失败"
        }
        #expect(!expectedRouteMessage.isEmpty)
        #expect(expectedRouteMessage != AppError.persistence(.ioError("refresh read failed")).userMessage)

        memPending.failNextLoadPending = .persistence(.ioError("refresh read failed"))
        await memRouter.review(id: 9999)
        #expect(memPending.failNextLoadPending == nil)
        #expect(memRouter.homeContent == snapshotBefore)
        #expect(memRouter.errorMessage == expectedRouteMessage)

        memRouter.clearError()
        archiveProxy.failNextLoadMarkers = .persistence(.ioError("badge read failed"))
        await memRouter.review(id: 9999)
        #expect(archiveProxy.failNextLoadMarkers == nil)
        #expect(memRouter.homeContent == snapshotBefore)
        #expect(memRouter.homeContent.rows.first?.reviewMarker == .saved)
        #expect(memRouter.errorMessage == expectedRouteMessage)
    }

    @Test("v3 (.m1) 磁盘坏头恢复：损坏已存 v3 header 后，pickRandom 只选健康 v2，resumePending fail-closed 保住待续档与文件并仅降级安装态；Raw CAS 显式丢弃后可使用健康 v2")
    func corruptV3HeaderOnDisk_resumePendingPreservesSlotDemotesV3AndPreservesHealthyV2Sibling() async throws {
        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)

        // 先构造并存入 9 周期合法 v3 文件（id=142, filename="shared_gen.zip"）
        var v3Opts = TrainingSetSQLiteFixture.ConfigOptions()
        v3Opts.userVersion = 3
        v3Opts.meta = TrainingSetMeta(
            stockCode: "600001",
            stockName: "v3同代恢复测试",
            startDatetime: Self.baseTimestamp,
            endDatetime: Self.baseTimestamp + 7 * 60
        )
        let m1 = (0..<8).map { i in (Self.baseTimestamp + Int64(i) * 60, Optional(i), i) }
        let tLast = Self.baseTimestamp + 7 * 60
        v3Opts.candles = [
            (.m1, m1),
            (.m3, [(Self.baseTimestamp + 2 * 60, nil, 2), (tLast, nil, 7)]),
            (.m5, [(Self.baseTimestamp + 4 * 60, nil, 4), (tLast, nil, 7)]),
            (.m15, [(tLast, nil, 7)]),
            (.m30, [(tLast, nil, 7)]),
            (.m60, [(tLast, nil, 7)]),
            (.daily, [(1_699_977_600, nil, 7)]),
            (.weekly, [(1_699_804_800, nil, 7)]),
            (.monthly, [(1_698_768_000, nil, 7)]),
        ]
        let (v3SQLiteURL, cleanupV3) = try TrainingSetSQLiteFixture.make(v3Opts)
        defer { cleanupV3() }
        let v3File = try cache.store(
            downloadedZip: v3SQLiteURL,
            meta: TrainingSetMetaItem(
                id: 142,
                stockCode: "600001",
                stockName: "v3同代恢复测试",
                filename: "shared_gen.zip",
                schemaVersion: 3,
                contentHash: "33333333"
            )
        )

        try appDB.resetAllTrainingProgress(toCapital: 100_000)
        let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
        let seededEngine = try await coord.startNewNormalSession()
        seededEngine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: seededEngine)
        await coord.endSession()
        let savedPending = try #require(try appDB.loadPending())
        #expect(savedPending.trainingSetFilename == v3File.filename)
        #expect(savedPending.trainingSetSchemaVersion == 3)

        // 再存入同 id / 同 filename 的健康 v2 兄弟文件
        var v2Opts = TrainingSetSQLiteFixture.ConfigOptions()
        v2Opts.userVersion = 2
        v2Opts.meta = TrainingSetMeta(
            stockCode: "600001",
            stockName: "v2同代兄弟",
            startDatetime: Self.baseTimestamp,
            endDatetime: Self.baseTimestamp + 7 * 180
        )
        let m3 = (0..<8).map { i in (Self.baseTimestamp + Int64(i) * 180, Optional(i), i) }
        v2Opts.candles = [
            (.m3, m3),
            (.m15, [(Self.baseTimestamp + 7 * 180, nil, 7)]),
            (.m60, [(Self.baseTimestamp + 3 * 180, nil, 3), (Self.baseTimestamp + 7 * 180, nil, 7)]),
            (.daily, [(1_699_977_600, nil, 7)]),
            (.weekly, [(1_699_804_800, nil, 7)]),
            (.monthly, [(1_698_768_000, nil, 7)]),
        ]
        let (v2SQLiteURL, cleanupV2) = try TrainingSetSQLiteFixture.make(v2Opts)
        defer { cleanupV2() }
        let v2File = try cache.store(
            downloadedZip: v2SQLiteURL,
            meta: TrainingSetMetaItem(
                id: 142,
                stockCode: "600001",
                stockName: "v2同代兄弟",
                filename: "shared_gen.zip",
                schemaVersion: 2,
                contentHash: "22222222"
            )
        )

        // 磁盘上破坏 v3 SQLite 头部字节（使 PRAGMA user_version 不可读）
        try Data("CORRUPTED_HEADER_BYTES".utf8).write(to: v3File.localURL, options: .atomic)

        // listAvailable 保留基于路径的 v3 身份用于恢复清理；pickRandom 绝不选中损坏的 v3
        #expect(Set(cache.listAvailable().map(\.schemaVersion)) == [2, 3])
        for _ in 0..<10 {
            #expect(cache.pickRandom()?.schemaVersion == 2)
        }

        // resumePending 必须 fail-closed 抛错（Task 4 .m1 绝不隐式清槽/返 nil/删保护文件），仅降级 v3 安装态并保住健康 v2 兄弟
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        let preservedPending = try #require(try appDB.loadPending())
        #expect(preservedPending.sessionKey == savedPending.sessionKey)
        let v3BindingAfter = try #require(try appDB.fetchBinding(logicalFilename: v3File.filename, schemaVersion: 3))
        #expect(v3BindingAfter.bindingState == .bound)
        #expect(v3BindingAfter.boundSha256 == v3File.contentSha256)
        #expect(v3BindingAfter.isInstalled == false)
        #expect(v3BindingAfter.hasLocalOwner == false)
        #expect(FileManager.default.fileExists(atPath: v3File.localURL.path))
        #expect(FileManager.default.fileExists(atPath: v2File.localURL.path))
        #expect(cache.listAvailable().map(\.schemaVersion) == [2])
        for _ in 0..<10 {
            #expect(cache.pickRandom()?.schemaVersion == 2)
        }

        // 操作员经 Raw CAS 显式弃档 + 启动 GC 清掉未引用坏包后，健康 v2 兄弟可合法新开训练
        let diag = try #require(try appDB.inspectPendingTrainingDiagnostic())
        #expect(try appDB.clearPending(ifCASToken: diag.casToken) == true)
        try cache.adoptLegacyCachesAndRunGC()
        #expect(!FileManager.default.fileExists(atPath: v3File.localURL.path))
        let recoveredEngine = try await coord.startNewNormalSession()
        await coord.endSession()
        #expect(recoveredEngine.allCandles[.m3]?.count == 8)
        #expect(recoveredEngine.tick.maxTick == 7)
    }

    private static func makeV3FixtureOptions(
        stockName: String,
        emptyKlines: Bool = false
    ) -> TrainingSetSQLiteFixture.ConfigOptions {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = 3
        opts.meta = TrainingSetMeta(
            stockCode: "600001",
            stockName: stockName,
            startDatetime: Self.baseTimestamp,
            endDatetime: Self.baseTimestamp + 7 * 60
        )
        if emptyKlines {
            opts.candles = []
            return opts
        }
        let m1 = (0..<8).map { i in (Self.baseTimestamp + Int64(i) * 60, Optional(i), i) }
        let tLast = Self.baseTimestamp + 7 * 60
        opts.candles = [
            (.m1, m1),
            (.m3, [(Self.baseTimestamp + 2 * 60, nil, 2), (tLast, nil, 7)]),
            (.m5, [(Self.baseTimestamp + 4 * 60, nil, 4), (tLast, nil, 7)]),
            (.m15, [(tLast, nil, 7)]),
            (.m30, [(tLast, nil, 7)]),
            (.m60, [(tLast, nil, 7)]),
            (.daily, [(1_699_977_600, nil, 7)]),
            (.weekly, [(1_699_804_800, nil, 7)]),
            (.monthly, [(1_698_768_000, nil, 7)]),
        ]
        return opts
    }

    @Test("v3 (.m1) 活跃局磁盘损坏：header 损坏时安全退出报告 .unreadable 且活跃租约阻止降级；endSession 释放租约后 resumePending fail-closed 仅降级安装态并保槽/同 SHA 修复可续")
    @MainActor
    func corruptV3HeaderWhileSessionActive_safeExitReportsUnreadable_andAfterReleaseDemotesWithoutDeletingSlot() async throws {
        try await assertUnreadableActiveV3SafeExitPreservesSessionAndDemotesOnResume(
            stockName: "v3活跃局损坏测试",
            filename: "active_v3_corrupt.zip",
            id: 143,
            corruptDiskFile: { targetURL in
                try Data("CORRUPTED_HEADER_BYTES".utf8).write(to: targetURL, options: .atomic)
            }
        )
    }

    @Test("v3 (.m1) 活跃局 K 线空表：header/meta 完好但 klines 为空时安全退出仍报告 .unreadable 且活跃租约阻止降级；释放租约后 resumePending fail-closed 仅降级并保槽")
    @MainActor
    func emptyV3KlinesWhileSessionActive_safeExitReportsUnreadable_andAfterReleaseDemotesWithoutDeletingSlot() async throws {
        let (emptyKlinesSQLiteURL, cleanupEmpty) = try TrainingSetSQLiteFixture.make(
            Self.makeV3FixtureOptions(stockName: "v3空K线测试", emptyKlines: true)
        )
        defer { cleanupEmpty() }

        // 先确认 openAndVerify 本身放行（header + meta + klines 列完整），确证缺陷曾真实存在
        let precheckReader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: emptyKlinesSQLiteURL,
            expectedSchemaVersion: 3
        )
        precheckReader.close()

        let emptyBytes = try Data(contentsOf: emptyKlinesSQLiteURL)
        try await assertUnreadableActiveV3SafeExitPreservesSessionAndDemotesOnResume(
            stockName: "v3空K线测试",
            filename: "active_v3_empty_klines.zip",
            id: 144,
            corruptDiskFile: { targetURL in
                try emptyBytes.write(to: targetURL, options: .atomic)
            }
        )
    }

    @MainActor
    private func assertUnreadableActiveV3SafeExitPreservesSessionAndDemotesOnResume(
        stockName: String,
        filename: String,
        id: Int,
        corruptDiskFile: (URL) throws -> Void
    ) async throws {
        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }

        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let (v3SQLiteURL, cleanupV3) = try TrainingSetSQLiteFixture.make(
            Self.makeV3FixtureOptions(stockName: stockName)
        )
        defer { cleanupV3() }
        let v3File = try cache.store(
            downloadedZip: v3SQLiteURL,
            meta: TrainingSetMetaItem(
                id: id,
                stockCode: "600001",
                stockName: stockName,
                filename: filename,
                schemaVersion: 3,
                contentHash: "44444444"
            )
        )

        try appDB.resetAllTrainingProgress(toCapital: 100_000)
        let coord = Self.makeCoordinator(appDB: appDB, cache: cache)
        let engine = try await coord.startNewNormalSession()
        engine.holdOrObserve(panel: .upper)
        try await coord.saveProgress(engine: engine)
        #expect(coord.pendingCheckpointStatus(for: engine) == .usable)
        let savedPendingBefore = try #require(try appDB.loadPending())

        try corruptDiskFile(v3File.localURL)
        #expect(coord.pendingCheckpointStatus(for: engine) == .unreadable)

        // 活跃 reader 持有租约期间，安全退出报告 .unreadable 且降级请求被拒绝（安装态/字节/槽位均原封不动）
        #expect(throws: AppError.self) {
            _ = try cache.evictCorruptBoundSlot(
                filename: v3File.filename,
                schemaVersion: 3,
                expectedSha256: v3File.contentSha256,
                dbFactory: DefaultTrainingSetDBFactory()
            )
        }
        let outcome = await TrainingSessionLifecycle(engine: engine, coordinator: coord).exitPreservingProgress()
        #expect(outcome == .cannotPreserve(reason: .unreadable))
        #expect(coord.activeEngine === engine)
        #expect(try appDB.fetchBinding(logicalFilename: v3File.filename, schemaVersion: 3)?.isInstalled == true)
        #expect(try appDB.loadPending()?.sessionKey == savedPendingBefore.sessionKey)
        #expect(FileManager.default.fileExists(atPath: v3File.localURL.path))

        // endSession 释放 reader 后，resumePending fail-closed 抛错且仅降级安装态（保槽、保 bound_sha256、不删保护文件）
        await coord.endSession()
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(try appDB.loadPending()?.sessionKey == savedPendingBefore.sessionKey)
        let demotedBinding = try #require(try appDB.fetchBinding(logicalFilename: v3File.filename, schemaVersion: 3))
        #expect(demotedBinding.bindingState == .bound)
        #expect(demotedBinding.boundSha256 == v3File.contentSha256)
        #expect(demotedBinding.isInstalled == false)
        #expect(demotedBinding.hasLocalOwner == false)
        #expect(cache.listAvailable().isEmpty)
        #expect(FileManager.default.fileExists(atPath: v3File.localURL.path))

        // 无租约下同 SHA 重新写入合法文件后，恢复可续
        _ = try cache.store(
            downloadedZip: v3SQLiteURL,
            meta: TrainingSetMetaItem(
                id: id,
                stockCode: "600001",
                stockName: stockName,
                filename: filename,
                schemaVersion: 3,
                contentHash: "44444444"
            )
        )
        let repairedEngine = try await coord.resumePending()
        #expect(repairedEngine != nil)
        await coord.endSession()
    }
}
#endif
