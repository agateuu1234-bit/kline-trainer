import Testing
import Foundation
@testable import KlineTrainerContracts

/// confirm 抛非-404/409 网络错误 → journal 行停留 confirmPending（可重扫）→ 坏 guard 给 2N、好 guard 给 N。
actor CountingAPIClient: APIClient {
    private(set) var confirmCount = 0
    func reserveTrainingSets(count: Int) async throws -> LeaseResponse { throw AppError.network(.offline) }
    func downloadTrainingSet(id: Int) async throws -> URL { throw AppError.network(.offline) }
    func confirmTrainingSet(id: Int, leaseId: String) async throws {
        confirmCount += 1
        throw AppError.network(.offline)   // 非 serverError(404/409) → attemptConfirm 归 .pending，行留 confirmPending
    }
}

@MainActor
@Suite("AppRouter")
struct AppRouterTests {

    // MARK: - fixtures（复用 PR #45/#46 public fakes + E6 coordinator 范式）

    static func validCandles(m3Count: Int = 8) -> [Period: [KLineCandle]] {
        func c(_ p: Period, dt: Int64, gi: Int? = nil, egi: Int, close: Double) -> KLineCandle {
            KLineCandle(period: p, datetime: dt, open: 10, high: 11, low: 9,
                        close: close, volume: 1000, amount: nil, ma66: nil,
                        bollUpper: nil, bollMid: nil, bollLower: nil,
                        macdDiff: nil, macdDea: nil, macdBar: nil,
                        globalIndex: gi, endGlobalIndex: egi)
        }
        let m3 = (0..<m3Count).map { c(.m3, dt: 1_774_575_180 + Int64($0) * 180, gi: $0, egi: $0, close: 10 + Double($0) * 0.1) }
        let last = m3Count - 1
        let mid = last / 2
        let m60 = [c(.m60, dt: m3[mid].datetime, egi: mid, close: 10.3),
                   c(.m60, dt: m3[last].datetime, egi: last, close: 10.7)]
        let daily = [c(.daily, dt: m3[0].datetime, egi: last, close: 10.7)]
        return [.m3: m3, .m60: m60, .daily: daily]
    }

    final class CapitalDAO: SettingsDAO, @unchecked Sendable {
        let capital: Double
        let initialCapital: Double
        var loadErr: AppError?
        private let lock = NSLock()
        private(set) var savedSettings: AppSettings?

        init(capital: Double, initialCapital: Double = AppSettings.defaultTotalCapital, loadErr: AppError? = nil) {
            self.capital = capital
            self.initialCapital = initialCapital
            self.loadErr = loadErr
        }

        func loadSettings() throws -> AppSettings {
            if let e = loadErr { throw e }
            return AppSettings(commissionRate: 0.0001, minCommissionEnabled: false,
                               totalCapital: capital, displayMode: .system,
                               initialCapital: initialCapital)
        }
        func saveSettings(_ s: AppSettings) throws {
            lock.lock(); defer { lock.unlock() }
            savedSettings = s
        }
        func resetCapital() throws {}
    }

    static func cachedFile(id: Int = 1) -> TrainingSetFile {
        TrainingSetFile(id: id, filename: "set\(id).sqlite",
                        localURL: URL(fileURLWithPath: "/tmp/set\(id).sqlite"),
                        schemaVersion: 2, lastAccessedAt: 1, downloadedAt: 1)
    }

    // [C2 修] 注意：`InMemoryRecordRepository.insertRecord` 丢弃此处传入的 id，自增分配 insert-order id（1,2,3…，mirror 生产 server-assigned rowid）。
    // 故测试**查询时用 insert-order id（单 record→1）**，非这里传入值。下方 id 参数仅为可读性（被 fake 丢弃）。
    static func record(id: Int64, profit: Double = 0) -> TrainingRecord {
        // [H] 修：trainingSetFilename 必须匹配 cache 里 seed 的文件名（review/replay 据它在 cache 解析文件），否则 .trainingSet(.fileNotFound)
        TrainingRecord(id: id, trainingSetFilename: "set1.sqlite", createdAt: 0,
                       stockCode: "000001", stockName: "测试股", startYear: 2020, startMonth: 1,
                       totalCapital: 100_000, profit: profit, returnRate: 0, maxDrawdown: 0,
                       buyCount: 0, sellCount: 0,
                       feeSnapshot: FeeSnapshot(commissionRate: 0, minCommissionEnabled: false), finalTick: 2)  // [C] 修：无 FeeSnapshot.zero
    }

