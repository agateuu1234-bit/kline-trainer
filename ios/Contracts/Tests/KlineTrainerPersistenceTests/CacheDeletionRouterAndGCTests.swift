import Foundation
import Testing
@preconcurrency import GRDB
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@MainActor
@Suite("CacheDeletionRouterAndGCTests")
struct CacheDeletionRouterAndGCTests {
    private typealias S = CacheDeletionTestSupport

    // MARK: - 3. AppRouter Stale Inventory Protection Re-check & Unknown Fail-Closed

    @Test("AppRouter 锁外快照非授权且未知保护 fail-closed：inventory 后并发新增 pending 或 activeReader 重核拦截，pending 损坏返回 .blockedByProtectionUnknown 且 clearAll 不删")
    func appRouterDelete_staleSnapshotBlockedInsideCacheQueueWhenPendingOrReaderAppears_andUnknownProtectionFailClosed() async throws {
        let env = try S.makeEnv()
        defer { env.cleanup() }
        let (srcA, cleanupA) = try S.makeHealthySqlite(stockCode: "600519", schemaVersion: 2)
        defer { cleanupA() }
        let (srcB, cleanupB) = try S.makeHealthySqlite(stockCode: "600036", schemaVersion: 2)
        defer { cleanupB() }

        let cache = try DefaultFileSystemCacheManager(cacheRoot: env.cacheRoot, manifestStore: env.appDB)
        _ = try cache.store(
            downloadedZip: srcA,
            meta: TrainingSetMetaItem(
                id: 1, stockCode: "600519", stockName: "测试600519",
                filename: "alpha.sqlite", schemaVersion: 2, contentHash: "11111111"
            )
        )
        _ = try cache.store(
            downloadedZip: srcB,
            meta: TrainingSetMetaItem(
                id: 2, stockCode: "600036", stockName: "测试600036",
                filename: "beta.sqlite", schemaVersion: 2, contentHash: "22222222"
            )
        )

        let stack = S.makeRouterStack(appDB: env.appDB, cache: cache)
        await stack.router.loadHome()
        let (items, initialProtection) = await stack.router.loadCacheInventory()
        #expect(initialProtection == .known([]))
        #expect(items.count == 2)
        let alphaItem = try #require(items.first { $0.file.filename == "alpha.sqlite" })
        let betaItem = try #require(items.first { $0.file.filename == "beta.sqlite" })

        let epoch = try env.appDB.activeEpoch()
        try env.appDB.savePending(try S.makePendingTraining(filename: "alpha.sqlite", sessionKey: "sk-stale-1", epoch: epoch))
        #expect(await stack.router.deleteCachedSet(alphaItem.file) == .blockedByPending)

        let deletionPort: any CacheDeletionPort = cache
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "alpha.sqlite",
            schemaVersion: 2,
            expectedSha256: alphaItem.file.contentSha256,
            protectionFallback: .known([])
        ) == .blockedByPending)

        try await assertReaderAndUnknownProtectionFailClosed(
            env: env, cache: cache, stack: stack, deletionPort: deletionPort, betaFile: betaItem.file
        )
    }

    private func assertReaderAndUnknownProtectionFailClosed(
        env: CacheDeletionTestEnv,
        cache: DefaultFileSystemCacheManager,
        stack: CacheDeletionRouterStack,
        deletionPort: any CacheDeletionPort,
        betaFile: TrainingSetFile
    ) async throws {
        let leasePort: any CacheLeaseProviding = cache
        let betaLease = try leasePort.acquirePublishedReader(
            filename: "beta.sqlite",
            expectedSchemaVersion: 2,
            purpose: .freshNormal,
            dbFactory: DefaultTrainingSetDBFactory()
        )
        #expect(await stack.router.deleteCachedSet(betaFile) == .blockedByPending)
        #expect(try deletionPort.clearDeletableCachedBindings(
            protectionFallback: .known([])
        ) == CacheClearOutcome(deletedCount: 0, skippedProtectedCount: 2, failedCount: 0, freedBytes: 0))
        betaLease.reader.close()

        let rawQueue = try DatabaseQueue(path: env.dbURL.path)
        try await rawQueue.write { db in
            try db.execute(sql: "UPDATE pending_training SET position_data = X'7B626164'")
        }
        #expect(await stack.router.deleteCachedSet(betaFile) == .blockedByProtectionUnknown)
        let clearUnknownOutcome = await stack.router.clearDeletableCachedSets()
        #expect(clearUnknownOutcome == CacheClearOutcome(
            deletedCount: 0, skippedProtectedCount: 2, failedCount: 0, freedBytes: 0
        ))
        #expect(cache.listAvailable().count == 2)
    }

    // MARK: - 4. Legacy Unlink Failure Hides Tombstone & Restart GC + ClearAll Byte Accounting

    @Test("legacy 路径 unlink 失败与重启 GC：原地 legacy 文件删后 unlink 失败即时隐身且禁开；重启仅对非共享 canonical 且同 SHA 无引用的遗留文件安全 unlink，clearAll 精确计数与字节")
    func clearAll_legacyUnlinkFailureHidesTombstone_andStartupGCGathersOrphanWithoutTouchingSharedCanonical() async throws {
        let env = try S.makeEnv()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: env.cacheRoot.path)
            env.cleanup()
        }
        let (srcSolo, cleanupSolo) = try S.makeHealthySqlite(stockCode: "600111", schemaVersion: 2)
        defer { cleanupSolo() }
        let (shaSolo, _) = try S.sha256AndSize(of: srcSolo)
        let (srcShared, cleanupShared) = try S.makeHealthySqlite(stockCode: "600222", schemaVersion: 2)
        defer { cleanupShared() }
        let (shaShared, bytesShared) = try S.sha256AndSize(of: srcShared)

        let soloDiskURL = env.cacheRoot.appendingPathComponent("10__legacy_solo.sqlite")
        let sharedADiskURL = env.cacheRoot.appendingPathComponent("20__shared_a.sqlite")
        let sharedBDiskURL = env.cacheRoot.appendingPathComponent("21__shared_b.sqlite")
        try FileManager.default.copyItem(at: srcSolo, to: soloDiskURL)
        try FileManager.default.copyItem(at: srcShared, to: sharedADiskURL)
        try FileManager.default.copyItem(at: srcShared, to: sharedBDiskURL)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: env.cacheRoot, manifestStore: env.appDB)
        #expect(Set(cache.listAvailable().map(\.filename)) == ["legacy_solo.sqlite", "shared_a.sqlite", "shared_b.sqlite"])
        #expect(try #require(try env.appDB.fetchObject(sha256: shaShared)).storageRelPath == "20__shared_a.sqlite")
        #expect(FileManager.default.fileExists(atPath: soloDiskURL.path))
        #expect(FileManager.default.fileExists(atPath: sharedADiskURL.path))
        #expect(!FileManager.default.fileExists(atPath: sharedBDiskURL.path))

        try await assertLegacyUnlinkFailureAndWrongShaPreserve(
            env: env, cache: cache, soloDiskURL: soloDiskURL, sharedADiskURL: sharedADiskURL
        )
        let cacheRestart = try DefaultFileSystemCacheManager(cacheRoot: env.cacheRoot, manifestStore: env.appDB)
        #expect(!FileManager.default.fileExists(atPath: soloDiskURL.path))
        #expect(FileManager.default.fileExists(atPath: sharedADiskURL.path))
        #expect(FileManager.default.fileExists(atPath: env.cacheRoot.appendingPathComponent("88__wrong_gc.sqlite").path))
        #expect(cacheRestart.listAvailable().map(\.filename) == ["shared_b.sqlite"])
        #expect((try env.appDB.fetchObject(sha256: shaSolo)) == nil)
        #expect((try env.appDB.fetchObject(sha256: shaShared)) != nil)

        try await assertMidBatchFailureRecoveryAndCleanClearBytes(
            env: env, cacheRestart: cacheRestart, srcShared: srcShared, bytesShared: bytesShared, sharedADiskURL: sharedADiskURL
        )
    }

    private func assertLegacyUnlinkFailureAndWrongShaPreserve(
        env: CacheDeletionTestEnv,
        cache: DefaultFileSystemCacheManager,
        soloDiskURL: URL,
        sharedADiskURL: URL
    ) async throws {
        let recSolo = try S.insertRecord(appDB: env.appDB, filename: "legacy_solo.sqlite", stockCode: "600111", createdAt: 200)
        let epoch = try env.appDB.activeEpoch()
        try env.appDB.savePending(try S.makePendingTraining(filename: "shared_b.sqlite", sessionKey: "sk-shared-b", epoch: epoch))
        let stack = S.makeRouterStack(appDB: env.appDB, cache: cache)

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: env.cacheRoot.path)
        let clearOutcome = await stack.router.clearDeletableCachedSets()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: env.cacheRoot.path)
        #expect(clearOutcome == CacheClearOutcome(deletedCount: 2, skippedProtectedCount: 1, failedCount: 0, freedBytes: 0))

        #expect(cache.listAvailable().map(\.filename) == ["shared_b.sqlite"])
        #expect(FileManager.default.fileExists(atPath: soloDiskURL.path))
        #expect(FileManager.default.fileExists(atPath: sharedADiskURL.path))
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await stack.coordinator.replay(recordId: recSolo)
        }
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await stack.coordinator.review(recordId: recSolo)
        }

        let (srcWrong, cleanupWrong) = try S.makeHealthySqlite(stockCode: "600998", schemaVersion: 2)
        defer { cleanupWrong() }
        let wrongShaExpected = String(repeating: "b", count: 64)
        _ = try env.appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "wrong_gc.sqlite", schemaVersion: 2, contentSha256: wrongShaExpected,
                storageRelPath: "88__wrong_gc.sqlite", byteSize: 4096, stockCode: "600998",
                stockName: "测试600998", startDatetime: 1_700_000_000, endDatetime: 1_700_001_260,
                source: .localDirect(trainingSetId: 88)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )
        _ = try env.appDB.deleteBinding(
            logicalFilename: "wrong_gc.sqlite", schemaVersion: 2, expectedSha256: wrongShaExpected,
            activeReaderSha256s: [], protectionFallback: .known([])
        )
        try FileManager.default.copyItem(at: srcWrong, to: env.cacheRoot.appendingPathComponent("88__wrong_gc.sqlite"))
    }

    private func assertMidBatchFailureRecoveryAndCleanClearBytes(
        env: CacheDeletionTestEnv,
        cacheRestart: DefaultFileSystemCacheManager,
        srcShared: URL,
        bytesShared: Int64,
        sharedADiskURL: URL
    ) async throws {
        try env.appDB.clearPending()
        let (srcNew, cleanupNew) = try S.makeHealthySqlite(stockCode: "600333", schemaVersion: 2)
        defer { cleanupNew() }
        let (_, bytesNew) = try S.sha256AndSize(of: srcNew)
        _ = try cacheRestart.store(
            downloadedZip: srcNew,
            meta: TrainingSetMetaItem(
                id: 301, stockCode: "600333", stockName: "测试600333",
                filename: "pair_1.sqlite", schemaVersion: 2, contentHash: "33333333"
            )
        )
        _ = try cacheRestart.store(
            downloadedZip: srcNew,
            meta: TrainingSetMetaItem(
                id: 302, stockCode: "600333", stockName: "测试600333",
                filename: "pair_2.sqlite", schemaVersion: 2, contentHash: "33333333"
            )
        )

        let stackRestart = S.makeRouterStack(appDB: env.appDB, cache: cacheRestart)
        let deletionRestart: any CacheDeletionPort = cacheRestart
        cacheRestart._setCrashHookForTesting { point in
            if point == .afterManifestDeleteBeforeUnlink {
                throw DefaultFileSystemCacheManager.SimulatedCrashError()
            }
        }
        let failBatch = try deletionRestart.clearDeletableCachedBindings(protectionFallback: .known([]))
        cacheRestart._setCrashHookForTesting(nil)
        #expect(failBatch.failedCount >= 1)

        if !cacheRestart.listAvailable().isEmpty {
            let clearRemainder = await stackRestart.router.clearDeletableCachedSets()
            #expect(clearRemainder.failedCount == 0)
        }
        #expect(cacheRestart.listAvailable().isEmpty)

        let cacheAfterCrashGC = try DefaultFileSystemCacheManager(cacheRoot: env.cacheRoot, manifestStore: env.appDB)
        #expect(cacheAfterCrashGC.listAvailable().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: sharedADiskURL.path))

        _ = try cacheAfterCrashGC.store(
            downloadedZip: srcNew,
            meta: TrainingSetMetaItem(
                id: 303, stockCode: "600333", stockName: "测试600333",
                filename: "pair_clean_1.sqlite", schemaVersion: 2, contentHash: "33333333"
            )
        )
        _ = try cacheAfterCrashGC.store(
            downloadedZip: srcNew,
            meta: TrainingSetMetaItem(
                id: 304, stockCode: "600333", stockName: "测试600333",
                filename: "pair_clean_2.sqlite", schemaVersion: 2, contentHash: "33333333"
            )
        )
        _ = try cacheAfterCrashGC.store(
            downloadedZip: srcShared,
            meta: TrainingSetMetaItem(
                id: 305, stockCode: "600222", stockName: "测试600222",
                filename: "solo_clean.sqlite", schemaVersion: 2, contentHash: "22222222"
            )
        )
        let cleanStack = S.makeRouterStack(appDB: env.appDB, cache: cacheAfterCrashGC)
        let clearFinal = await cleanStack.router.clearDeletableCachedSets()
        #expect(clearFinal == CacheClearOutcome(
            deletedCount: 3, skippedProtectedCount: 0, failedCount: 0, freedBytes: bytesShared + bytesNew
        ))
        #expect(cacheAfterCrashGC.listAvailable().isEmpty)
    }

    // MARK: - 5. Reset / Archived Epoch Delete Converges >20 Capacity Without Restart

    @Test("reset/deleteArchivedEpoch 退护后无需重启即收敛至 <= 20 且同步刷新首页计数")
    func resetAndEpochDelete_convergeOver20CapacityWithoutRestart() async throws {
        let env = try S.makeEnv()
        defer { env.cleanup() }
        let start1: Int64 = 1_700_000_000 + 86_400
        let protectedName1 = "600001_\(start1).sqlite"
        for i in 1...21 {
            let startDT = 1_700_000_000 + Int64(i) * 86_400
            let (src, cleanSrc) = try S.makeHealthySqlite(
                stockCode: String(format: "600%03d", i), schemaVersion: 2, startDatetime: startDT
            )
            defer { cleanSrc() }
            let logicalName = i == 1 ? protectedName1 : "cap_\(i).sqlite"
            let dest = env.cacheRoot.appendingPathComponent("\(i)__\(logicalName)")
            try FileManager.default.copyItem(at: src, to: dest)
            let accessDate = Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + i * 10))
            try FileManager.default.setAttributes([.modificationDate: accessDate], ofItemAtPath: dest.path)
        }

        let epoch1 = try env.appDB.activeEpoch()
        try env.appDB.savePending(try S.makePendingTraining(filename: protectedName1, sessionKey: "sk-cap-1", epoch: epoch1))

        let cache = try DefaultFileSystemCacheManager(cacheRoot: env.cacheRoot, manifestStore: env.appDB)
        #expect(cache.listAvailable().count == 21)
        let stack = S.makeRouterStack(appDB: env.appDB, cache: cache)
        await stack.router.loadHome()
        #expect(stack.router.homeContent.availableCacheCount == 21)

        try await stack.router.resetAllProgressAndReload()
        #expect(cache.listAvailable().count == 20)
        #expect(stack.router.homeContent.availableCacheCount == 20)
        #expect(!FileManager.default.fileExists(atPath: env.cacheRoot.appendingPathComponent("1__\(protectedName1)").path))

        try await assertDeleteArchivedEpochConvergesOver20(env: env, cache: cache, stack: stack, epoch1: epoch1)
    }

    private func assertDeleteArchivedEpochConvergesOver20(
        env: CacheDeletionTestEnv,
        cache: DefaultFileSystemCacheManager,
        stack: CacheDeletionRouterStack,
        epoch1: TrainingEpoch
    ) async throws {
        let recId = try S.insertRecord(appDB: env.appDB, filename: "cap_2.sqlite", stockCode: "600002", createdAt: 500)
        try await stack.router.updateInitialCapitalAndResetAndReload(200_000)
        let archivedEpoch = try #require(stack.router.epochs.first { $0.id == epoch1.id && $0.status == .archived })

        try env.appDB.saveReplay(try S.makePendingReplay(recordId: recId, filename: "cap_2.sqlite"))
        let (extraSrc, cleanExtra) = try S.makeHealthySqlite(stockCode: "600099", schemaVersion: 2)
        defer { cleanExtra() }
        let (extraSha, extraBytes) = try S.sha256AndSize(of: extraSrc)
        let extraRel = "objects/\(extraSha).sqlite"
        try FileManager.default.copyItem(at: extraSrc, to: env.cacheRoot.appendingPathComponent(extraRel))
        _ = try env.appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "cap_extra.sqlite", schemaVersion: 2, contentSha256: extraSha,
                storageRelPath: extraRel, byteSize: extraBytes, stockCode: "600099",
                stockName: "测试600099", startDatetime: 1_700_000_000, endDatetime: 1_700_001_260,
                source: .localDirect(trainingSetId: 99), maxCachedSets: 25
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
}
