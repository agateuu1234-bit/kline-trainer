import Foundation
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("AppRouter Analytics")
struct AppRouterAnalyticsTests {

    private final class BlockingRecordRepository: RecordRepository, @unchecked Sendable {
        private let lock = NSLock()
        private let baseRecords: [TrainingRecord]
        private let opsToReturn: [Int64: [TradeOperation]]
        private let entered = DispatchSemaphore(value: 0)
        private let gate = DispatchSemaphore(value: 0)

        init(records: [TrainingRecord], opsToReturn: [Int64: [TradeOperation]]) {
            self.baseRecords = records
            self.opsToReturn = opsToReturn
        }

        func waitUntilLoadEntered() {
            entered.wait()
        }

        func releaseLoad() {
            gate.signal()
        }

        func insertRecord(_: TrainingRecord, ops: [TradeOperation], drawings: [DrawingObject]) throws -> Int64 { 1 }
        func listRecords(limit: Int?) throws -> [TrainingRecord] {
            lock.lock(); defer { lock.unlock() }; return baseRecords
        }
        func loadRecordBundle(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
            fatalError("unused")
        }
        func loadRecordBundleRawFees(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
            fatalError("unused")
        }
        func statistics() throws -> (totalCount: Int, winCount: Int, currentCapital: Double) {
            (baseRecords.count, baseRecords.filter { $0.profit > 0 }.count, 100_000)
        }
        func loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]] {
            entered.signal()
            gate.wait()
            return opsToReturn
        }
    }

    private func makeRecord(
        createdAt: Int64,
        stockCode: String = "600519",
        stockName: String = "贵州茅台",
        profit: Double = 1_000,
        returnRate: Double = 0.01
    ) -> TrainingRecord {
        TrainingRecord(
            id: nil,
            trainingSetFilename: "set1.sqlite",
            createdAt: createdAt,
            stockCode: stockCode,
            stockName: stockName,
            startYear: 2023,
            startMonth: 6,
            totalCapital: 100_000,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: -0.02,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 160
        )
    }

    private func makeOp(tick: Int, direction: TradeDirection, price: Double, commission: Double) -> TradeOperation {
        TradeOperation(
            globalTick: tick,
            period: .m3,
            direction: direction,
            price: price,
            shares: 100,
            positionTier: .tier1,
            commission: commission,
            stampDuty: direction == .sell ? 1.2 : 0,
            totalCost: 1_000,
            createdAt: 1_700_000_000
        )
    }

    @Test("AppNavigationPathReducer 覆盖全部单级与多级推栈/回退场景")
    func navigationPathReducerCoversAllFlows() {
        #expect(AppNavigationPathReducer.desiredPath(isAnalyticsPresented: false, isTrainingActive: false) == [])
        #expect(AppNavigationPathReducer.desiredPath(isAnalyticsPresented: true, isTrainingActive: false) == [.analytics])
        #expect(
            AppNavigationPathReducer.desiredPath(isAnalyticsPresented: true, isTrainingActive: true)
                == [.analytics, .training]
        )
        #expect(AppNavigationPathReducer.desiredPath(isAnalyticsPresented: false, isTrainingActive: true) == [.training])
    }

    @Test("0 局历史打开战绩分析跳过 trade_operations 查询且不进入 loading")
    func openAnalyticsWithZeroRecordsSkipsTradeOperationsQuery() async {
        let f = AppRouterTests.makeRouter(seedRecords: [])
        await f.router.loadHome()

        f.router.openAnalytics()
        #expect(f.router.isAnalyticsPresented == true)
        #expect(f.router.isLoadingAnalytics == false)
        #expect(f.router.analyticsContent.isEmpty == true)
        #expect(f.records.loadTradeOperationsCallCount == 0)
    }

    @Test("openAnalytics 先产出乐观快照，再异步批量加载逐笔成交更新 Card 4 诊断")
    func openAnalyticsBuildsOptimisticSnapshotThenLoadsOpsAndUpdatesDiagnostics() async throws {
        let f = AppRouterTests.makeRouter(seedRecords: [])
        let recId = try f.records.insertRecord(
            makeRecord(createdAt: 1_000, profit: 500, returnRate: 0.005),
            ops: [
                makeOp(tick: 10, direction: .buy, price: 10.0, commission: 5.0),
                makeOp(tick: 90, direction: .sell, price: 15.0, commission: 5.0),
            ],
            drawings: []
        )
        await f.router.loadHome()

        f.router.openAnalytics()
        // 乐观快照立即可用，异步加载进行中
        #expect(f.router.isAnalyticsPresented == true)
        #expect(f.router.analyticsContent.sessionCount == 1)

        await f.router.analyticsLoadTask?.value
        #expect(f.router.isLoadingAnalytics == false)
        #expect(f.router.analyticsErrorMessage == nil)
        #expect(f.records.loadTradeOperationsCallCount == 1)
        #expect(f.router.analyticsContent.diagnostics.hasTradeSamples == true)
        #expect(f.router.analyticsContent.diagnostics.winAvgTicks == 80)
        #expect(abs(f.router.analyticsContent.diagnostics.totalFees - 11.2) < 1e-6)
        #expect(f.router.analyticsOpsByRecordId[recId]?.count == 2)
    }

    @Test("切换统计区间纯内存重算，零额外 SQLite/Repository 读取")
    func selectAnalyticsRangeRecomputesInMemoryWithZeroAdditionalDBCalls() async throws {
        let f = AppRouterTests.makeRouter(seedRecords: [])
        for i in 1...15 {
            _ = try f.records.insertRecord(
                makeRecord(createdAt: Int64(i) * 1_000, profit: Double(i * 100), returnRate: 0.01),
                ops: [
                    makeOp(tick: 10, direction: .buy, price: 10.0, commission: 5.0),
                    makeOp(tick: 90, direction: .sell, price: 11.0, commission: 5.0),
                ],
                drawings: []
            )
        }
        await f.router.loadHome()

        f.router.openAnalytics()
        await f.router.analyticsLoadTask?.value
        let callsAfterOpen = f.records.loadTradeOperationsCallCount
        #expect(callsAfterOpen == 1)

        f.router.selectAnalyticsRange(.last10)
        #expect(f.router.analyticsContent.sessionCount == 10)
        #expect(f.router.analyticsContent.range == .last10)
        #expect(f.records.loadTradeOperationsCallCount == callsAfterOpen)

        f.router.selectAnalyticsRange(.last30)
        #expect(f.router.analyticsContent.sessionCount == 15)
        #expect(f.records.loadTradeOperationsCallCount == callsAfterOpen)
    }

    @Test("快速关闭分析页使过期后台查询写回被 generation 守卫拦截")
    func dismissAnalyticsCancelsStaleInFlightGenerationWriteback() async throws {
        let rec = TrainingRecord(
            id: 42, trainingSetFilename: "set1.sqlite", createdAt: 1_000,
            stockCode: "600519", stockName: "贵州茅台", startYear: 2023, startMonth: 6,
            totalCapital: 100_000, profit: 500, returnRate: 0.005, maxDrawdown: -0.01,
            buyCount: 1, sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true), finalTick: 160
        )
        let op = makeOp(tick: 10, direction: .buy, price: 10.0, commission: 5.0)
        let blockingRepo = BlockingRecordRepository(records: [rec], opsToReturn: [42: [op]])
        let pending = InMemoryPendingTrainingRepository()
        let replay = InMemoryPendingReplayRepository()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pending,
                pendingReplay: replay
            )
        )
        cache._seedForTesting([AppRouterTests.cachedFile()])
        let settings = SettingsStore(settingsDAO: AppRouterTests.CapitalDAO(capital: 100_000))
        let coordinator = TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(candles: AppRouterTests.validCandles()),
            recordRepo: blockingRepo, pendingRepo: pending,
            pendingReplayRepo: replay,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: InMemorySessionFinalizationPort(records: InMemoryRecordRepository(), pending: pending),
            settingsDAO: InMemorySettingsDAO(), cache: cache, settings: settings
        )
        let runner = DownloadAcceptanceRunner(
            api: CountingAPIClient(), cache: cache,
            dbFactory: PreviewTrainingSetDBFactory(candles: AppRouterTests.validCandles()),
            journal: InMemoryAcceptanceJournalDAO(), integrity: FakeZipIntegrityVerifier(),
            extractor: FakeZipExtractor(), dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: FakeDownloadAcceptanceCleaner()
        )
        let router = AppRouter(
            coordinator: coordinator, settings: settings, acceptance: runner,
            recordRepo: blockingRepo, pendingRepo: pending, cache: cache
        )
        await router.loadHome()

        router.openAnalytics()
        let inFlightTask = router.analyticsLoadTask
        await Task.detached { blockingRepo.waitUntilLoadEntered() }.value

        router.dismissAnalytics()
        blockingRepo.releaseLoad()
        await inFlightTask?.value

        #expect(router.isAnalyticsPresented == false)
        #expect(router.analyticsOpsByRecordId.isEmpty)
        #expect(router.analyticsErrorMessage == nil)
    }

    @Test("逐笔成交批量读取失败时保留 Cards 1-3/5 并展示非阻塞错误提示")
    func loadTradeOperationsFailurePreservesExistingOverviewAndSetsErrorMessage() async throws {
        let f = AppRouterTests.makeRouter(capital: 102_000, initialCapital: 100_000, seedRecords: [])
        _ = try f.records.insertRecord(
            makeRecord(createdAt: 1_000, profit: 2_000, returnRate: 0.02),
            ops: [],
            drawings: []
        )
        await f.router.loadHome()
        f.records.failNextLoadTradeOperations = .persistence(.dbCorrupted)

        f.router.openAnalytics()
        await f.router.analyticsLoadTask?.value

        #expect(f.router.isLoadingAnalytics == false)
        #expect(f.router.analyticsErrorMessage != nil)
        #expect(f.router.analyticsContent.sessionCount == 1)
        #expect(f.router.analyticsContent.overview.totalProfitText == "¥ 2,000")
    }

    @Test("分析页内点击极值单局触发 selectRecord 弹出历史弹窗，loadHome 自动刷新打开的分析页")
    func loadHomeRefreshesOpenAnalyticsAndSelectRecordOpensHistoryModal() async throws {
        let f = AppRouterTests.makeRouter(seedRecords: [])
        let recId = try f.records.insertRecord(
            makeRecord(createdAt: 1_000, stockCode: "000001", stockName: "平安银行", profit: 1_500, returnRate: 0.015),
            ops: [],
            drawings: []
        )
        await f.router.loadHome()

        f.router.openAnalytics()
        await f.router.analyticsLoadTask?.value

        f.router.selectRecord(id: recId)
        if case .history(let modalRecord) = f.router.activeModal {
            #expect(modalRecord.id == recId)
        } else {
            Issue.record("期望 activeModal 为 .history")
        }

        _ = try f.records.insertRecord(
            makeRecord(createdAt: 2_000, stockCode: "600519", stockName: "贵州茅台", profit: 3_000, returnRate: 0.03),
            ops: [],
            drawings: []
        )
        await f.router.loadHome()
        await f.router.analyticsLoadTask?.value
        #expect(f.router.analyticsContent.sessionCount == 2)
    }

    @Test("盲测防剧透：pending_training 进行中对局的标的绝不泄露到战绩分析")
    func blindTestAntiSpoilerPendingTrainingNeverAppearsInAnalytics() async throws {
        let f = AppRouterTests.makeRouter(seedRecords: [])
        _ = try f.records.insertRecord(
            makeRecord(createdAt: 1_000, stockCode: "600519", stockName: "贵州茅台", profit: 1_000, returnRate: 0.01),
            ops: [],
            drawings: []
        )
        let spoilerPending = try PendingTraining(
            trainingSetFilename: "SPOILER_SECRET_300750.sqlite",
            globalTickIndex: 42,
            upperPeriod: .daily,
            lowerPeriod: .m15,
            positionData: Data(),
            cashBalance: 90_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 9_999,
            accumulatedCapital: 90_000,
            drawdown: .initial,
            sessionKey: "SK-spoiler"
        )
        try f.pending.savePending(spoilerPending)
        await f.router.loadHome()

        f.router.openAnalytics()
        await f.router.analyticsLoadTask?.value

        #expect(f.router.analyticsContent.sessionCount == 1)
        let labels = f.router.analyticsContent.equityPoints.map(\.stockLabel)
            + f.router.analyticsContent.extremes.bestSessions.map(\.stockName)
            + f.router.analyticsContent.extremes.worstSessions.map(\.stockCode)
        for text in labels {
            #expect(!text.contains("300750"))
            #expect(!text.contains("SPOILER"))
        }
    }
}
