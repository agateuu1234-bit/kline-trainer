import CryptoKit
import Foundation
import Testing
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@Suite("CachePublicationAndCrashTests")
struct CachePublicationAndCrashTests {

    private final class MutableStubAPIClient: APIClient, @unchecked Sendable {
        private let lock = NSLock()
        private var _downloadResult: Result<URL, AppError>
        private var _confirmResults: [Result<Void, AppError>]
        private var _beforeConfirmHook: (@Sendable () throws -> Void)?

        init(
            downloadResult: Result<URL, AppError>,
            confirmResults: [Result<Void, AppError>] = [.success(())],
            beforeConfirmHook: (@Sendable () throws -> Void)? = nil
        ) {
            _downloadResult = downloadResult
            _confirmResults = confirmResults
            _beforeConfirmHook = beforeConfirmHook
        }

        func setDownloadResult(_ result: Result<URL, AppError>) {
            lock.withLock { _downloadResult = result }
        }

        func setConfirmResults(_ results: [Result<Void, AppError>]) {
            lock.withLock { _confirmResults = results }
        }

        func setBeforeConfirmHook(_ hook: (@Sendable () throws -> Void)?) {
            lock.withLock { _beforeConfirmHook = hook }
        }

        func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
            throw AppError.internalError(module: "test", detail: "unused")
        }

        func downloadTrainingSet(id: Int) async throws -> URL {
            let res = lock.withLock { _downloadResult }
            return try res.get()
        }