    /// 走状态机种入一条 confirmPending 行（downloaded→…→stored→confirmPending）。
    static func seedConfirmPending(_ j: InMemoryAcceptanceJournalDAO, tsId: Int, lease: String) throws {
        let path = "/tmp/\(tsId).sqlite"; let hash = "abcd1234"   // 8-char lowercase hex(CRC32)
        try j.upsert(trainingSetId: tsId, leaseId: lease, state: .downloaded, sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try j.upsert(trainingSetId: tsId, leaseId: lease, state: .crcOK, sqliteLocalPath: nil, contentHash: hash, lastError: nil)
        try j.upsert(trainingSetId: tsId, leaseId: lease, state: .unzipped, sqliteLocalPath: path, contentHash: hash, lastError: nil)
        try j.upsert(trainingSetId: tsId, leaseId: lease, state: .dbVerified, sqliteLocalPath: path, contentHash: hash, lastError: nil)
        try j.upsert(trainingSetId: tsId, leaseId: lease, state: .stored, sqliteLocalPath: path, contentHash: hash, lastError: nil)
        try j.upsert(trainingSetId: tsId, leaseId: lease, state: .confirmPending, sqliteLocalPath: path, contentHash: hash, lastError: nil)
    }

    /// 组装一个 router + 暴露其内部依赖供测试断言/seed。
    static func makeRouter(
        candles: [Period: [KLineCandle]] = validCandles(),
        capital: Double = 100_000,
        initialCapital: Double = AppSettings.defaultTotalCapital,
        settingsLoadError: AppError? = nil,
        seedFiles: [TrainingSetFile] = [cachedFile()],
        seedRecords: [TrainingRecord] = [],
        api: any APIClient = CountingAPIClient(),
        resetPort: (any TrainingResetPort)? = nil,
        settingsDAO: CapitalDAO? = nil
    ) -> (router: AppRouter, records: InMemoryRecordRepository,
          pending: InMemoryPendingTrainingRepository, journal: InMemoryAcceptanceJournalDAO,
          cache: InMemoryCacheManager, api: any APIClient, coordinator: TrainingSessionCoordinator) {
        let ledger = InMemoryAppLedger(initialCapital: initialCapital)
        ledger.setBalanceForTesting(capital)
        let records = InMemoryRecordRepository(ledger: ledger)
        for r in seedRecords { try? records.insertRecord(r, ops: [], drawings: []) }   // [C] 修：insertRecord 是 3 参
        let pending = InMemoryPendingTrainingRepository()
        let replay = InMemoryPendingReplayRepository()
        let review = InMemoryReviewArchiveRepository()
        let dao = settingsDAO ?? CapitalDAO(capital: capital, initialCapital: initialCapital, loadErr: settingsLoadError)
        ledger.attach(pending: pending, replay: replay, review: review, settingsDAO: dao)
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pending,
                pendingReplay: replay
            )
        )
        cache._seedForTesting(seedFiles)
        let settings = SettingsStore(settingsDAO: dao, resetPort: resetPort ?? ledger)
        let coordinator = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(candles: candles),
            recordRepo: records, pendingRepo: pending,
            pendingReplayRepo: replay,
            reviewArchiveRepo: review,
            finalization: InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending),
            settingsDAO: dao, cache: cache, settings: settings)
        let runner = DownloadAcceptanceRunner(
            api: api, cache: cache, dbFactory: PreviewTrainingSetDBFactory(candles: candles),
            journal: journal, integrity: FakeZipIntegrityVerifier(),
            extractor: FakeZipExtractor(), dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: FakeDownloadAcceptanceCleaner())
        let router = AppRouter(coordinator: coordinator, settings: settings, acceptance: runner,
                               recordRepo: records, pendingRepo: pending, cache: cache)
        return (router, records, pending, journal, cache, api, coordinator)
    }

    // [C] 修：HomeContent 的 configuredCapital/hasPending 只是 init 参，非 stored property——断言改读 stored 派生属性
    //         （hasCachedSets / isHistoryEmpty 是 stored；hasPending→isResuming 派生）。
    /// ⭐⭐ 钉住「存档读不出来时，关掉 App 重开能出来」这条**用户可见文案所依赖的**路径。
    ///
    /// 「暂时退不出本局」的 `.unreadable` 支对用户说「可以直接关闭 App 再重新打开」。
    /// 那句话能不能兑现，全靠 `loadHome()` 里 `try pendingRepo.loadPending()` 抛错后
    /// 走 catch → `emptyHome()`（`hasPending: false`）⇒ 首页落到「开始训练」，人就出来了。
    /// ⛔ 在此之前**没有任何测试**钉这条路径（Kimi R3-low）：若哪天 catch 改成保留旧 homeContent
    ///    或渲染错误页，那句文案会**无声腐烂**，而扫文案的守卫照样绿（它只检查文案里有没有
    ///    「关闭 App」四个字，管不到这四个字兑不兑现）。
    @Test("⭐⭐存档读不出来时 loadHome 落到空首页（=「开始训练」）—— 文案里那条逃生路的地基")
    func loadHome_unreadablePending_fallsBackToEmptyHomeSoUserCanEscape() async throws {
        let f = Self.makeRouter(seedRecords: [])
        // 用**真实开局**产生一条 pending（比手工拼字段更贴近实际）：
        // 若不注入故障，首页本该是「继续训练」——下面的反向对照证明这一点。
        let engine = try await f.coordinator.startNewNormalSession()
        try await f.coordinator.saveProgress(engine: engine)
        await f.coordinator.endSession()

        // ⚠️ **必须先把首页装到「继续训练」**再注入故障。
        //    否则这条测试是**恒真**的：`homeContent` 的初值本来就是空首页（isResuming == false），
        //    断言在「catch 什么都不做」的变异下照样成立 —— 实测过，那次变异一条都没红。
        await f.router.loadHome()
        #expect(try #require(f.router.homeContent).isResuming == true, "前置：此刻应是「继续训练」")

        f.pending.failNextLoadPending = .persistence(.dbCorrupted)
        await f.router.loadHome()

        let home = try #require(f.router.homeContent)
        #expect(home.isResuming == false,
                "⛔ 读不出存档时首页必须**落回**「开始训练」——否则文案许诺的『关掉重开就能出来』兑现不了")
        #expect(home.primaryActionLabel == "开始训练")
    }

    @Test("反向对照：pending 读得出来时首页是「继续训练」（证明上一条不是恒真）")
    func loadHome_readablePending_showsResume() async throws {
        let f = Self.makeRouter(seedRecords: [])
        let engine = try await f.coordinator.startNewNormalSession()
        try await f.coordinator.saveProgress(engine: engine)
        await f.coordinator.endSession()

        await f.router.loadHome()

        let home = try #require(f.router.homeContent)
        #expect(home.isResuming == true)
        #expect(home.primaryActionLabel == "继续训练")
    }

    @Test("loadHome 装配：有缓存集 + 有 records → hasCachedSets=true / isHistoryEmpty=false / 无错误")
    func loadHome_assembles() async {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1, profit: 100), Self.record(id: 2, profit: -50)])
        await f.router.loadHome()
        #expect(f.router.homeContent.hasCachedSets == true)
        #expect(f.router.homeContent.isHistoryEmpty == false)
        #expect(f.router.errorMessage == nil)
    }

    @Test("loadHome 空态：0 records + 无缓存 + settings loadError 不 crash")
    func loadHome_emptyState() async {
        let f = Self.makeRouter(settingsLoadError: .persistence(.dbCorrupted),
                                seedFiles: [], seedRecords: [])
        await f.router.loadHome()
        #expect(f.router.homeContent.hasCachedSets == false)
        #expect(f.router.homeContent.isHistoryEmpty == true)
    }

    @Test("startTraining 成功 → activeTraining 非 nil（normal 模式）")
    func startTraining_success() async {
        let f = Self.makeRouter()
        await f.router.startTraining()
        #expect(f.router.activeTraining != nil)
        #expect(f.router.activeTraining?.lifecycle.engine.flow.mode == .normal)
        #expect(f.router.errorMessage == nil)
    }

    @Test("startTraining 失败（无缓存集）→ errorMessage 且 activeTraining nil")
    func startTraining_noCache_error() async {
        let f = Self.makeRouter(seedFiles: [])
        await f.router.startTraining()
        #expect(f.router.activeTraining == nil)
        #expect(f.router.errorMessage != nil)
    }

    @Test("continueTraining 无 pending → 不 push")
    func continue_noPending() async {
        let f = Self.makeRouter()
        await f.router.continueTraining()
        #expect(f.router.activeTraining == nil)
    }

    @Test("selectRecord → activeModal=.history(对应 record)")
    func selectRecord_setsHistoryModal() async {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1)])   // [C2] 单 record → 实际 id=1
        await f.router.loadHome()              // 填 router.records 缓存
        f.router.selectRecord(id: 1)
        if case .history(let r)? = f.router.activeModal { #expect(r.id == 1) } else { Issue.record("expected .history") }
    }

    @Test("review(id) → push review 模式 engine")
    func review_pushesReviewMode() async {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1)])   // [C2] 查询用 insert-order id=1
        await f.router.review(id: 1)
        #expect(f.router.activeModal == nil)
        #expect(f.router.activeTraining?.lifecycle.engine.flow.mode == .review)
    }

    @Test("completeExitTraining → activeTraining nil + reload home + 归 .idle")
    func exitTraining_clears() async throws {
        let f = Self.makeRouter()
        await f.router.startTraining()
        let token = try #require(f.router.beginSessionTeardown())
        await f.router.completeExitTraining(token: token)
        #expect(f.router.activeTraining == nil)
        #expect(f.router.operationPhase == .idle)
    }

    @Test("runLaunchRecovery 恰一次：连调两次 → confirmCount==N 非 2N（router didRunLaunchRecovery 门）")
    func launchRecovery_exactlyOnce() async throws {
        let counting = CountingAPIClient()
        let f = Self.makeRouter(api: counting)
        try Self.seedConfirmPending(f.journal, tsId: 1, lease: "L1")
        await f.router.runLaunchRecovery()
        await f.router.runLaunchRecovery()
        #expect(await counting.confirmCount == 1)
    }

    @Test("sessionEnded normal recordId → activeModal=.settlement(record) 并释放令牌归 .activeSession")
    func sessionEnded_normalShowsSettlement() async throws {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1)])   // [C2] insert-order id=1
        await f.router.startTraining()                 // activeTraining = normal
        let token = try #require(f.router.beginSessionTeardown())
        await f.router.sessionEnded(recordId: 1, teardownToken: token)
        if case .settlement(let r)? = f.router.activeModal { #expect(r.id == 1) } else { Issue.record("expected .settlement") }
        #expect(f.router.operationPhase == .activeSession)
    }

    @Test("sessionEnded normal nil（finalize 抛）→ errorMessage + activeTraining nil + 归 .idle")
    func sessionEnded_normalNilError() async throws {
        let f = Self.makeRouter()
        await f.router.startTraining()
        let token = try #require(f.router.beginSessionTeardown())
        await f.router.sessionEnded(recordId: nil, teardownToken: token)     // mode==normal + nil → 入账失败分支
        #expect(f.router.activeTraining == nil)
        #expect(f.router.errorMessage != nil)
        #expect(f.router.operationPhase == .idle)
    }

    @Test("[D7 防御路径] sessionEnded replay nil → retreat：activeTraining nil 且无 settlement")
    func sessionEnded_replayRetreat() async throws {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1)])   // [C2] insert-order id=1
        await f.router.replay(id: 1)                    // activeTraining = replay
        #expect(f.router.activeTraining?.lifecycle.engine.flow.mode == .replay)   // 证 replay 真成功（非静默抛错）
        let token = try #require(f.router.beginSessionTeardown())
        await f.router.sessionEnded(recordId: nil, teardownToken: token)
        #expect(f.router.activeTraining == nil)
        #expect(f.router.activeModal == nil)
        #expect(f.router.operationPhase == .idle)
    }

    @Test("[D7 防御路径] teardown：replay nil 兜底后 coordinator.activeReader == nil（endAfterSettlement→endSession）")
    func sessionEnded_replayTearsDownReader() async throws {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1)])   // [C2] insert-order id=1
        await f.router.replay(id: 1)
        #expect(f.coordinator.activeReader != nil)      // replay 成功 → reader 开（前提：filename 匹配 + id=1，见 record fixture）
        let token = try #require(f.router.beginSessionTeardown())
        await f.router.sessionEnded(recordId: nil, teardownToken: token)      // retreat 须 endAfterSettlement → endSession
        #expect(f.coordinator.activeReader == nil)      // 直接断言 reader 关闭（若漏调 endAfterSettlement 则非 nil → FAIL）
    }

    @Test("confirmSettlement → activeTraining nil + modal nil + reload")
    func confirmSettlement_clears() async throws {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1)])   // [C2] insert-order id=1
        await f.router.startTraining()
        let token = try #require(f.router.beginSessionTeardown())
        await f.router.sessionEnded(recordId: 1, teardownToken: token)
        #expect(f.router.activeModal != nil)            // 证结算窗已弹（loadRecordBundle(1) 成功）
        await f.router.confirmSettlement()
        #expect(f.router.activeTraining == nil)
        #expect(f.router.activeModal == nil)
        #expect(f.router.operationPhase == .idle)
    }

    // MARK: - Wave 3 顺位 8：replay 结算窗（present 设 .settlement modal + 非持久化不变量）

    @Test("presentReplaySettlement: 设 .settlement(in-memory record) modal 且不持久化（records/pending 不变）")
    func presentReplaySettlement_showsModalNoPersist() async throws {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1)])   // [C2] insert-order id=1
        await f.router.replay(id: 1)                                  // activeTraining = replay，reader 开
        #expect(f.router.activeTraining?.lifecycle.engine.flow.mode == .replay)
        let recordsBefore = try f.records.listRecords(limit: nil).count   // = 1（仅 seed 源 record）
        let life = try #require(f.router.activeTraining?.lifecycle)
        let payload = try await life.replaySettlementRecord()               // id==nil 非持久 payload
        let token = try #require(f.router.beginSessionTeardown())
        f.router.presentReplaySettlement(record: payload, teardownToken: token)
        #expect(f.router.operationPhase == .activeSession)
        if case .settlement(let r)? = f.router.activeModal {
            #expect(r.id == nil)                                       // in-memory 非持久
            #expect(r.stockCode == payload.stockCode)                 // modal 携带的正是该 payload（无变换/串味）
            #expect(r.totalCapital == payload.totalCapital)
        } else { Issue.record("expected .settlement") }
        #expect(try f.records.listRecords(limit: nil).count == recordsBefore)   // 不写 record
        #expect(try f.pending.loadPending() == nil)                            // 不触 pending
    }

    @Test("replay 结算 confirm → teardown reader + activeTraining/modal nil + 仍不持久化")
    func presentReplaySettlement_confirmTearsDown() async throws {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1)])
        await f.router.replay(id: 1)
        #expect(f.coordinator.activeReader != nil)
        let life = try #require(f.router.activeTraining?.lifecycle)
        let token = try #require(f.router.beginSessionTeardown())
        f.router.presentReplaySettlement(record: try await life.replaySettlementRecord(), teardownToken: token)
        let before = try f.records.listRecords(limit: nil).count
        await f.router.confirmSettlement()
        #expect(f.router.activeTraining == nil)
        #expect(f.router.activeModal == nil)
        #expect(f.coordinator.activeReader == nil)                    // endAfterSettlement→endSession 关 reader
        #expect(try f.records.listRecords(limit: nil).count == before)   // confirm 不持久化
        #expect(try f.pending.loadPending() == nil)
    }

    // MARK: - RFC-A R-plan-7-1：resetAllProgressAndReload

    @Test("resetAndReload：homeContent 即时显权威默认资金，历史记录保留（D6）")
    func resetAndReload_homeShowsDefaultCapitalKeepsRecords() async throws {
        let f = Self.makeRouter(capital: 200_000,
                                seedRecords: [Self.record(id: 1, profit: 50_000),
                                              Self.record(id: 2, profit: 80_000)])
        await f.router.loadHome()
        #expect(f.router.homeContent.totalCapital == "¥ 200,000.00")
        try await f.router.resetAllProgressAndReload()
        #expect(f.router.homeContent.totalCapital == "¥ 1,000,000.00")
        #expect(try f.records.listRecords(limit: nil).count == 2)
        #expect(f.router.allRecords.count == 2)
        #expect(f.router.homeContent.isHistoryEmpty == true)
    }

    @Test("resetAndReload：使用自定义 initialCapital 重置资金并保留历史记录")
    func resetAndReload_usesCustomInitialCapital_keepsRecords() async throws {
        let f = Self.makeRouter(capital: 200_000,
                                initialCapital: 500_000,
                                seedRecords: [Self.record(id: 1, profit: 50_000),
                                              Self.record(id: 2, profit: 80_000)])
        await f.router.loadHome()
        try await f.router.resetAllProgressAndReload()
        #expect(f.router.homeContent.totalCapital == "¥ 500,000.00")
        #expect(try f.records.listRecords(limit: nil).count == 2)
    }

    @Test("updateInitialCapitalAndResetAndReload：持久化新初始资金、重置当前资金、刷新 home 并保留记录")
    func updateInitialCapitalAndResetAndReload_persistsResetsAndReloads() async throws {
        let dao = CapitalDAO(capital: 200_000, initialCapital: 1_000_000)
        let f = Self.makeRouter(capital: 200_000,
                                seedRecords: [Self.record(id: 1, profit: 50_000),
                                              Self.record(id: 2, profit: 80_000)],
                                settingsDAO: dao)
        await f.router.loadHome()
        try await f.router.updateInitialCapitalAndResetAndReload(2_000_000)
        #expect(f.router.homeContent.totalCapital == "¥ 2,000,000.00")
        #expect(dao.savedSettings?.initialCapital == 2_000_000)
        #expect(try f.records.listRecords(limit: nil).count == 2)
    }
}

