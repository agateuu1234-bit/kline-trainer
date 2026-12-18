import Foundation
import Testing
@preconcurrency import GRDB
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

#if DEBUG
@MainActor
@Suite("AppRouter SQLite End-to-End Integration")
struct AppRouterSQLiteIntegrationTests {

    @Test("Spec L714: 真实 SQLite DebugSeed -> loadHome -> resumePending -> finalize -> reset -> 切换期次与全生涯 -> 删档")
    func realSQLiteRouterFullEpochAndAnalyticsLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppRouterSQLite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cfg = AppConfig(
            dbPath: dir.appendingPathComponent("app.sqlite"),
            cacheRootDir: dir.appendingPathComponent("cache"),
            backendBaseURL: URL(string: "http://debug.local")!
        )
        let c = try AppContainer(config: cfg, debugSeedFixtures: true)
        await c.router.loadHome()

        let ep1 = try #require(c.router.activeEpoch)
        #expect(ep1.epochNumber == 1)
        #expect(c.router.homeContent.isResuming == true)

        // 1. resumePending -> step -> finalize -> sessionEnded(token) -> confirmSettlement
        await c.router.continueTraining()
        let life = try #require(c.router.activeTraining?.lifecycle)
        #expect(c.router.operationPhase == .activeSession)
        life.engine.holdOrObserve(panel: .upper)
        let finalizedId = try #require(try await life.finalizeForSettlement())
        let settleToken = try #require(c.router.beginSessionTeardown())
        await c.router.sessionEnded(recordId: finalizedId, teardownToken: settleToken)
        if case .settlement = c.router.activeModal {} else {
            Issue.record("期望真实 SQLite finalize 后弹出 .settlement")
        }
        await c.router.confirmSettlement()
        #expect(c.router.operationPhase == .idle)
        #expect(c.router.allRecords.count == 3)

        // 2. 重置封存第 1 期 -> 第 2 期（50 万）
        try await c.router.updateInitialCapitalAndResetAndReload(500_000)
        let ep2 = try #require(c.router.activeEpoch)
        #expect(ep2.epochNumber == 2)
        #expect(c.router.homeContent.configuredCapital == 500_000)
        #expect(c.router.homeContent.archivedEpochCount == 1)

        // 3. 打开战绩分析页 -> 切换第 1 期存档与全生涯
        c.router.openAnalytics(initialScope: .activeEpoch)
        #expect(c.router.analyticsContent.isEmpty == true)

        await c.router.selectAnalyticsScope(.epoch(ep1.id))
        await c.router.analyticsLoadTask?.value
        #expect(c.router.analyticsScope == .epoch(ep1.id))
        #expect(c.router.analyticsContent.sessionCount == 3)

        await c.router.selectAnalyticsScope(.career)
        await c.router.analyticsLoadTask?.value
        #expect(c.router.analyticsScope == .career)
        #expect(c.router.analyticsContent.overview.equityMode == .normalizedNAV)
        #expect(c.router.analyticsContent.sessionCount == 3)