        func confirmTrainingSet(id: Int, leaseId: String) async throws {
            let hook = lock.withLock { _beforeConfirmHook }
            if let hook {
                try hook()
            }
            let res = lock.withLock { () -> Result<Void, AppError> in
                if _confirmResults.isEmpty { return .success(()) }
                return _confirmResults.count > 1 ? _confirmResults.removeFirst() : _confirmResults[0]
            }
            try res.get()
        }
    }

    private func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func makeTestEnv() throws -> (dir: URL, appDB: DefaultAppDB, cacheRoot: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CachePubCrash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("app.sqlite")
        let cacheRoot = dir.appendingPathComponent("cache", isDirectory: true)
        let appDB = try DefaultAppDB(dbPath: dbURL)
        return (dir, appDB, cacheRoot)
    }

    private func makeHealthySqlite(stockCode: String = "600001", schemaVersion: Int = 2) throws -> (url: URL, cleanup: () -> Void) {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = schemaVersion
        opts.meta = TrainingSetMeta(
            stockCode: stockCode,
            stockName: "测试\(stockCode)",
            startDatetime: 1_700_000_000,
            endDatetime: 1_700_086_400
        )
        if schemaVersion == 3 {
            let base: Int64 = 1_700_000_000
            let m1 = (0..<8).map { i in (base + Int64(i) * 60, Optional(i), i) }
            let last = base + 7 * 60
            opts.candles = [
                (.m1, m1),
                (.m3, [(base + 2 * 60, nil, 2), (last, nil, 7)]),
                (.m5, [(base + 4 * 60, nil, 4), (last, nil, 7)]),
                (.m15, [(last, nil, 7)]),
                (.m30, [(last, nil, 7)]),
                (.m60, [(last, nil, 7)]),
                (.daily, [(1_699_977_600, nil, 7)]),
                (.weekly, [(1_699_804_800, nil, 7)]),
                (.monthly, [(1_698_768_000, nil, 7)]),
            ]
        }
        return try TrainingSetSQLiteFixture.make(opts)
    }

    private func makeZipFromSqlite(in dir: URL, sqliteURL: URL, name: String) throws -> (zipURL: URL, expectedCRC32Hex: String) {
        let data = try Data(contentsOf: sqliteURL)
        return try ZipFixture.makeMinimalSqliteZip(
            in: dir,
            zipFileName: "\(name).zip",
            sqliteFileName: "\(name).sqlite",
            sqlitePayload: data
        )
    }

    @Test("publishDownload: 落盘 objects/<sha256>.sqlite，单事务写 cache_objects + cache_bindings(has_local_owner=0) + .stored journal")
    func publishDownload_writesCanonicalObjectAndSingleTransactionJournal() async throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcURL, cleanupSrc) = try makeHealthySqlite(stockCode: "600519", schemaVersion: 3)
        defer { cleanupSrc() }
        let expectedSha = try sha256Hex(of: srcURL)
        let (zipURL, crcHex) = try makeZipFromSqlite(in: dir, sqliteURL: srcURL, name: "600519_1700000000")

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let api = MutableStubAPIClient(
            downloadResult: .success(zipURL),
            confirmResults: [.failure(AppError.network(.offline))]
        )
        let runner = DownloadAcceptanceRunner(
            api: api,
            cache: cache,
            dbFactory: DefaultTrainingSetDBFactory(),
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let meta = TrainingSetMetaItem(
            id: 101,
            stockCode: "600519",
            stockName: "测试600519",
            filename: "600519_1700000000.zip",
            schemaVersion: 3,
            contentHash: crcHex
        )

        let res = await runner.run(meta: meta, leaseId: "lease-pub-1")
        guard case .rejected = res else {
            Issue.record("expected network pending (.rejected) outcome, got \(res)")
            return
        }

        let canonicalPath = "objects/\(expectedSha).sqlite"
        let canonicalFile = cacheRoot.appendingPathComponent(canonicalPath)
        #expect(FileManager.default.fileExists(atPath: canonicalFile.path))

        let obj = try #require(try appDB.fetchObject(sha256: expectedSha))
        #expect(obj.storageRelPath == canonicalPath)
        #expect(obj.schemaVersion == 3)

        let binding = try #require(try appDB.fetchBinding(logicalFilename: "600519_1700000000.sqlite", schemaVersion: 3))
        #expect(binding.boundSha256 == expectedSha)
        #expect(binding.bindingState == .bound)
        #expect(binding.isInstalled)
        #expect(!binding.hasLocalOwner)

        let pendingRows = try appDB.listByState(.confirmPending)
        #expect(pendingRows.count == 1)
        #expect(pendingRows[0].contentSha256 == expectedSha)
        #expect(pendingRows[0].logicalFilename == "600519_1700000000.sqlite")
        #expect(pendingRows[0].schemaVersion == 3)
        #expect(pendingRows[0].sqliteLocalPath == canonicalPath)
    }

    @Test("同 SHA 复用真实 storage_rel_path：已收编旧路径再次发布相同 bytes 时绝不建第二份文件或覆写原路径")
    func publish_sameShaWithExistingLegacyRelPath_reusesExistingPathWithoutDuplication() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcURL, cleanupSrc) = try makeHealthySqlite(stockCode: "600036", schemaVersion: 2)
        defer { cleanupSrc() }
        let sha = try sha256Hex(of: srcURL)
        let byteSize = Int64((try Data(contentsOf: srcURL)).count)

        // 先放一个旧路径文件在 cacheRoot 并登记为已收编 legacy storage_rel_path
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let legacyRel = "55__legacy_alias_a.sqlite"
        let legacyURL = cacheRoot.appendingPathComponent(legacyRel)
        try FileManager.default.copyItem(at: srcURL, to: legacyURL)
        _ = try appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "legacy_alias_a.sqlite",
                schemaVersion: 2,
                contentSha256: sha,
                storageRelPath: legacyRel,
                byteSize: byteSize,
                stockCode: "600036",
                stockName: "测试600036",
                startDatetime: 1_700_000_000,
                endDatetime: 1_700_086_400,
                source: .localDirect(trainingSetId: 55)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let adoptedObj = try #require(try appDB.fetchObject(sha256: sha))
        #expect(adoptedObj.storageRelPath == legacyRel)

        // 再次发布完全相同字节的另一逻辑文件名：必须复用 legacyRel，不能建 objects/<sha>.sqlite
        let aliasMeta = TrainingSetMetaItem(
            id: 56,
            stockCode: "600036",
            stockName: "测试600036",
            filename: "alias_b.zip",
            schemaVersion: 2,
            contentHash: "deadbeef"
        )
        let published = try cache.store(downloadedZip: srcURL, meta: aliasMeta)
        #expect(published.contentSha256 == sha)
        #expect(published.localURL.standardizedFileURL.resolvingSymlinksInPath().path == legacyURL.standardizedFileURL.resolvingSymlinksInPath().path)
        let canonicalURL = cacheRoot.appendingPathComponent("objects/\(sha).sqlite")
        #expect(!FileManager.default.fileExists(atPath: canonicalURL.path))
    }

    @Test("已知 bound digest 禁止不匹配替换：同 (filename, schemaVersion) 不同 SHA 失败闭合且原绑定/文件不动")
    func publish_boundBindingDifferentSha_failsClosedPreservingExisting() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcA, cleanupA) = try makeHealthySqlite(stockCode: "600001", schemaVersion: 2)
        defer { cleanupA() }
        let (srcB, cleanupB) = try makeHealthySqlite(stockCode: "600002", schemaVersion: 2)
        defer { cleanupB() }
        let shaA = try sha256Hex(of: srcA)
        let shaB = try sha256Hex(of: srcB)
        #expect(shaA != shaB)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let first = try cache.store(
            downloadedZip: srcA,
            meta: TrainingSetMetaItem(
                id: 10, stockCode: "600001", stockName: "A",
                filename: "immutable.sqlite", schemaVersion: 2, contentHash: "11111111"
            )
        )
        #expect(first.contentSha256 == shaA)

        #expect(throws: (any Error).self) {
            _ = try cache.store(
                downloadedZip: srcB,
                meta: TrainingSetMetaItem(
                    id: 10, stockCode: "600002", stockName: "B",
                    filename: "immutable.sqlite", schemaVersion: 2, contentHash: "22222222"
                )
            )
        }

        let binding = try #require(try appDB.fetchBinding(logicalFilename: "immutable.sqlite", schemaVersion: 2))
        #expect(binding.boundSha256 == shaA)
        #expect(FileManager.default.fileExists(atPath: first.localURL.path))
        #expect(try appDB.fetchObject(sha256: shaB) == nil)
    }

    @Test("已登记 cache_objects 文件外部缺失/损坏：activeReaderCounts > 0 时 fail-closed；无 reader 与保护时 retire 并转 canonical 路径")
    func publish_missingOrCorruptExistingObject_respectsActiveReadersAndProtection() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (src, cleanupSrc) = try makeHealthySqlite(stockCode: "600010", schemaVersion: 2)
        defer { cleanupSrc() }
        let sha = try sha256Hex(of: src)
        let byteSize = Int64((try Data(contentsOf: src)).count)

        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let legacyRel = "70__legacy_corrupt_case.sqlite"
        let legacyURL = cacheRoot.appendingPathComponent(legacyRel)
        try FileManager.default.copyItem(at: src, to: legacyURL)
        _ = try appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "legacy_corrupt_case.sqlite",
                schemaVersion: 2,
                contentSha256: sha,
                storageRelPath: legacyRel,
                byteSize: byteSize,
                stockCode: "600010",
                stockName: "测试600010",
                startDatetime: 1_700_000_000,
                endDatetime: 1_700_086_400,
                source: .localDirect(trainingSetId: 70)
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        #expect(try appDB.fetchObject(sha256: sha)?.storageRelPath == legacyRel)

        // 外部破坏原旧路径文件
        try Data("CORRUPT".utf8).write(to: legacyURL, options: .atomic)

        // 1. activeReaderCounts > 0 时必须 fail-closed 拒写，不 retire、不覆写
        cache._setActiveReaderCountForTesting(sha256: sha, count: 1)
        #expect(throws: (any Error).self) {
            _ = try cache.store(
                downloadedZip: src,
                meta: TrainingSetMetaItem(
                    id: 71, stockCode: "600010", stockName: "测试600010",
                    filename: "new_alias.sqlite", schemaVersion: 2, contentHash: "deadbeef"
                )
            )
        }
        #expect(try appDB.fetchObject(sha256: sha)?.storageRelPath == legacyRel)
        cache._setActiveReaderCountForTesting(sha256: sha, count: 0)

        // 2. 无 reader 且无 pending 保护：retire 旧 object 并按 canonical objects/<sha>.sqlite 发布
        let published = try cache.store(
            downloadedZip: src,
            meta: TrainingSetMetaItem(
                id: 71, stockCode: "600010", stockName: "测试600010",
                filename: "new_alias.sqlite", schemaVersion: 2, contentHash: "deadbeef"
            )
        )
        let canonicalRel = "objects/\(sha).sqlite"
        #expect(try appDB.fetchObject(sha256: sha)?.storageRelPath == canonicalRel)
        #expect(published.localURL.lastPathComponent == "\(sha).sqlite")
        #expect(FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent(canonicalRel).path))
    }

    @Test("20 组全受保护时拒绝超容写入，未受保护时按 (last_accessed_at_ns, content_sha256) 驱逐并安全处理共享物理文件")
    func publish_20Cap_rejectsWhenAllProtected_evictsOldestUnprotected() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)

        var storedShas: [String] = []
        for i in 1...20 {
            let (src, cleanup) = try makeHealthySqlite(stockCode: String(format: "600%03d", i), schemaVersion: 2)
            defer { cleanup() }
            let f = try cache.store(
                downloadedZip: src,
                meta: TrainingSetMetaItem(
                    id: i, stockCode: String(format: "600%03d", i), stockName: "S\(i)",
                    filename: "cap_\(i).sqlite", schemaVersion: 2, contentHash: "deadbeef"
                )
            )
            let sha = try #require(f.contentSha256)
            storedShas.append(sha)
            cache._setActiveReaderCountForTesting(sha256: sha, count: 1)
        }
        #expect(cache.listAvailable().count == 20)

        // 全部 20 个被 activeReader 保护 -> 第 21 个拒绝超容写入
        let (src21, cleanup21) = try makeHealthySqlite(stockCode: "600021", schemaVersion: 2)
        defer { cleanup21() }
        #expect(throws: (any Error).self) {
            _ = try cache.store(
                downloadedZip: src21,
                meta: TrainingSetMetaItem(
                    id: 21, stockCode: "600021", stockName: "S21",
                    filename: "cap_21.sqlite", schemaVersion: 2, contentHash: "deadbeef"
                )
            )
        }
        #expect(cache.listAvailable().count == 20)

        // 释放第 2 个的保护（保留第 1 个受保护），第 21 个应驱逐 cap_2.sqlite 而保留 cap_1.sqlite
        cache._setActiveReaderCountForTesting(sha256: storedShas[1], count: 0)
        _ = try cache.store(
            downloadedZip: src21,
            meta: TrainingSetMetaItem(
                id: 21, stockCode: "600021", stockName: "S21",
                filename: "cap_21.sqlite", schemaVersion: 2, contentHash: "deadbeef"
            )
        )
        let afterNames = Set(cache.listAvailable().map(\.filename))
        #expect(afterNames.count == 20)
        #expect(afterNames.contains("cap_1.sqlite"))
        #expect(!afterNames.contains("cap_2.sqlite"))
        #expect(afterNames.contains("cap_21.sqlite"))
        for sha in storedShas {
            cache._setActiveReaderCountForTesting(sha256: sha, count: 0)
        }
    }

    @Test("409/404 .rejected 撤回：有其它 fresh 归属者保活；rejected-only 无保护立即删 object 与文件；有 pending/activeReader 保护则留盘供续局但禁 fresh；confirmPending->409 撤回事务回滚不留半态")
    func retractRejectedLease_respectsRemainingOwnersPendingProtectionAndSingleTxRollback() async throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Case 1: B2 (localDirect) 共享同 SHA 时 B1 409 撤回 -> object 保活，B2 保持可用
        let (srcShared, cleanupShared) = try makeHealthySqlite(stockCode: "600100", schemaVersion: 2)
        defer { cleanupShared() }
        let shaShared = try sha256Hex(of: srcShared)
        let (zipShared, crcShared) = try makeZipFromSqlite(in: dir, sqliteURL: srcShared, name: "shared_b1")

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        _ = try cache.store(
            downloadedZip: srcShared,
            meta: TrainingSetMetaItem(
                id: 100, stockCode: "600100", stockName: "共享",
                filename: "shared_b2.sqlite", schemaVersion: 2, contentHash: crcShared
            )
        )
        let api409 = MutableStubAPIClient(
            downloadResult: .success(zipShared),
            confirmResults: [.failure(AppError.network(.leaseExpired))]
        )
        let runner409 = DownloadAcceptanceRunner(
            api: api409, cache: cache, dbFactory: DefaultTrainingSetDBFactory(), journal: appDB,
            integrity: DefaultZipIntegrityVerifier(), extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(), cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let b1Meta = TrainingSetMetaItem(
            id: 101, stockCode: "600100", stockName: "共享",
            filename: "shared_b1.zip", schemaVersion: 2, contentHash: crcShared
        )
        let outB1 = await runner409.run(meta: b1Meta, leaseId: "lease-b1")
        if case .rejected(.network(.leaseExpired)) = outB1 {} else {
            Issue.record("expected leaseExpired, got \(outB1)")
        }
        #expect(try appDB.fetchObject(sha256: shaShared) != nil)
        #expect(FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent("objects/\(shaShared).sqlite").path))
        #expect(cache.listAvailable().map(\.filename) == ["shared_b2.sqlite"])

        // Case 2: confirmPending -> 409 遇 retract 事务崩溃 -> 重启前保持 confirmPending 无半态 -> retryPendingConfirmations 后原子 .rejected 且删除无保护物理文件
        let (srcSolo, cleanupSolo) = try makeHealthySqlite(stockCode: "600102", schemaVersion: 2)
        defer { cleanupSolo() }
        let shaSolo = try sha256Hex(of: srcSolo)
        let (zipSolo, crcSolo) = try makeZipFromSqlite(in: dir, sqliteURL: srcSolo, name: "solo_409")
        api409.setDownloadResult(.success(zipSolo))

        cache._setCrashHookForTesting { point in
            if point == .afterConfirmPendingBeforeRetract {
                throw DefaultFileSystemCacheManager.SimulatedCrashError()
            }
        }
        let soloMeta = TrainingSetMetaItem(
            id: 102, stockCode: "600102", stockName: "独享",
            filename: "solo_409.zip", schemaVersion: 2, contentHash: crcSolo
        )
        let outSoloCrash = await runner409.run(meta: soloMeta, leaseId: "lease-solo")
        if case .rejected(.network(.leaseExpired)) = outSoloCrash {} else {
            Issue.record("expected leaseExpired, got \(outSoloCrash)")
        }
        // 重启前：未拆成 .rejected + 留盘无撕裂，依然停留 .confirmPending 且 cache_objects/binding 仍在
        #expect(try appDB.listByState(.confirmPending).count == 1)
        #expect(try appDB.listByState(.rejected).contains(where: { $0.leaseId == "lease-solo" }) == false)
        #expect(try appDB.fetchObject(sha256: shaSolo) != nil)

        // 模拟重启恢复后调用 retryPendingConfirmations()
        cache._setCrashHookForTesting(nil)
        await runner409.retryPendingConfirmations()
        #expect(try appDB.listByState(.confirmPending).isEmpty)
        #expect(try appDB.listByState(.rejected).contains(where: { $0.leaseId == "lease-solo" }))
        #expect(try appDB.fetchObject(sha256: shaSolo) == nil)
        #expect(!FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent("objects/\(shaSolo).sqlite").path))

        // Case 3: rejected-only 受 pending_training 保护 -> 留 object 供续局，但 listFreshEligibleBindings 不含
        let (srcPend, cleanupPend) = try makeHealthySqlite(stockCode: "600103", schemaVersion: 2)
        defer { cleanupPend() }
        let shaPend = try sha256Hex(of: srcPend)
        let (zipPend, crcPend) = try makeZipFromSqlite(in: dir, sqliteURL: srcPend, name: "pend_409")
        let apiPend = MutableStubAPIClient(
            downloadResult: .success(zipPend),
            confirmResults: [.failure(AppError.network(.leaseNotFound))],
            beforeConfirmHook: {
                let pending = try PendingTraining(
                    trainingSetFilename: "pend_409.sqlite",
                    trainingSetSchemaVersion: 2,
                    globalTickIndex: 1,
                    upperPeriod: .m60,
                    lowerPeriod: .daily,
                    positionData: try JSONEncoder().encode(PositionManager()),
                    cashBalance: 100_000,
                    feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                    tradeOperations: [],
                    drawings: [],
                    startedAt: 1_700_000_050,
                    accumulatedCapital: 100_000,
                    drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
                    sessionKey: "sk-pend-409"
                )
                try appDB.savePending(pending)
            }
        )
        let runnerPend = DownloadAcceptanceRunner(
            api: apiPend, cache: cache, dbFactory: DefaultTrainingSetDBFactory(), journal: appDB,
            integrity: DefaultZipIntegrityVerifier(), extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(), cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let pendMeta = TrainingSetMetaItem(
            id: 103, stockCode: "600103", stockName: "续局保护",
            filename: "pend_409.zip", schemaVersion: 2, contentHash: crcPend
        )
        _ = await runnerPend.run(meta: pendMeta, leaseId: "lease-pend")
        #expect(try appDB.fetchObject(sha256: shaPend) != nil)
        #expect(FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent("objects/\(shaPend).sqlite").path))
        #expect(try appDB.listFreshEligibleBindings().contains(where: { $0.binding.logicalFilename == "pend_409.sqlite" }) == false)
    }

    @Test("5 崩溃注入点恢复：1.staging 后 2.objects 落盘事务前 3..stored 提交 confirm 前 4..confirmPending 后/409 撤回前 5.DB 删除后 unlink 前")
    func crashInjection_allFiveBoundaries_recoverDeterministicallyOnRestart() async throws {
        // Crash 1: afterStagingBeforeObjectMove -> leaves .staging-*, cleaned on restart
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }
            let (src, cleanup) = try makeHealthySqlite(stockCode: "600201", schemaVersion: 2)
            defer { cleanup() }

            let cache1 = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            cache1._setCrashHookForTesting { point in
                if point == .afterStagingBeforeObjectMove {
                    throw DefaultFileSystemCacheManager.SimulatedCrashError()
                }
            }
            #expect(throws: DefaultFileSystemCacheManager.SimulatedCrashError.self) {
                _ = try cache1.store(
                    downloadedZip: src,
                    meta: TrainingSetMetaItem(id: 201, stockCode: "600201", stockName: "C1", filename: "c1.sqlite", schemaVersion: 2, contentHash: "11111111")
                )
            }
            let objectsDir = cacheRoot.appendingPathComponent("objects", isDirectory: true)
            let preRestartFiles = (try? FileManager.default.contentsOfDirectory(atPath: objectsDir.path)) ?? []
            #expect(preRestartFiles.contains(where: { $0.hasPrefix(".staging-") }))
            #expect(try appDB.listInstalledBindings().isEmpty)

            _ = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let postRestartFiles = (try? FileManager.default.contentsOfDirectory(atPath: objectsDir.path)) ?? []
            #expect(postRestartFiles.isEmpty)
        }

        // Crash 2: afterObjectMoveBeforeCommit -> leaves orphan objects/<sha>.sqlite, reclaimed on restart GC
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }
            let (src, cleanup) = try makeHealthySqlite(stockCode: "600202", schemaVersion: 2)
            defer { cleanup() }
            let sha = try sha256Hex(of: src)

            let cache1 = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            cache1._setCrashHookForTesting { point in
                if point == .afterObjectMoveBeforeCommit {
                    throw DefaultFileSystemCacheManager.SimulatedCrashError()
                }
            }
            #expect(throws: DefaultFileSystemCacheManager.SimulatedCrashError.self) {
                _ = try cache1.store(
                    downloadedZip: src,
                    meta: TrainingSetMetaItem(id: 202, stockCode: "600202", stockName: "C2", filename: "c2.sqlite", schemaVersion: 2, contentHash: "22222222")
                )
            }
            let orphanURL = cacheRoot.appendingPathComponent("objects/\(sha).sqlite")
            #expect(FileManager.default.fileExists(atPath: orphanURL.path))
            #expect(try appDB.fetchObject(sha256: sha) == nil)

            _ = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            #expect(!FileManager.default.fileExists(atPath: orphanURL.path))
        }

        // Crash 3: .stored committed before confirm (confirm fails transiently) -> retryPendingConfirmations confirms
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }
            let (src, cleanup) = try makeHealthySqlite(stockCode: "600203", schemaVersion: 2)
            defer { cleanup() }
            let (zipURL, crcHex) = try makeZipFromSqlite(in: dir, sqliteURL: src, name: "c3")

            let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let api = MutableStubAPIClient(
                downloadResult: .success(zipURL),
                confirmResults: [.failure(AppError.network(.timeout))]
            )
            let runner = DownloadAcceptanceRunner(
                api: api, cache: cache, dbFactory: DefaultTrainingSetDBFactory(), journal: appDB,
                integrity: DefaultZipIntegrityVerifier(), extractor: DefaultZipExtractor(),
                dataVerifier: FakeTrainingSetDataVerifier(), cleaner: DefaultDownloadAcceptanceCleaner()
            )
            let meta = TrainingSetMetaItem(id: 203, stockCode: "600203", stockName: "C3", filename: "c3.zip", schemaVersion: 2, contentHash: crcHex)
            _ = await runner.run(meta: meta, leaseId: "lease-c3")
            #expect(try appDB.listByState(.confirmPending).count == 1)

            // Restart recovery succeeds confirm
            api.setConfirmResults([.success(())])
            let cacheRestart = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let runnerRestart = DownloadAcceptanceRunner(
                api: api, cache: cacheRestart, dbFactory: DefaultTrainingSetDBFactory(), journal: appDB,
                integrity: DefaultZipIntegrityVerifier(), extractor: DefaultZipExtractor(),
                dataVerifier: FakeTrainingSetDataVerifier(), cleaner: DefaultDownloadAcceptanceCleaner()
            )
            await runnerRestart.retryPendingConfirmations()
            #expect(try appDB.listByState(.confirmPending).isEmpty)
            #expect(try appDB.listByState(.confirmed).count == 1)
            #expect(cacheRestart.listAvailable().count == 1)
        }

        // Crash 4 & 5: afterManifestDeleteBeforeUnlink -> DB deleted, file left on disk, restart GC unlinks it
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }
            let (src, cleanup) = try makeHealthySqlite(stockCode: "600205", schemaVersion: 2)
            defer { cleanup() }
            let sha = try sha256Hex(of: src)

            let cache1 = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let stored = try cache1.store(
                downloadedZip: src,
                meta: TrainingSetMetaItem(id: 205, stockCode: "600205", stockName: "C5", filename: "c5.sqlite", schemaVersion: 2, contentHash: "55555555")
            )
            cache1._setCrashHookForTesting { point in
                if point == .afterManifestDeleteBeforeUnlink {
                    throw DefaultFileSystemCacheManager.SimulatedCrashError()
                }
            }
            #expect(throws: DefaultFileSystemCacheManager.SimulatedCrashError.self) {
                try cache1.delete(stored)
            }
            #expect(try appDB.fetchObject(sha256: sha) == nil)
            #expect(FileManager.default.fileExists(atPath: stored.localURL.path))

            let cache2 = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            #expect(!FileManager.default.fileExists(atPath: stored.localURL.path))
            #expect(cache2.listAvailable().isEmpty)
        }
    }

    @Test("20 满容时发布同 digest 新逻辑别名 A 驱逐唯一旧宿主 B：B 置 tombstone，A 复用原物理存储且字节完好可读、重启不误删，全受保护时整事务回滚")
    func publish_atFullCapacity_sameDigestNewAliasEvictingOldestSoleOwner_preservesPhysicalBytesAndTombstonesOldest() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let leaseCache = cache as any CacheLeaseProviding
        let dbFactory = DefaultTrainingSetDBFactory()

        // 1. 先存入最旧条目 B（唯一持有 digest S）
        let (srcB, cleanupB) = try makeHealthySqlite(stockCode: "600900", schemaVersion: 2)
        defer { cleanupB() }
        let shaS = try sha256Hex(of: srcB)
        let metaB = TrainingSetMetaItem(
            id: 1, stockCode: "600900", stockName: "测试600900",
            filename: "oldest_b.sqlite", schemaVersion: 2, contentHash: "bbbb0001"
        )
        let fileB = try cache.store(downloadedZip: srcB, meta: metaB)
        #expect(fileB.contentSha256 == shaS)
        // 确保后续 19 条的 last_accessed_at_ns 严格晚于 B，使 B 成为确定性最旧项
        Thread.sleep(forTimeInterval: 0.005)

        var otherShas: [String] = []
        for i in 2...20 {
            let (srcI, cleanupI) = try makeHealthySqlite(stockCode: String(format: "600%03d", i), schemaVersion: 2)
            defer { cleanupI() }
            let storedI = try cache.store(
                downloadedZip: srcI,
                meta: TrainingSetMetaItem(
                    id: i, stockCode: String(format: "600%03d", i), stockName: "S\(i)",
                    filename: "cap_\(i).sqlite", schemaVersion: 2, contentHash: "deadbeef"
                )
            )
            otherShas.append(try #require(storedI.contentSha256))
        }
        #expect(cache.listAvailable().count == 20)

        // 2. 满容下以全新逻辑名 A 发布与 B 完全相同字节 (digest S)
        let metaA = TrainingSetMetaItem(
            id: 21, stockCode: "600900", stockName: "测试600900",
            filename: "alias_a.sqlite", schemaVersion: 2, contentHash: "aaaa0021"
        )
        let fileA = try cache.store(downloadedZip: srcB, meta: metaA)
        #expect(fileA.contentSha256 == shaS)
        #expect(fileA.localURL.standardizedFileURL.resolvingSymlinksInPath().path
                == fileB.localURL.standardizedFileURL.resolvingSymlinksInPath().path)
        #expect(FileManager.default.fileExists(atPath: fileA.localURL.path))
        #expect(try sha256Hex(of: fileA.localURL) == shaS)

        // B 成为 deletion tombstone，A 成为唯一 installed owner，逻辑总数保持 20
        let bindingB = try #require(try appDB.fetchBinding(logicalFilename: "oldest_b.sqlite", schemaVersion: 2))
        #expect(bindingB.isDeletionTombstone)
        #expect(bindingB.boundSha256 == shaS)
        let bindingA = try #require(try appDB.fetchBinding(logicalFilename: "alias_a.sqlite", schemaVersion: 2))
        #expect(bindingA.bindingState == .bound)
        #expect(bindingA.isInstalled)
        #expect(bindingA.boundSha256 == shaS)
        #expect(try appDB.fetchObject(sha256: shaS)?.storageRelPath == "objects/\(shaS).sqlite")
        let available = cache.listAvailable()
        #expect(available.count == 20)
        #expect(available.contains(where: { $0.filename == "alias_a.sqlite" }))
        #expect(!available.contains(where: { $0.filename == "oldest_b.sqlite" }))

        // 真实 reader 可打开 A 且字节/stockCode 正确
        let acquiredA = try leaseCache.acquirePublishedReader(
            filename: "alias_a.sqlite",
            expectedSchemaVersion: 2,
            purpose: .freshNormal,
            dbFactory: dbFactory
        )
        #expect(try acquiredA.reader.loadMeta().stockCode == "600900")
        acquiredA.reader.close()

        // 3. 重启后 startup GC 不得误删 S，A 仍可读且 B 仍 tombstone
        let cacheRestart = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        #expect(FileManager.default.fileExists(atPath: fileA.localURL.path))
        #expect(cacheRestart.listAvailable().count == 20)
        #expect(try #require(try appDB.fetchBinding(logicalFilename: "oldest_b.sqlite", schemaVersion: 2)).isDeletionTombstone)
        let acquiredRestart = try (cacheRestart as any CacheLeaseProviding).acquirePublishedReader(
            filename: "alias_a.sqlite",
            expectedSchemaVersion: 2,
            purpose: .freshNormal,
            dbFactory: dbFactory
        )
        #expect(try acquiredRestart.reader.loadMeta().stockCode == "600900")
        acquiredRestart.reader.close()

        // 4. 全 20 项受保护时发布同 digest 新别名 C 必须整事务回滚，不驱逐也不改变现有 20 项
        cacheRestart._setActiveReaderCountForTesting(sha256: shaS, count: 1)
        for sha in otherShas {
            cacheRestart._setActiveReaderCountForTesting(sha256: sha, count: 1)
        }
        defer {
            cacheRestart._setActiveReaderCountForTesting(sha256: shaS, count: 0)
            for sha in otherShas {
                cacheRestart._setActiveReaderCountForTesting(sha256: sha, count: 0)
            }
        }
        #expect(throws: (any Error).self) {
            _ = try cacheRestart.store(
                downloadedZip: srcB,
                meta: TrainingSetMetaItem(
                    id: 22, stockCode: "600900", stockName: "测试600900",
                    filename: "alias_c.sqlite", schemaVersion: 2, contentHash: "cccc0022"
                )
            )
        }
        #expect(try appDB.fetchBinding(logicalFilename: "alias_c.sqlite", schemaVersion: 2) == nil)
        #expect(cacheRestart.listAvailable().count == 20)
        #expect(try #require(try appDB.fetchBinding(logicalFilename: "alias_a.sqlite", schemaVersion: 2)).isInstalled)
        #expect(FileManager.default.fileExists(atPath: fileA.localURL.path))
    }
}