// MARK: - Task 5: 设置路由与首页配置注入

extension AppRouterTests {
    @Test("openSettings(route:) 设置初始路由与模态，默认 .root；dismissSettings 仅关闭设置模态")
    func openSettingsRouteAndDismiss() async {
        let f = Self.makeRouter(seedRecords: [Self.record(id: 1)])
        await f.router.loadHome()
        #expect(f.router.settingsInitialRoute == .root)
        #expect(f.router.activeModal == nil)

        f.router.openSettings(route: .cache)
        #expect(f.router.settingsInitialRoute == .cache)
        #expect(HistoryDialogPresentation.isSettings(f.router.activeModal) == true)

        f.router.dismissSettings()
        #expect(f.router.activeModal == nil)

        f.router.openSettings()
        #expect(f.router.settingsInitialRoute == .root)
        #expect(HistoryDialogPresentation.isSettings(f.router.activeModal) == true)

        f.router.selectRecord(id: 1)
        f.router.dismissSettings()
        if case .history(let r)? = f.router.activeModal {
            #expect(r.id == 1)
        } else {
            Issue.record("dismissSettings 不应清除非设置模态")
        }
    }

    @Test("loadHome 正确透传 initialCapital、availableCacheCount 与 hasConfigError")
    func loadHome_injectsOptionsFromSettingsAndCache() async {
        let f = Self.makeRouter(
            capital: 580_000,
            initialCapital: 500_000,
            seedFiles: [Self.cachedFile(id: 1), Self.cachedFile(id: 2)]
        )
        await f.router.loadHome()
        #expect(f.router.homeContent.initialCapitalShort == "50 万")
        #expect(f.router.homeContent.availableCacheCount == 2)
        #expect(f.router.homeContent.cachePillText == "2 组可用")
        #expect(f.router.homeContent.capitalDeltaText == "¥ 80,000.00")
        #expect(f.router.homeContent.cumulativeReturnRateText == "16.00%")
        #expect(f.router.homeContent.hasConfigError == false)

        let errRouter = Self.makeRouter(
            settingsLoadError: .persistence(.dbCorrupted),
            seedFiles: []
        )
        await errRouter.router.loadHome()
        #expect(errRouter.router.homeContent.hasConfigError == true)
        #expect(errRouter.router.homeContent.availableCacheCount == 0)
        #expect(errRouter.router.homeContent.cachePillText == "无缓存")
    }

