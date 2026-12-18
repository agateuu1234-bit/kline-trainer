import CryptoKit
import Foundation
import Testing
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@Suite("CacheLegacyAdoptionTests")
struct CacheLegacyAdoptionTests {

    private final class StubAPIClient: APIClient, @unchecked Sendable {
        let zipURL: URL
        init(zipURL: URL) { self.zipURL = zipURL }
        func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
            throw AppError.internalError(module: "test", detail: "unused")
        }
        func downloadTrainingSet(id: Int) async throws -> URL { zipURL }
        func confirmTrainingSet(id: Int, leaseId: String) async throws {}
    }

    private func makeTestEnv() throws -> (dir: URL, appDB: DefaultAppDB, cacheRoot: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheAdopt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("app.sqlite")
        let cacheRoot = dir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let appDB = try DefaultAppDB(dbPath: dbURL)
        return (dir, appDB, cacheRoot)
    }

    private func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeHealthySqlite(
        stockCode: String = "600001",
        stockName: String? = nil,
        startDatetime: Int64 = 1_700_000_000,
        schemaVersion: Int = 2,
        tickCount: Int = 8
    ) throws -> (url: URL, cleanup: () -> Void) {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = schemaVersion
        let name = stockName ?? "测试\(stockCode)"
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

        if schemaVersion == 3 {
            let m1 = (0..<tickCount).map { i in (atomicStart + Int64(i) * 60, Optional(i), i) }
            let lastIdx = tickCount - 1
            let lastDT = atomicStart + Int64(lastIdx) * 60
            let bounds = calendarBounds(for: lastDT)
            opts.meta = TrainingSetMeta(
                stockCode: stockCode,
                stockName: name,
                startDatetime: startDatetime,
                endDatetime: lastDT
            )
            opts.candles = [
                (.m1, m1),
                (.m3, [(lastDT, nil, lastIdx)]),
                (.m5, [(lastDT, nil, lastIdx)]),
                (.m15, [(lastDT, nil, lastIdx)]),
                (.m30, [(lastDT, nil, lastIdx)]),
                (.m60, [(lastDT, nil, lastIdx)]),
                (.daily, [(bounds.daily, nil, lastIdx)]),
                (.weekly, [(bounds.weekly, nil, lastIdx)]),
                (.monthly, [(bounds.monthly, nil, lastIdx)]),
            ]
        } else {
            let m3 = (0..<tickCount).map { i in (atomicStart + Int64(i) * 180, Optional(i), i) }
            let lastIdx = tickCount - 1
            let lastDT = atomicStart + Int64(lastIdx) * 180
            let bounds = calendarBounds(for: lastDT)
            opts.meta = TrainingSetMeta(
                stockCode: stockCode,
                stockName: name,
                startDatetime: startDatetime,
                endDatetime: lastDT
            )
            opts.candles = [
                (.m3, m3),
                (.m15, [(lastDT, nil, lastIdx)]),
                (.m60, [(lastDT, nil, lastIdx)]),
                (.daily, [(bounds.daily, nil, lastIdx)]),
                (.weekly, [(bounds.weekly, nil, lastIdx)]),
                (.monthly, [(bounds.monthly, nil, lastIdx)]),
            ]
        }
        return try TrainingSetSQLiteFixture.make(opts)
    }

    private func advanceJournal(
        appDB: DefaultAppDB,
        tid: Int,
        leaseId: String,
        targetState: P2JournalState,
        sqliteLocalPath: String?
    ) throws {
        try appDB.upsert(trainingSetId: tid, leaseId: leaseId, state: .downloaded, sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        if targetState == .downloaded { return }
        try appDB.upsert(trainingSetId: tid, leaseId: leaseId, state: .crcOK, sqliteLocalPath: nil, contentHash: "deadbeef", lastError: nil)
        if targetState == .crcOK { return }
        try appDB.upsert(trainingSetId: tid, leaseId: leaseId, state: .unzipped, sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        if targetState == .unzipped { return }
        try appDB.upsert(trainingSetId: tid, leaseId: leaseId, state: .dbVerified, sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        if targetState == .dbVerified { return }
        try appDB.upsert(trainingSetId: tid, leaseId: leaseId, state: .stored, sqliteLocalPath: sqliteLocalPath, contentHash: "deadbeef", lastError: nil)
        if targetState == .stored { return }
        try appDB.upsert(trainingSetId: tid, leaseId: leaseId, state: .confirmPending, sqliteLocalPath: sqliteLocalPath, contentHash: nil, lastError: nil)
        if targetState == .confirmPending { return }
        if targetState == .confirmed {
            try appDB.upsert(trainingSetId: tid, leaseId: leaseId, state: .confirmed, sqliteLocalPath: sqliteLocalPath, contentHash: nil, lastError: nil)
        } else if targetState == .rejected {
            try appDB.upsert(trainingSetId: tid, leaseId: leaseId, state: .rejected, sqliteLocalPath: nil, contentHash: nil, lastError: "409")
        }
    }

    private func makePendingTraining(
        filename: String,
        schemaVersion: Int = 2,
        globalTick: Int = 2,
        opTick: Int? = nil,
        positionData: Data? = nil,
        sessionKey: String = "sk-adopt"
    ) throws -> PendingTraining {
        let validPos = try JSONEncoder().encode(PositionManager())
        let ops: [TradeOperation] = opTick.map {
            [TradeOperation(
                globalTick: $0, period: .m60, direction: .buy,
                price: 10, shares: 100, positionTier: .tier1,
                commission: 1, stampDuty: 0, totalCost: 1001, createdAt: 1_700_000_010
            )]
        } ?? []
        return try PendingTraining(
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: globalTick,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: positionData ?? validPos,
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: ops,
            drawings: [],
            startedAt: 1_700_000_010,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: sessionKey
        )
    }

    @Test("按 journal 溯源收编：live .stored/.confirmPending/.confirmed 设 has_local_owner=0 并补齐 journal SHA；真 direct/无 journal 设 has_local_owner=1")
    func adoption_reconcilesLiveJournalVsLocalOwner_andBackfillsJournalSha() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcLive, cleanupLive) = try makeHealthySqlite(stockCode: "600001", schemaVersion: 2)
        defer { cleanupLive() }
        let shaLive = try sha256Hex(of: srcLive)
        let livePath = cacheRoot.appendingPathComponent("10__live_confirmed.sqlite")
        try FileManager.default.copyItem(at: srcLive, to: livePath)
        try advanceJournal(appDB: appDB, tid: 10, leaseId: "l-10", targetState: .confirmed, sqliteLocalPath: livePath.path)

        let (srcPending, cleanupPending) = try makeHealthySqlite(stockCode: "600002", schemaVersion: 3)
        defer { cleanupPending() }
        let shaPending = try sha256Hex(of: srcPending)
        let genV3 = cacheRoot.appendingPathComponent("generations/v3", isDirectory: true)
        try FileManager.default.createDirectory(at: genV3, withIntermediateDirectories: true)
        let pendingPath = genV3.appendingPathComponent("11__v3__live_pending.sqlite")
        try FileManager.default.copyItem(at: srcPending, to: pendingPath)
        try advanceJournal(appDB: appDB, tid: 11, leaseId: "l-11", targetState: .confirmPending, sqliteLocalPath: pendingPath.path)

        let (srcDirect, cleanupDirect) = try makeHealthySqlite(stockCode: "600003", schemaVersion: 2)
        defer { cleanupDirect() }
        let shaDirect = try sha256Hex(of: srcDirect)
        let directPath = cacheRoot.appendingPathComponent("12__direct_local.sqlite")
        try FileManager.default.copyItem(at: srcDirect, to: directPath)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)

        let bLive = try #require(try appDB.fetchBinding(logicalFilename: "live_confirmed.sqlite", schemaVersion: 2))
        #expect(bLive.bindingState == .bound)
        #expect(bLive.isInstalled)
        #expect(!bLive.hasLocalOwner)
        #expect(bLive.boundSha256 == shaLive)

        let bPending = try #require(try appDB.fetchBinding(logicalFilename: "live_pending.sqlite", schemaVersion: 3))
        #expect(bPending.bindingState == .bound)
        #expect(bPending.isInstalled)
        #expect(!bPending.hasLocalOwner)
        #expect(bPending.boundSha256 == shaPending)

        let bDirect = try #require(try appDB.fetchBinding(logicalFilename: "direct_local.sqlite", schemaVersion: 2))
        #expect(bDirect.bindingState == .bound)
        #expect(bDirect.isInstalled)
        #expect(bDirect.hasLocalOwner)
        #expect(bDirect.boundSha256 == shaDirect)

        let confirmedRow = try #require(try appDB.listByState(.confirmed).first)
        #expect(confirmedRow.contentSha256 == shaLive)
        #expect(confirmedRow.logicalFilename == "live_confirmed.sqlite")
        #expect(confirmedRow.schemaVersion == 2)

        let confirmPendingRow = try #require(try appDB.listByState(.confirmPending).first)
        #expect(confirmPendingRow.contentSha256 == shaPending)
        #expect(confirmPendingRow.logicalFilename == "live_pending.sqlite")
        #expect(confirmPendingRow.schemaVersion == 3)

        #expect(cache.listAvailable().count == 3)
    }

    @Test("已知仅 .rejected 旧路径：补齐 .rejected SHA，严禁 has_local_owner=1 且禁 fresh；有 pending 留 object 供续局，无保护即清；pre-.stored 孤儿安全回收")
    func adoption_rejectedOnly_neverPromotesLocalOwnerOrFresh_andReclaimsPreStoredOrphan() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        // A: rejected-only 无 pending -> 补齐 SHA，不入 cache_objects，文件回收
        let (srcUnprot, cleanupUnprot) = try makeHealthySqlite(stockCode: "600011", schemaVersion: 2)
        defer { cleanupUnprot() }
        let shaUnprot = try sha256Hex(of: srcUnprot)
        let unprotPath = cacheRoot.appendingPathComponent("21__rej_unprotected.sqlite")
        try FileManager.default.copyItem(at: srcUnprot, to: unprotPath)
        try advanceJournal(appDB: appDB, tid: 21, leaseId: "l-21", targetState: .rejected, sqliteLocalPath: unprotPath.path)

        // B: rejected-only 有 pending_training 保护 -> 补齐 SHA，留 cache_objects 供续局，禁 has_local_owner=1 且禁 fresh
        let (srcProt, cleanupProt) = try makeHealthySqlite(stockCode: "600012", startDatetime: 1_756_656_000, schemaVersion: 2)
        defer { cleanupProt() }
        let shaProt = try sha256Hex(of: srcProt)
        let protPath = cacheRoot.appendingPathComponent("22__600012_1756656000.sqlite")
        try FileManager.default.copyItem(at: srcProt, to: protPath)
        try advanceJournal(appDB: appDB, tid: 22, leaseId: "l-22", targetState: .rejected, sqliteLocalPath: protPath.path)
        try appDB.savePending(try makePendingTraining(filename: "600012_1756656000.sqlite", schemaVersion: 2, sessionKey: "sk-rej-prot"))

        // C: pre-.stored 未发布孤儿 (.dbVerified, sqlite_local_path=nil) -> 不升 local owner，安全回收
        let (srcPre, cleanupPre) = try makeHealthySqlite(stockCode: "600013", schemaVersion: 2)
        defer { cleanupPre() }
        let shaPre = try sha256Hex(of: srcPre)
        let prePath = cacheRoot.appendingPathComponent("23__pre_stored_orphan.sqlite")
        try FileManager.default.copyItem(at: srcPre, to: prePath)
        try advanceJournal(appDB: appDB, tid: 23, leaseId: "l-23", targetState: .dbVerified, sqliteLocalPath: nil)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)

        // A 检查
        #expect(!FileManager.default.fileExists(atPath: unprotPath.path))
        #expect(try appDB.fetchObject(sha256: shaUnprot) == nil)
        let rejRows = try appDB.listByState(.rejected)
        let rejA = try #require(rejRows.first(where: { $0.leaseId == "l-21" }))
        #expect(rejA.contentSha256 == shaUnprot)

        // B 检查
        #expect(FileManager.default.fileExists(atPath: protPath.path))
        #expect(try appDB.fetchObject(sha256: shaProt) != nil)
        let bProt = try #require(try appDB.fetchBinding(logicalFilename: "600012_1756656000.sqlite", schemaVersion: 2))
        #expect(bProt.bindingState == .bound)
        #expect(bProt.boundSha256 == shaProt)
        #expect(!bProt.isInstalled)
        #expect(!bProt.hasLocalOwner)
        let rejB = try #require(rejRows.first(where: { $0.leaseId == "l-22" }))
        #expect(rejB.contentSha256 == shaProt)
        #expect(try appDB.listFreshEligibleBindings().isEmpty)
        #expect(cache.pickRandom() == nil)
        #expect(cache.listAvailable().isEmpty)

        // C 检查
        #expect(!FileManager.default.fileExists(atPath: prePath.path))
        #expect(try appDB.fetchObject(sha256: shaPre) == nil)
    }

    @Test("同 bytes 多旧路径 alias 物理去重：保留唯一 canonical storage_rel_path，多别名共享 cache_objects(S) 且事务后 unlink 非 canonical 冗余旧文件（实盘仅剩 1 份）；同键多不同 bytes/ID 置 conflicted 且留盘")
    func adoption_sameBytesMultiAliasSharesObjectAndDedupsPhysicalFiles_differentBytesMarksConflicted() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcShared, cleanupShared) = try makeHealthySqlite(stockCode: "600030", schemaVersion: 2)
        defer { cleanupShared() }
        let shaShared = try sha256Hex(of: srcShared)

        let pathA = cacheRoot.appendingPathComponent("30__alias_a.sqlite")
        let pathB = cacheRoot.appendingPathComponent("31__alias_b.sqlite")
        try FileManager.default.copyItem(at: srcShared, to: pathA)
        try FileManager.default.copyItem(at: srcShared, to: pathB)

        // 同键不同 bytes 冲突文件：40__clash.sqlite 与 41__clash.sqlite
        let (srcClash1, cleanupC1) = try makeHealthySqlite(stockCode: "600040", schemaVersion: 2)
        defer { cleanupC1() }
        let (srcClash2, cleanupC2) = try makeHealthySqlite(stockCode: "600041", schemaVersion: 2)
        defer { cleanupC2() }
        let clashPath1 = cacheRoot.appendingPathComponent("40__clash.sqlite")
        let clashPath2 = cacheRoot.appendingPathComponent("41__clash.sqlite")
        try FileManager.default.copyItem(at: srcClash1, to: clashPath1)
        try FileManager.default.copyItem(at: srcClash2, to: clashPath2)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)

        let obj = try #require(try appDB.fetchObject(sha256: shaShared))
        let bA = try #require(try appDB.fetchBinding(logicalFilename: "alias_a.sqlite", schemaVersion: 2))
        let bB = try #require(try appDB.fetchBinding(logicalFilename: "alias_b.sqlite", schemaVersion: 2))
        #expect(bA.boundSha256 == shaShared && bA.isInstalled)
        #expect(bB.boundSha256 == shaShared && bB.isInstalled)

        // 物理文件去重：实盘仅剩 canonical 1 份
        let existsA = FileManager.default.fileExists(atPath: pathA.path)
        let existsB = FileManager.default.fileExists(atPath: pathB.path)
        #expect(existsA != existsB, "应仅保留唯一 canonical 物理文件")
        #expect(FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent(obj.storageRelPath).path))

        // 冲突绑定：置 conflicted 且留盘
        let bClash = try #require(try appDB.fetchBinding(logicalFilename: "clash.sqlite", schemaVersion: 2))
        #expect(bClash.bindingState == .conflicted)
        #expect(bClash.boundSha256 == nil)
        #expect(!bClash.isInstalled)
        #expect(FileManager.default.fileExists(atPath: clashPath1.path))
        #expect(FileManager.default.fileExists(atPath: clashPath2.path))
        #expect(cache.listAvailable().count == 2)
    }

    @Test("deletion tombstone 与 legacy unlink 失败重启 GC：bound+boundSha+is_installed=0 不因同 SHA 他别名或旧 .confirmed 复活；遗留同名同 SHA 文件确认无引用后安全 unlink，未知/错 hash 保留不误删")
    func adoption_respectsDeletionTombstone_andGCsStaleFailedUnlinkLegacyFileSafely() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let (srcShared, cleanupShared) = try makeHealthySqlite(stockCode: "600050", schemaVersion: 2)
        defer { cleanupShared() }
        let shaShared = try sha256Hex(of: srcShared)
        let byteSize = Int64((try Data(contentsOf: srcShared)).count)

        let b2Rel = "objects/\(shaShared).sqlite"
        let objectsDir = cacheRoot.appendingPathComponent("objects", isDirectory: true)
        try FileManager.default.createDirectory(at: objectsDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: srcShared, to: cacheRoot.appendingPathComponent(b2Rel))

        // 先发布 B1 (download) 与 B2 (localDirect)，然后删除 B1 置 tombstone + 保留历史 .confirmed journal
        try advanceJournal(appDB: appDB, tid: 51, leaseId: "l-b1", targetState: .dbVerified, sqliteLocalPath: b2Rel)
        _ = try appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "b1.sqlite", schemaVersion: 2, contentSha256: shaShared,
                storageRelPath: b2Rel, byteSize: byteSize, stockCode: "600050", stockName: "测试600050",
                startDatetime: 1_700_000_000, endDatetime: 1_700_001_260,
                source: .download(trainingSetId: 51, leaseId: "l-b1", contentHash: "deadbeef", sqliteLocalPath: b2Rel)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )
        try appDB.upsert(trainingSetId: 51, leaseId: "l-b1", state: .confirmPending, sqliteLocalPath: b2Rel, contentHash: nil, lastError: nil)
        try appDB.upsert(trainingSetId: 51, leaseId: "l-b1", state: .confirmed, sqliteLocalPath: b2Rel, contentHash: nil, lastError: nil)

        _ = try appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "b2.sqlite", schemaVersion: 2, contentSha256: shaShared,
                storageRelPath: b2Rel, byteSize: byteSize, stockCode: "600050", stockName: "测试600050",
                startDatetime: 1_700_000_000, endDatetime: 1_700_001_260,
                source: .localDirect(trainingSetId: 52)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )
        _ = try appDB.deleteBinding(
            logicalFilename: "b1.sqlite", schemaVersion: 2,
            expectedSha256: shaShared, activeReaderSha256s: [], protectionFallback: .known([])
        )

        // 模拟 B1 的遗留旧路径仍停留在盘上（同 SHA，非 canonical storageRelPath）
        let staleB1URL = cacheRoot.appendingPathComponent("51__b1.sqlite")
        try FileManager.default.copyItem(at: srcShared, to: staleB1URL)

        // 另放一个 tombstone binding "wrong_hash.sqlite"，其盘上旧路径文件已被换为不同 SHA（未知用户数据）
        let (srcWrong, cleanupWrong) = try makeHealthySqlite(stockCode: "600059", schemaVersion: 2)
        defer { cleanupWrong() }
        let shaExpected = String(repeating: "a", count: 64)
        _ = try appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "wrong_hash.sqlite", schemaVersion: 2, contentSha256: shaExpected,
                storageRelPath: "59__wrong_hash.sqlite", byteSize: 4096, stockCode: "600059", stockName: "测试600059",
                startDatetime: 1_700_000_000, endDatetime: 1_700_001_260,
                source: .localDirect(trainingSetId: 59)
            ),
            allowLegacyPromotion: false, activeReaderSha256s: []
        )
        _ = try appDB.deleteBinding(
            logicalFilename: "wrong_hash.sqlite", schemaVersion: 2,
            expectedSha256: shaExpected, activeReaderSha256s: [], protectionFallback: .known([])
        )
        let wrongURL = cacheRoot.appendingPathComponent("59__wrong_hash.sqlite")
        try FileManager.default.copyItem(at: srcWrong, to: wrongURL)

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)

        // B1 绝不复活；staleB1URL 被安全 GC；B2 完好；wrongURL 错 hash 留盘不误删
        let b1After = try #require(try appDB.fetchBinding(logicalFilename: "b1.sqlite", schemaVersion: 2))
        #expect(b1After.isDeletionTombstone)
        #expect(!FileManager.default.fileExists(atPath: staleB1URL.path))
        #expect(FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent(b2Rel).path))
        #expect(cache.listAvailable().map(\.logicalFilenameOrFilename) == ["b2.sqlite"])
        #expect(FileManager.default.fileExists(atPath: wrongURL.path))
    }

    @Test("损坏旧档留盘不入 cache_objects；未知/模糊归属 fail-safe 不虚构 lease；重启二次收编完全幂等")
    func adoption_corruptFileKeptOnDisk_ambiguousFailSafe_andRestartIdempotent() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let corruptURL = cacheRoot.appendingPathComponent("88__corrupt.sqlite")
        try Data("NOT_A_SQLITE".utf8).write(to: corruptURL)

        // 模糊归属：journal 有同 path 但不同 training_set_id 冲突行
        let (srcAmbig, cleanupAmbig) = try makeHealthySqlite(stockCode: "600089", schemaVersion: 2)
        defer { cleanupAmbig() }
        let ambigURL = cacheRoot.appendingPathComponent("89__ambig.sqlite")
        try FileManager.default.copyItem(at: srcAmbig, to: ambigURL)
        try advanceJournal(appDB: appDB, tid: 999, leaseId: "l-ambig", targetState: .confirmed, sqliteLocalPath: ambigURL.path)

        let (srcGood, cleanupGood) = try makeHealthySqlite(stockCode: "600090", schemaVersion: 2)
        defer { cleanupGood() }
        let shaGood = try sha256Hex(of: srcGood)
        let goodURL = cacheRoot.appendingPathComponent("90__good.sqlite")
        try FileManager.default.copyItem(at: srcGood, to: goodURL)

        let cache1 = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        #expect(FileManager.default.fileExists(atPath: corruptURL.path))
        #expect(FileManager.default.fileExists(atPath: ambigURL.path))
        #expect(try appDB.fetchBinding(logicalFilename: "corrupt.sqlite", schemaVersion: 2) == nil)
        #expect(try appDB.fetchBinding(logicalFilename: "ambig.sqlite", schemaVersion: 2) == nil)
        let goodObj1 = try #require(try appDB.fetchObject(sha256: shaGood))
        #expect(cache1.listAvailable().map(\.filename) == ["good.sqlite"])

        // 重启二次收编完全幂等
        let cache2 = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let goodObj2 = try #require(try appDB.fetchObject(sha256: shaGood))
        #expect(goodObj2.lastAccessedAtNs == goodObj1.lastAccessedAtNs)
        #expect(goodObj2.storageRelPath == goodObj1.storageRelPath)
        #expect(cache2.listAvailable().map(\.filename) == ["good.sqlite"])
    }

    @Test("PendingTraining-only 规范旧名（含 .SZ 后缀，无 TrainingRecord）：错 stockCode 或错 startDatetime 且 maxTick 充足时拒 bind 且不清槽、不命中 isCorruptTrainingSet；正确文件锁定真实 digest")
    func compatibility_canonicalPendingOnly_rejectsMismatchKeepingSlot_acceptsValidMatch() throws {
        // Case A: 错 stockCode -> 保持 legacy_unbound，不删槽，不删文件
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }

            let filename = "000001.SZ_1756656000.sqlite"
            try appDB.savePending(try makePendingTraining(filename: filename, schemaVersion: 2, globalTick: 2, sessionKey: "sk-canon-bad-code"))
            let (srcBadCode, cleanup) = try makeHealthySqlite(stockCode: "000002.SZ", startDatetime: 1_756_656_000, schemaVersion: 2, tickCount: 10)
            defer { cleanup() }
            let diskURL = cacheRoot.appendingPathComponent("1__\(filename)")
            try FileManager.default.copyItem(at: srcBadCode, to: diskURL)

            let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let b = try appDB.fetchBinding(logicalFilename: filename, schemaVersion: 2)
            #expect(b == nil || b?.bindingState == .legacyUnbound)
            #expect(try appDB.loadPending()?.sessionKey == "sk-canon-bad-code")
            #expect(FileManager.default.fileExists(atPath: diskURL.path))
            #expect(cache.listAvailable().isEmpty)
        }

        // Case B: 错 startDatetime -> 保持 legacy_unbound，不删槽，不删文件
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }

            let filename = "000001.SZ_1756656000.sqlite"
            try appDB.savePending(try makePendingTraining(filename: filename, schemaVersion: 2, globalTick: 2, sessionKey: "sk-canon-bad-dt"))
            let (srcBadDT, cleanup) = try makeHealthySqlite(stockCode: "000001.SZ", startDatetime: 1_756_656_123, schemaVersion: 2, tickCount: 10)
            defer { cleanup() }
            let diskURL = cacheRoot.appendingPathComponent("1__\(filename)")
            try FileManager.default.copyItem(at: srcBadDT, to: diskURL)

            _ = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let b = try appDB.fetchBinding(logicalFilename: filename, schemaVersion: 2)
            #expect(b == nil || b?.bindingState == .legacyUnbound)
            #expect(try appDB.loadPending()?.sessionKey == "sk-canon-bad-dt")
            #expect(FileManager.default.fileExists(atPath: diskURL.path))
        }

        // Case C: 完全匹配 -> 晋升 bound 并锁定真实 SHA
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }

            let filename = "000001.SZ_1756656000.sqlite"
            try appDB.savePending(try makePendingTraining(filename: filename, schemaVersion: 2, globalTick: 2, sessionKey: "sk-canon-ok"))
            let (srcOK, cleanup) = try makeHealthySqlite(stockCode: "000001.SZ", startDatetime: 1_756_656_000, schemaVersion: 2, tickCount: 10)
            defer { cleanup() }
            let shaOK = try sha256Hex(of: srcOK)
            let diskURL = cacheRoot.appendingPathComponent("1__\(filename)")
            try FileManager.default.copyItem(at: srcOK, to: diskURL)

            _ = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let b = try #require(try appDB.fetchBinding(logicalFilename: filename, schemaVersion: 2))
            #expect(b.bindingState == .bound)
            #expect(b.boundSha256 == shaOK)
            #expect(b.isInstalled)
        }
    }

    @Test("PendingTraining-only 非规范旧名（含 DEBUG 命名或 YYYYMM）：严禁凭候选 meta 自述认证，保持 legacy_unbound；经可信 LeaseResponse/TrainingSetMetaItem 重下校验后合法晋升锁定 digest")
    func compatibility_nonCanonicalPendingOnly_requiresTrustedLeaseRedownloadToPromote() async throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        let filename = "600519_202001.sqlite"
        try appDB.savePending(try makePendingTraining(filename: filename, schemaVersion: 2, globalTick: 2, sessionKey: "sk-noncanon"))
        try await AppDBFixture.openRaw(at: dir.appendingPathComponent("app.sqlite")).write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO cache_bindings
                  (logical_filename, schema_version, bound_sha256, training_set_id,
                   binding_state, is_installed, has_local_owner)
                VALUES (?, 2, NULL, NULL, 'legacy_unbound', 0, 0)
                """, arguments: [filename])
        }

        let (srcCandidate, cleanup) = try makeHealthySqlite(stockCode: "600519", startDatetime: 1_577_808_000, schemaVersion: 2, tickCount: 10)
        defer { cleanup() }
        let sha = try sha256Hex(of: srcCandidate)
        let diskURL = cacheRoot.appendingPathComponent("7__\(filename)")
        try FileManager.default.copyItem(at: srcCandidate, to: diskURL)

        // Adoption 禁止凭候选 meta 自述认证
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let bAfterAdopt = try #require(try appDB.fetchBinding(logicalFilename: filename, schemaVersion: 2))
        #expect(bAfterAdopt.bindingState == .legacyUnbound)
        #expect(bAfterAdopt.boundSha256 == nil)
        #expect(try appDB.loadPending()?.sessionKey == "sk-noncanon")
        #expect(FileManager.default.fileExists(atPath: diskURL.path))

        // 经可信 LeaseResponse / TrainingSetMetaItem 重下校验后合法晋升锁定 digest
        let zipPair = try ZipFixture.makeMinimalSqliteZip(
            in: dir,
            zipFileName: "600519_202001.zip",
            sqliteFileName: "600519_202001.sqlite",
            sqlitePayload: try Data(contentsOf: srcCandidate)
        )
        let runner = DownloadAcceptanceRunner(
            api: StubAPIClient(zipURL: zipPair.zipURL),
            cache: cache,
            dbFactory: DefaultTrainingSetDBFactory(),
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let trustedMeta = TrainingSetMetaItem(
            id: 7, stockCode: "600519", stockName: "测试600519",
            filename: "600519_202001.zip", schemaVersion: 2, contentHash: zipPair.expectedCRC32Hex
        )
        let out = await runner.run(meta: trustedMeta, leaseId: "lease-trusted-promote")
        guard case .confirmed(let file) = out else {
            Issue.record("expected confirmed after trusted lease redownload, got \(out)")
            return
        }
        #expect(file.contentSha256 == sha)
        let bAfterDownload = try #require(try appDB.fetchBinding(logicalFilename: filename, schemaVersion: 2))
        #expect(bAfterDownload.bindingState == .bound)
        #expect(bAfterDownload.boundSha256 == sha)
        #expect(bAfterDownload.isInstalled)
    }

    @Test("TrainingRecord / PendingReplay 全引用校验：错 stockCode/stockName/startYearMonth/不够 maxTick/缺 replay 周期均拒 bind 且不删槽；ref-less 健康 v2/v3 正常收编")
    func compatibility_fullReferenceChecks_preserveSlotOnMismatch_adoptReflessV2V3() throws {
        // 1. TrainingRecord 错 stockCode / 不够 maxTick -> 拒 bind 且留盘
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }

            let rec = TrainingRecord(
                id: nil, trainingSetFilename: "rec_check.sqlite", trainingSetSchemaVersion: 2,
                createdAt: 1_700_000_500, stockCode: "600001", stockName: "测试600001",
                startYear: 2023, startMonth: 11, totalCapital: 100_000, profit: 0, returnRate: 0,
                maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                finalTick: 20
            )
            _ = try appDB.insertRecord(rec, ops: [], drawings: [])

            let (srcTooShort, cleanup) = try makeHealthySqlite(stockCode: "600001", stockName: "测试600001", startDatetime: 1_700_000_000, schemaVersion: 2, tickCount: 8)
            defer { cleanup() }
            try FileManager.default.copyItem(at: srcTooShort, to: cacheRoot.appendingPathComponent("1__rec_check.sqlite"))

            _ = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let b = try appDB.fetchBinding(logicalFilename: "rec_check.sqlite", schemaVersion: 2)
            #expect(b == nil || b?.bindingState == .legacyUnbound)
            #expect(try appDB.listRecords(limit: nil).count == 1)
        }

        // 2. PendingReplay tick 越界 -> 拒 bind 且不删 replay 槽
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }

            let rec = TrainingRecord(
                id: nil, trainingSetFilename: "rep_check.sqlite", trainingSetSchemaVersion: 2,
                createdAt: 1_700_000_500, stockCode: "600002", stockName: "测试600002",
                startYear: 2023, startMonth: 11, totalCapital: 100_000, profit: 0, returnRate: 0,
                maxDrawdown: 0, buyCount: 0, sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                finalTick: 5
            )
            let recId = try appDB.insertRecord(rec, ops: [], drawings: [])
            let replay = try PendingReplay(
                recordId: recId, trainingSetFilename: "rep_check.sqlite", trainingSetSchemaVersion: 2,
                globalTickIndex: 99, upperPeriod: .m60, lowerPeriod: .daily,
                positionData: try JSONEncoder().encode(PositionManager()), cashBalance: 100_000,
                feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
                tradeOperations: [], drawings: [], startedAt: 1_700_000_600,
                accumulatedCapital: 100_000, drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
            )
            try appDB.saveReplay(replay)

            let (srcShort, cleanup) = try makeHealthySqlite(stockCode: "600002", stockName: "测试600002", startDatetime: 1_700_000_000, schemaVersion: 2, tickCount: 8)
            defer { cleanup() }
            try FileManager.default.copyItem(at: srcShort, to: cacheRoot.appendingPathComponent("2__rep_check.sqlite"))

            _ = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let b = try appDB.fetchBinding(logicalFilename: "rep_check.sqlite", schemaVersion: 2)
            #expect(b == nil || b?.bindingState == .legacyUnbound)
            #expect(try appDB.loadReplay() != nil)
        }

        // 3. ref-less 健康 v2 / v3 正常收编
        do {
            let (dir, appDB, cacheRoot) = try makeTestEnv()
            defer { try? FileManager.default.removeItem(at: dir) }

            let (srcV2, c2) = try makeHealthySqlite(stockCode: "600070", schemaVersion: 2)
            defer { c2() }
            let (srcV3, c3) = try makeHealthySqlite(stockCode: "600071", schemaVersion: 3)
            defer { c3() }
            try FileManager.default.copyItem(at: srcV2, to: cacheRoot.appendingPathComponent("70__refless_v2.sqlite"))
            let genV3 = cacheRoot.appendingPathComponent("generations/v3", isDirectory: true)
            try FileManager.default.createDirectory(at: genV3, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: srcV3, to: genV3.appendingPathComponent("71__v3__refless_v3.sqlite"))

            let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            #expect(cache.listAvailable().count == 2)
        }
    }

    @Test("现盘超 20 组旧档收编时不静默丢失，待退护后随 LRU 收敛至 <= 20；已归档记录不永久 pin 文件")
    func adoption_over20LegacyFiles_preservesAllThenConvergesViaLRU() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        for i in 1...22 {
            let (src, cleanup) = try makeHealthySqlite(stockCode: String(format: "601%03d", i), startDatetime: 1_756_656_000, schemaVersion: 2)
            defer { cleanup() }
            let fileURL = cacheRoot.appendingPathComponent("\(i)__601\(String(format: "%03d", i))_1756656000.sqlite")
            try FileManager.default.copyItem(at: src, to: fileURL)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 10)],
                ofItemAtPath: fileURL.path
            )
        }

        // 第 1 个有 pending_training 保护，第 2 个有已归档 record（不永久 pin）
        try appDB.savePending(try makePendingTraining(filename: "601001_1756656000.sqlite", schemaVersion: 2, sessionKey: "sk-over20"))
        let rec = TrainingRecord(
            id: nil, trainingSetFilename: "601002_1756656000.sqlite", trainingSetSchemaVersion: 2,
            createdAt: 1_756_656_100, stockCode: "601002", stockName: "测试601002",
            startYear: 2025, startMonth: 9, totalCapital: 100_000, profit: 0, returnRate: 0,
            maxDrawdown: 0, buyCount: 0, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            finalTick: 3
        )
        _ = try appDB.insertRecord(rec, ops: [], drawings: [])

        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        // 收编时不静默丢失：全部 22 组保留
        #expect(cache.listAvailable().count == 22)

        // 收敛至 20 组：601001 受 pending 保护保留，601002（仅有归档记录）与 601003 被驱逐
        let unref1 = try appDB.convergeInstalledCapacity(maxCachedSets: 20, activeReaderSha256s: [])
        #expect(unref1.count == 2)
        let after = Set(cache.listAvailable().map(\.filename))
        #expect(after.count == 20)
        #expect(after.contains("601001_1756656000.sqlite"))
        #expect(!after.contains("601002_1756656000.sqlite"))
    }

    @Test("已绑定/tombstone 已知 SHA 遇同逻辑键冲突 legacy 文件：2 次重启均不 unpin/不复活/不删任何物理文件，原绑定与 pending 持续可读；未绑定真冲突仍置 conflicted")
    func adoption_existingBoundAndTombstone_neverUnpinnedOrRevivedByConflictingLegacyFiles_acrossRestarts() throws {
        let (dir, appDB, cacheRoot) = try makeTestEnv()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. 重启前先完成合法收编：installed pinned legacy 文件 + pending_training，以及一个 deletion tombstone
        let (srcOrig, cleanupOrig) = try makeHealthySqlite(stockCode: "600801", startDatetime: 1_756_656_000, schemaVersion: 2, tickCount: 10)
        defer { cleanupOrig() }
        let shaOrig = try sha256Hex(of: srcOrig)
        let origFilename = "600801_1756656000.sqlite"
        let origLegacyURL = cacheRoot.appendingPathComponent("10__\(origFilename)")
        try FileManager.default.copyItem(at: srcOrig, to: origLegacyURL)
        try appDB.savePending(try makePendingTraining(filename: origFilename, schemaVersion: 2, globalTick: 2, sessionKey: "sk-pinned-orig"))

        let (srcTomb, cleanupTomb) = try makeHealthySqlite(stockCode: "600802", startDatetime: 1_756_656_000, schemaVersion: 2, tickCount: 10)
        defer { cleanupTomb() }
        let shaTomb = try sha256Hex(of: srcTomb)
        let tombFilename = "600802_1756656000.sqlite"
        let tombSeedURL = cacheRoot.appendingPathComponent("15__\(tombFilename)")
        try FileManager.default.copyItem(at: srcTomb, to: tombSeedURL)

        let cache1 = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let bOrig1 = try #require(try appDB.fetchBinding(logicalFilename: origFilename, schemaVersion: 2))
        #expect(bOrig1.bindingState == .bound && bOrig1.boundSha256 == shaOrig && bOrig1.isInstalled)
        let tombFile = try #require(cache1.listAvailable().first { $0.filename == tombFilename })
        try cache1.delete(tombFile)
        #expect(try #require(try appDB.fetchBinding(logicalFilename: tombFilename, schemaVersion: 2)).isDeletionTombstone)

        // 2. 外部引入同逻辑键、不同 SHA / 不同 trainingSetId 的冲突 legacy 文件（分别撞 pinned bound 与 tombstone）
        let (srcAlien1, cleanupAlien1) = try makeHealthySqlite(stockCode: "600891", startDatetime: 1_756_656_000, schemaVersion: 2, tickCount: 10)
        defer { cleanupAlien1() }
        let alienOrigURL1 = cacheRoot.appendingPathComponent("20__\(origFilename)")
        try FileManager.default.copyItem(at: srcAlien1, to: alienOrigURL1)

        let (srcAlien2, cleanupAlien2) = try makeHealthySqlite(stockCode: "600892", startDatetime: 1_756_656_000, schemaVersion: 2, tickCount: 10)
        defer { cleanupAlien2() }
        let alienOrigURL2 = cacheRoot.appendingPathComponent("21__\(origFilename)")
        try FileManager.default.copyItem(at: srcAlien2, to: alienOrigURL2)

        let (srcAlienTomb, cleanupAlienTomb) = try makeHealthySqlite(stockCode: "600893", startDatetime: 1_756_656_000, schemaVersion: 2, tickCount: 10)
        defer { cleanupAlienTomb() }
        let alienTombURL = cacheRoot.appendingPathComponent("25__\(tombFilename)")
        try FileManager.default.copyItem(at: srcAlienTomb, to: alienTombURL)

        // 同时引入一组真正未绑定的多候选冲突，确认其仍按 spec 置 .conflicted 且留盘
        let (srcUnbound1, cleanupU1) = try makeHealthySqlite(stockCode: "600894", schemaVersion: 2)
        defer { cleanupU1() }
        let (srcUnbound2, cleanupU2) = try makeHealthySqlite(stockCode: "600895", schemaVersion: 2)
        defer { cleanupU2() }
        let unboundClash1 = cacheRoot.appendingPathComponent("31__unbound_clash.sqlite")
        let unboundClash2 = cacheRoot.appendingPathComponent("32__unbound_clash.sqlite")
        try FileManager.default.copyItem(at: srcUnbound1, to: unboundClash1)
        try FileManager.default.copyItem(at: srcUnbound2, to: unboundClash2)

        // 3. 第 1 次重启后 + 第 2 次重启后（验证中间 startup GC 不会清除原 cache_objects）
        for _ in 0..<2 {
            let restarted = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
            let bOrig = try #require(try appDB.fetchBinding(logicalFilename: origFilename, schemaVersion: 2))
            #expect(bOrig.bindingState == .bound)
            #expect(bOrig.boundSha256 == shaOrig)
            #expect(bOrig.isInstalled)
            #expect(bOrig.hasLocalOwner)
            #expect(bOrig.trainingSetId == 10)
            #expect(try appDB.fetchObject(sha256: shaOrig)?.storageRelPath == "10__\(origFilename)")

            let bTomb = try #require(try appDB.fetchBinding(logicalFilename: tombFilename, schemaVersion: 2))
            #expect(bTomb.isDeletionTombstone)
            #expect(bTomb.boundSha256 == shaTomb)
            #expect(!bTomb.isInstalled)

            // 全部原物理文件与外来冲突文件均留盘不被误删
            #expect(FileManager.default.fileExists(atPath: origLegacyURL.path))
            #expect(FileManager.default.fileExists(atPath: alienOrigURL1.path))
            #expect(FileManager.default.fileExists(atPath: alienOrigURL2.path))
            #expect(FileManager.default.fileExists(atPath: alienTombURL.path))
            #expect(FileManager.default.fileExists(atPath: unboundClash1.path))
            #expect(FileManager.default.fileExists(atPath: unboundClash2.path))

            // 原合法 pinned 缓存仍可正常开读并保留 pending_training
            let lease = try (restarted as any CacheLeaseProviding).acquirePublishedReader(
                filename: origFilename,
                expectedSchemaVersion: 2,
                purpose: .pendingResume(.normal(sessionKey: "sk-pinned-orig")),
                dbFactory: DefaultTrainingSetDBFactory()
            )
            #expect(try lease.reader.loadMeta().stockCode == "600801")
            lease.reader.close()
            #expect(try appDB.loadPending()?.sessionKey == "sk-pinned-orig")
            #expect(restarted.listAvailable().map(\.filename) == [origFilename])

            // 真未绑定多候选冲突保持 .conflicted
            let bUnbound = try #require(try appDB.fetchBinding(logicalFilename: "unbound_clash.sqlite", schemaVersion: 2))
            #expect(bUnbound.bindingState == .conflicted)
            #expect(bUnbound.boundSha256 == nil)
            #expect(!bUnbound.isInstalled)
        }
    }
}

private extension TrainingSetFile {
    var logicalFilenameOrFilename: String { filename }
}
