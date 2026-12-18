import Foundation
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@MainActor
@Suite("CacheDeletionAndSharedAliasTests")
struct CacheDeletionAndSharedAliasTests {
    private typealias S = CacheDeletionTestSupport

    // MARK: - 1. Shared Alias Deletion, Tombstone Persistence & Legitimate Republish

    @Test("共享 SHA 别名删除与 tombstone 禁开：删 B1 逻辑计数 +1 且 freedBytes == 0，B2 仍可读；重启收编及直接 Replay/Review B1 均被拒且 retryPendingConfirmations 不复活，仅新合法 publish 后重激活")
    func deleteSharedAlias_marksTombstone_blocksReplayReviewAndResurrection_untilLegitimateRepublish() async throws {
        let env = try S.makeEnv()
        defer { env.cleanup() }
        let (srcURL, cleanupSrc) = try S.makeHealthySqlite(stockCode: "600519", schemaVersion: 2)
        defer { cleanupSrc() }
        let (sharedSha, _) = try S.sha256AndSize(of: srcURL)
        let zipEnv = try S.makeEnv()
        defer { zipEnv.cleanup() }
        let (zipURL, crcHex) = try S.makeZip(in: zipEnv.dir, sqliteURL: srcURL, name: "600519_1700000000")

        let cache = try DefaultFileSystemCacheManager(cacheRoot: env.cacheRoot, manifestStore: env.appDB)
        let api = StubCacheDeletionAPIClient(downloadURL: zipURL)
        let stack = S.makeRouterStack(appDB: env.appDB, cache: cache, api: api)
        let metaB1 = makeMeta(id: 101, filename: "b1_shared.zip", crcHex: crcHex)
        let (recB1, recB2) = try await publishSharedPair(
            cache: cache,
            appDB: env.appDB,
            stack: stack,
            srcURL: srcURL,
            metaB1: metaB1,
            crcHex: crcHex,
            sharedSha: sharedSha
        )
        try await assertTombstoneDeleteAndReadability(
            cache: cache,
            env: env,
            stack: stack,
            recB1: recB1,
            recB2: recB2,
            sharedSha: sharedSha
        )
        try await assertRestartNoResurrectAndRepublish(
            env: env,
            api: api,
            metaB1: metaB1,
            recB1: recB1
        )
    }

    private func makeMeta(
        id: Int,
        stockCode: String = "600519",
        filename: String,
        crcHex: String
    ) -> TrainingSetMetaItem {
        TrainingSetMetaItem(
            id: id,
            stockCode: stockCode,
            stockName: "测试\(stockCode)",
            filename: filename,
            schemaVersion: 2,
            contentHash: crcHex
        )
    }

    private func publishSharedPair(
        cache: DefaultFileSystemCacheManager,
        appDB: DefaultAppDB,
        stack: CacheDeletionRouterStack,
        srcURL: URL,
        metaB1: TrainingSetMetaItem,
        crcHex: String,
        sharedSha: String
    ) async throws -> (Int64, Int64) {
        let runRes = await stack.acceptance.run(meta: metaB1, leaseId: "lease-b1-confirmed")
        guard case .confirmed = runRes else {
            Issue.record("expected .confirmed for B1, got \(runRes)")
            throw AppError.internalError(module: "test", detail: "B1 confirmation failed")
        }
        let metaB2 = makeMeta(id: 102, filename: "b2_shared.sqlite", crcHex: crcHex)
        let fileB2 = try cache.store(downloadedZip: srcURL, meta: metaB2)
        #expect(fileB2.contentSha256 == sharedSha)
        let recB1 = try S.insertRecord(appDB: appDB, filename: "b1_shared.sqlite", createdAt: 101)
        let recB2 = try S.insertRecord(appDB: appDB, filename: "b2_shared.sqlite", createdAt: 102)
        let fileB1 = try #require(cache.listAvailable().first { $0.filename == "b1_shared.sqlite" })
        #expect(fileB1.contentSha256 == sharedSha)
        return (recB1, recB2)
    }

