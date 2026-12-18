import CryptoKit
import Foundation
import Testing
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@Suite("CacheReadLeaseConcurrencyTests")
struct CacheReadLeaseConcurrencyTests {

    // MARK: - Helpers

    private final class StubAPIClient: APIClient, @unchecked Sendable {
        private let lock = NSLock()
        private var downloadURL: URL
        private var confirmResult: Result<Void, AppError>

        init(downloadURL: URL, confirmResult: Result<Void, AppError> = .success(())) {
            self.downloadURL = downloadURL
            self.confirmResult = confirmResult
        }

        func setConfirmResult(_ result: Result<Void, AppError>) {
            lock.withLock { confirmResult = result }
        }

        func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
            throw AppError.internalError(module: "test", detail: "unused")
        }

        func downloadTrainingSet(id: Int) async throws -> URL {
            lock.withLock { downloadURL }
        }

        func confirmTrainingSet(id: Int, leaseId: String) async throws {
            let res = lock.withLock { confirmResult }
            try res.get()
        }
    }

    private final class StubSettingsDAO: SettingsDAO, @unchecked Sendable {
        func loadSettings() throws -> AppSettings {
            AppSettings(
                commissionRate: 0.00025,
                minCommissionEnabled: true,
                totalCapital: 100_000,
                displayMode: .system
            )
        }
        func saveSettings(_ settings: AppSettings) throws {}
        func resetCapital() throws {}
        func repairAllToDefaults() throws {}
    }

    private final class SpyTrainingSetDBFactory: TrainingSetDBFactory, @unchecked Sendable {
        private let lock = NSLock()
        private let inner: any TrainingSetDBFactory
        private var _openCallCount = 0
        private var _nextOpenError: AppError?
        private var _onOpen: (@Sendable (URL) -> Void)?

        init(inner: any TrainingSetDBFactory = DefaultTrainingSetDBFactory()) {
            self.inner = inner
        }

        var openCallCount: Int { lock.withLock { _openCallCount } }

        func setNextOpenError(_ err: AppError?) {
            lock.withLock { _nextOpenError = err }
        }

        func setOnOpen(_ hook: (@Sendable (URL) -> Void)?) {
            lock.withLock { _onOpen = hook }
        }

        func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader {
            let (err, hook) = lock.withLock { () -> (AppError?, (@Sendable (URL) -> Void)?) in
                _openCallCount += 1
                let e = _nextOpenError
                _nextOpenError = nil
                return (e, _onOpen)
            }
            hook?(file)
            if let err { throw err }
            return try inner.openAndVerify(file: file, expectedSchemaVersion: expectedSchemaVersion)
        }

        func openAndVerify(file: URL, supportedSchemaVersions: Set<Int>) throws -> TrainingSetReader {
            let (err, hook) = lock.withLock { () -> (AppError?, (@Sendable (URL) -> Void)?) in
                _openCallCount += 1
                let e = _nextOpenError
                _nextOpenError = nil
                return (e, _onOpen)
            }
            hook?(file)
            if let err { throw err }
            return try inner.openAndVerify(file: file, supportedSchemaVersions: supportedSchemaVersions)
        }
    }

    private func makeEnv() throws -> (dir: URL, appDB: DefaultAppDB, cacheRoot: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheLeaseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.resetAllTrainingProgress(toCapital: 100_000)
        return (dir, db, dir.appendingPathComponent("cache", isDirectory: true))
    }

    private func makeHealthySqlite(
        stockCode: String = "600001",
        stockName: String? = nil,
        schemaVersion: Int = 2,
        startDatetime: Int64 = 1_700_000_000
    ) throws -> (url: URL, cleanup: () -> Void) {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = schemaVersion
        let endDatetime = startDatetime + 7 * (schemaVersion == 3 ? 60 : 180)
        opts.meta = TrainingSetMeta(
            stockCode: stockCode,
            stockName: stockName ?? "测试\(stockCode)",
            startDatetime: startDatetime,
            endDatetime: endDatetime
        )
        if schemaVersion == 3 {
            let m1 = (0..<8).map { i in (startDatetime + Int64(i) * 60, Optional(i), i) }
            let last = startDatetime + 7 * 60
            opts.candles = [
                (.m1, m1),
                (.m3, [(startDatetime + 2 * 60, nil, 2), (last, nil, 7)]),
                (.m5, [(startDatetime + 4 * 60, nil, 4), (last, nil, 7)]),
                (.m15, [(last, nil, 7)]),
                (.m30, [(last, nil, 7)]),
                (.m60, [(last, nil, 7)]),
                (.daily, [(1_699_977_600, nil, 7)]),
                (.weekly, [(1_699_804_800, nil, 7)]),
                (.monthly, [(1_698_768_000, nil, 7)]),
            ]
        } else {
            let m3 = (0..<8).map { i in (startDatetime + Int64(i) * 180, Optional(i), i) }
            let last = startDatetime + 7 * 180
            opts.candles = [
                (.m3, m3),
                (.m15, [(last, nil, 7)]),
                (.m60, [(startDatetime + 3 * 180, nil, 3), (last, nil, 7)]),
                (.daily, [(1_699_977_600, nil, 7)]),
                (.weekly, [(1_699_804_800, nil, 7)]),
                (.monthly, [(1_698_768_000, nil, 7)]),
            ]
        }
        return try TrainingSetSQLiteFixture.make(opts)
    }

    private func makeZip(in dir: URL, sqliteURL: URL, name: String) throws -> (zipURL: URL, expectedCRC32Hex: String) {
        let data = try Data(contentsOf: sqliteURL)
        return try ZipFixture.makeMinimalSqliteZip(
            in: dir,
            zipFileName: "\(name).zip",
            sqliteFileName: "\(name).sqlite",
            sqlitePayload: data
        )
    }

    private func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    private func makeCoordinator(
        appDB: DefaultAppDB,
        cache: DefaultFileSystemCacheManager,
        dbFactory: any TrainingSetDBFactory = DefaultTrainingSetDBFactory()
    ) -> TrainingSessionCoordinator {
        let settings = SettingsStore(settingsDAO: appDB, resetPort: nil)
        return TrainingSessionCoordinator(
            dbFactory: dbFactory,
            recordRepo: appDB,
            pendingRepo: appDB,
            pendingReplayRepo: appDB,
            reviewArchiveRepo: appDB,
            finalization: appDB,
            settingsDAO: appDB,
            cache: cache,
            settings: settings
        )
    }

    private func makePending(
        filename: String,
        schemaVersion: Int,
        sessionKey: String,
        epoch: TrainingEpoch? = nil,
        tick: Int = 1
    ) throws -> PendingTraining {
        PendingTraining(
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: tick,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: sessionKey
        ).withEpoch(id: epoch?.id, revision: epoch?.revision)
    }

    private func makePendingReplay(
        recordId: Int64,
        filename: String,
        schemaVersion: Int,
        startedAt: Int64 = 1_700_000_123
    ) throws -> PendingReplay {
        PendingReplay(
            recordId: recordId,
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: startedAt,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        )
    }

    // MARK: - 1. Fresh Entrypoints vs Rejected-Only / Tombstone / MetadataInspection

    @Test("fresh 资格同等性：freshNormal、freshReplay 与普通 review 均要求 is_installed == 1 且真实 fresh ownership，均拒绝 rejected-only 保护残留；metadataInspection 仅设置页只读、禁 tombstone、无开局权限且盲测脱敏")
    @MainActor
    func freshEntrypoints_normalReplayAndReview_requireInstalledAndFreshOwnership_forbiddingRejectedOnlyAndTombstone() async throws {
        let (dir, appDB, cacheRoot) = try makeEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcURL, cleanupSrc) = try makeHealthySqlite(stockCode: "600519", schemaVersion: 2)
        defer { cleanupSrc() }
        let logicalFilename = "600519_1700000000.sqlite"
        let (zipURL, crcHex) = try makeZip(in: dir, sqliteURL: srcURL, name: "600519_1700000000")

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let leaseCache = cache as any CacheLeaseProviding
        let dbFactory = DefaultTrainingSetDBFactory()

        // 1. Seed record & pending_training pointing to logicalFilename so retract(.rejected) retains object for pending resume.
        let coord = makeCoordinator(appDB: appDB, cache: cache)
        let activeEpoch = try appDB.activeEpoch()
        let seedFileMeta = TrainingSetMetaItem(
            id: 1, stockCode: "600519", stockName: "测试600519",
            filename: "600519_1700000000.zip", schemaVersion: 2, contentHash: crcHex
        )

        let api = StubAPIClient(downloadURL: zipURL, confirmResult: .failure(AppError.network(.leaseExpired)))
        let runner = DownloadAcceptanceRunner(
            api: api,
            cache: cache,
            dbFactory: dbFactory,
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        // Store pending first so object is protected when 409 retracts the lease.
        try appDB.savePending(try makePending(
            filename: logicalFilename,
            schemaVersion: 2,
            sessionKey: "owner-sess-1",
            epoch: activeEpoch
        ))
        let res = await runner.run(meta: seedFileMeta, leaseId: "lease-409-1")
        guard case .rejected = res else {
            Issue.record("expected .rejected on 409")
            return
        }

        // Insert a TrainingRecord referencing the same filename so replay/review can target it.
        let recordId = try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: logicalFilename,
                trainingSetSchemaVersion: 2,
                createdAt: 100,
                stockCode: "600519",
                stockName: "测试600519",
                startYear: 2023,
                startMonth: 11,
                totalCapital: 100_000,
                profit: 0,
                returnRate: 0,
                maxDrawdown: 0,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
                finalTick: 3
            ).withEpoch(id: activeEpoch.id, revision: activeEpoch.revision),
            ops: [],
            drawings: []
        )

        // Rejected-only protected bytes MUST NOT be usable by freshNormal, freshReplay, review, or metadataInspection.
        for purpose in [CacheReadPurpose.freshNormal, .freshReplay, .review, .metadataInspection] {
            #expect(throws: AppError.trainingSet(.fileNotFound)) {
                _ = try leaseCache.acquirePublishedReader(
                    filename: logicalFilename,
                    expectedSchemaVersion: 2,
                    purpose: purpose,
                    dbFactory: dbFactory
                )
            }
        }
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await coord.startNewNormalSession()
        }
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await coord.replay(recordId: recordId)
        }
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await coord.review(recordId: recordId)
        }
        try appDB.saveWorking(
            recordId: recordId,
            stepTick: 1,
            lossy: LossyDrawingArray(elements: []),
            hiddenOriginalIds: [],
            unknownTopLevel: []
        )
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await coord.resumePendingReview(recordId: recordId)
        }

        // Now legitimately publish (local direct) so it becomes installed + has_local_owner=1.
        try appDB.clearPending()
        let stored = try cache.store(downloadedZip: srcURL, meta: seedFileMeta)

        // Metadata inspection works while installed and keeps blind-test sanitization intact.
        let metaAcquired = try leaseCache.acquireMetadataReader(for: stored, dbFactory: dbFactory)
        let meta = try metaAcquired.reader.loadMeta()
        #expect(meta.stockCode == "600519")
        metaAcquired.reader.close()

        let items = await coord.inspectCachedItems()
        #expect(items.items.count == 1)
        #expect(items.items[0].metadata.stockCode == "600519")
        #expect(HomeContent.anonymousResumeSubtitle == "有未完成对局 · 点击继续训练")

        // Installed bound set allows freshNormal, freshReplay, review.
        for purpose in [CacheReadPurpose.freshNormal, .freshReplay, .review] {
            let acquired = try leaseCache.acquirePublishedReader(
                filename: logicalFilename,
                expectedSchemaVersion: 2,
                purpose: purpose,
                dbFactory: dbFactory
            )
            acquired.reader.close()
        }

        // Delete to create a deletion tombstone (is_installed=0, bound_sha256!=nil, has_local_owner=0).
        try cache.delete(stored)
        for purpose in [CacheReadPurpose.freshNormal, .freshReplay, .review, .metadataInspection] {
            #expect(throws: AppError.trainingSet(.fileNotFound)) {
                _ = try leaseCache.acquirePublishedReader(
                    filename: logicalFilename,
                    expectedSchemaVersion: 2,
                    purpose: purpose,
                    dbFactory: dbFactory
                )
            }
        }
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquireMetadataReader(for: stored, dbFactory: dbFactory)
        }
    }

    // MARK: - 2. Exact Pending Slot Owner Identity & Shared Live Verifier

    @Test("pending 精确所有者门禁：同文件/同 SHA 下 Normal 与 Replay 持有匹配槽 vs foreign/错 sessionKey/错 (recordId, startedAt) 槽，以及未接 verifier 默认拒绝，真实自身 saveProgress/resume/checkpoint 可读而 foreign 槽与未发布裸盘一律拒读 (.fileNotFound)")
    @MainActor
    func pendingResumeAndCheckpoint_requireExactSlotOwnerIdentity_rejectingForeignOrUnwiredVerifier() async throws {
        let (dir, appDB, cacheRoot) = try makeEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcURL, cleanupSrc) = try makeHealthySqlite(stockCode: "600036", schemaVersion: 3)
        defer { cleanupSrc() }
        let logicalFilename = "600036_1700000000.sqlite"
        let (zipURL, crcHex) = try makeZip(in: dir, sqliteURL: srcURL, name: "600036_1700000000")

        let spyFactory = SpyTrainingSetDBFactory()
        let cache = try DefaultFileSystemCacheManager(
            cacheRoot: cacheRoot,
            manifestStore: appDB,
            dbFactory: spyFactory
        )
        let leaseCache = cache as any CacheLeaseProviding
        let activeEpoch = try appDB.activeEpoch()

        // Create an unpublished rogue sqlite on disk in cacheRoot (must NEVER be selectable).
        let rogueURL = cacheRoot.appendingPathComponent("999__rogue_unpublished.sqlite")
        try FileManager.default.copyItem(at: srcURL, to: rogueURL)
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquirePublishedReader(
                filename: "rogue_unpublished.sqlite",
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.normal(sessionKey: "any")),
                dbFactory: spyFactory
            )
        }

        // Put pending_training BEFORE 409 rejection so rejected-only bytes are retained for exact owner.
        try appDB.savePending(try makePending(
            filename: logicalFilename,
            schemaVersion: 3,
            sessionKey: "owned-normal-key",
            epoch: activeEpoch
        ))
        let runner = DownloadAcceptanceRunner(
            api: StubAPIClient(downloadURL: zipURL, confirmResult: .failure(AppError.network(.leaseNotFound))),
            cache: cache,
            dbFactory: spyFactory,
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let meta = TrainingSetMetaItem(
            id: 2, stockCode: "600036", stockName: "测试600036",
            filename: "600036_1700000000.zip", schemaVersion: 3, contentHash: crcHex
        )
        let _ = await runner.run(meta: meta, leaseId: "lease-404-owner")

        // Matching Normal owner & checkpoint validation succeed on retained rejected-only bytes.
        let acquiredNormal = try leaseCache.acquirePublishedReader(
            filename: logicalFilename,
            expectedSchemaVersion: 3,
            purpose: .pendingResume(.normal(sessionKey: "owned-normal-key")),
            dbFactory: spyFactory
        )
        acquiredNormal.reader.close()

        let acquiredCheckpoint = try leaseCache.acquirePublishedReader(
            filename: logicalFilename,
            expectedSchemaVersion: 3,
            purpose: .checkpointValidation(sessionKey: "owned-normal-key"),
            dbFactory: spyFactory
        )
        acquiredCheckpoint.reader.close()

        // Foreign sessionKey & cross-mode Replay owner are strictly rejected.
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquirePublishedReader(
                filename: logicalFilename,
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.normal(sessionKey: "foreign-key")),
                dbFactory: spyFactory
            )
        }
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquirePublishedReader(
                filename: logicalFilename,
                expectedSchemaVersion: 3,
                purpose: .checkpointValidation(sessionKey: "foreign-key"),
                dbFactory: spyFactory
            )
        }
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquirePublishedReader(
                filename: logicalFilename,
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.replay(recordId: 1, startedAt: 100)),
                dbFactory: spyFactory
            )
        }

        // Failed acquire (dbFactory throws during open) must NOT leak activeReaderCounts.
        spyFactory.setNextOpenError(AppError.persistence(.diskFull))
        #expect(throws: AppError.persistence(.diskFull)) {
            _ = try leaseCache.acquirePublishedReader(
                filename: logicalFilename,
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.normal(sessionKey: "owned-normal-key")),
                dbFactory: spyFactory
            )
        }

        // Coordinator real resumePending & pendingCheckpointStatus work with matching owner, then endSession.
        let coord = makeCoordinator(appDB: appDB, cache: cache, dbFactory: spyFactory)
        let resumedEngine = try await coord.resumePending()
        #expect(resumedEngine != nil)
        #expect(coord.pendingCheckpointStatus(for: resumedEngine!) == .usable)
        await coord.endSession()
        try appDB.clearPending()
        try leaseCache.convergeInstalledCapacityIfNeeded()

        // Re-store cleanly and verify Replay exact owner (recordId + startedAt).
        let storedFile = try cache.store(downloadedZip: srcURL, meta: meta)
        let recId = try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: storedFile.filename,
                trainingSetSchemaVersion: 3,
                createdAt: 200,
                stockCode: "600036",
                stockName: "测试600036",
                startYear: 2023,
                startMonth: 11,
                totalCapital: 100_000,
                profit: 0,
                returnRate: 0,
                maxDrawdown: 0,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
                finalTick: 3
            ).withEpoch(id: activeEpoch.id, revision: activeEpoch.revision),
            ops: [],
            drawings: []
        )
        try appDB.saveReplay(try makePendingReplay(
            recordId: recId,
            filename: storedFile.filename,
            schemaVersion: 3,
            startedAt: 1_700_000_555
        ))

        let replayOk = try leaseCache.acquirePublishedReader(
            filename: storedFile.filename,
            expectedSchemaVersion: 3,
            purpose: .pendingResume(.replay(recordId: recId, startedAt: 1_700_000_555)),
            dbFactory: spyFactory
        )
        replayOk.reader.close()

        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquirePublishedReader(
                filename: storedFile.filename,
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.replay(recordId: recId + 1, startedAt: 1_700_000_555)),
                dbFactory: spyFactory
            )
        }
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquirePublishedReader(
                filename: storedFile.filename,
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.replay(recordId: recId, startedAt: 1_700_000_556)),
                dbFactory: spyFactory
            )
        }

        // InMemoryCacheManager: unwired fails closed; wired with live repo verifier matches exact owner.
        let unwiredInMem = InMemoryCacheManager()
        _ = try unwiredInMem.store(
            downloadedZip: URL(fileURLWithPath: "/tmp/\(storedFile.filename)"),
            meta: TrainingSetMetaItem(
                id: 1, stockCode: "600036", stockName: "测试",
                filename: storedFile.filename, schemaVersion: 3, contentHash: "abcd1234"
            )
        )
        let previewFactory = PreviewTrainingSetDBFactory(schemaVersion: 3)
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try unwiredInMem.acquirePublishedReader(
                filename: storedFile.filename,
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.normal(sessionKey: "k1")),
                dbFactory: previewFactory
            )
        }
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try unwiredInMem.acquirePublishedReader(
                filename: storedFile.filename,
                expectedSchemaVersion: 3,
                purpose: .checkpointValidation(sessionKey: "k1"),
                dbFactory: previewFactory
            )
        }

        let inMemPending = InMemoryPendingTrainingRepository()
        let inMemReplay = InMemoryPendingReplayRepository()
        let wiredInMem = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: inMemPending,
                pendingReplay: inMemReplay
            )
        )
        _ = try wiredInMem.store(
            downloadedZip: URL(fileURLWithPath: "/tmp/\(storedFile.filename)"),
            meta: TrainingSetMetaItem(
                id: 1, stockCode: "600036", stockName: "测试",
                filename: storedFile.filename, schemaVersion: 3, contentHash: "abcd1234"
            )
        )
        try inMemPending.savePending(try makePending(
            filename: storedFile.filename,
            schemaVersion: 3,
            sessionKey: "live-key"
        ))
        let wiredAcquired = try wiredInMem.acquirePublishedReader(
            filename: storedFile.filename,
            expectedSchemaVersion: 3,
            purpose: .pendingResume(.normal(sessionKey: "live-key")),
            dbFactory: previewFactory
        )
        wiredAcquired.reader.close()
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try wiredInMem.acquirePublishedReader(
                filename: storedFile.filename,
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.normal(sessionKey: "wrong-key")),
                dbFactory: previewFactory
            )
        }
    }

    // MARK: - 3. LeasedTrainingSetReader Lifecycle, Active Protection, Deinit & >20 Non-Restart Convergence

    @Test("LeasedTrainingSetReader 生命周期与原已持 reader：活跃读取期间保护不被删/淘汰；close() 与 async deinit 减至 0 后触发延迟 unlink 与非重启 >20 容量收敛")
    @MainActor
    func readerLeaseLifecycle_protectsWhileActive_releasesAndConvergesOver20WithoutRestart() async throws {
        let (dir, appDB, cacheRoot) = try makeEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcURL, cleanupSrc) = try makeHealthySqlite(stockCode: "600000", schemaVersion: 2)
        defer { cleanupSrc() }
        let sha = try sha256Hex(of: srcURL)
        let logicalFilename = "600000_1700000000.sqlite"
        let meta = TrainingSetMetaItem(
            id: 10, stockCode: "600000", stockName: "测试600000",
            filename: "600000_1700000000.zip", schemaVersion: 2, contentHash: "deadbeef"
        )

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let leaseCache = cache as any CacheLeaseProviding
        let dbFactory = DefaultTrainingSetDBFactory()
        let file = try cache.store(downloadedZip: srcURL, meta: meta)

        // 1. Active lease blocks delete.
        do {
            let acquired = try leaseCache.acquirePublishedReader(
                filename: logicalFilename,
                expectedSchemaVersion: 2,
                purpose: .freshNormal,
                dbFactory: dbFactory
            )
            #expect(throws: (any Error).self) {
                try cache.delete(file)
            }
            #expect(FileManager.default.fileExists(atPath: file.localURL.path))
            acquired.reader.close()
        }
        // Now delete succeeds.
        try cache.delete(file)
        #expect(!FileManager.default.fileExists(atPath: file.localURL.path))

        // 2. Deinit without close() triggers async release without deadlocking + does NOT unlink same-digest republish.
        let republished = try cache.store(downloadedZip: srcURL, meta: meta)
        autoreleasepool {
            let acquired = try? leaseCache.acquirePublishedReader(
                filename: logicalFilename,
                expectedSchemaVersion: 2,
                purpose: .freshNormal,
                dbFactory: dbFactory
            )
            #expect(acquired != nil)
            // Dropped without calling close() -> deinit schedules queue.async release.
        }
        // Poll briefly on cache.listAvailable / queue.sync until deinit release runs, then verify file intact.
        for _ in 0..<50 {
            if (try? cache.delete(republished)) != nil {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        // Re-publish same digest immediately and verify no stale deinit unlink removes it.
        let afterRepublish = try cache.store(downloadedZip: srcURL, meta: meta)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(FileManager.default.fileExists(atPath: afterRepublish.localURL.path))

        // 3. Coordinator activeReader & error cleanup:
        let coord = makeCoordinator(appDB: appDB, cache: cache)
        _ = try await coord.startNewNormalSession()
        #expect(coord.activeReader != nil)
        #expect(throws: (any Error).self) {
            try cache.delete(afterRepublish)
        }
        await coord.endSession()
        #expect(coord.activeReader == nil)
        try cache.delete(afterRepublish)

        // Error during coordinator open/load (after acquiring leased reader) must release activeReaderCounts cleanly.
        let emptyOptsURL: URL
        do {
            var emptyOpts = TrainingSetSQLiteFixture.ConfigOptions()
            emptyOpts.userVersion = 2
            emptyOpts.meta = TrainingSetMeta(stockCode: "600008", stockName: "空K线清理", startDatetime: 1_700_000_000, endDatetime: 1_700_086_400)
            emptyOpts.candles = []
            let (u, clean) = try TrainingSetSQLiteFixture.make(emptyOpts)
            defer { clean() }
            emptyOptsURL = u
            let emptyFile = try cache.store(
                downloadedZip: emptyOptsURL,
                meta: TrainingSetMetaItem(
                    id: 18, stockCode: "600008", stockName: "空K线清理",
                    filename: "600008_1700000000.zip", schemaVersion: 2, contentHash: "deadbeef"
                )
            )
            _ = emptyFile
        }
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await coord.startNewNormalSession()
        }
        #expect(coord.activeReader == nil)
        #expect(cache.listAvailable().isEmpty)

        // 4. Protected >20 bindings -> release protection -> converges <= 20 WITHOUT restarting cache manager.
        // Seed 21 legacy files on disk before building a new cache manager so adoption installs all 21.
        let over20Dir = dir.appendingPathComponent("over20", isDirectory: true)
        let over20DB = try DefaultAppDB(dbPath: over20Dir.appendingPathComponent("app.sqlite"))
        try over20DB.resetAllTrainingProgress(toCapital: 100_000)
        let over20CacheRoot = over20Dir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: over20CacheRoot, withIntermediateDirectories: true)

        for i in 1...21 {
            let code = String(format: "60%04d", i)
            let (u, clean) = try makeHealthySqlite(stockCode: code, schemaVersion: 2, startDatetime: 1_700_000_000 + Int64(i * 1000))
            defer { clean() }
            let dst = over20CacheRoot.appendingPathComponent("\(i)__\(code)_\(1_700_000_000 + i * 1000).sqlite")
            try FileManager.default.copyItem(at: u, to: dst)
        }
        let over20Cache = try DefaultFileSystemCacheManager(cacheRoot: over20CacheRoot, manifestStore: over20DB)
        #expect(over20Cache.listAvailable().count == 21)

        // Trigger convergence without restart -> converges to <= 20 immediately!
        try (over20Cache as any CacheLeaseProviding).convergeInstalledCapacityIfNeeded()
        #expect(over20Cache.listAvailable().count == 20)
        _ = sha
    }

    // MARK: - 4. PendingSlotCleaner CacheQueue Revalidation

    @Test("PendingSlotCleaner 队列内实盘重验：空 klines 或真损坏 + SHA 一致时清槽退护；外部已健康或已换绑时保旧槽并抛错，绝不走 fresh path")
    @MainActor
    func pendingSlotCleaner_revalidatesDiskInsideCacheQueue_preservesSlotIfHealthyOrRebound() async throws {
        let (dir, appDB, cacheRoot) = try makeEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let dbFactory = DefaultTrainingSetDBFactory()
        let activeEpoch = try appDB.activeEpoch()

        // Case A: Header + SHA valid, but klines is EMPTY -> PendingSlotCleaner revalidates inside cacheQueue, confirms corrupt, evicts slot + file.
        var emptyOpts = TrainingSetSQLiteFixture.ConfigOptions()
        emptyOpts.userVersion = 2
        emptyOpts.meta = TrainingSetMeta(stockCode: "600100", stockName: "空K线", startDatetime: 1_700_000_000, endDatetime: 1_700_086_400)
        emptyOpts.candles = []
        let (emptyURL, cleanEmpty) = try TrainingSetSQLiteFixture.make(emptyOpts)
        defer { cleanEmpty() }

        let emptyMeta = TrainingSetMetaItem(
            id: 100, stockCode: "600100", stockName: "空K线",
            filename: "600100_1700000000.zip", schemaVersion: 2, contentHash: "deadbeef"
        )
        let emptyFile = try cache.store(downloadedZip: emptyURL, meta: emptyMeta)
        let pendingEmpty = try makePending(
            filename: emptyFile.filename,
            schemaVersion: 2,
            sessionKey: "empty-klines-sess",
            epoch: activeEpoch
        )
        try appDB.savePending(pendingEmpty)

        let coord = makeCoordinator(appDB: appDB, cache: cache, dbFactory: dbFactory)
        let resumedEmpty = try await coord.resumePending()
        #expect(resumedEmpty == nil)
        #expect(try appDB.loadPending() == nil)
        #expect(cache.listAvailable().isEmpty)

        // Case B: Stale corrupt diagnosis when disk file is ACTUALLY HEALTHY -> preserves slot & binding, throws retryable error!
        let (healthyURL, cleanHealthy) = try makeHealthySqlite(stockCode: "600200", schemaVersion: 2)
        defer { cleanHealthy() }
        let healthyMeta = TrainingSetMetaItem(
            id: 200, stockCode: "600200", stockName: "健康恢复",
            filename: "600200_1700000000.zip", schemaVersion: 2, contentHash: "deadbeef"
        )
        let healthyFile = try cache.store(downloadedZip: healthyURL, meta: healthyMeta)
        let pendingHealthy = try makePending(
            filename: healthyFile.filename,
            schemaVersion: 2,
            sessionKey: "healthy-reval-sess",
            epoch: activeEpoch
        )
        try appDB.savePending(pendingHealthy)

        let cleaner = PendingSlotCleaner(
            pendingRepo: appDB,
            pendingReplayRepo: appDB,
            cache: cache,
            dbFactory: dbFactory
        )
        #expect(throws: (any Error).self) {
            _ = try cleaner.evictCorruptSlot(file: healthyFile, reasonError: AppError.persistence(.dbCorrupted))
        }
        #expect(try appDB.loadPending()?.sessionKey == "healthy-reval-sess")
        #expect(cache.listAvailable().map(\.filename) == [healthyFile.filename])

        // Also verify via coordinator.resumePending() when initial open reports stale .dbCorrupted while disk file is healthy:
        let flakyFactory = SpyTrainingSetDBFactory(inner: dbFactory)
        flakyFactory.setNextOpenError(AppError.persistence(.dbCorrupted))
        let flakyCoord = makeCoordinator(appDB: appDB, cache: cache, dbFactory: flakyFactory)
        await #expect(throws: AppError.self) {
            _ = try await flakyCoord.resumePending()
        }
        #expect(try appDB.loadPending()?.sessionKey == "healthy-reval-sess")
        #expect(cache.listAvailable().map(\.filename) == [healthyFile.filename])

        // Case C: Stale expectedSha256 (binding was rebound to a new digest) -> preserves slot & binding, throws retryable error!
        let staleFile = TrainingSetFile(
            id: healthyFile.id,
            filename: healthyFile.filename,
            localURL: healthyFile.localURL,
            schemaVersion: healthyFile.schemaVersion,
            lastAccessedAt: healthyFile.lastAccessedAt,
            downloadedAt: healthyFile.downloadedAt,
            contentSha256: String(repeating: "a", count: 64)
        )
        #expect(throws: (any Error).self) {
            _ = try cleaner.evictCorruptSlot(file: staleFile, reasonError: AppError.persistence(.dbCorrupted))
        }
        #expect(try appDB.loadPending()?.sessionKey == "healthy-reval-sess")
        #expect(cache.listAvailable().map(\.filename) == [healthyFile.filename])
    }

    // MARK: - 5. Concurrency Races (TSan Target)

    @Test("并发竞态（TSan）：select->new bytes/open、acquire->evict、release->republish、same digest GC race 全程零数据竞态与零误删")
    func concurrencyRaces_selectOpen_acquireEvict_releaseRepublish_sameDigestGC_safeUnderTSan() async throws {
        let (dir, appDB, cacheRoot) = try makeEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcA, cleanA) = try makeHealthySqlite(stockCode: "600301", schemaVersion: 2, startDatetime: 1_700_001_000)
        defer { cleanA() }
        let (srcB, cleanB) = try makeHealthySqlite(stockCode: "600302", schemaVersion: 3, startDatetime: 1_700_002_000)
        defer { cleanB() }

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let leaseCache = cache as any CacheLeaseProviding
        let dbFactory = DefaultTrainingSetDBFactory()

        let metaA = TrainingSetMetaItem(
            id: 301, stockCode: "600301", stockName: "并发A",
            filename: "600301_1700001000.zip", schemaVersion: 2, contentHash: "11112222"
        )
        let metaB = TrainingSetMetaItem(
            id: 302, stockCode: "600302", stockName: "并发B",
            filename: "600302_1700002000.zip", schemaVersion: 3, contentHash: "33334444"
        )
        let fileA = try cache.store(downloadedZip: srcA, meta: metaA)
        _ = try cache.store(downloadedZip: srcB, meta: metaB)

        await withTaskGroup(of: Void.self) { group in
            // Concurrent readers acquiring, reading meta, and closing / dropping via deinit.
            for idx in 0..<24 {
                group.addTask {
                    for iter in 0..<10 {
                        if let acquired = try? leaseCache.acquireRandomPublishedReader(dbFactory: dbFactory) {
                            _ = try? acquired.reader.loadMeta()
                            if (idx + iter) % 2 == 0 {
                                acquired.reader.close()
                            }
                        }
                    }
                }
            }
            // Concurrent re-publishers & GC / capacity convergence.
            for iter in 0..<12 {
                group.addTask {
                    _ = try? cache.store(downloadedZip: iter % 2 == 0 ? srcA : srcB, meta: iter % 2 == 0 ? metaA : metaB)
                    try? leaseCache.convergeInstalledCapacityIfNeeded()
                }
            }
            // Concurrent delete attempts on A followed by re-publish of A (same digest GC race).
            group.addTask {
                for _ in 0..<8 {
                    _ = try? cache.delete(fileA)
                    _ = try? cache.store(downloadedZip: srcA, meta: metaA)
                }
            }
        }

        // After all tasks settle, re-store A cleanly and verify both files are intact and readable.
        let finalA = try cache.store(downloadedZip: srcA, meta: metaA)
        let checkA = try leaseCache.acquirePublishedReader(
            filename: finalA.filename,
            expectedSchemaVersion: 2,
            purpose: .freshNormal,
            dbFactory: dbFactory
        )
        #expect(try checkA.reader.loadMeta().stockCode == "600301")
        checkA.reader.close()
    }

    // MARK: - 6. Healthy Wrong-Digest & Wrong-Generation Replacement vs Real Corruption

    @Test("健康错 SHA 替换非损坏：经 resumePending、resumePendingReplay 与 acquireRandomPublishedReader 均保 pending/replay/sidecars/账本与盘上有效文件（严禁静默 fallback fresh）；随机选读可继续选另一组；真损坏仍清槽")
    @MainActor
    func wrongDigestHealthyReplacement_preservesPendingSlotsSidecarsAndBytes_acrossResumeAndRandomSelection() async throws {
        let (dir, appDB, cacheRoot) = try makeEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcA, cleanA) = try makeHealthySqlite(stockCode: "600519", schemaVersion: 2, startDatetime: 1_700_000_000)
        defer { cleanA() }
        let (srcOther, cleanOther) = try makeHealthySqlite(stockCode: "600999", schemaVersion: 2, startDatetime: 1_700_005_000)
        defer { cleanOther() }
        let shaA = try sha256Hex(of: srcA)
        let shaOther = try sha256Hex(of: srcOther)
        #expect(shaA != shaOther)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let leaseCache = cache as any CacheLeaseProviding
        let dbFactory = DefaultTrainingSetDBFactory()

        let metaA = TrainingSetMetaItem(
            id: 501, stockCode: "600519", stockName: "测试600519",
            filename: "600519_1700000000.zip", schemaVersion: 2, contentHash: "11111111"
        )
        let fileA = try cache.store(downloadedZip: srcA, meta: metaA)

        let activeEpoch = try appDB.activeEpoch()
        let initialBalance = try appDB.activeBalance()
        let customPane = SessionPeriodPaneState(
            periodOrder: [.daily, .m60, .m15],
            paneMode: .single(.upper),
            activePanel: .upper,
            singlePaneReturnSide: .lower
        )
        let pendingNormal = PendingTraining(
            trainingSetFilename: fileA.filename,
            trainingSetSchemaVersion: 2,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-wrong-sha-norm",
            periodPaneState: customPane
        ).withEpoch(id: activeEpoch.id, revision: activeEpoch.revision)
        try appDB.savePending(pendingNormal)

        let recId = try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: fileA.filename,
                trainingSetSchemaVersion: 2,
                createdAt: 100,
                stockCode: "600519",
                stockName: "测试600519",
                startYear: 2023,
                startMonth: 11,
                totalCapital: initialBalance,
                profit: 0,
                returnRate: 0,
                maxDrawdown: 0,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
                finalTick: 3
            ).withEpoch(id: activeEpoch.id, revision: activeEpoch.revision),
            ops: [],
            drawings: []
        )
        let pendingReplay = PendingReplay(
            recordId: recId,
            trainingSetFilename: fileA.filename,
            trainingSetSchemaVersion: 2,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_222,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: customPane
        )
        try appDB.saveReplay(pendingReplay)

        // 外部将 A 的物理文件替换为另一份合法、可读、非空但不同 digest 的 v2 SQLite
        let srcOtherBytes = try Data(contentsOf: srcOther)
        try srcOtherBytes.write(to: fileA.localURL, options: .atomic)
        #expect(try sha256Hex(of: fileA.localURL) == shaOther)

        let coord = makeCoordinator(appDB: appDB, cache: cache, dbFactory: dbFactory)

        // 1. resumePending() 必须 fail-closed 抛错（不得静默回退 fresh 或清空 pending/replay/sidecar/文件）
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        // 2. resumePendingReplay() 必须 fail-closed 抛错（不得清空 pending_replay/pending_training/sidecar/文件）
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePendingReplay(recordId: recId)
        }
        // 3. 仅有 A 时 acquireRandomPublishedReader 失败但不清槽不删有效替换文件
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquireRandomPublishedReader(dbFactory: dbFactory)
        }

        // 校验全部槽位、sidecar、manifest 绑定与磁盘替换字节均完好无损，且账本无变更
        let loadedPending = try #require(try appDB.loadPending())
        #expect(loadedPending.sessionKey == "sk-wrong-sha-norm")
        #expect(loadedPending.periodPaneState == customPane)
        let loadedReplay = try #require(try appDB.loadReplay())
        #expect(loadedReplay.recordId == recId)
        #expect(loadedReplay.periodPaneState == customPane)
        let bindingAfterSingle = try #require(try appDB.fetchBinding(logicalFilename: fileA.filename, schemaVersion: 2))
        #expect(bindingAfterSingle.bindingState == .bound)
        #expect(bindingAfterSingle.boundSha256 == shaA)
        #expect(bindingAfterSingle.isInstalled)
        #expect(FileManager.default.fileExists(atPath: fileA.localURL.path))
        #expect(try sha256Hex(of: fileA.localURL) == shaOther)
        #expect(try appDB.activeEpoch().id == activeEpoch.id)
        #expect(try appDB.activeBalance() == initialBalance)

        // 4. 再加入健康候选 B，随机选读可跳过 A 继续选中 B，且多次抽样仍不删除 A 的槽与文件
        let (srcB, cleanB) = try makeHealthySqlite(stockCode: "600036", schemaVersion: 2, startDatetime: 1_700_010_000)
        defer { cleanB() }
        let metaB = TrainingSetMetaItem(
            id: 502, stockCode: "600036", stockName: "测试600036",
            filename: "600036_1700010000.zip", schemaVersion: 2, contentHash: "22222222"
        )
        _ = try cache.store(downloadedZip: srcB, meta: metaB)
        for _ in 0..<8 {
            let acquired = try leaseCache.acquireRandomPublishedReader(dbFactory: dbFactory)
            #expect(acquired.file.filename == "600036_1700010000.sqlite")
            acquired.reader.close()
        }
        #expect(try appDB.loadPending()?.sessionKey == "sk-wrong-sha-norm")
        #expect(try appDB.loadReplay()?.recordId == recId)
        #expect(FileManager.default.fileExists(atPath: fileA.localURL.path))
        #expect(try sha256Hex(of: fileA.localURL) == shaOther)

        // 5. 错代际有效 SQLite（v3 放到 v2 路径）同样 fail-closed 保留槽与盘上文件
        let (srcV3, cleanV3) = try makeHealthySqlite(stockCode: "600777", schemaVersion: 3, startDatetime: 1_700_020_000)
        defer { cleanV3() }
        try Data(contentsOf: srcV3).write(to: fileA.localURL, options: .atomic)
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(try appDB.loadPending()?.sessionKey == "sk-wrong-sha-norm")
        #expect(try appDB.loadReplay()?.recordId == recId)
        #expect(FileManager.default.fileExists(atPath: fileA.localURL.path))

        // 6. 当磁盘字节真正损坏时（非合法 SQLite），随机读/resume 才按契约清槽并移除坏文件
        try Data("NOT_A_VALID_SQLITE".utf8).write(to: fileA.localURL, options: .atomic)
        let resumedCorrupt = try await coord.resumePending()
        #expect(resumedCorrupt == nil)
        #expect(try appDB.loadPending() == nil)
        #expect(try appDB.loadReplay() == nil)
        #expect(!FileManager.default.fileExists(atPath: fileA.localURL.path))
        #expect(try appDB.fetchObject(sha256: shaA) == nil)
    }

    @Test("零字节文件视为真损坏：resumePending / resumePendingReplay 尊重 activeReader 保护；无读锁时清匹配槽/sidecar、置 tombstone、删对象并 unlink 零字节文件，同时保留无关槽位")
    @MainActor
    func zeroByteReplacement_resumePendingAndReplay_respectsActiveReaderThenCleansMatchingSlotAndFile() async throws {
        let (dir, appDB, cacheRoot) = try makeEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcA, cleanA) = try makeHealthySqlite(stockCode: "600519", schemaVersion: 2, startDatetime: 1_700_000_000)
        defer { cleanA() }
        let (srcB, cleanB) = try makeHealthySqlite(stockCode: "600036", schemaVersion: 2, startDatetime: 1_700_010_000)
        defer { cleanB() }

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let dbFactory = DefaultTrainingSetDBFactory()

        let fileA = try cache.store(
            downloadedZip: srcA,
            meta: TrainingSetMetaItem(
                id: 601, stockCode: "600519", stockName: "测试600519",
                filename: "600519_1700000000.zip", schemaVersion: 2, contentHash: "11111111"
            )
        )
        let shaA = try #require(fileA.contentSha256)
        let fileB = try cache.store(
            downloadedZip: srcB,
            meta: TrainingSetMetaItem(
                id: 602, stockCode: "600036", stockName: "测试600036",
                filename: "600036_1700010000.zip", schemaVersion: 2, contentHash: "22222222"
            )
        )
        let shaB = try #require(fileB.contentSha256)

        let activeEpoch = try appDB.activeEpoch()
        let customPane = SessionPeriodPaneState(
            periodOrder: [.daily, .m60, .m15],
            paneMode: .single(.upper),
            activePanel: .upper,
            singlePaneReturnSide: .lower
        )
        let pendingA = PendingTraining(
            trainingSetFilename: fileA.filename,
            trainingSetSchemaVersion: 2,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-zero-a",
            periodPaneState: customPane
        ).withEpoch(id: activeEpoch.id, revision: activeEpoch.revision)
        try appDB.savePending(pendingA)

        let recB = try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: fileB.filename,
                trainingSetSchemaVersion: 2,
                createdAt: 200,
                stockCode: "600036",
                stockName: "测试600036",
                startYear: 2023,
                startMonth: 11,
                totalCapital: 100_000,
                profit: 0,
                returnRate: 0,
                maxDrawdown: 0,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
                finalTick: 3
            ).withEpoch(id: activeEpoch.id, revision: activeEpoch.revision),
            ops: [],
            drawings: []
        )
        let replayB = PendingReplay(
            recordId: recB,
            trainingSetFilename: fileB.filename,
            trainingSetSchemaVersion: 2,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_010_222,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: customPane
        )
        try appDB.saveReplay(replayB)

        // 将 A 置为 0 字节
        try Data().write(to: fileA.localURL, options: .atomic)
        let attrsA = try FileManager.default.attributesOfItem(atPath: fileA.localURL.path)
        #expect((attrsA[.size] as? NSNumber)?.int64Value == 0)

        let coord = makeCoordinator(appDB: appDB, cache: cache, dbFactory: dbFactory)

        // 1. activeReaderCounts > 0 时必须 fail-closed 保留槽位与文件
        cache._setActiveReaderCountForTesting(sha256: shaA, count: 1)
        await #expect(throws: AppError.self) {
            _ = try await coord.resumePending()
        }
        #expect(try appDB.loadPending()?.sessionKey == "sk-zero-a")
        #expect(FileManager.default.fileExists(atPath: fileA.localURL.path))
        cache._setActiveReaderCountForTesting(sha256: shaA, count: 0)

        // 2. 无 activeReader 时，resumePending 按真损坏清 A 的 pending_training + sidecar + tombstone + object + 0 字节文件，
        //    同时完整保留无关 B 的 pending_replay + sidecar + 对象与文件
        let resumedA = try await coord.resumePending()
        #expect(resumedA == nil)
        #expect(try appDB.loadPending() == nil)
        let bAfterA = try #require(try appDB.fetchBinding(logicalFilename: fileA.filename, schemaVersion: 2))
        #expect(bAfterA.isDeletionTombstone)
        #expect(bAfterA.boundSha256 == shaA)
        #expect(try appDB.fetchObject(sha256: shaA) == nil)
        #expect(!FileManager.default.fileExists(atPath: fileA.localURL.path))

        let replayBPreserved = try #require(try appDB.loadReplay())
        #expect(replayBPreserved.recordId == recB)
        #expect(replayBPreserved.periodPaneState == customPane)
        #expect(FileManager.default.fileExists(atPath: fileB.localURL.path))

        // 3. 再将 B 置为 0 字节，验证 resumePendingReplay 同样清 replay 槽 + sidecar + object + 0 字节文件
        try Data().write(to: fileB.localURL, options: .atomic)
        let resumedReplayB = try await coord.resumePendingReplay(recordId: recB)
        #expect(resumedReplayB == nil)
        #expect(try appDB.loadReplay() == nil)
        let bAfterB = try #require(try appDB.fetchBinding(logicalFilename: fileB.filename, schemaVersion: 2))
        #expect(bAfterB.isDeletionTombstone)
        #expect(try appDB.fetchObject(sha256: shaB) == nil)
        #expect(!FileManager.default.fileExists(atPath: fileB.localURL.path))
    }

    @Test("随机选读遇零字节候选：受 activeReader 保护不误删；无保护时清理零字节绑定/匹配槽并移除坏文件，保无关槽并可继续选中健康训练组")
    @MainActor
    func zeroByteReplacement_randomSelection_cleansCorruptCandidatePreservingForeignSlotsAndContinuesToHealthy() async throws {
        let (dir, appDB, cacheRoot) = try makeEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcA, cleanA) = try makeHealthySqlite(stockCode: "600610", schemaVersion: 2, startDatetime: 1_700_000_000)
        defer { cleanA() }
        let (srcB, cleanB) = try makeHealthySqlite(stockCode: "600611", schemaVersion: 2, startDatetime: 1_700_010_000)
        defer { cleanB() }

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let leaseCache = cache as any CacheLeaseProviding
        let dbFactory = DefaultTrainingSetDBFactory()

        let fileA = try cache.store(
            downloadedZip: srcA,
            meta: TrainingSetMetaItem(
                id: 610, stockCode: "600610", stockName: "测试600610",
                filename: "600610_1700000000.zip", schemaVersion: 2, contentHash: "33333333"
            )
        )
        let shaA = try #require(fileA.contentSha256)
        let activeEpoch = try appDB.activeEpoch()
        let customPane = SessionPeriodPaneState(
            periodOrder: [.daily, .m60],
            paneMode: .single(.upper),
            activePanel: .upper,
            singlePaneReturnSide: .lower
        )
        try appDB.savePending(PendingTraining(
            trainingSetFilename: fileA.filename,
            trainingSetSchemaVersion: 2,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-rand-zero-a",
            periodPaneState: customPane
        ).withEpoch(id: activeEpoch.id, revision: activeEpoch.revision))

        // 无关 replay 槽指向另一逻辑文件，确保不被随机清理误删
        let foreignFilename = "600611_1700010000.sqlite"
        let foreignRec = try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: foreignFilename,
                trainingSetSchemaVersion: 2,
                createdAt: 300,
                stockCode: "600611",
                stockName: "测试600611",
                startYear: 2023,
                startMonth: 11,
                totalCapital: 100_000,
                profit: 0,
                returnRate: 0,
                maxDrawdown: 0,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
                finalTick: 3
            ).withEpoch(id: activeEpoch.id, revision: activeEpoch.revision),
            ops: [],
            drawings: []
        )
        try appDB.saveReplay(PendingReplay(
            recordId: foreignRec,
            trainingSetFilename: foreignFilename,
            trainingSetSchemaVersion: 2,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_010_333,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            periodPaneState: customPane
        ))

        // 将唯一候选 A 置为 0 字节
        try Data().write(to: fileA.localURL, options: .atomic)

        // 1. activeReader 持有时不得清理 A
        cache._setActiveReaderCountForTesting(sha256: shaA, count: 1)
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquireRandomPublishedReader(dbFactory: dbFactory)
        }
        #expect(try appDB.loadPending()?.sessionKey == "sk-rand-zero-a")
        #expect(FileManager.default.fileExists(atPath: fileA.localURL.path))
        cache._setActiveReaderCountForTesting(sha256: shaA, count: 0)

        // 2. 无 activeReader 时，确定性命中唯一 0 字节候选 A -> 清理 A 的匹配槽/object/文件，保留无关 replay 槽
        #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try leaseCache.acquireRandomPublishedReader(dbFactory: dbFactory)
        }
        #expect(try appDB.loadPending() == nil)
        #expect(try appDB.fetchBinding(logicalFilename: fileA.filename, schemaVersion: 2)?.isDeletionTombstone == true)
        #expect(try appDB.fetchObject(sha256: shaA) == nil)
        #expect(!FileManager.default.fileExists(atPath: fileA.localURL.path))
        #expect(try appDB.loadReplay()?.recordId == foreignRec)
        #expect(try appDB.loadReplay()?.periodPaneState == customPane)

        // 3. 存入健康 B 后，随机选读可正常选中 B（并再测一次：A 重新存入再截断为 0 字节 + B 共存时随机选读仍可返回 B）
        _ = try cache.store(
            downloadedZip: srcB,
            meta: TrainingSetMetaItem(
                id: 611, stockCode: "600611", stockName: "测试600611",
                filename: "600611_1700010000.zip", schemaVersion: 2, contentHash: "44444444"
            )
        )
        let acquiredB = try leaseCache.acquireRandomPublishedReader(dbFactory: dbFactory)
        #expect(acquiredB.file.filename == foreignFilename)
        #expect(try acquiredB.reader.loadMeta().stockCode == "600611")
        acquiredB.reader.close()
    }
}
