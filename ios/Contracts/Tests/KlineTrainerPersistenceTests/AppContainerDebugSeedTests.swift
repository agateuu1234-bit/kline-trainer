import Testing
import Foundation
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

#if DEBUG
@Suite("AppContainer debug seed：init 内 seed（settings 不 stale）+ 全空 guard（不破坏真实数据）（§C）")
@MainActor
struct AppContainerDebugSeedTests {

    private func makeConfig() throws -> (AppConfig, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SeedTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = AppConfig(dbPath: dir.appendingPathComponent("app.sqlite"),
                            cacheRootDir: dir.appendingPathComponent("training-sets"),
                            backendBaseURL: URL(string: "http://debug.local")!)
        return (cfg, dir)
    }

    @Test("seed（debugSeedFixtures:true）：cache/history/pending 非空 + settings 反映 fixture（非 stale 0）")
    func seed_populatesAll_andFreshSettings() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: true)
        #expect(!c.cache.listAvailable().isEmpty)
        let file = c.cache.listAvailable().first!
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: file.localURL, expectedSchemaVersion: 2)
        reader.close()
        #expect(try c.db.statistics().totalCount >= 2)
        #expect(try c.db.listRecords(limit: nil).count >= 2)
        #expect(try c.db.loadPending() != nil)
        await c.router.loadHome()
        #expect(c.router.homeContent.hasCachedSets == true)
        #expect(c.router.homeContent.isResuming == true)
        // codex-13b-R3：live SettingsStore eager-load 到 seeded settings（非 stale zero-default）
        #expect(c.settings.loadError == nil)
        let epoch = try c.db.activeEpoch()
        let seededRecords = try c.db.listRecords(epochId: epoch.id, limit: nil)
        #expect(seededRecords.count >= 2)
        if let lastSeeded = seededRecords.first {
            let expectedEnding = max(0, lastSeeded.totalCapital + lastSeeded.profit)
            #expect(abs(c.settings.settings.totalCapital - expectedEnding) <= 1e-6)
        }
        if let minCreatedAt = seededRecords.map(\.createdAt).min() {
            #expect(epoch.startedAt <= minCreatedAt)
        }
    }

    @Test("未 seed（debugSeedFixtures:false）：cache/records/pending 皆空（对照，证 seed 测非 vacuous）")
    func noSeed_isEmptyProgress() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: false)
        #expect(c.cache.listAvailable().isEmpty)
        #expect(try c.db.statistics().totalCount == 0)   // 区分：seeded 测断言 >= 2
        #expect(try c.db.loadPending() == nil)           // 区分：seeded 测断言 != nil
        #expect(c.settings.settings.totalCapital == AppSettings.defaultTotalCapital)  // #6：空库现也默认 100 万（非 0）
    }

    @Test("幂等：同 config 第二个 container（seed:true）→ 全空 guard 跳过，records/cache 不叠加")
    func seed_idempotent() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c1 = try AppContainer(config: cfg, debugSeedFixtures: true)
        let recCount1 = try c1.db.listRecords(limit: nil).count
        let cacheCount1 = c1.cache.listAvailable().count
        let c2 = try AppContainer(config: cfg, debugSeedFixtures: true)   // 同 db/cache 路径
        #expect(try c2.db.listRecords(limit: nil).count == recCount1, "幂等：records 不叠加")
        #expect(c2.cache.listAvailable().count == cacheCount1, "幂等：cache 不叠加")
    }

    @Test("seed 的训练组可真开局（resumePending 重建引擎并可合法 finalize 结算）")
    func seed_pendingResumable() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: true)
        let engine = try #require(try await c.coordinator.resumePending())
        engine.holdOrObserve(panel: .upper)
        let recId = try #require(try await c.coordinator.finalize(engine: engine))
        #expect(recId > 0)
    }

    // codex-13b-R1：cache 空但 app.sqlite 有真实 history（iOS 清 Caches 但留 app.sqlite）→ seed 拒绝（records guard）。
    @Test("全空 guard：cache 空但 db 有真实 history → seed no-op，不混入 fixture records")
    func seed_refusesWhenHistoryExists() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: false)   // 不 seed
        let realRec = TrainingRecord(
            id: nil, trainingSetFilename: "real-user-set.sqlite", createdAt: 1,
            stockCode: "999999", stockName: "真实用户股", startYear: 2024, startMonth: 1,
            totalCapital: 50_000, profit: 100, returnRate: 0.002, maxDrawdown: -0.01,
            buyCount: 1, sellCount: 0,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0009, minCommissionEnabled: true), finalTick: 5)
        _ = try c.db.insertRecord(realRec, ops: [], drawings: [])
        #expect(c.cache.listAvailable().isEmpty)

        try AppContainer.seedDebugFixtures(db: c.db, cache: c.cache)      // 模拟带 env 重启 + Caches 被清

        #expect(try c.db.statistics().totalCount == 1, "真实 history 未被 fixture records 混入")
        #expect(try c.db.listRecords(limit: nil).first?.stockCode == "999999", "真实 record 保留")
        #expect(c.cache.listAvailable().isEmpty, "未 seed cache（保护真实安装）")
    }

    // codex-13b-R1：cache 空但 db 有真实 pending → seed 拒绝（pending guard），不覆盖真实会话与 settings。
    @Test("全空 guard：cache 空但 db 有真实 pending/settings → seed no-op，不覆盖")
    func seed_refusesWhenPendingExists() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: false)
        let realSettings = AppSettings(commissionRate: 0.0009, minCommissionEnabled: true,
                                       totalCapital: 555_555, displayMode: .system)
        try c.db.saveSettings(realSettings)
        let realPending = try PendingTraining(
            trainingSetFilename: "real-user-set.sqlite", globalTickIndex: 7,
            upperPeriod: .m3, lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()), cashBalance: 9_999,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0009, minCommissionEnabled: true),
            tradeOperations: [], drawings: [], startedAt: 100,
            accumulatedCapital: 9_999, drawdown: DrawdownAccumulator(peakCapital: 9_999, maxDrawdown: 0),
            sessionKey: "real-user-session")
        try c.db.savePending(realPending)
        #expect(c.cache.listAvailable().isEmpty)

        try AppContainer.seedDebugFixtures(db: c.db, cache: c.cache)

        #expect(try c.db.loadPending()?.sessionKey == "real-user-session", "真实 pending 未被 fixture 覆盖")
        // R-plan-22-1：total_capital 单写者，saveSettings 不写 → 验偏好键（commissionRate）未被覆盖。
        #expect(try c.db.loadSettings().commissionRate == 0.0009, "真实 settings 未被 fixture 覆盖")
        #expect(c.cache.listAvailable().isEmpty, "未 seed cache")
    }

    // codex-13b-R2-F1：seeded 训练组须能 fresh start（make 默认上区 .m60/下区 .daily 非空）。
    @Test("seeded 训练组：startNewNormalSession（默认 .m60/.daily）成功开局")
    func seed_freshStartSucceeds() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: true)
        let engine = try await c.coordinator.startNewNormalSession()
        #expect(engine.upperPanel.period == .m60)
        #expect(engine.lowerPanel.period == .daily)
    }

    // codex-13b-R2-F1：seeded 训练组须能 review + replay 既有 record（全 6 周期 → make 默认 panel 可开）。
    @Test("seeded 训练组：review + replay 既有 record 成功")
    func seed_reviewAndReplaySucceed() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: true)
        let recId = try c.db.listRecords(limit: nil).first!.id!
        let reviewEngine = try await c.coordinator.review(recordId: recId)
        #expect(reviewEngine.flow.mode == .review)
        await c.coordinator.endSession()
        let replayEngine = try await c.coordinator.replay(recordId: recId)
        #expect(replayEngine.flow.mode == .replay)
    }

    // codex-13b-R2-F2：cache/history/pending 全空但 settings 被自定义 → seed 拒绝（不覆盖 settings）。
    @Test("全空 guard：仅 settings 被自定义（cache/history/pending 空）→ seed no-op 不覆盖")
    func seed_refusesWhenOnlySettingsCustomized() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: false)
        try c.db.saveSettings(AppSettings(commissionRate: 0.0007, minCommissionEnabled: true,
                                          totalCapital: 333_333, displayMode: .system))
        #expect(c.cache.listAvailable().isEmpty)
        #expect(try c.db.statistics().totalCount == 0)
        #expect(try c.db.loadPending() == nil)

        try AppContainer.seedDebugFixtures(db: c.db, cache: c.cache)

        // R-plan-22-1：total_capital 单写者，saveSettings 不写 → 验偏好键（commissionRate）未被覆盖。
        #expect(try c.db.loadSettings().commissionRate == 0.0007, "自定义 settings 未被 fixture 覆盖")
        #expect(c.cache.listAvailable().isEmpty, "未 seed")
    }

    @Test("全空 guard：仅 initialCapital 被自定义（其余为默认且 cache/history/pending 空）→ seed no-op 不覆盖")
    func seed_refusesWhenOnlyInitialCapitalCustomized() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: false)
        let custom = AppSettings(commissionRate: 0, minCommissionEnabled: false,
                                 totalCapital: AppSettings.defaultTotalCapital, displayMode: .system,
                                 initialCapital: 500_000)
        try c.db.saveSettings(custom)

        try AppContainer.seedDebugFixtures(db: c.db, cache: c.cache)

        #expect(try c.db.loadSettings().initialCapital == 500_000, "自定义 initialCapital 未被 fixture 覆盖")
        #expect(c.cache.listAvailable().isEmpty, "未 seed")
    }

    // Task 5 Medium-10：运行时 #1 端到端真协调器路径。
    // seeded（有记录+pending+cache）→ resetAllProgress（RFC-A：清 pending+置资金，**保留**记录，cache 保留）
    // → startNewNormalSession（cache 仍在可开局）→ A4 startingCapital 直读权威 settings=100 万（不论记录）。
    @Test("重置后开新局：startingCapital 走权威 settings=100 万（真协调器路径）")
    func test_after_reset_freshStart_startsAtDefault() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: true)
        #expect(try c.db.statistics().totalCount >= 2)        // 前置：seed 有记录
        try await c.settings.resetAllProgress()
        #expect(try c.db.statistics().totalCount >= 2)        // RFC-A：reset 保留历史记录（不再清）
        #expect(try c.db.loadPending() == nil)                // pending 已清
        #expect(!c.cache.listAvailable().isEmpty)             // cache 保留（可开局）
        let engine = try await c.coordinator.startNewNormalSession()
        // currentTotalCapital = cashBalance + shares*price；开局无持仓 → = 起始资金。
        #expect(engine.currentTotalCapital == AppSettings.defaultTotalCapital)
        #expect(engine.tick.globalTickIndex == DebugFixtureData.fullLoadBeforeM3Count)  // 开局=起始点 12000（真 seeded→coordinator 端到端，app 开局非空）
    }

    // 13c-R2 根治端到端：实际 seeded + cached 的训练组（= 帧预算 runbook 真正剖析的那份）须满载。
    // 直接打开缓存 sqlite，loadAllCandles() 验每周期渲染负载——证 seed 调用点确用满载根数（非仅 make 能力）。
    @Test("seeded 缓存 fixture 满载：每周期 ≥ defaultVisibleCount(80)，默认面板 .m60/.daily ≥ maxVisibleCount(240)")
    func seededFixture_isFullLoad() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(config: cfg, debugSeedFixtures: true)
        let file = c.cache.listAvailable().first!
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: file.localURL, expectedSchemaVersion: 2)
        defer { reader.close() }
        let byPeriod = try reader.loadAllCandles()
        for period in TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: 2)! {
            let count = byPeriod[period]?.count ?? 0
            #expect(count >= RenderStateBuilder.defaultVisibleCount,
                    "seeded 周期 \(period) 蜡烛数 \(count) 须 ≥ defaultVisibleCount(\(RenderStateBuilder.defaultVisibleCount))")
        }
        #expect((byPeriod[.m60]?.count ?? 0) >= PinchZoomModel.maxVisibleCount,
                "seeded .m60 须 ≥ maxVisibleCount(\(PinchZoomModel.maxVisibleCount))")
        #expect((byPeriod[.daily]?.count ?? 0) >= PinchZoomModel.maxVisibleCount,
                "seeded .daily 须 ≥ maxVisibleCount(\(PinchZoomModel.maxVisibleCount))")
    }

    @Test("legacy 缓存收编优先于 DEBUG seed（不混入 fixture），且空白首次 DebugSeed 跨重启幂等")
    func appContainerInit_adoptsLegacyBeforeDebugSeed_andFreshDebugSeedIsIdempotent() async throws {
        let (legacyCfg, legacyDir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: legacyDir) }
        try FileManager.default.createDirectory(at: legacyCfg.cacheRootDir, withIntermediateDirectories: true)
        let (srcURL, cleanSrc) = try CacheDeletionTestSupport.makeHealthySqlite(stockCode: "600888", schemaVersion: 2)
        defer { cleanSrc() }
        let legacyFileURL = legacyCfg.cacheRootDir.appendingPathComponent("10__legacy_seed_guard.sqlite")
        try FileManager.default.copyItem(at: srcURL, to: legacyFileURL)

        let legacyContainer = try AppContainer(config: legacyCfg, debugSeedFixtures: true)
        #expect(legacyContainer.cache.listAvailable().map(\.filename) == ["legacy_seed_guard.sqlite"])
        #expect(try legacyContainer.db.listRecords(limit: nil).isEmpty)
        #expect(try legacyContainer.db.loadPending() == nil)
        await legacyContainer.router.loadHome()
        #expect(legacyContainer.router.homeContent.availableCacheCount == 1)

        let (freshCfg, freshDir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: freshDir) }
        let firstContainer = try AppContainer(config: freshCfg, debugSeedFixtures: true)
        let firstCacheCount = firstContainer.cache.listAvailable().count
        let firstRecordCount = try firstContainer.db.listRecords(limit: nil).count
        let firstPendingFile = try firstContainer.db.loadPending()?.trainingSetFilename
        #expect(firstCacheCount >= 1)
        #expect(firstRecordCount >= 2)
        #expect(firstPendingFile != nil)
        await firstContainer.router.loadHome()
        #expect(firstContainer.router.homeContent.availableCacheCount == firstCacheCount)

        let restartedContainer = try AppContainer(config: freshCfg, debugSeedFixtures: true)
        #expect(restartedContainer.cache.listAvailable().count == firstCacheCount)
        #expect(try restartedContainer.db.listRecords(limit: nil).count == firstRecordCount)
        #expect(try restartedContainer.db.loadPending()?.trainingSetFilename == firstPendingFile)
        await restartedContainer.router.loadHome()
        #expect(restartedContainer.router.homeContent.availableCacheCount == firstCacheCount)
    }

    @Test("v1BlockedReceiptRecheck：首个 finalize 命中回执读取故障并进入只读阻塞态，随后 recheck 核对真库已入账记录并解锁")
    func v1BlockedReceiptRecheck_blocksAndRecoversViaRealReceipt() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(
            config: cfg,
            debugSeedFixtures: true,
            debugLedgerScenario: .v1BlockedReceiptRecheck
        )
        await c.router.loadHome()
        #expect(c.router.homeContent.isResuming == true)

        await c.router.continueTraining()
        let training = try #require(c.router.activeTraining)
        #expect(training.lifecycle.canMutateActiveSession == true)

        do {
            _ = try await training.lifecycle.finalizeForSettlement()
            Issue.record("首次 finalize 应抛出注入的回执不确定故障并进入阻塞态")
        } catch {
            // Expected injected fault on first attempt
        }

        #expect(training.lifecycle.isFinalizeBlockedPendingReconciliation == true)
        #expect(training.lifecycle.canMutateActiveSession == false)

        let matchedId = try #require(try await training.lifecycle.recheckPendingFinalizeReceipt())
        #expect(matchedId > 0)
        #expect(training.lifecycle.isFinalizeBlockedPendingReconciliation == false)
        let persisted = try c.db.listRecords(limit: nil)
        #expect(persisted.contains(where: { $0.id == matchedId }))
    }

    @Test("v1DisplayOverflow：有效 .m1 极端盯市价触发真实 unavailable 与百分比溢出展示 — ，推进后恢复有限值")
    func v1DisplayOverflow_rendersRealDashAndRecoversOnNextTick() async throws {
        let (cfg, dir) = try makeConfig()
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = try AppContainer(
            config: cfg,
            debugSeedFixtures: true,
            debugLedgerScenario: .v1DisplayOverflow
        )
        await c.router.loadHome()
        #expect(c.router.homeContent.isResuming == true)

        await c.router.continueTraining()
        let training = try #require(c.router.activeTraining)
        let engine = training.lifecycle.engine
        #expect(engine.currentEquityValuation == .unavailable)

        let overflowTopBar = TrainingTopBarContent(
            totalCapital: engine.currentTotalCapital,
            initialCapital: engine.initialCapital,
            averageCost: engine.position.averageCost,
            shares: engine.position.shares,
            returnRate: engine.returnRate,
            positionTier: engine.availablePositionTier,
            stockName: nil,
            stockCode: nil
        )
        #expect(overflowTopBar.totalCapital == "—")
        #expect(overflowTopBar.sessionPnLAmount == "—")
        #expect(overflowTopBar.sessionPnLPercent == "—")
        #expect(overflowTopBar.returnRate == "—")
        #expect(overflowTopBar.position == "仓位 —")
        #expect(overflowTopBar.positionShort == "—")
        #expect(overflowTopBar.sharesText == "200")
        #expect(overflowTopBar.holdingCostPerShare == "10.13")

        #expect(engine.hasFiniteTradeValuation == false)
        let actionBar = TradeActionBarContent(price: engine.currentPrice)
        #expect(actionBar.priceLabel == "下单价 ¥ 1.00e+306")

        let ctxBlocked = TrainingKeyboardShortcutContext(
            canAdvance: engine.flow.canAdvance() && training.lifecycle.canMutateActiveSession,
            canBuySell: engine.flow.canBuySell() && training.lifecycle.canMutateActiveSession,
            canBuy: engine.buyEnabled && training.lifecycle.canMutateActiveSession && engine.hasFiniteTradeValuation,
            canSell: engine.sellEnabled && training.lifecycle.canMutateActiveSession && engine.hasFiniteTradeValuation,
            paneMode: engine.paneMode,
            isTradeBoxOpen: false,
            hasCrosshair: false,
            isDrawingActive: false,
            isTextInputActive: false,
            hasBlockingModalOrAlert: false
        )
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("b"), modifiers: [], context: ctxBlocked) == nil)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .character("s"), modifiers: [], context: ctxBlocked) == nil)
        #expect(TrainingKeyboardShortcutPolicy.resolveAction(key: .space, modifiers: [], context: ctxBlocked) == .holdOrObserve)

        let beforeShares = engine.position.shares
        let beforeCash = engine.cashBalance
        let fullSellResult = engine.sell(panel: .upper, shares: beforeShares)
        if case .success = fullSellResult {
            Issue.record("1e306 全卖溢出报价不得成交或变更持仓")
        }
        #expect(engine.position.shares == beforeShares)
        #expect(engine.cashBalance == beforeCash)

        engine.holdOrObserve(panel: .upper)
        guard case .finite(let recoveredTotal) = engine.currentEquityValuation else {
            Issue.record("推进到正常 K 线后估值应恢复为 .finite")
            return
        }
        #expect(recoveredTotal.isFinite && recoveredTotal > 0)
        #expect(engine.hasFiniteTradeValuation == true)
        #expect(engine.availablePositionTier == 1)

        #expect(engine.forceCloseManually() == true)
        let recordId = try #require(try await training.lifecycle.finalizeForSettlement())
        let record = try #require(try c.db.listRecords(limit: nil).first(where: { $0.id == recordId }))
        let settlement = SettlementContent(record: record)
        #expect(settlement.profitAmount == "¥ 158.91")
        #expect(settlement.totalCapital == "¥ 10,158.91")
    }
}
#endif
