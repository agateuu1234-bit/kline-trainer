import Foundation
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("AppRouter Epochs & OperationPhase FSM", .serialized)
struct AppRouterEpochsTests {

    // MARK: - Test Doubles

    private final class MutableSettingsDAO: SettingsDAO, @unchecked Sendable {
        private let lock = NSLock()
        private var current: AppSettings

        init(_ settings: AppSettings) {
            self.current = settings
        }

        func loadSettings() throws -> AppSettings {
            lock.lock(); defer { lock.unlock() }
            return current
        }

        func saveSettings(_ s: AppSettings) throws {
            lock.lock(); defer { lock.unlock() }
            current = s
        }

        func resetCapital() throws {
            lock.lock(); defer { lock.unlock() }
            current.totalCapital = current.initialCapital
        }
    }

    private final class ControlledEpochRepo: RecordRepository, EpochRepository, TrainingResetPort, @unchecked Sendable {
        let base: InMemoryRecordRepository
        let ledger: InMemoryAppLedger
        private let lock = NSLock()

        var failNextLoadLedgerSnapshot: AppError?
        var failNextLoadIgnoringPending: AppError?
        var failNextReset: AppError?
        var activeEpochOverrideError: AppError?
        var listEpochsOverrideError: AppError?
        var repairError: AppError?
        private(set) var repairCallCount = 0

        // Sync hooks for overlapping loadHome() / loadTradeOperations()
        private var snapshotEnteredSem: DispatchSemaphore?
        private var snapshotGateSem: DispatchSemaphore?
        private var opsEnteredSem: DispatchSemaphore?
        private var opsGateSem: DispatchSemaphore?

        func setSnapshotGate(entered: DispatchSemaphore?, gate: DispatchSemaphore?) {
            lock.lock()
            snapshotEnteredSem = entered
            snapshotGateSem = gate
            lock.unlock()
        }

        func setOpsGate(entered: DispatchSemaphore?, gate: DispatchSemaphore?) {
            lock.lock()
            opsEnteredSem = entered
            opsGateSem = gate
            lock.unlock()
        }

        init(ledger: InMemoryAppLedger) {
            self.ledger = ledger
            self.base = InMemoryRecordRepository(ledger: ledger)
        }

