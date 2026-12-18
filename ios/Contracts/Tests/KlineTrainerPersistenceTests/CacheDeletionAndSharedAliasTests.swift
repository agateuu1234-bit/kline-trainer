import CryptoKit
import Foundation
import Testing
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@MainActor
@Suite("CacheDeletionAndSharedAliasTests")
struct CacheDeletionAndSharedAliasTests {

    private final class StubAPIClient: APIClient, @unchecked Sendable {
        private let lock = NSLock()
        private var sourceZipURL: URL
        private var confirmError: AppError?

        init(downloadURL: URL, confirmError: AppError? = nil) {
            self.sourceZipURL = downloadURL
            self.confirmError = confirmError
        }

        func setConfirmError(_ error: AppError?) {
            lock.withLock { confirmError = error }
        }

        func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
            throw AppError.internalError(module: "test", detail: "unused")
        }

        func downloadTrainingSet(id: Int) async throws -> URL {
            let src = lock.withLock { sourceZipURL }
            let copyURL = src.deletingLastPathComponent()
                .appendingPathComponent("dl-\(UUID().uuidString)-\(src.lastPathComponent)")
            try FileManager.default.copyItem(at: src, to: copyURL)
            return copyURL
        }

        func confirmTrainingSet(id: Int, leaseId: String) async throws {
            let err = lock.withLock { confirmError }
            if let err { throw err }
        }
    }

    private func makeEnv() throws -> (
        dir: URL,
        dbURL: URL,
        cacheRoot: URL,
        appDB: DefaultAppDB,
        cleanup: () -> Void
    ) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheDeleteAlias-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("app.sqlite")
        let cacheRoot = dir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let appDB = try DefaultAppDB(dbPath: dbURL)
        try appDB.resetAllTrainingProgress(toCapital: 100_000)
        return (dir, dbURL, cacheRoot, appDB, { try? FileManager.default.removeItem(at: dir) })
    }

    private func makeHealthySqlite(
        stockCode: String = "600519",
        stockName: String? = nil,
        schemaVersion: Int = 2,
        startDatetime: Int64 = 1_700_000_000
    ) throws -> (url: URL, cleanup: () -> Void) {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = schemaVersion
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        let atomicStart: Int64 = {
            let d = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(startDatetime)))
            var comps = cal.dateComponents([.year, .month, .day], from: d)
            comps.hour = 9
            comps.minute = 33
            return Int64(cal.date(from: comps)!.timeIntervalSince1970)
        }()
        func calendarBounds(for dt: Int64) -> (daily: Int64, weekly: Int64, monthly: Int64) {
            let dayStart = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(dt)))
            let pyWeekday = (cal.component(.weekday, from: dayStart) + 5) % 7
            let monday = cal.date(byAdding: .day, value: -pyWeekday, to: dayStart)!
            var mComps = cal.dateComponents([.year, .month], from: dayStart)
            mComps.day = 1
            let monthStart = cal.date(from: mComps)!
            return (
                Int64(dayStart.timeIntervalSince1970),
                Int64(monday.timeIntervalSince1970),
                Int64(monthStart.timeIntervalSince1970)
            )
        }
        let step: Int64 = schemaVersion == 3 ? 60 : 180
        let lastDT = atomicStart + 7 * step
        let bounds = calendarBounds(for: lastDT)
        opts.meta = TrainingSetMeta(
            stockCode: stockCode,
            stockName: stockName ?? "测试\(stockCode)",
            startDatetime: startDatetime,
            endDatetime: lastDT
        )
        if schemaVersion == 3 {
            let m1 = (0..<8).map { i in (atomicStart + Int64(i) * 60, Optional(i), i) }
            opts.candles = [
                (.m1, m1),
                (.m3, [(atomicStart + 2 * 60, nil, 2), (lastDT, nil, 7)]),
                (.m5, [(atomicStart + 4 * 60, nil, 4), (lastDT, nil, 7)]),
                (.m15, [(lastDT, nil, 7)]),
                (.m30, [(lastDT, nil, 7)]),
                (.m60, [(lastDT, nil, 7)]),
                (.daily, [(bounds.daily, nil, 7)]),
                (.weekly, [(bounds.weekly, nil, 7)]),
                (.monthly, [(bounds.monthly, nil, 7)]),
            ]
        } else {
            let m3 = (0..<8).map { i in (atomicStart + Int64(i) * 180, Optional(i), i) }
            opts.candles = [
                (.m3, m3),
                (.m15, [(lastDT, nil, 7)]),
                (.m60, [(atomicStart + 3 * 180, nil, 3), (lastDT, nil, 7)]),
                (.daily, [(bounds.daily, nil, 7)]),
                (.weekly, [(bounds.weekly, nil, 7)]),
                (.monthly, [(bounds.monthly, nil, 7)]),
            ]
        }
        return try TrainingSetSQLiteFixture.make(opts)
    }

    private func makeZip(in dir: URL, sqliteURL: URL, name: String) throws -> (zipURL: URL, crcHex: String) {
        let data = try Data(contentsOf: sqliteURL)
        let res = try ZipFixture.makeMinimalSqliteZip(
            in: dir,
            zipFileName: "\(name).zip",
            sqliteFileName: "\(name).sqlite",
            sqlitePayload: data
        )
        return (res.zipURL, res.expectedCRC32Hex)
    }

    private func sha256AndSize(of url: URL) throws -> (sha256: String, byteSize: Int64) {
        let data = try Data(contentsOf: url)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return (sha, Int64(data.count))
    }

    private func makeRouterStack(
        appDB: DefaultAppDB,
        cache: DefaultFileSystemCacheManager,
        api: (any APIClient)? = nil
    ) -> (
        router: AppRouter,
        coordinator: TrainingSessionCoordinator,
        acceptance: DownloadAcceptanceRunner,
        settings: SettingsStore
    ) {
        let settings = SettingsStore(settingsDAO: appDB, resetPort: appDB)
        let resolvedAPI: any APIClient = api ?? StubAPIClient(downloadURL: URL(fileURLWithPath: "/dev/null"))
        let dbFactory = DefaultTrainingSetDBFactory()
        let acceptance = DownloadAcceptanceRunner(
            api: resolvedAPI,
            cache: cache,
            dbFactory: dbFactory,
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let coordinator = TrainingSessionCoordinator(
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
        let router = AppRouter(
            coordinator: coordinator,
            settings: settings,
            acceptance: acceptance,
            recordRepo: appDB,
            pendingRepo: appDB,
            cache: cache
        )
        return (router, coordinator, acceptance, settings)
    }

    private func insertRecord(
        appDB: DefaultAppDB,
        filename: String,
        schemaVersion: Int = 2,
        stockCode: String = "600519",
        stockName: String? = nil,
        createdAt: Int64 = 100
    ) throws -> Int64 {
        let activeEpoch = try appDB.activeEpoch()
        return try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: filename,
                trainingSetSchemaVersion: schemaVersion,
                createdAt: createdAt,
                stockCode: stockCode,
                stockName: stockName ?? "测试\(stockCode)",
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
    }

    private func makePendingTraining(
        filename: String,
        schemaVersion: Int = 2,
        sessionKey: String = "sk-del",
        epoch: TrainingEpoch
    ) throws -> PendingTraining {
        PendingTraining(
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
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: sessionKey
        ).withEpoch(id: epoch.id, revision: epoch.revision)
    }

    // MARK: - 1. Shared Alias Deletion, Tombstone Persistence & Legitimate Republish

    @Test("共享 SHA 别名删除与 tombstone 禁开：删 B1 逻辑计数 +1 且 freedBytes == 0，B2 仍可读；重启收编及直接 Replay/Review B1 均被拒且 retryPendingConfirmations 不复活，仅新合法 publish 后重激活")
    func deleteSharedAlias_marksTombstone_blocksReplayReviewAndResurrection_untilLegitimateRepublish() async throws {
        let (_, _, cacheRoot, appDB, cleanup) = try makeEnv()
        defer { cleanup() }

        let (srcURL, cleanupSrc) = try makeHealthySqlite(stockCode: "600519", schemaVersion: 2)
        defer { cleanupSrc() }
        let (sharedSha, _) = try sha256AndSize(of: srcURL)
        let (zipDir, _, _, _, cleanupZip) = try makeEnv()
        defer { cleanupZip() }
        let (zipURL, crcHex) = try makeZip(in: zipDir, sqliteURL: srcURL, name: "600519_1700000000")

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let api = StubAPIClient(downloadURL: zipURL)
        let stack = makeRouterStack(appDB: appDB, cache: cache, api: api)

        // Publish B1 via DownloadAcceptanceRunner (.confirmed journal exists) and B2 via store with identical bytes.
        let metaB1 = TrainingSetMetaItem(
            id: 101,
            stockCode: "600519",
            stockName: "测试600519",
            filename: "b1_shared.zip",
            schemaVersion: 2,
            contentHash: crcHex
        )
        let runRes = await stack.acceptance.run(meta: metaB1, leaseId: "lease-b1-confirmed")
        guard case .confirmed = runRes else {
            Issue.record("expected .confirmed for B1, got \(runRes)")
            return
        }
        let metaB2 = TrainingSetMetaItem(
            id: 102,
            stockCode: "600519",
            stockName: "测试600519",
            filename: "b2_shared.sqlite",
            schemaVersion: 2,
            contentHash: crcHex
        )
        let fileB2 = try cache.store(downloadedZip: srcURL, meta: metaB2)
        #expect(fileB2.contentSha256 == sharedSha)

        let recB1 = try insertRecord(appDB: appDB, filename: "b1_shared.sqlite", createdAt: 101)
        let recB2 = try insertRecord(appDB: appDB, filename: "b2_shared.sqlite", createdAt: 102)

        let deletionPort: any CacheDeletionPort = cache
        let fileB1 = try #require(cache.listAvailable().first { $0.filename == "b1_shared.sqlite" })
        #expect(fileB1.contentSha256 == sharedSha)

        // Delete B1 via CacheDeletionPort: logical delete succeeds, freedBytes == 0 (B2 shares object).
        let delOutcome = try deletionPort.deleteCachedBinding(
            logicalFilename: "b1_shared.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        )
        #expect(delOutcome == .deleted(freedBytes: 0))

        // B1 is a deletion tombstone, B2 remains installed & readable, physical file intact.
        let b1Record = try #require(try appDB.fetchBinding(logicalFilename: "b1_shared.sqlite", schemaVersion: 2))
        #expect(b1Record.isDeletionTombstone)
        #expect(b1Record.boundSha256 == sharedSha)
        let canonicalPath = cacheRoot.appendingPathComponent("objects/\(sharedSha).sqlite")
        #expect(FileManager.default.fileExists(atPath: canonicalPath.path))
        #expect(cache.listAvailable().map(\.filename) == ["b2_shared.sqlite"])

        // Direct Replay and Review on B1 MUST reject with .trainingSet(.fileNotFound).
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await stack.coordinator.replay(recordId: recB1)
        }
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await stack.coordinator.review(recordId: recB1)
        }

        // B2 remains completely playable via Replay & Review.
        let replayB2 = try await stack.coordinator.replay(recordId: recB2)
        #expect(replayB2.flow.mode == .replay)
        await stack.coordinator.endSession()
        let reviewB2 = try await stack.coordinator.review(recordId: recB2)
        #expect(reviewB2.flow.mode == .review)
        await stack.coordinator.endSession()

        // Restart & retryPendingConfirmations MUST NOT resurrect B1 even though .confirmed journal & shared object exist.
        let cacheRestart = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let stackRestart = makeRouterStack(appDB: appDB, cache: cacheRestart, api: api)
        await stackRestart.acceptance.retryPendingConfirmations()
        #expect(cacheRestart.listAvailable().map(\.filename) == ["b2_shared.sqlite"])
        let b1AfterRestart = try #require(try appDB.fetchBinding(logicalFilename: "b1_shared.sqlite", schemaVersion: 2))
        #expect(b1AfterRestart.isDeletionTombstone)

        // Bound identity history preserved: publishing B1 with DIFFERENT bytes MUST fail closed.
        let (otherSrc, cleanupOther) = try makeHealthySqlite(stockCode: "600999", schemaVersion: 2)
        defer { cleanupOther() }
        #expect(throws: (any Error).self) {
            _ = try cacheRestart.store(
                downloadedZip: otherSrc,
                meta: TrainingSetMetaItem(
                    id: 101,
                    stockCode: "600999",
                    stockName: "测试600999",
                    filename: "b1_shared.sqlite",
                    schemaVersion: 2,
                    contentHash: "deadbeef"
                )
            )
        }
        #expect(try #require(try appDB.fetchBinding(logicalFilename: "b1_shared.sqlite", schemaVersion: 2)).isDeletionTombstone)

        // Legitimate republish of B1 with matching SHA reactivates B1 cleanly.
        let republished = await stackRestart.acceptance.run(meta: metaB1, leaseId: "lease-b1-republish")
        guard case .confirmed = republished else {
            Issue.record("expected .confirmed on legitimate republish")
            return
        }
        #expect(Set(cacheRestart.listAvailable().map(\.filename)) == ["b1_shared.sqlite", "b2_shared.sqlite"])
        let replayB1Again = try await stackRestart.coordinator.replay(recordId: recB1)
        #expect(replayB1Again.flow.mode == .replay)
        await stackRestart.coordinator.endSession()
    }

    // MARK: - 2. Expected SHA Mismatch, Pending/Reader Protection & Last Physical Bytes Only

    @Test("expectedSha256 不匹配拒删，pending/activeReader 保护阻断 .blockedByPending，退护后删最后归属者 B2 时实盘归零且 freedBytes == 实际物理字节")
    func deleteProtectedAlias_expectedShaAndProtection_thenUnlinksLastPhysicalFile() async throws {
        let (_, _, cacheRoot, appDB, cleanup) = try makeEnv()
        defer { cleanup() }

        let (srcURL, cleanupSrc) = try makeHealthySqlite(stockCode: "600519", schemaVersion: 2)
        defer { cleanupSrc() }
        let (sharedSha, physicalBytes) = try sha256AndSize(of: srcURL)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let deletionPort: any CacheDeletionPort = cache
        let leasePort: any CacheLeaseProviding = cache
        let dbFactory = DefaultTrainingSetDBFactory()

        _ = try cache.store(
            downloadedZip: srcURL,
            meta: TrainingSetMetaItem(id: 1, stockCode: "600519", stockName: "测试600519", filename: "b1.sqlite", schemaVersion: 2, contentHash: "11111111")
        )
        _ = try cache.store(
            downloadedZip: srcURL,
            meta: TrainingSetMetaItem(id: 2, stockCode: "600519", stockName: "测试600519", filename: "b2.sqlite", schemaVersion: 2, contentHash: "11111111")
        )

        // expectedSha256 mismatch fails without deleting.
        let wrongSha = String(repeating: "f", count: 64)
        let mismatchOutcome = try deletionPort.deleteCachedBinding(
            logicalFilename: "b1.sqlite",
            schemaVersion: 2,
            expectedSha256: wrongSha,
            protectionFallback: .known([])
        )
        if case .failed = mismatchOutcome {} else {
            Issue.record("expected .failed on expectedSha256 mismatch, got \(mismatchOutcome)")
        }
        #expect(cache.listAvailable().count == 2)

        // Save pending_training protecting B1.
        let epoch = try appDB.activeEpoch()
        try appDB.savePending(try makePendingTraining(filename: "b1.sqlite", sessionKey: "sk-b1", epoch: epoch))

        // B1 is blockedByPending; B2 can be deleted with freedBytes == 0 (B1 still keeps object alive).
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "b1.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        ) == .blockedByPending)

        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "b2.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        ) == .deleted(freedBytes: 0))

        let objectsDir = cacheRoot.appendingPathComponent("objects", isDirectory: true)
        let objectFilesAfterB2 = try FileManager.default.contentsOfDirectory(atPath: objectsDir.path)
        #expect(objectFilesAfterB2 == ["\(sharedSha).sqlite"])

        // Clear pending_training, then acquire active reader lease on B1 -> still blockedByPending.
        try appDB.clearPending()
        let leased = try leasePort.acquirePublishedReader(
            filename: "b1.sqlite",
            expectedSchemaVersion: 2,
            purpose: .freshNormal,
            dbFactory: dbFactory
        )
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "b1.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        ) == .blockedByPending)

        // Close active reader -> deleting last owner B1 unlinks physical file and reports exact physicalBytes.
        leased.reader.close()
        let lastOutcome = try deletionPort.deleteCachedBinding(
            logicalFilename: "b1.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        )
        #expect(lastOutcome == .deleted(freedBytes: physicalBytes))

        let objectFilesFinal = try FileManager.default.contentsOfDirectory(atPath: objectsDir.path)
        #expect(objectFilesFinal.isEmpty)
        #expect(cache.listAvailable().isEmpty)
    }

    // MARK: - 3. AppRouter Stale Inventory Protection Re-check & Unknown Fail-Closed

    @Test("AppRouter 锁外快照非授权且未知保护 fail-closed：inventory 后并发新增 pending 或 activeReader 重核拦截，pending 损坏返回 .blockedByProtectionUnknown 且 clearAll 不删")
    func appRouterDelete_staleSnapshotBlockedInsideCacheQueueWhenPendingOrReaderAppears_andUnknownProtectionFailClosed() async throws {
        let (_, dbURL, cacheRoot, appDB, cleanup) = try makeEnv()
        defer { cleanup() }

        let (srcA, cleanupA) = try makeHealthySqlite(stockCode: "600519", schemaVersion: 2)
        defer { cleanupA() }
        let (srcB, cleanupB) = try makeHealthySqlite(stockCode: "600036", schemaVersion: 2)
        defer { cleanupB() }

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        _ = try cache.store(
            downloadedZip: srcA,
            meta: TrainingSetMetaItem(id: 1, stockCode: "600519", stockName: "测试600519", filename: "alpha.sqlite", schemaVersion: 2, contentHash: "11111111")
        )
        _ = try cache.store(
            downloadedZip: srcB,
            meta: TrainingSetMetaItem(id: 2, stockCode: "600036", stockName: "测试600036", filename: "beta.sqlite", schemaVersion: 2, contentHash: "22222222")
        )

        let stack = makeRouterStack(appDB: appDB, cache: cache)
        await stack.router.loadHome()
        let (items, initialProtection) = await stack.router.loadCacheInventory()
        #expect(initialProtection == .known([]))
        #expect(items.count == 2)
        let alphaItem = try #require(items.first { $0.file.filename == "alpha.sqlite" })
        let betaItem = try #require(items.first { $0.file.filename == "beta.sqlite" })

        // 1. After inventory snapshot, pending_training is inserted for alpha -> AppRouter delete returns .blockedByPending.
        let epoch = try appDB.activeEpoch()
        try appDB.savePending(try makePendingTraining(filename: "alpha.sqlite", sessionKey: "sk-stale-1", epoch: epoch))
        #expect(await stack.router.deleteCachedSet(alphaItem.file) == .blockedByPending)

        // 2. Also prove CacheDeletionPort directly ignores stale .known([]) protectionFallback when pending or activeReader exists.
        let deletionPort: any CacheDeletionPort = cache
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "alpha.sqlite",
            schemaVersion: 2,
            expectedSha256: alphaItem.file.contentSha256,
            protectionFallback: .known([])
        ) == .blockedByPending)

        // 3. After inventory snapshot, an active reader is acquired on beta -> AppRouter & CacheDeletionPort re-check inside cacheQueue.
        let leasePort: any CacheLeaseProviding = cache
        let betaLease = try leasePort.acquirePublishedReader(
            filename: "beta.sqlite",
            expectedSchemaVersion: 2,
            purpose: .freshNormal,
            dbFactory: DefaultTrainingSetDBFactory()
        )
        #expect(await stack.router.deleteCachedSet(betaItem.file) == .blockedByPending)
        #expect(try deletionPort.clearDeletableCachedBindings(
            protectionFallback: .known([])
        ) == CacheClearOutcome(deletedCount: 0, skippedProtectedCount: 2, failedCount: 0, freedBytes: 0))
        betaLease.reader.close()

        // 4. Corrupt pending_training in real SQLite -> unknown protection fail-closed on both single delete & clearAll.
        let rawQueue = try DatabaseQueue(path: dbURL.path)
        try await rawQueue.write { db in
            try db.execute(sql: "UPDATE pending_training SET position_data = X'7B626164'")
        }
        #expect(await stack.router.deleteCachedSet(betaItem.file) == .blockedByProtectionUnknown)
        let clearUnknownOutcome = await stack.router.clearDeletableCachedSets()
        #expect(clearUnknownOutcome == CacheClearOutcome(deletedCount: 0, skippedProtectedCount: 2, failedCount: 0, freedBytes: 0))
        #expect(cache.listAvailable().count == 2)
    }

    // MARK: - 4. Legacy Unlink Failure Hides Tombstone & Restart GC + ClearAll Byte Accounting

    @Test("legacy 路径 unlink 失败与重启 GC：原地 legacy 文件删后 unlink 失败即时隐身且禁开；重启仅对非共享 canonical 且同 SHA 无引用的遗留文件安全 unlink，clearAll 精确计数与字节")
    func clearAll_legacyUnlinkFailureHidesTombstone_andStartupGCGathersOrphanWithoutTouchingSharedCanonical() async throws {
        let (_, _, cacheRoot, appDB, cleanup) = try makeEnv()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cacheRoot.path)
            cleanup()
        }

        // Seed 3 legacy files on disk before first DefaultFileSystemCacheManager init:
        // - 10__legacy_solo.sqlite (unique bytes S1)
        // - 20__shared_a.sqlite (shared bytes S2, adopted as canonical storage_rel_path for S2)
        // - 21__shared_b.sqlite (shared bytes S2, protected by pending_training during clearAll)
        let (srcSolo, cleanupSolo) = try makeHealthySqlite(stockCode: "600111", schemaVersion: 2)
        defer { cleanupSolo() }
        let (shaSolo, _) = try sha256AndSize(of: srcSolo)

        let (srcShared, cleanupShared) = try makeHealthySqlite(stockCode: "600222", schemaVersion: 2)
        defer { cleanupShared() }
        let (shaShared, bytesShared) = try sha256AndSize(of: srcShared)

        let soloDiskURL = cacheRoot.appendingPathComponent("10__legacy_solo.sqlite")
        let sharedADiskURL = cacheRoot.appendingPathComponent("20__shared_a.sqlite")
        let sharedBDiskURL = cacheRoot.appendingPathComponent("21__shared_b.sqlite")
        try FileManager.default.copyItem(at: srcSolo, to: soloDiskURL)
        try FileManager.default.copyItem(at: srcShared, to: sharedADiskURL)
        try FileManager.default.copyItem(at: srcShared, to: sharedBDiskURL)

        // First startup adopts legacy caches: 20__shared_a.sqlite becomes canonical path for S2, 21__shared_b.sqlite deduped.
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        #expect(Set(cache.listAvailable().map(\.filename)) == ["legacy_solo.sqlite", "shared_a.sqlite", "shared_b.sqlite"])
        let sharedObjBefore = try #require(try appDB.fetchObject(sha256: shaShared))
        #expect(sharedObjBefore.storageRelPath == "20__shared_a.sqlite")
        #expect(FileManager.default.fileExists(atPath: soloDiskURL.path))
        #expect(FileManager.default.fileExists(atPath: sharedADiskURL.path))
        #expect(!FileManager.default.fileExists(atPath: sharedBDiskURL.path))

        // Insert TrainingRecord for legacy_solo to verify Replay/Review reject immediately after clearAll.
        let recSolo = try insertRecord(appDB: appDB, filename: "legacy_solo.sqlite", stockCode: "600111", createdAt: 200)

        // Protect shared_b via pending_training so shared_a stays shared with shared_b during clearAll.
        let epoch = try appDB.activeEpoch()
        try appDB.savePending(try makePendingTraining(filename: "shared_b.sqlite", sessionKey: "sk-shared-b", epoch: epoch))

        let stack = makeRouterStack(appDB: appDB, cache: cache)

        // Make cacheRoot read-only (0555) so Darwin.unlink of 10__legacy_solo.sqlite fails with EACCES.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: cacheRoot.path)
        let clearOutcome = await stack.router.clearDeletableCachedSets()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cacheRoot.path)

        // legacy_solo and shared_a are logically deleted (2); shared_b is skipped (1);
        // freedBytes == 0 because shared_a is shared with shared_b and legacy_solo's unlink failed.
        #expect(clearOutcome == CacheClearOutcome(
            deletedCount: 2,
            skippedProtectedCount: 1,
            failedCount: 0,
            freedBytes: 0
        ))

        // Immediately invisible in listAvailable, Replay, Review; file still exists on disk until GC.
        #expect(cache.listAvailable().map(\.filename) == ["shared_b.sqlite"])
        #expect(FileManager.default.fileExists(atPath: soloDiskURL.path))
        #expect(FileManager.default.fileExists(atPath: sharedADiskURL.path))
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await stack.coordinator.replay(recordId: recSolo)
        }
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await stack.coordinator.review(recordId: recSolo)
        }

        // Plant a wrong-SHA legacy file at a tombstone binding path to verify restart GC never deletes wrong-SHA data.
        let (srcWrong, cleanupWrong) = try makeHealthySqlite(stockCode: "600998", schemaVersion: 2)
        defer { cleanupWrong() }
        let wrongShaExpected = String(repeating: "b", count: 64)
        _ = try appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "wrong_gc.sqlite",
                schemaVersion: 2,
                contentSha256: wrongShaExpected,
                storageRelPath: "88__wrong_gc.sqlite",
                byteSize: 4096,
                stockCode: "600998",
                stockName: "测试600998",
                startDatetime: 1_700_000_000,
                endDatetime: 1_700_001_260,
                source: .localDirect(trainingSetId: 88)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )
        _ = try appDB.deleteBinding(
            logicalFilename: "wrong_gc.sqlite",
            schemaVersion: 2,
            expectedSha256: wrongShaExpected,
            activeReaderSha256s: [],
            protectionFallback: .known([])
        )
        let wrongGCURL = cacheRoot.appendingPathComponent("88__wrong_gc.sqlite")
        try FileManager.default.copyItem(at: srcWrong, to: wrongGCURL)

        // Restart: startup GC MUST unlink 10__legacy_solo.sqlite (same SHA S1, unreferenced tombstone),
        // MUST preserve 20__shared_a.sqlite (canonical active path for S2 used by shared_b),
        // and MUST preserve 88__wrong_gc.sqlite (wrong SHA).
        let cacheRestart = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        #expect(!FileManager.default.fileExists(atPath: soloDiskURL.path))
        #expect(FileManager.default.fileExists(atPath: sharedADiskURL.path))
        #expect(FileManager.default.fileExists(atPath: wrongGCURL.path))
        #expect(cacheRestart.listAvailable().map(\.filename) == ["shared_b.sqlite"])
        #expect((try appDB.fetchObject(sha256: shaSolo)) == nil)
        #expect((try appDB.fetchObject(sha256: shaShared)) != nil)

        // Now unprotect shared_b, add two aliases sharing a new file, and clearAll -> exact freedBytes counted ONCE.
        try appDB.clearPending()
        let (srcNew, cleanupNew) = try makeHealthySqlite(stockCode: "600333", schemaVersion: 2)
        defer { cleanupNew() }
        let (_, bytesNew) = try sha256AndSize(of: srcNew)
        _ = try cacheRestart.store(
            downloadedZip: srcNew,
            meta: TrainingSetMetaItem(id: 301, stockCode: "600333", stockName: "测试600333", filename: "pair_1.sqlite", schemaVersion: 2, contentHash: "33333333")
        )
        _ = try cacheRestart.store(
            downloadedZip: srcNew,
            meta: TrainingSetMetaItem(id: 302, stockCode: "600333", stockName: "测试600333", filename: "pair_2.sqlite", schemaVersion: 2, contentHash: "33333333")
        )
        let stackRestart = makeRouterStack(appDB: appDB, cache: cacheRestart)
        // Verify clearDeletableCachedBindings reports failedCount when an item fails mid-batch.
        let deletionRestart: any CacheDeletionPort = cacheRestart
        cacheRestart._setCrashHookForTesting { point in
            if point == .afterManifestDeleteBeforeUnlink {
                throw DefaultFileSystemCacheManager.SimulatedCrashError()
            }
        }
        let failBatch = try deletionRestart.clearDeletableCachedBindings(protectionFallback: .known([]))
        cacheRestart._setCrashHookForTesting(nil)
        #expect(failBatch.failedCount >= 1)

        // Re-verify any remaining items can be cleared cleanly with exact freedBytes.
        let remainingAfterFail = cacheRestart.listAvailable()
        if !remainingAfterFail.isEmpty {
            let clearRemainder = await stackRestart.router.clearDeletableCachedSets()
            #expect(clearRemainder.failedCount == 0)
        }
        #expect(cacheRestart.listAvailable().isEmpty)
        // Restart once more to GC any file whose manifest delete happened before SimulatedCrashError.
        let cacheAfterCrashGC = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        #expect(cacheAfterCrashGC.listAvailable().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: sharedADiskURL.path))
        // Suppress unused variable warning for bytesShared/bytesNew by asserting on a clean two-alias + solo clearAll.
        _ = try cacheAfterCrashGC.store(
            downloadedZip: srcNew,
            meta: TrainingSetMetaItem(id: 303, stockCode: "600333", stockName: "测试600333", filename: "pair_clean_1.sqlite", schemaVersion: 2, contentHash: "33333333")
        )
        _ = try cacheAfterCrashGC.store(
            downloadedZip: srcNew,
            meta: TrainingSetMetaItem(id: 304, stockCode: "600333", stockName: "测试600333", filename: "pair_clean_2.sqlite", schemaVersion: 2, contentHash: "33333333")
        )
        _ = try cacheAfterCrashGC.store(
            downloadedZip: srcShared,
            meta: TrainingSetMetaItem(id: 305, stockCode: "600222", stockName: "测试600222", filename: "solo_clean.sqlite", schemaVersion: 2, contentHash: "22222222")
        )
        let cleanStack = makeRouterStack(appDB: appDB, cache: cacheAfterCrashGC)
        let clearFinal = await cleanStack.router.clearDeletableCachedSets()
        #expect(clearFinal == CacheClearOutcome(
            deletedCount: 3,
            skippedProtectedCount: 0,
            failedCount: 0,
            freedBytes: bytesShared + bytesNew
        ))
        #expect(cacheAfterCrashGC.listAvailable().isEmpty)
    }

    // MARK: - 5. Reset / Archived Epoch Delete Converges >20 Capacity Without Restart

    @Test("reset/deleteArchivedEpoch 退护后无需重启即收敛至 <= 20 且同步刷新首页计数")
    func resetAndEpochDelete_convergeOver20CapacityWithoutRestart() async throws {
        let (_, _, cacheRoot, appDB, cleanup) = try makeEnv()
        defer { cleanup() }

        // Seed 21 legacy files before startup (adoption preserves >20 until convergence).
        // Index 1 uses canonical backend name (stockCode_startDatetime.sqlite) so PendingTraining-only
        // compatibility check promotes it to bound while protecting it.
        let start1: Int64 = 1_700_000_000 + 86_400
        let protectedName1 = "600001_\(start1).sqlite"
        for i in 1...21 {
            let startDT = 1_700_000_000 + Int64(i) * 86_400
            let (src, cleanSrc) = try makeHealthySqlite(
                stockCode: String(format: "600%03d", i),
                schemaVersion: 2,
                startDatetime: startDT
            )
            defer { cleanSrc() }
            let logicalName = i == 1 ? protectedName1 : "cap_\(i).sqlite"
            let dest = cacheRoot.appendingPathComponent("\(i)__\(logicalName)")
            try FileManager.default.copyItem(at: src, to: dest)
            let accessDate = Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + i * 10))
            try FileManager.default.setAttributes([.modificationDate: accessDate], ofItemAtPath: dest.path)
        }

        // Protect the oldest file (protectedName1) with pending_training.
        let epoch1 = try appDB.activeEpoch()
        try appDB.savePending(try makePendingTraining(filename: protectedName1, sessionKey: "sk-cap-1", epoch: epoch1))

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        #expect(cache.listAvailable().count == 21)

        let stack = makeRouterStack(appDB: appDB, cache: cache)
        await stack.router.loadHome()
        #expect(stack.router.homeContent.availableCacheCount == 21)

        // Reset progress clears pending_training and MUST immediately converge capacity to <= 20 without restart.
        try await stack.router.resetAllProgressAndReload()
        #expect(cache.listAvailable().count == 20)
        #expect(stack.router.homeContent.availableCacheCount == 20)
        #expect(!FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent("1__\(protectedName1)").path))

        // Also verify deleteArchivedEpoch converges >20 protected by pending_replay without restart.
        // Insert a record in epoch1, archive epoch1 via updateInitialCapitalAndResetAndReload,
        // then test deleteArchivedEpoch when pending_replay cleared + >20 installed.
        let recId = try insertRecord(appDB: appDB, filename: "cap_2.sqlite", stockCode: "600002", createdAt: 500)
        try await stack.router.updateInitialCapitalAndResetAndReload(200_000)
        let archivedEpoch = try #require(stack.router.epochs.first { $0.id == epoch1.id && $0.status == .archived })

        // Simulate 21st file bound via legacy adoption on disk? No, install 20th+21st by adding a pending_replay on cap_2 and seeding 21st via DB commit.
        try appDB.saveReplay(PendingReplay(
            recordId: recId,
            trainingSetFilename: "cap_2.sqlite",
            trainingSetSchemaVersion: 2,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_050,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        ))
        let (extraSrc, cleanExtra) = try makeHealthySqlite(stockCode: "600099", schemaVersion: 2)
        defer { cleanExtra() }
        let (extraSha, extraBytes) = try sha256AndSize(of: extraSrc)
        let extraRel = "objects/\(extraSha).sqlite"
        try FileManager.default.copyItem(at: extraSrc, to: cacheRoot.appendingPathComponent(extraRel))
        _ = try appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "cap_extra.sqlite",
                schemaVersion: 2,
                contentSha256: extraSha,
                storageRelPath: extraRel,
                byteSize: extraBytes,
                stockCode: "600099",
                stockName: "测试600099",
                startDatetime: 1_700_000_000,
                endDatetime: 1_700_001_260,
                source: .localDirect(trainingSetId: 99),
                maxCachedSets: 25
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )
        await stack.router.loadHome()
        #expect(stack.router.homeContent.availableCacheCount == 21)

        await stack.router.deleteArchivedEpoch(id: archivedEpoch.id)
        #expect(cache.listAvailable().count == 20)
        #expect(stack.router.homeContent.availableCacheCount == 20)
    }

    // MARK: - 6. InMemoryCacheManager CacheDeletionPort Mirror

    @Test("InMemoryCacheManager CacheDeletionPort 镜像：共享别名 freedBytes == 0、last physical bytes only、expectedSha256、tombstone 与 clearAll 精确计数")
    func inMemoryCacheManager_mirrorsCacheDeletionPortSharedAliasAndClearAccounting() async throws {
        let (dir, _, _, _, cleanup) = try makeEnv()
        defer { cleanup() }

        let fileAURL = dir.appendingPathComponent("shared_mem.sqlite")
        let payload = Data(repeating: 0x5A, count: 3072)
        try payload.write(to: fileAURL)
        let wrongFileURL = dir.appendingPathComponent("unique_mem.sqlite")
        try Data(repeating: 0x7B, count: 1536).write(to: wrongFileURL)

        let pendingRepo = InMemoryPendingTrainingRepository()
        let replayRepo = InMemoryPendingReplayRepository()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pendingRepo,
                pendingReplay: replayRepo
            )
        )

        let f1 = try cache.store(
            downloadedZip: fileAURL,
            meta: TrainingSetMetaItem(id: 1, stockCode: "600001", stockName: "A1", filename: "m1.sqlite", schemaVersion: 2, contentHash: "11111111")
        )
        let f2 = try cache.store(
            downloadedZip: fileAURL,
            meta: TrainingSetMetaItem(id: 2, stockCode: "600001", stockName: "A2", filename: "m2.sqlite", schemaVersion: 2, contentHash: "11111111")
        )
        _ = try cache.store(
            downloadedZip: wrongFileURL,
            meta: TrainingSetMetaItem(id: 3, stockCode: "600002", stockName: "A3", filename: "m3.sqlite", schemaVersion: 2, contentHash: "22222222")
        )

        let deletionPort: any CacheDeletionPort = cache
        let sharedSha = try #require(f1.contentSha256)
        #expect(f2.contentSha256 == sharedSha)

        // expectedSha256 mismatch fails
        let mismatch = try deletionPort.deleteCachedBinding(
            logicalFilename: "m1.sqlite",
            schemaVersion: 2,
            expectedSha256: String(repeating: "e", count: 64),
            protectionFallback: .known([])
        )
        if case .failed = mismatch {} else {
            Issue.record("expected .failed on sha mismatch")
        }

        // Delete m1 -> shared with m2 -> freedBytes == 0
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "m1.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        ) == .deleted(freedBytes: 0))

        // Stale fallback .known([]) blocked when live pending exists in repoVerifier
        try pendingRepo.savePending(PendingTraining(
            trainingSetFilename: "m2.sqlite",
            trainingSetSchemaVersion: 2,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data("{}".utf8),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: "sk-mem"
        ))
        let inventory = try deletionPort.inspectInventoryWithProtection(protectionFallback: .known([]))
        #expect(inventory.protection.isProtected(filename: "m2.sqlite", schemaVersion: 2))
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "m2.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        ) == .blockedByPending)

        // clearAll deletes m3 (1536 bytes), skips m2 (protected)
        let clearRes = try deletionPort.clearDeletableCachedBindings(protectionFallback: .known([]))
        #expect(clearRes == CacheClearOutcome(deletedCount: 1, skippedProtectedCount: 1, failedCount: 0, freedBytes: 1536))

        // Unprotect m2 and delete last physical owner -> freedBytes == 3072
        try pendingRepo.clearPending()
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "m2.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        ) == .deleted(freedBytes: 3072))
    }
}