    @Test("fileNotFound 路由恢复指引：startTraining 不虚假声称保留，continueTraining 保留原对局且不泄密")
    func missingTrainingSetStartAndContinueRoutes() async throws {
        let fresh = Self.makeRouter(seedFiles: [], seedRecords: [])
        await fresh.router.startTraining()
        #expect(fresh.router.activeTraining == nil)
        #expect(fresh.router.operationPhase == .idle)
        let freshMessage = try #require(fresh.router.errorMessage)
        #expect(freshMessage.contains("离线缓存管理"))
        #expect(!freshMessage.contains("保留"))
        #expect(AppError.trainingSet(.fileNotFound).userMessage == "训练组文件不存在")
        #expect(AppError.trainingSet(.fileNotFound).isRecoverable == false)

        let resumeFixture = Self.makeRouter(seedFiles: [], seedRecords: [Self.record(id: 1)])
        let pending = PendingTraining(
            trainingSetFilename: "blind_secret_600519.sqlite",
            trainingSetSchemaVersion: 2,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: .initial,
            sessionKey: "sk-missing-resume"
        ).withEpoch(id: 1, revision: 1)
        try resumeFixture.pending.savePending(pending)
        await resumeFixture.router.loadHome()
        await resumeFixture.router.continueTraining()
        #expect(resumeFixture.router.activeTraining == nil)
        #expect(resumeFixture.router.operationPhase == .idle)
        let resumeMessage = try #require(resumeFixture.router.errorMessage)
        #expect(resumeMessage.contains("保留"))
        #expect(resumeMessage.contains("离线缓存管理"))
        #expect(resumeMessage.contains("不保证"))
        #expect(!resumeMessage.contains("blind_secret_600519"))
        #expect(!resumeMessage.contains("600519"))
        #expect(try resumeFixture.pending.loadPending() == pending)
        #expect(try resumeFixture.records.listRecords(limit: nil).count == 1)
    }