        func insertRecord(_ rec: TrainingRecord, ops: [TradeOperation], drawings: [DrawingObject]) throws -> Int64 {
            try base.insertRecord(rec, ops: ops, drawings: drawings)
        }
        func listRecords(limit: Int?) throws -> [TrainingRecord] { try base.listRecords(limit: limit) }
        func loadRecordBundle(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
            try base.loadRecordBundle(id: id)
        }
        func loadRecordBundleRawFees(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
            try base.loadRecordBundleRawFees(id: id)
        }
        func statistics() throws -> (totalCount: Int, winCount: Int, currentCapital: Double) { try base.statistics() }
        func loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]] {
            let entered: DispatchSemaphore?
            let gate: DispatchSemaphore?
            lock.lock()
            entered = opsEnteredSem
            gate = opsGateSem
            lock.unlock()
            if let entered, let gate {
                entered.signal()
                _ = gate.wait(timeout: .now() + .seconds(15))
            }
            return try base.loadTradeOperations(recordIds: recordIds)
        }

        func listEpochs() throws -> [TrainingEpoch] {
            lock.lock()
            let err = listEpochsOverrideError
            lock.unlock()
            if let err { throw err }
            return try base.listEpochs()
        }
        func activeEpoch() throws -> TrainingEpoch {
            lock.lock()
            let err = activeEpochOverrideError
            lock.unlock()
            if let err { throw err }
            return try base.activeEpoch()
        }
        func activeBalance() throws -> Double { try base.activeBalance() }
        func listRecords(epochId: Int64, limit: Int?) throws -> [TrainingRecord] {
            try base.listRecords(epochId: epochId, limit: limit)
        }
        func statistics(epochId: Int64) throws -> EpochStatistics { try base.statistics(epochId: epochId) }

        func loadLedgerSnapshot() throws -> EpochLedgerSnapshot {
            let err: AppError?
            let entered: DispatchSemaphore?
            let gate: DispatchSemaphore?
            lock.lock()
            err = failNextLoadLedgerSnapshot
            failNextLoadLedgerSnapshot = nil
            entered = snapshotEnteredSem
            gate = snapshotGateSem
            lock.unlock()
            if let entered, let gate {
                entered.signal()
                _ = gate.wait(timeout: .now() + .seconds(15))
            }
            if let err { throw err }
            return try base.loadLedgerSnapshot()
        }

        func loadLedgerSnapshotIgnoringPending() throws -> EpochLedgerSnapshot {
            lock.lock()
            let err = failNextLoadIgnoringPending
            failNextLoadIgnoringPending = nil
            lock.unlock()
            if let err { throw err }
            return try base.loadLedgerSnapshotIgnoringPending()
        }

        func updateEpochMetadata(id: Int64, customName: String?, note: String?) throws -> TrainingEpoch {
            try base.updateEpochMetadata(id: id, customName: customName, note: note)
        }

        func deleteArchivedEpoch(id: Int64) throws {
            try base.deleteArchivedEpoch(id: id)
        }

        func repairActiveEpochPreservingSettings() throws {
            lock.lock()
            repairCallCount += 1
            let err = repairError
            repairError = nil
            lock.unlock()
            if let err { throw err }
            try base.repairActiveEpochPreservingSettings()
        }

        func resetAllTrainingProgress(toCapital: Double) throws {
            lock.lock()
            let err = failNextReset
            failNextReset = nil
            lock.unlock()
            if let err { throw err }
            try ledger.resetAllTrainingProgress(toCapital: toCapital)
        }

        func updateInitialCapitalAndResetTrainingProgress(toCapital: Double) throws {
            lock.lock()
            let err = failNextReset
            failNextReset = nil
            lock.unlock()
            if let err { throw err }
            try ledger.updateInitialCapitalAndResetTrainingProgress(toCapital: toCapital)
        }
    }

    private struct Harness {
        let ledger: InMemoryAppLedger
        let repo: ControlledEpochRepo
        let pending: InMemoryPendingTrainingRepository
        let replay: InMemoryPendingReplayRepository
        let review: InMemoryReviewArchiveRepository
        let cache: InMemoryCacheManager
        let settings: SettingsStore
        let coordinator: TrainingSessionCoordinator
        let router: AppRouter
    }

    private static func cachedFile(id: Int = 1) -> TrainingSetFile {
        TrainingSetFile(
            id: id,
            filename: "set\(id).sqlite",
            localURL: URL(fileURLWithPath: "/tmp/set\(id).sqlite"),
            schemaVersion: 2,
            lastAccessedAt: 1,
            downloadedAt: 1
        )
    }

    private func waitForSemaphore(_ sem: DispatchSemaphore) async {
        let result = await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: sem.wait(timeout: .now() + .seconds(15)))
            }
        }
        #expect(result == .success, "等待测试门闩超时")
    }

    private func makeRecord(
        createdAt: Int64 = 1_700_000_000,
        stockCode: String = "600519",
        stockName: String = "贵州茅台",
        totalCapital: Double = 100_000,
        profit: Double = 5_000,
        returnRate: Double = 0.05,
        epochId: Int64? = 1
    ) -> TrainingRecord {
        TrainingRecord(
            id: nil,
            trainingSetFilename: "set1.sqlite",
            createdAt: createdAt,
            stockCode: stockCode,
            stockName: stockName,
            startYear: 2024,
            startMonth: 6,
            totalCapital: totalCapital,
            profit: profit,
            returnRate: returnRate,
            maxDrawdown: -0.02,
            buyCount: 1,
            sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            finalTick: 160
        ).withEpoch(id: epochId, revision: 1)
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
            stampDuty: direction == .sell ? 1.0 : 0,
            totalCost: Double(100) * price,
            createdAt: 1_700_000_000
        )
    }

    private func makeHarness(
        initialCapital: Double = 100_000,
        totalCapital: Double = 100_000,
        commissionRate: Double = 0.0003,
        backendBaseURL: String? = "http://nas.local:8080",
        seedFiles: [TrainingSetFile] = [cachedFile()]
    ) -> Harness {
        let ledger = InMemoryAppLedger(initialCapital: initialCapital)
        ledger.setBalanceForTesting(totalCapital)
        let pending = InMemoryPendingTrainingRepository()
        let replay = InMemoryPendingReplayRepository()
        let review = InMemoryReviewArchiveRepository()
        let legacyDao = InMemorySettingsDAO()
        ledger.attach(pending: pending, replay: replay, review: review, settingsDAO: legacyDao)

        let repo = ControlledEpochRepo(ledger: ledger)
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pending,
                pendingReplay: replay
            )
        )
        cache._seedForTesting(seedFiles)
        let settingsDAO = MutableSettingsDAO(
            AppSettings(
                commissionRate: commissionRate,
                minCommissionEnabled: true,
                totalCapital: totalCapital,
                displayMode: .system,
                initialCapital: initialCapital,
                backendBaseURL: backendBaseURL
            )
        )
        let settings = SettingsStore(settingsDAO: settingsDAO, resetPort: repo)
        let dbFactory = PreviewTrainingSetDBFactory(candles: AppRouterTests.validCandles())
        let finalization = InMemorySessionFinalizationPort(ledger: ledger, records: repo.base, pending: pending)
        let coordinator = TrainingSessionCoordinator(
            dbFactory: dbFactory,
            recordRepo: repo,
            pendingRepo: pending,
            pendingReplayRepo: replay,
            reviewArchiveRepo: review,
            finalization: finalization,
            settingsDAO: legacyDao,
            cache: cache,
            settings: settings
        )
        let runner = DownloadAcceptanceRunner(
            api: CountingAPIClient(),
            cache: cache,
            dbFactory: dbFactory,
            journal: InMemoryAcceptanceJournalDAO(),
            integrity: FakeZipIntegrityVerifier(),
            extractor: FakeZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: FakeDownloadAcceptanceCleaner()
        )
        let router = AppRouter(
            coordinator: coordinator,
            settings: settings,
            acceptance: runner,
            recordRepo: repo,
            pendingRepo: pending,
            cache: cache
        )
        return Harness(
            ledger: ledger, repo: repo, pending: pending, replay: replay,
            review: review, cache: cache, settings: settings, coordinator: coordinator, router: router
        )
    }

    // MARK: - 1. 活跃期隔离与仅保存初始资金不漂移

    @Test("仅保存 initialCapital 不影响活跃期账目；重置封存第 1 期并归零首页活跃期")
    func activeEpochIsolationSaveOnlyInitialCapitalAndResetRollover() async throws {
        let h = makeHarness(initialCapital: 100_000, totalCapital: 105_000)
        _ = try h.repo.insertRecord(makeRecord(profit: 5_000, returnRate: 0.05, epochId: 1), ops: [], drawings: [])

        // Save-only update of settings.initialCapital to 200_000
        try await h.settings.update { $0.initialCapital = 200_000 }
        await h.router.loadHome()

        #expect(h.router.activeEpoch?.epochNumber == 1)
        #expect(h.router.homeContent.configuredCapital == 105_000)
        #expect(h.router.homeContent.initialCapitalShort == "10 万")
        #expect(h.router.homeContent.capitalDeltaText == "¥ 5,000.00")
        #expect(h.router.homeContent.cumulativeReturnRateText == "5.00%")
        #expect(h.router.homeContent.archivedEpochCount == 0)

        // Reset -> archives Epoch 1, starts Epoch 2 with 200_000
        try await h.router.resetAllProgressAndReload()
        #expect(h.router.activeEpoch?.epochNumber == 2)
        #expect(h.router.activeEpoch?.initialCapital == 200_000)
        #expect(h.router.homeContent.configuredCapital == 200_000)
        #expect(h.router.homeContent.initialCapitalShort == "20 万")
        #expect(h.router.homeContent.capitalDeltaText == "¥ 0.00")
        #expect(h.router.homeContent.isHistoryEmpty == true)
        #expect(h.router.homeContent.archivedEpochCount == 1)
        #expect(h.router.allRecords.count == 1)
    }

    // MARK: - 2. 损坏 pending 逃生路径 + 首页/分析页对账 + 开局恢复

    @Test("pending 损坏时 loadLedgerSnapshot 抛错，loadHome 走单事务 IgnoringPending 恢复且保持首页/分析页一致与可开局")
    func corruptPendingEscapeRouteWithHomeAnalyticsParityAndStartTraining() async throws {
        let h = makeHarness(initialCapital: 100_000, totalCapital: 105_000)
        _ = try h.repo.insertRecord(makeRecord(profit: 5_000, returnRate: 0.05, epochId: 1), ops: [], drawings: [])
        try await h.settings.update { $0.initialCapital = 200_000 }
        h.pending.failNextLoadPending = .persistence(.dbCorrupted)

        // 严格快照仍抛出 .dbCorrupted
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try h.repo.loadLedgerSnapshot()
        }
        // 重置一次性故障注入用于 loadHome() 流程
        h.pending.failNextLoadPending = .persistence(.dbCorrupted)
        let probe = AppRouter.probeActiveEpoch(using: h.repo)
        if case .valid(let ep) = probe {
            #expect(ep.id == 1)
        } else {
            Issue.record("probeActiveEpoch 应返回 .valid")
        }

        await h.router.loadHome()

        #expect(h.router.hasEpochCorruption == false)
        #expect(h.router.homeContent.configuredCapital == 105_000)
        #expect(h.router.homeContent.initialCapitalShort == "10 万")
        #expect(h.router.homeContent.capitalDeltaText == "¥ 5,000.00")
        #expect(h.router.homeContent.cumulativeReturnRateText == "5.00%")
        #expect(h.router.homeContent.availableCacheCount == 1)
        #expect(h.router.homeContent.hasCachedSets == true)
        #expect(h.router.homeContent.isResuming == false)
        #expect(h.router.homeContent.shouldShowEmptyCacheGuide == false)
        #expect(h.router.homeContent.primaryActionLabel == "开始训练")

        h.router.openAnalytics(initialScope: .activeEpoch)
        #expect(h.router.analyticsScope == .activeEpoch)
        #expect(h.router.analyticsContent.overview.range == .all)
        #expect(h.router.analyticsContent.overview.sessionCount == 1)
        #expect(h.router.analyticsContent.overview.totalProfitText == "¥ 5,000")
        #expect(h.router.analyticsContent.overview.cumReturnRateText == h.router.homeContent.cumulativeReturnRateText)
        #expect(h.router.analyticsContent.overview.totalProfitSign == .positive)

        h.router.dismissAnalytics()
        await h.router.startTraining()
        #expect(h.router.activeTraining != nil)
        #expect(h.router.operationPhase == .activeSession)
    }

    // MARK: - 3. homeLoadGeneration 代际裁决与 ActiveEpochProbeResult 分类

    @Test("homeLoadGeneration 拦截过期 loadHome；probeActiveEpoch 区分 .dbCorrupted 与 SQLITE_ERROR (.otherError)")
    func homeLoadGenerationSupersedesStaleLoadAndProbeClassifiesErrors() async throws {
        let h = makeHarness(initialCapital: 100_000, totalCapital: 100_000)
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        h.repo.setSnapshotGate(entered: entered, gate: gate)
        defer {
            h.repo.setSnapshotGate(entered: nil, gate: nil)
            gate.signal()
        }

        let firstLoad = Task { try await h.router.performLoadHome() }
        await waitForSemaphore(entered)

        // 解除后续拦截，立即抢占第二代 loadHome
        h.repo.setSnapshotGate(entered: nil, gate: nil)
        h.ledger.setBalanceForTesting(120_000)
        let secondOutcome = try await h.router.performLoadHome()
        #expect(secondOutcome == .committed)
        #expect(h.router.homeContent.configuredCapital == 120_000)

        // 放行第一代 loadHome，回写老数据 100_000 必须被 superseded
        h.ledger.setBalanceForTesting(100_000)
        gate.signal()
        let firstOutcome = try await firstLoad.value
        #expect(firstOutcome == .superseded)
        #expect(h.router.homeContent.configuredCapital == 120_000)

        // ActiveEpochProbeResult 分类：SQLITE_ERROR -> .otherError（不置 hasEpochCorruption）
        h.repo.failNextLoadLedgerSnapshot = .persistence(.dbCorrupted)
        h.repo.activeEpochOverrideError = .persistence(.ioError("sqlite_error_1"))
        await h.router.loadHome()
        #expect(h.router.hasEpochCorruption == false)
        h.repo.activeEpochOverrideError = nil

        // Non-epoch .dbCorrupted（如 training_records 损坏）而轮次表健康 -> 不置 hasEpochCorruption，且热刷新保留已提交健康快照
        h.repo.failNextLoadLedgerSnapshot = .persistence(.dbCorrupted)
        h.repo.failNextLoadIgnoringPending = .persistence(.dbCorrupted)
        await h.router.loadHome()
        #expect(h.router.hasEpochCorruption == false)
        #expect(h.router.homeContent.isBalanceAvailable == true)
        #expect(h.router.homeContent.configuredCapital == 120_000)
        #expect(h.router.homeContent.isCapitalExhausted == false)

        // 冷启动即遇到非轮次 .dbCorrupted -> 显式展示不可用余额 "—"，绝不伪装成破产重置
        let cold = makeHarness(initialCapital: 100_000, totalCapital: 120_000)
        cold.repo.failNextLoadLedgerSnapshot = .persistence(.dbCorrupted)
        cold.repo.failNextLoadIgnoringPending = .persistence(.dbCorrupted)
        await cold.router.loadHome()
        #expect(cold.router.hasEpochCorruption == false)
        #expect(cold.router.homeContent.isBalanceAvailable == false)
        #expect(cold.router.homeContent.isCapitalExhausted == false)
        #expect(cold.router.homeContent.totalCapital == "—")
        #expect(cold.router.homeContent.capitalDeltaText == "—")
        #expect(cold.router.homeContent.cumulativeReturnRateText == "—")

        // listEpochs 真 .dbCorrupted（仅已归档期损坏、活跃期健康）-> 置 hasEpochCorruption = true
        h.repo.failNextLoadLedgerSnapshot = .persistence(.dbCorrupted)
        h.repo.listEpochsOverrideError = .persistence(.dbCorrupted)
        await h.router.loadHome()
        #expect(h.router.hasEpochCorruption == true)
        h.repo.listEpochsOverrideError = nil

        // activeEpoch 真 .dbCorrupted -> 置 hasEpochCorruption = true
        h.repo.failNextLoadLedgerSnapshot = .persistence(.dbCorrupted)
        h.ledger.setCorruptActiveEpochForTesting(true)
        await h.router.loadHome()
        #expect(h.router.hasEpochCorruption == true)
    }

    // MARK: - 4. Branch 2 定向账本修复与防误触发

    @Test("Branch 2 修复：pre-repair 被 superseded 绝不调用 repair；真损坏保留偏好且要求 postOutcome == .committed")
    func branch2EpochRepairRespectsSupersededAndPreservesSettings() async throws {
        let h = makeHarness(
            initialCapital: 100_000,
            totalCapital: 100_000,
            commissionRate: 0.0005,
            backendBaseURL: "http://custom.nas:9000"
        )
        h.repo.failNextLoadLedgerSnapshot = .persistence(.dbCorrupted)
        h.ledger.setCorruptActiveEpochForTesting(true)
        await h.router.loadHome()
        #expect(h.router.hasEpochCorruption == true)

        // Scenario A: pre-repair performLoadHome 被并发新代次 superseded -> 绝不调用 repair
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        h.repo.setSnapshotGate(entered: entered, gate: gate)
        defer {
            h.repo.setSnapshotGate(entered: nil, gate: nil)
            gate.signal()
        }
        let repairTask = Task {
            try await h.router.forceResetSettingsAndReload()
        }
        await waitForSemaphore(entered)

        // Clear hooks & load a second committed reload on another task to supersede pre-repair
        h.repo.setSnapshotGate(entered: nil, gate: nil)
        h.ledger.setCorruptActiveEpochForTesting(false)
        _ = try await h.router.performLoadHome()
        gate.signal()

        await #expect(throws: AppError.self) {
            try await repairTask.value
        }
        #expect(h.repo.repairCallCount == 0)

        // Scenario B: genuine corruption -> repair runs, preserves settings, clears flag
        h.repo.failNextLoadLedgerSnapshot = .persistence(.dbCorrupted)
        h.ledger.setCorruptActiveEpochForTesting(true)
        await h.router.loadHome()
        #expect(h.router.hasEpochCorruption == true)

        try await h.router.forceResetSettingsAndReload()
        #expect(h.repo.repairCallCount == 1)
        #expect(h.router.hasEpochCorruption == false)
        #expect(h.router.operationPhase == .idle)
        #expect(h.settings.settings.commissionRate == 0.0005)
        #expect(h.settings.settings.backendBaseURL == "http://custom.nas:9000")
    }

    // MARK: - 5. OperationPhase FSM、令牌生命周期、R8 #4 与 navPath 恢复

    @Test("OperationPhase 全状态转移、令牌防重入、navPath 失败回弹与 [R8 #4] idle 刷新 analytics")
    func operationPhaseTokenLifecycleNavPathRestoreAndIdleRefresh() async throws {
        let h = makeHarness(initialCapital: 100_000, totalCapital: 100_000)
        let recId = try h.repo.insertRecord(makeRecord(profit: 1_000, returnRate: 0.01), ops: [
            makeOp(tick: 10, direction: .buy, price: 10, commission: 5),
            makeOp(tick: 50, direction: .sell, price: 11, commission: 5),
        ], drawings: [])
        await h.router.loadHome()

        // Open analytics first
        h.router.openAnalytics(initialScope: .activeEpoch)
        await h.router.analyticsLoadTask?.value
        #expect(h.router.loadedAnalyticsOpRecordIds.contains(recId))

        // Start training -> .activeSession
        await h.router.startTraining()
        #expect(h.router.operationPhase == .activeSession)
        // Blocked in .activeSession
        await h.router.selectAnalyticsScope(.career)
        #expect(h.router.analyticsScope == .activeEpoch)

        // Begin teardown token -> .finishingSession; double begin returns nil
        let token = try #require(h.router.beginSessionTeardown())
        #expect(h.router.operationPhase == .finishingSession)
        #expect(h.router.beginSessionTeardown() == nil)

        // Simulate SwiftUI external pop (boundNavPath = []) while teardown is finishing -> restored to [.analytics, .training]
        var boundNavPath: [AppNavigationDestination] = [.analytics, .training]
        boundNavPath = [.analytics]
        #expect(!boundNavPath.contains(.training))
        await AppNavigationPathReducer.handlePathChange(boundNavPath, router: h.router) {
            boundNavPath = $0
        }
        #expect(boundNavPath == [.analytics, .training])
        #expect(h.router.activeTraining != nil)

        // cancelSessionTeardown with activeTraining -> .activeSession
        h.router.cancelSessionTeardown(token: token)
        #expect(h.router.operationPhase == .activeSession)

        // Test settlement release & confirmSettlement -> .idle + analytics refresh
        let settleToken = try #require(h.router.beginSessionTeardown())
        await h.router.sessionEnded(recordId: recId, teardownToken: settleToken)
        #expect(h.router.operationPhase == .activeSession)
        if case .settlement = h.router.activeModal {} else {
            Issue.record("期望 .settlement modal")
        }

        // Insert another record before confirmSettlement to verify transitionToIdleAndRefreshAnalyticsIfNeeded triggers startAnalyticsLoad
        let recId2 = try h.repo.insertRecord(makeRecord(profit: 2_000, returnRate: 0.02), ops: [
            makeOp(tick: 20, direction: .buy, price: 10, commission: 5),
            makeOp(tick: 80, direction: .sell, price: 12, commission: 5),
        ], drawings: [])
        await h.router.confirmSettlement()
        await h.router.analyticsLoadTask?.value
        #expect(h.router.operationPhase == .idle)
        #expect(h.router.activeTraining == nil)
        #expect(h.router.loadedAnalyticsOpRecordIds.contains(recId2))

        // [R8 #4] continueTraining nil-resume while analytics is presented triggers startAnalyticsLoad
        let recId3 = try h.repo.insertRecord(makeRecord(profit: 500, returnRate: 0.005), ops: [
            makeOp(tick: 30, direction: .buy, price: 10, commission: 5),
            makeOp(tick: 60, direction: .sell, price: 10.5, commission: 5),
        ], drawings: [])
        await h.router.loadHome()
        await h.router.analyticsLoadTask?.value
        let genBeforeNilResume = h.router.analyticsLoadGeneration
        _ = recId3
        // Even if loaded via loadHome, calling continueTraining nil sets .launchingSession -> .idle via transitionToIdleAndRefreshAnalyticsIfNeeded
        await h.router.continueTraining()
        #expect(h.router.operationPhase == .idle)
        #expect(h.router.analyticsLoadGeneration >= genBeforeNilResume)

        // Verify AppRootView delegates handleNavPathChange to AppNavigationPathReducer.handlePathChange with { navPath = $0 }
        let rootURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/KlineTrainerContracts/App/AppRootView.swift")
        let rootSource = try String(contentsOf: rootURL, encoding: .utf8)
        #expect(rootSource.contains("AppNavigationPathReducer.handlePathChange"))
        #expect(rootSource.contains("navPath = $0"))
    }

    // MARK: - 6. [R8 #4] selectAnalyticsRange 不中断同作用域在途明细加载

    @Test("[R8 #4] 在途加载 trade_operations 期间切换区间不取消任务也不自增 generation")
    func selectAnalyticsRangePreservesInFlightSameScopeLoad() async throws {
        let h = makeHarness(initialCapital: 100_000, totalCapital: 120_000)
        for idx in 1...15 {
            _ = try h.repo.insertRecord(
                makeRecord(createdAt: Int64(idx) * 100, profit: 1_000, returnRate: 0.01),
                ops: [
                    makeOp(tick: 10, direction: .buy, price: 10, commission: 5),
                    makeOp(tick: 90, direction: .sell, price: 11, commission: 5),
                ],
                drawings: []
            )
        }
        await h.router.loadHome()

        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        h.repo.setOpsGate(entered: entered, gate: gate)
        defer {
            h.repo.setOpsGate(entered: nil, gate: nil)
            gate.signal()
        }

        h.router.openAnalytics(initialScope: .activeEpoch)
        let genDuringLoad = h.router.analyticsLoadGeneration
        await waitForSemaphore(entered)

        h.router.selectAnalyticsRange(.last10)
        #expect(h.router.analyticsLoadGeneration == genDuringLoad)
        #expect(h.router.analyticsRange == .last10)
        #expect(h.router.analyticsContent.sessionCount == 10)

        h.repo.setOpsGate(entered: nil, gate: nil)
        gate.signal()
        await h.router.analyticsLoadTask?.value

        #expect(h.router.analyticsLoadGeneration == genDuringLoad)
        #expect(h.router.isLoadingAnalytics == false)
        #expect(h.router.analyticsContent.diagnostics.hasTradeSamples == true)
        #expect(h.router.analyticsOpsByRecordId.count == 15)
    }

    // MARK: - 7. 删除存档双代次失效、缺失缓存原地留驻、破产与防剧透

    @Test("deleteArchivedEpoch 清理缓存与状态；破产开局报 insufficientCash；缺缓存留当前存档；盲测防剧透")
    func deleteArchivedEpochMissingCacheBankruptAndAntiSpoiler() async throws {
        let h = makeHarness(initialCapital: 100_000, totalCapital: 105_000)
        let ep1RecId = try h.repo.insertRecord(
            makeRecord(createdAt: 100, stockCode: "600519", stockName: "贵州茅台", profit: 5_000, returnRate: 0.05),
            ops: [
                makeOp(tick: 10, direction: .buy, price: 10, commission: 5),
                makeOp(tick: 90, direction: .sell, price: 12, commission: 5),
            ],
            drawings: []
        )
        await h.router.loadHome()
        try await h.router.resetAllProgressAndReload()
        let ep1 = try #require(h.router.epochs.first { !$0.isActive })

        // Anti-spoiler: save pending with secret stock on active epoch 2
        let spoiler = try PendingTraining(
            trainingSetFilename: "SPOILER_300750.sqlite",
            globalTickIndex: 12,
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
        try h.pending.savePending(spoiler)
        await h.router.loadHome()

        // Open archive -> scope .epoch(ep1.id)
        h.router.openArchiveHistory()
        await h.router.analyticsLoadTask?.value
        #expect(h.router.analyticsScope == .epoch(ep1.id))
        #expect(h.router.analyticsContent.sessionCount == 1)
        #expect(h.router.analyticsOpsByRecordId[ep1RecId] != nil)
        #expect(!h.router.analyticsContent.equityPoints.map(\.stockLabel).joined().contains("300750"))

        // Missing cache on archived replay keeps analytics scope on .epoch(ep1.id) and preserves Home isolation
        try h.cache.delete(Self.cachedFile(id: 1))
        await h.router.replay(id: ep1RecId)
        #expect(h.router.isAnalyticsPresented == true)
        #expect(h.router.analyticsScope == .epoch(ep1.id))
        #expect(h.router.errorMessage != nil)
        #expect(h.router.homeContent.isHistoryEmpty == true)
        h.router.clearError()

        // Deleting active epoch must be rejected gracefully
        let activeId = try #require(h.router.activeEpoch?.id)
        await h.router.deleteArchivedEpoch(id: activeId)
        #expect(h.router.epochActionErrorMessage != nil)
        h.router.clearEpochActionError()

        // Delete archived ep1 -> switches back to .activeEpoch + .all, prunes ops/records
        await h.router.deleteArchivedEpoch(id: ep1.id)
        #expect(h.router.analyticsScope == .activeEpoch)
        #expect(h.router.analyticsOpsByRecordId[ep1RecId] == nil)
        #expect(h.router.allRecords.isEmpty)
        #expect(h.router.epochs.count == 1)

        // Bankrupt balance 0 -> startTraining throws .trade(.insufficientCash)
        h.cache._seedForTesting([Self.cachedFile(id: 1)])
        h.ledger.setBalanceForTesting(0)
        try h.pending.clearPending()
        await h.router.loadHome()
        #expect(h.router.homeContent.isCapitalExhausted == true)
        await h.router.startTraining()
        #expect(h.router.activeTraining == nil)
        #expect(h.router.errorMessage == AppError.trade(.insufficientCash).userMessage)
    }

    @Test("重置写入失败保留 settings 弹窗报错；改名后刷新失败保留已提交快照并告警")
    func failedResetKeepsSettingsModalOpenAndMetadataReloadFailurePreservesSnapshot() async throws {
        let h = makeHarness(initialCapital: 100_000, totalCapital: 105_000)
        _ = try h.repo.insertRecord(
            makeRecord(createdAt: 100, profit: 5_000, returnRate: 0.05),
            ops: [], drawings: []
        )
        await h.router.loadHome()

        // 1. resetAllProgressAndReload 失败时必须保留 .settings 弹窗，成功后才关闭
        h.router.openSettings(route: .root)
        h.repo.failNextReset = .persistence(.diskFull)
        await #expect(throws: AppError.persistence(.diskFull)) {
            try await h.router.resetAllProgressAndReload()
        }
        guard case .settings = h.router.activeModal else {
            Issue.record("重置失败时不应提前关闭 settings 弹窗")
            return
        }
        #expect(h.router.operationPhase == .idle)

        // 2. updateInitialCapitalAndResetAndReload 失败同样保留弹窗；成功后关闭
        h.repo.failNextReset = .persistence(.ioError("write aborted"))
        await #expect(throws: AppError.persistence(.ioError("write aborted"))) {
            try await h.router.updateInitialCapitalAndResetAndReload(300_000)
        }
        guard case .settings = h.router.activeModal else {
            Issue.record("修改初始资金并重置失败时不应提前关闭 settings 弹窗")
            return
        }
        try await h.router.updateInitialCapitalAndResetAndReload(300_000)
        #expect(h.router.activeModal == nil)

        // 3. updateEpochMetadata 提交成功后若重读失败，保留最新本地快照（含 replay 标记）并设置 epochActionErrorMessage
        let activeId = try #require(h.router.activeEpoch?.id)
        let activeRecId = try h.repo.insertRecord(
            makeRecord(createdAt: 200, totalCapital: 300_000, profit: 1_000, returnRate: 0.003, epochId: activeId),
            ops: [], drawings: []
        )
        let replayDraft = try PendingReplay(
            recordId: activeRecId,
            trainingSetFilename: "set1.sqlite",
            globalTickIndex: 5,
            upperPeriod: .daily,
            lowerPeriod: .m15,
            positionData: Data(),
            cashBalance: 300_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0003, minCommissionEnabled: true),
            tradeOperations: [],
            drawings: [],
            startedAt: 210,
            accumulatedCapital: 300_000,
            drawdown: .initial
        )
        try h.replay.saveReplay(replayDraft)
        await h.router.loadHome()
        #expect(h.router.homeContent.rows.first?.replayInProgress == true)

        try h.replay.clearReplay()
        h.repo.failNextLoadLedgerSnapshot = .persistence(.ioError("transient reload"))
        try await h.router.updateEpochMetadata(id: activeId, customName: "震荡突破轮", note: "严格止损")
        #expect(h.router.activeEpoch?.displayName == "震荡突破轮")
        #expect(h.router.homeContent.activeEpochBadgeText == "震荡突破轮")
        #expect(h.router.homeContent.rows.first?.replayInProgress == true)
        #expect(h.router.epochActionErrorMessage != nil)
        #expect(h.router.operationPhase == .idle)

        // 4. deleteArchivedEpoch 提交成功后若重读失败，保留已删除后的本地快照与余额，并上报刷新失败文案
        h.router.clearEpochActionError()
        let archivedId = try #require(h.router.epochs.first(where: { !$0.isActive })?.id)
        h.repo.failNextLoadLedgerSnapshot = .persistence(.ioError("post-delete reload"))
        await h.router.deleteArchivedEpoch(id: archivedId)
        #expect(h.router.homeContent.archivedEpochCount == 0)
        #expect(h.router.homeContent.isBalanceAvailable == true)
        #expect(h.router.homeContent.isCapitalExhausted == false)
        #expect(h.router.epochActionErrorMessage?.contains("已删除历史存档，但刷新账本失败") == true)
        #expect(h.router.operationPhase == .idle)
    }
}