        // 4. 切回第 1 期后删除已封存存档 -> 真实 SQLite 级联清空并回退活跃期
        await c.router.selectAnalyticsScope(.epoch(ep1.id))
        await c.router.analyticsLoadTask?.value
        await c.router.deleteArchivedEpoch(id: ep1.id)
        #expect(c.router.epochs.count == 1)
        #expect(c.router.allRecords.isEmpty)
        #expect(c.router.analyticsScope == .activeEpoch)
        #expect(try c.db.listRecords(epochId: ep1.id, limit: nil).isEmpty)
    }

    @Test("真实 SQLite 损坏 pending_training 逃生恢复与缺表 probeActiveEpoch 分类")
    func realSQLiteCorruptPendingEscapeAndMissingTableProbeClassification() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppRouterSQLiteCorrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("app.sqlite")
        let cfg = AppConfig(
            dbPath: dbURL,
            cacheRootDir: dir.appendingPathComponent("cache"),
            backendBaseURL: URL(string: "http://debug.local")!
        )
        let c = try AppContainer(config: cfg, debugSeedFixtures: true)

        // Directly corrupt pending_training.position_data JSON on real SQLite
        let rawQueue = try DatabaseQueue(path: dbURL.path)
        try await rawQueue.write { db in
            try db.execute(sql: "UPDATE pending_training SET position_data = X'7B626164'")
        }

        // Strict snapshot throws .dbCorrupted, while probe returns .valid
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try c.db.loadLedgerSnapshot()
        }
        if case .valid = AppRouter.probeActiveEpoch(using: c.db) {} else {
            Issue.record("pending_training 损坏时 probeActiveEpoch 必须返回 .valid")
        }

        await c.router.loadHome()
        #expect(c.router.hasEpochCorruption == false)
        #expect(c.router.homeContent.isResuming == false)
        #expect(c.router.homeContent.primaryActionLabel == "开始训练")
        #expect(c.router.homeContent.isHistoryEmpty == false)

        c.router.openAnalytics(initialScope: .activeEpoch)
        #expect(c.router.analyticsContent.overview.cumReturnRateText == c.router.homeContent.cumulativeReturnRateText)
        c.router.dismissAnalytics()

        await c.router.startTraining()
        #expect(c.router.activeTraining != nil)
        #expect(c.router.operationPhase == .activeSession)
        if let tok = c.router.beginSessionTeardown() {
            await c.router.completeExitTraining(token: tok)
        }

        // Dropping training_epochs yields .otherError (SQLITE_ERROR 1), NOT .dbCorrupted
        var noFKConfig = Configuration()
        noFKConfig.foreignKeysEnabled = false
        let noFKQueue = try DatabaseQueue(path: dbURL.path, configuration: noFKConfig)
        try await noFKQueue.write { db in
            try db.execute(sql: "DROP TABLE training_epochs;")
        }
        if case .otherError = AppRouter.probeActiveEpoch(using: c.db) {} else {
            Issue.record("缺失 training_epochs 表应映射为 .otherError，而非 .dbCorrupted")
        }
    }

    @Test("真实 AppContainer SQLite+FS：>20 保护组经 reset/deleteArchivedEpoch 退护无需重启即收敛并刷新首页与字节计数")
    func appRouter_over20ProtectedSets_convergesWithoutRestartAfterResetOrPendingClear() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RouterSQLite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let backendURL = try #require(URL(string: "http://127.0.0.1"))
        let cfg = AppConfig(
            dbPath: dir.appendingPathComponent("app.sqlite"),
            cacheRootDir: dir.appendingPathComponent("cache", isDirectory: true),
            backendBaseURL: backendURL
        )
        try FileManager.default.createDirectory(at: cfg.cacheRootDir, withIntermediateDirectories: true)

        let seedDB = try DefaultAppDB(dbPath: cfg.dbPath)
        try seedDB.resetAllTrainingProgress(toCapital: 100_000)
        let start1: Int64 = 1_700_000_000 + 86_400
        let protectedName1 = "600001_\(start1).sqlite"
        for i in 1...21 {
            let startDT = 1_700_000_000 + Int64(i) * 86_400
            let (src, cleanSrc) = try CacheDeletionTestSupport.makeHealthySqlite(
                stockCode: String(format: "600%03d", i), schemaVersion: 2, startDatetime: startDT
            )
            defer { cleanSrc() }
            let logicalName = i == 1 ? protectedName1 : "int_\(i).sqlite"
            let dest = cfg.cacheRootDir.appendingPathComponent("\(i)__\(logicalName)")
            try FileManager.default.copyItem(at: src, to: dest)
            let mtime = Date(timeIntervalSince1970: TimeInterval(1_700_000_000 + i * 10))
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: dest.path)
        }
        let epoch1 = try seedDB.activeEpoch()
        try seedDB.savePending(try CacheDeletionTestSupport.makePendingTraining(
            filename: protectedName1, sessionKey: "sk-int-1", epoch: epoch1
        ))

        let container = try AppContainer(config: cfg, debugSeedFixtures: false)
        await container.router.loadHome()
        #expect(container.cache.listAvailable().count == 21)
        #expect(container.router.homeContent.availableCacheCount == 21)

        try await container.router.resetAllProgressAndReload()
        #expect(container.cache.listAvailable().count == 20)
        #expect(container.router.homeContent.availableCacheCount == 20)
        #expect(!container.cache.listAvailable().contains { $0.filename == protectedName1 })

        let appDB = try #require(container.db as? DefaultAppDB)
        let recId = try CacheDeletionTestSupport.insertRecord(
            appDB: appDB, filename: "int_2.sqlite", stockCode: "600002", createdAt: 500
        )
        try await container.router.updateInitialCapitalAndResetAndReload(250_000)
        let archived = try #require(
            container.router.epochs.first { $0.id == epoch1.id && $0.status == .archived }
        )
        try appDB.saveReplay(try CacheDeletionTestSupport.makePendingReplay(
            recordId: recId, filename: "int_2.sqlite"
        ))

        let (extraSrc, cleanExtra) = try CacheDeletionTestSupport.makeHealthySqlite(
            stockCode: "600099", schemaVersion: 2
        )
        defer { cleanExtra() }
        let (extraSha, extraBytes) = try CacheDeletionTestSupport.sha256AndSize(of: extraSrc)
        let extraRel = "objects/\(extraSha).sqlite"
        try FileManager.default.copyItem(at: extraSrc, to: cfg.cacheRootDir.appendingPathComponent(extraRel))
        _ = try appDB.commitPublication(
            CachePublishCandidate(
                logicalFilename: "int_extra.sqlite", schemaVersion: 2, contentSha256: extraSha,
                storageRelPath: extraRel, byteSize: extraBytes, stockCode: "600099",
                stockName: "测试600099", startDatetime: 1_700_000_000, endDatetime: 1_700_001_260,
                source: .localDirect(trainingSetId: 199), maxCachedSets: 25
            ),
            allowLegacyPromotion: false,
            activeReaderSha256s: []
        )
        await container.router.loadHome()
        #expect(container.router.homeContent.availableCacheCount == 21)

        await container.router.deleteArchivedEpoch(id: archived.id)
        #expect(container.cache.listAvailable().count == 20)
        #expect(container.router.homeContent.availableCacheCount == 20)

        let firstFile = try #require(container.cache.listAvailable().first)
        let singleOutcome = await container.router.deleteCachedSet(firstFile)
        if case .deleted(let freedBytes) = singleOutcome {
            #expect(freedBytes > 0)
        } else {
            Issue.record("expected .deleted with positive bytes, got \(singleOutcome)")
        }
        #expect(container.router.homeContent.availableCacheCount == 19)

        let clearOutcome = await container.router.clearDeletableCachedSets()
        #expect(clearOutcome.deletedCount == 19)
        #expect(clearOutcome.skippedProtectedCount == 0)
        #expect(clearOutcome.failedCount == 0)
        #expect(clearOutcome.freedBytes > 0)
        #expect(container.cache.listAvailable().isEmpty)
        #expect(container.router.homeContent.availableCacheCount == 0)
    }

    private func makeMissingFileConfig(dir: URL) throws -> AppConfig {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cacheDir = dir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let backendURL = try #require(URL(string: "http://127.0.0.1"))
        return AppConfig(
            dbPath: dir.appendingPathComponent("app.sqlite"),
            cacheRootDir: cacheDir,
            backendBaseURL: backendURL
        )
    }

    @Test("真实 AppContainer SQLite：1.24→1.25 legacy_unbound / 缺失文件下 continue/review/replay 友好指引且无损不泄密")
    func appRouter_realSQLiteMissingTrainingSet_guidesRecoveryPreservesStateAndNoLeak() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RouterSQLiteMissing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cfg = try makeMissingFileConfig(dir: dir)
        let seedDB = try DefaultAppDB(dbPath: cfg.dbPath)
        try seedDB.resetAllTrainingProgress(toCapital: 100_000)
        let epoch = try seedDB.activeEpoch()
        let pendingFilename = "secret_blind_600519.sqlite"
        let recordFilename = "legacy_unbound_600001.sqlite"
        let savedPending = try CacheDeletionTestSupport.makePendingTraining(
            filename: pendingFilename, sessionKey: "sk-legacy-missing", epoch: epoch
        )
        try seedDB.savePending(savedPending)
        let recId = try CacheDeletionTestSupport.insertRecord(
            appDB: seedDB, filename: recordFilename, stockCode: "600001", createdAt: 1_700_000_000
        )

        let container = try AppContainer(config: cfg, debugSeedFixtures: false)
        await container.router.loadHome()
        #expect(container.router.homeContent.isResuming == true)
        #expect(container.router.homeContent.availableCacheCount == 0)

        await container.router.continueTraining()
        #expect(container.router.activeTraining == nil)
        let resumeMsg = try #require(container.router.errorMessage)
        #expect(resumeMsg.contains("离线缓存管理") && resumeMsg.contains("保留") && resumeMsg.contains("不保证"))
        #expect(!resumeMsg.contains("600519") && !resumeMsg.contains(pendingFilename))
        #expect(try seedDB.loadPending() == savedPending)

        for action in [{ await container.router.review(id: recId) }, { await container.router.replay(id: recId) }] {
            container.router.clearError()
            await action()
            #expect(container.router.activeTraining == nil)
            let msg = try #require(container.router.errorMessage)
            #expect(msg.contains("离线缓存管理") && msg.contains("记录") && msg.contains("保留") && msg.contains("不保证"))
            #expect(!msg.contains(recordFilename))
        }
        #expect(try seedDB.listRecords(limit: nil).count == 1)
    }
}
#endif