    private func assertTombstoneDeleteAndReadability(
        cache: DefaultFileSystemCacheManager,
        env: CacheDeletionTestEnv,
        stack: CacheDeletionRouterStack,
        recB1: Int64,
        recB2: Int64,
        sharedSha: String
    ) async throws {
        let deletionPort: any CacheDeletionPort = cache
        let delOutcome = try deletionPort.deleteCachedBinding(
            logicalFilename: "b1_shared.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        )
        #expect(delOutcome == .deleted(freedBytes: 0))

        let b1Record = try #require(
            try env.appDB.fetchBinding(logicalFilename: "b1_shared.sqlite", schemaVersion: 2)
        )
        #expect(b1Record.isDeletionTombstone)
        #expect(b1Record.boundSha256 == sharedSha)
        let canonicalPath = env.cacheRoot.appendingPathComponent("objects/\(sharedSha).sqlite")
        #expect(FileManager.default.fileExists(atPath: canonicalPath.path))
        #expect(cache.listAvailable().map(\.filename) == ["b2_shared.sqlite"])

        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await stack.coordinator.replay(recordId: recB1)
        }
        await #expect(throws: AppError.trainingSet(.fileNotFound)) {
            _ = try await stack.coordinator.review(recordId: recB1)
        }
        let replayB2 = try await stack.coordinator.replay(recordId: recB2)
        #expect(replayB2.flow.mode == .replay)
        await stack.coordinator.endSession()
        let reviewB2 = try await stack.coordinator.review(recordId: recB2)
        #expect(reviewB2.flow.mode == .review)
        await stack.coordinator.endSession()
    }

    private func assertRestartNoResurrectAndRepublish(
        env: CacheDeletionTestEnv,
        api: StubCacheDeletionAPIClient,
        metaB1: TrainingSetMetaItem,
        recB1: Int64
    ) async throws {
        let cacheRestart = try DefaultFileSystemCacheManager(cacheRoot: env.cacheRoot, manifestStore: env.appDB)
        let stackRestart = S.makeRouterStack(appDB: env.appDB, cache: cacheRestart, api: api)
        await stackRestart.acceptance.retryPendingConfirmations()
        #expect(cacheRestart.listAvailable().map(\.filename) == ["b2_shared.sqlite"])
        let b1AfterRestart = try #require(
            try env.appDB.fetchBinding(logicalFilename: "b1_shared.sqlite", schemaVersion: 2)
        )
        #expect(b1AfterRestart.isDeletionTombstone)

        let (otherSrc, cleanupOther) = try S.makeHealthySqlite(stockCode: "600999", schemaVersion: 2)
        defer { cleanupOther() }
        #expect(throws: (any Error).self) {
            _ = try cacheRestart.store(
                downloadedZip: otherSrc,
                meta: makeMeta(id: 101, stockCode: "600999", filename: "b1_shared.sqlite", crcHex: "deadbeef")
            )
        }
        #expect(try #require(
            try env.appDB.fetchBinding(logicalFilename: "b1_shared.sqlite", schemaVersion: 2)
        ).isDeletionTombstone)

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
        let env = try S.makeEnv()
        defer { env.cleanup() }
        let (srcURL, cleanupSrc) = try S.makeHealthySqlite(stockCode: "600519", schemaVersion: 2)
        defer { cleanupSrc() }
        let (sharedSha, physicalBytes) = try S.sha256AndSize(of: srcURL)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: env.cacheRoot, manifestStore: env.appDB)
        let deletionPort: any CacheDeletionPort = cache
        let leasePort: any CacheLeaseProviding = cache

        _ = try cache.store(downloadedZip: srcURL, meta: makeMeta(id: 1, filename: "b1.sqlite", crcHex: "11111111"))
        _ = try cache.store(downloadedZip: srcURL, meta: makeMeta(id: 2, filename: "b2.sqlite", crcHex: "11111111"))

        let mismatchOutcome = try deletionPort.deleteCachedBinding(
            logicalFilename: "b1.sqlite",
            schemaVersion: 2,
            expectedSha256: String(repeating: "f", count: 64),
            protectionFallback: .known([])
        )
        if case .failed = mismatchOutcome {} else {
            Issue.record("expected .failed on expectedSha256 mismatch, got \(mismatchOutcome)")
        }
        #expect(cache.listAvailable().count == 2)

        try await assertPendingAndLeaseBlockThenDeleteLastPhysical(
            env: env,
            cache: cache,
            deletionPort: deletionPort,
            leasePort: leasePort,
            sharedSha: sharedSha,
            physicalBytes: physicalBytes
        )
    }

    private func assertPendingAndLeaseBlockThenDeleteLastPhysical(
        env: CacheDeletionTestEnv,
        cache: DefaultFileSystemCacheManager,
        deletionPort: any CacheDeletionPort,
        leasePort: any CacheLeaseProviding,
        sharedSha: String,
        physicalBytes: Int64
    ) async throws {
        let epoch = try env.appDB.activeEpoch()
        try env.appDB.savePending(try S.makePendingTraining(filename: "b1.sqlite", sessionKey: "sk-b1", epoch: epoch))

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

        let objectsDir = env.cacheRoot.appendingPathComponent("objects", isDirectory: true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: objectsDir.path) == ["\(sharedSha).sqlite"])

        try env.appDB.clearPending()
        let leased = try leasePort.acquirePublishedReader(
            filename: "b1.sqlite",
            expectedSchemaVersion: 2,
            purpose: .freshNormal,
            dbFactory: DefaultTrainingSetDBFactory()
        )
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "b1.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        ) == .blockedByPending)

        leased.reader.close()
        let lastOutcome = try deletionPort.deleteCachedBinding(
            logicalFilename: "b1.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        )
        #expect(lastOutcome == .deleted(freedBytes: physicalBytes))
        #expect(try FileManager.default.contentsOfDirectory(atPath: objectsDir.path).isEmpty)
        #expect(cache.listAvailable().isEmpty)
    }

    // MARK: - 6. InMemoryCacheManager CacheDeletionPort Mirror

    @Test("InMemoryCacheManager CacheDeletionPort 镜像：共享别名 freedBytes == 0、last physical bytes only、expectedSha256、tombstone 与 clearAll 精确计数")
    func inMemoryCacheManager_mirrorsCacheDeletionPortSharedAliasAndClearAccounting() async throws {
        let env = try S.makeEnv()
        defer { env.cleanup() }

        let fileAURL = env.dir.appendingPathComponent("shared_mem.sqlite")
        try Data(repeating: 0x5A, count: 3072).write(to: fileAURL)
        let wrongFileURL = env.dir.appendingPathComponent("unique_mem.sqlite")
        try Data(repeating: 0x7B, count: 1536).write(to: wrongFileURL)

        let pendingRepo = InMemoryPendingTrainingRepository()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pendingRepo,
                pendingReplay: InMemoryPendingReplayRepository()
            )
        )
        let f1 = try cache.store(
            downloadedZip: fileAURL,
            meta: makeMeta(id: 1, stockCode: "600001", filename: "m1.sqlite", crcHex: "11111111")
        )
        let f2 = try cache.store(
            downloadedZip: fileAURL,
            meta: makeMeta(id: 2, stockCode: "600001", filename: "m2.sqlite", crcHex: "11111111")
        )
        _ = try cache.store(
            downloadedZip: wrongFileURL,
            meta: makeMeta(id: 3, stockCode: "600002", filename: "m3.sqlite", crcHex: "22222222")
        )

        let deletionPort: any CacheDeletionPort = cache
        let sharedSha = try #require(f1.contentSha256)
        #expect(f2.contentSha256 == sharedSha)

        let mismatch = try deletionPort.deleteCachedBinding(
            logicalFilename: "m1.sqlite",
            schemaVersion: 2,
            expectedSha256: String(repeating: "e", count: 64),
            protectionFallback: .known([])
        )
        if case .failed = mismatch {} else {
            Issue.record("expected .failed on sha mismatch")
        }
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "m1.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        ) == .deleted(freedBytes: 0))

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

        let clearRes = try deletionPort.clearDeletableCachedBindings(protectionFallback: .known([]))
        #expect(clearRes == CacheClearOutcome(deletedCount: 1, skippedProtectedCount: 1, failedCount: 0, freedBytes: 1536))
        try pendingRepo.clearPending()
        #expect(try deletionPort.deleteCachedBinding(
            logicalFilename: "m2.sqlite",
            schemaVersion: 2,
            expectedSha256: sharedSha,
            protectionFallback: .known([])
        ) == .deleted(freedBytes: 3072))
    }
}
