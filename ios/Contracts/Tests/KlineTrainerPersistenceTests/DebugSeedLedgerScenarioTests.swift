import Testing
import Foundation
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

#if DEBUG
@Suite("Task 5b — #if DEBUG synthetic v1 ledger scenarios (KLINE_LEDGER_SCENARIO)")
@MainActor
struct DebugSeedLedgerScenarioTests {

    private func makeConfig() throws -> (AppConfig, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DebugScenario-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = AppConfig(
            dbPath: dir.appendingPathComponent("app.sqlite"),
            cacheRootDir: dir.appendingPathComponent("training-sets"),
            backendBaseURL: URL(string: "http://debug.local")!
        )
        return (cfg, dir)
    }

    @Test("v1HealthyResume：写入合法 schema3/.m1 缓存、v1 历史记录与健康 pending_training，盲测匿名可继续训练")
    func v1HealthyResume_seedsValidSchema3AndResumesCleanly() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }

        let c = try AppContainer(
            config: cfg,
            debugSeedFixtures: true,
            debugLedgerScenario: .v1HealthyResume
        )
        let cached = c.cache.listAvailable()
        #expect(!cached.isEmpty)
        #expect(cached.contains { $0.schemaVersion == 3 })
        let v3File = cached.first { $0.schemaVersion == 3 }!
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: v3File.localURL,
            expectedSchemaVersion: 3
        )
        try DefaultTrainingSetDataVerifier().verifyNonEmpty(reader: reader)
        reader.close()

        let recs = try c.db.listRecords(limit: nil)
        #expect(!recs.isEmpty)
        #expect(recs.allSatisfy { $0.writerVersion == LedgerWriterVersion.v1ExactCash && $0.trainingSetSchemaVersion == 3 })
        let seededRecord = try #require(recs.first)
        let seededId = try #require(seededRecord.id)
        _ = try seededRecord.resolvedClosingCash()
        #expect(seededRecord.maxDrawdown < 0)

        await c.router.loadHome()
        #expect(c.router.homeContent.pendingTrainingState == .resumable)
        #expect(c.router.homeContent.primaryActionSubtitle == HomeContent.anonymousResumeSubtitle)

        await c.router.review(id: seededId)
        #expect(c.router.errorMessage == nil)
        let reviewLifecycle = try #require(c.router.activeTraining?.lifecycle)
        #expect(reviewLifecycle.engine.ledgerMode == .v3Versioned)
        #expect(reviewLifecycle.engine.flow.mode == .review)
        #expect(await c.router.abortTrainingFromExternalPop() == true)
        #expect(c.router.activeTraining == nil)

        await c.router.continueTraining()
        #expect(c.router.activeTraining?.lifecycle.engine.ledgerMode == .v3Versioned)
    }

    @Test("v1CorruptDualSlots：双槽同时损坏且均为 schema3，loadHome 直接展示双诊断与精确 CAS token")
    func v1CorruptDualSlots_surfacesBothCorruptDiagnosticsWithCAS() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }

        let c = try AppContainer(
            config: cfg,
            debugSeedFixtures: true,
            debugLedgerScenario: .v1CorruptDualSlots
        )
        await c.router.loadHome()

        guard case .corrupt(_, let tToken) = c.router.homeContent.pendingTrainingState,
              case .corrupt(_, let rToken) = c.router.homeContent.pendingReplayState else {
            Issue.record("期望 v1CorruptDualSlots 下 pendingTrainingState 与 pendingReplayState 均为 .corrupt")
            return
        }
        #expect(tToken.kind == .normal)
        #expect(rToken.kind == .replay)

        await c.router.discardCorruptPendingTraining(casToken: tToken)
        #expect(c.router.homeContent.pendingTrainingState == .empty)
        if case .corrupt(_, let remainingReplayToken) = c.router.homeContent.pendingReplayState {
            #expect(remainingReplayToken == rToken)
        } else {
            Issue.record("丢弃 pending_training 后应保留 pending_replay 损坏状态")
        }
    }

    @Test("v1UnableToForceClose：预置 100@0.01 余 2 实盘仓位，步进或手动结束触发无法强平状态并保留实时持仓现金")
    func v1UnableToForceClose_triggersNegativeCashOnForceCloseAndPreservesPosition() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }

        let c = try AppContainer(
            config: cfg,
            debugSeedFixtures: true,
            debugLedgerScenario: .v1UnableToForceClose
        )
        await c.router.loadHome()
        #expect(c.router.homeContent.pendingTrainingState == .resumable)

        await c.router.continueTraining()
        let lifecycle = try #require(c.router.activeTraining?.lifecycle)
        let engine = lifecycle.engine
        #expect(engine.position.shares == 100)
        #expect(engine.cashBalance == 2.0)

        while !lifecycle.isAtEnd {
            engine.holdOrObserve(panel: .upper)
        }
        #expect(lifecycle.isUnableToForceClose == true)
        #expect(lifecycle.shouldAutoFinalize(didFinalize: false) == false)
        #expect(engine.position.shares == 100)
        #expect(engine.cashBalance == 2.0)

        // 只读查看 → 返回并保留本局（经由 Router 完整退场）→ 重新继续训练（maxTick 续局不得误报「结算入账失败」）
        lifecycle.enterReadOnlyUnableToForceCloseView()
        #expect(lifecycle.isReadOnlyUnableToForceCloseView == true)
        #expect(await c.router.abortTrainingFromExternalPop() == true)
        await c.router.loadHome()
        #expect(c.router.homeContent.pendingTrainingState == .resumable)
        #expect(try c.db.activeBalance() == 8.0)

        await c.router.continueTraining()
        let resumed = try #require(c.router.activeTraining?.lifecycle)
        #expect(resumed.isReadOnlyUnableToForceCloseView == false)
        #expect(resumed.isAtEnd == true)
        #expect(resumed.isUnableToForceClose == true)
        #expect(resumed.shouldAutoFinalize(didFinalize: false) == false)
        #expect(resumed.resolveAutoEnd(didFinalize: false) == .unableToForceClose)
        #expect(resumed.engine.position.shares == 100)
        #expect(resumed.engine.cashBalance == 2.0)
        #expect(resumed.engine.tradeOperations.count == 1)
        #expect(try c.db.listRecords(limit: nil).isEmpty)

        // 再次进入只读查看并保留，再恢复并显式放弃本局（epoch 8.0 始终不变）
        resumed.enterReadOnlyUnableToForceCloseView()
        #expect(resumed.isReadOnlyUnableToForceCloseView == true)
        #expect(await c.router.abortTrainingFromExternalPop() == true)
        await c.router.loadHome()
        #expect(c.router.homeContent.pendingTrainingState == .resumable)

        await c.router.continueTraining()
        let resumed2 = try #require(c.router.activeTraining?.lifecycle)
        #expect(resumed2.resolveAutoEnd(didFinalize: false) == .unableToForceClose)
        let teardownToken = try #require(c.router.beginSessionTeardown())
        try await resumed2.discard()
        await c.router.completeExitTraining(token: teardownToken)
        #expect(c.router.homeContent.pendingTrainingState == .empty)
        #expect(try c.db.activeBalance() == 8.0)
        #expect(try c.db.listRecords(limit: nil).isEmpty)
    }
}
#endif