    @Test("fileNotFound 路由恢复指引：review/replay 保留原记录且其它 AppError 保持原契约")
    func missingTrainingSetReviewAndReplayRoutes() async throws {
        let recordMissing = Self.makeRouter(seedFiles: [], seedRecords: [Self.record(id: 1)])
        await recordMissing.router.loadHome()
        await recordMissing.router.review(id: 1)
        #expect(recordMissing.router.activeTraining == nil)
        #expect(recordMissing.router.operationPhase == .idle)
        let reviewMessage = try #require(recordMissing.router.errorMessage)
        #expect(reviewMessage.contains("记录"))
        #expect(reviewMessage.contains("保留"))
        #expect(reviewMessage.contains("离线缓存管理"))
        #expect(reviewMessage.contains("不保证"))
        #expect(!reviewMessage.contains("set1.sqlite"))
        #expect(try recordMissing.records.listRecords(limit: nil).count == 1)

        recordMissing.router.clearError()
        await recordMissing.router.replay(id: 1)
        #expect(recordMissing.router.activeTraining == nil)
        #expect(recordMissing.router.operationPhase == .idle)
        let replayMessage = try #require(recordMissing.router.errorMessage)
        #expect(replayMessage.contains("记录"))
        #expect(replayMessage.contains("保留"))
        #expect(replayMessage.contains("离线缓存管理"))
        #expect(replayMessage.contains("不保证"))
        #expect(try recordMissing.records.listRecords(limit: nil).count == 1)

        recordMissing.router.clearError()
        await recordMissing.router.review(id: 9999)
        #expect(recordMissing.router.errorMessage == AppError.persistence(.dbCorrupted).userMessage)
    }
}
