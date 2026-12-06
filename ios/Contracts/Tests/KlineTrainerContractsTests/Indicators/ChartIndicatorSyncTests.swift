import Foundation
import Testing
@testable import KlineTrainerContracts

private final class FailingSettingsDAO: SettingsDAO, @unchecked Sendable {
    var saveCallCount = 0
    func loadSettings() throws -> AppSettings {
        throw AppError.persistence(.ioError("simulated_load_failure"))
    }
    func saveSettings(_ settings: AppSettings) throws {
        saveCallCount += 1
    }
    func repairAllToDefaults() throws {}
    func resetCapital() throws {}
}

private final class ControlledSaveSettingsDAO: SettingsDAO, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AppSettings
    private var savedCount = 0
    private var enteredFirstBlockedSave = false
    private var shouldFailOnSave: Bool
    private var remainingSaveFailures: Int
    private var blockSaveOnce: Bool
    private let allowSaveProceed = DispatchSemaphore(value: 0)

    init(
        initial: AppSettings = AppSettings(
            commissionRate: 0.0003,
            minCommissionEnabled: true,
            totalCapital: 100_000,
            displayMode: .dark,
            initialCapital: 100_000
        ),
        shouldFailOnSave: Bool = false,
        remainingSaveFailures: Int = 0,
        blockSaveOnce: Bool = false
    ) {
        self.stored = initial
        self.shouldFailOnSave = shouldFailOnSave
        self.remainingSaveFailures = remainingSaveFailures
        self.blockSaveOnce = blockSaveOnce
    }

    var saveCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return savedCount
    }

    private var hasEnteredFirstBlockedSave: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enteredFirstBlockedSave
    }

    func waitUntilFirstSaveEntered() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if hasEnteredFirstBlockedSave {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return hasEnteredFirstBlockedSave
    }

    func releaseBlockedSave() {
        allowSaveProceed.signal()
    }

    func loadSettings() throws -> AppSettings {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func saveSettings(_ settings: AppSettings) throws {
        lock.lock()
        let shouldBlock = blockSaveOnce
        if shouldBlock {
            blockSaveOnce = false
            enteredFirstBlockedSave = true
        }
        let fail: Bool
        if shouldFailOnSave {
            fail = true
        } else if remainingSaveFailures > 0 {
            remainingSaveFailures -= 1
            fail = true
        } else {
            fail = false
        }
        lock.unlock()

        if shouldBlock {
            _ = allowSaveProceed.wait(timeout: .now() + .seconds(30))
        }

        lock.lock()
        defer { lock.unlock() }
        savedCount += 1
        if fail {
            throw AppError.persistence(.ioError("simulated_save_failure"))
        }
        stored = settings
    }

    func repairAllToDefaults() throws {}
    func resetCapital() throws {}
}

@MainActor
@Suite("ChartIndicatorSync 双向同步与容错持久化", .serialized)
struct ChartIndicatorSyncTests {

    private func makeEngine() -> TrainingEngine {
        TrainingEngine.preview()
    }

    @Test("apply 同步归一化并立即写入 engine 与 SettingsStore")
    func applyNormalizesAndPersists() async throws {
        let dao = InMemorySettingsDAO()
        let store = SettingsStore(settingsDAO: dao)
        let engine = makeEngine()

        var raw = ChartIndicatorConfig.default
        raw.main.nakedMode = true
        raw.main.maLines[0].period = 999          // 应归一化裁剪到 500
        raw.subChart1 = .macd
        raw.subChartParams.macd = MACDParams(fast: 20, slow: 10, signal: 9) // slow 应归一化为 21
        raw.subChart2 = .none

        let errMsg = await ChartIndicatorSync.apply(raw, settingsStore: store, engine: engine)
        #expect(errMsg == nil)

        let expected = raw.normalized()
        #expect(engine.chartIndicatorConfig == expected)
        #expect(store.settings.chartIndicatorConfig == expected)
        let loaded = try dao.loadSettings()
        #expect(loaded.chartIndicatorConfig == expected)
    }

    @Test("engine 为 nil 时仅持久化 SettingsStore 不崩溃")
    func applyWithoutEnginePersistsSettingsStore() async {
        let dao = InMemorySettingsDAO()
        let store = SettingsStore(settingsDAO: dao)

        var config = ChartIndicatorConfig.default
        config.subChart1 = .rsi
        config.subChart2 = .kdj

        let errMsg = await ChartIndicatorSync.apply(config, settingsStore: store, engine: nil)
        #expect(errMsg == nil)
        #expect(store.settings.chartIndicatorConfig == config)
    }

    @Test("loadError != nil 时仍实时生效于内存 engine、不写坏库且返回可读提示")
    func applyWhenLoadErrorUpdatesEngineInMemoryAndWarns() async {
        let dao = FailingSettingsDAO()
        let store = SettingsStore(settingsDAO: dao)
        let engine = makeEngine()
        #expect(store.loadError != nil)

        var config = ChartIndicatorConfig.default
        config.subChart1 = .atr
        config.subChart2 = .none

        let errMsg = await ChartIndicatorSync.apply(config, settingsStore: store, engine: engine)
        #expect(errMsg != nil)
        #expect(!(errMsg?.isEmpty ?? true))
        #expect(engine.chartIndicatorConfig == config)
        #expect(dao.saveCallCount == 0)
    }

    @Test("resetToDefault 将 engine 与 SettingsStore 同时恢复默认配置")
    func resetToDefaultRestoresDefaultConfig() async {
        let dao = InMemorySettingsDAO()
        let store = SettingsStore(settingsDAO: dao)
        let engine = makeEngine()

        var modified = ChartIndicatorConfig.default
        modified.main.nakedMode = true
        modified.subChart1 = .wr
        modified.subChart2 = .obv
        _ = await ChartIndicatorSync.apply(modified, settingsStore: store, engine: engine)
        #expect(engine.chartIndicatorConfig == modified)

        let errMsg = await ChartIndicatorSync.resetToDefault(settingsStore: store, engine: engine)
        #expect(errMsg == nil)
        #expect(engine.chartIndicatorConfig == .default)
        #expect(store.settings.chartIndicatorConfig == .default)
    }

    @Test("管理页退出在途保存未落盘时，概览页立即接续修改保留双端改动不丢写")
    func backwardHandoffPreservesBothManagementAndOverviewEdits() async throws {
        let dao = ControlledSaveSettingsDAO(blockSaveOnce: true)
        let store = SettingsStore(settingsDAO: dao)
        let saveState = ChartIndicatorSync.state(for: store)

        var mgmtConfig = ChartIndicatorConfig.default
        mgmtConfig.subChart1 = .rsi

        let mgmtTask = saveState.enqueue(mgmtConfig, settingsStore: store, engine: nil)
        #expect(saveState.hasPendingSave)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == mgmtConfig)

        let entered = await dao.waitUntilFirstSaveEntered()
        #expect(entered)

        var overviewConfig = ChartIndicatorSync.effectiveConfig(settingsStore: store)
        overviewConfig.subChart2 = .kdj
        let overviewTask = saveState.enqueue(overviewConfig, settingsStore: store, engine: nil)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == overviewConfig)

        dao.releaseBlockedSave()
        let mgmtResult = await mgmtTask.value
        let overviewResult = await overviewTask.value

        #expect(!mgmtResult.isLatest)
        #expect(overviewResult.isLatest)
        #expect(overviewResult.errorMessage == nil)
        #expect(!saveState.hasPendingSave)
        #expect(store.settings.chartIndicatorConfig == overviewConfig)
        #expect(try dao.loadSettings().chartIndicatorConfig == overviewConfig)
    }

    @Test("概览页排队在途保存期间进入管理页继续编辑，跳过陈旧快照保留最终组合")
    func forwardHandoffSkipsSupersededSnapshotAndPersistsCombinedEdit() async throws {
        let dao = ControlledSaveSettingsDAO(blockSaveOnce: true)
        let store = SettingsStore(settingsDAO: dao)
        let saveState = ChartIndicatorSync.state(for: store)

        var configA = ChartIndicatorConfig.default
        configA.subChart1 = .macd
        var configB = ChartIndicatorConfig.default
        configB.subChart1 = .atr

        let taskA = saveState.enqueue(configA, settingsStore: store, engine: nil)
        let taskB = saveState.enqueue(configB, settingsStore: store, engine: nil)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == configB)

        let entered = await dao.waitUntilFirstSaveEntered()
        #expect(entered)

        var configBPlusC = ChartIndicatorSync.effectiveConfig(settingsStore: store)
        configBPlusC.subChart2 = .obv
        let taskC = saveState.enqueue(configBPlusC, settingsStore: store, engine: nil)

        dao.releaseBlockedSave()
        let resultA = await taskA.value
        let resultB = await taskB.value
        let resultC = await taskC.value

        #expect(!resultA.isLatest)
        #expect(!resultB.isLatest)
        #expect(resultC.isLatest)
        #expect(resultC.errorMessage == nil)
        #expect(!saveState.hasPendingSave)
        #expect(dao.saveCount == 2)
        #expect(store.settings.chartIndicatorConfig == configBPlusC)
        #expect(try dao.loadSettings().chartIndicatorConfig == configBPlusC)
    }

    @Test("子页退出后在途保存失败时清除挂起态、回滚 effectiveConfig 并通知观察者")
    func failureRollbackNotifiesObserverAndRevertsEffectiveConfig() async {
        let dao = ControlledSaveSettingsDAO(shouldFailOnSave: true)
        let store = SettingsStore(settingsDAO: dao)
        let saveState = ChartIndicatorSync.state(for: store)
        let initialToken = saveState.lastFailureToken

        var modified = ChartIndicatorConfig.default
        modified.subChart1 = .cci

        let task = saveState.enqueue(modified, settingsStore: store, engine: nil)
        #expect(saveState.hasPendingSave)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == modified)

        let result = await task.value
        #expect(result.isLatest)
        #expect(!(result.errorMessage ?? "").isEmpty)
        #expect(!saveState.hasPendingSave)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == .default)
        #expect(saveState.lastFailureToken == initialToken &+ 1)
        #expect(saveState.lastFailureGeneration == result.generation)
        #expect(saveState.isCurrentGeneration(saveState.lastFailureGeneration))
        #expect(!(saveState.lastFailureMessage ?? "").isEmpty)
        let consumed = saveState.consumePendingFailureIfCurrent()
        #expect(!(consumed ?? "").isEmpty)
        #expect(saveState.consumePendingFailureIfCurrent() == nil)
    }

    @Test("在途保存阻断后失败仍记录待消费错误并仅由 consumePendingFailureIfCurrent 消费一次")
    func inFlightBlockedSaveFailureConsumesOnceAtomically() async {
        let dao = ControlledSaveSettingsDAO(shouldFailOnSave: true, blockSaveOnce: true)
        let store = SettingsStore(settingsDAO: dao)
        let saveState = ChartIndicatorSync.state(for: store)
        let initialToken = saveState.lastFailureToken

        var modified = ChartIndicatorConfig.default
        modified.subChart1 = .wr

        let task = saveState.enqueue(modified, settingsStore: store, engine: nil)
        let entered = await dao.waitUntilFirstSaveEntered()
        #expect(entered)
        #expect(saveState.consumePendingFailureIfCurrent() == nil)
        dao.releaseBlockedSave()

        let result = await task.value
        #expect(result.isLatest)
        #expect(!(result.errorMessage ?? "").isEmpty)
        #expect(!saveState.hasPendingSave)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == .default)
        #expect(saveState.lastFailureToken == initialToken &+ 1)
        #expect(saveState.lastFailureGeneration == result.generation)
        #expect(saveState.isCurrentGeneration(saveState.lastFailureGeneration))
        #expect(!(saveState.lastFailureMessage ?? "").isEmpty)
        let firstConsumed = saveState.consumePendingFailureIfCurrent()
        #expect(!(firstConsumed ?? "").isEmpty)
        #expect(saveState.consumePendingFailureIfCurrent() == nil)
    }

    @Test("首次保存失败后接续退出冲刷较新草稿，同步更新 effectiveConfig 并成功落盘")
    func failedSaveFollowedByFlushedNewerDraftPersistsNewerDraft() async throws {
        let dao = ControlledSaveSettingsDAO(remainingSaveFailures: 1, blockSaveOnce: true)
        let store = SettingsStore(settingsDAO: dao)
        let saveState = ChartIndicatorSync.state(for: store)

        var editA = ChartIndicatorConfig.default
        editA.subChart1 = .rsi
        let taskA = saveState.enqueue(editA, settingsStore: store, engine: nil)
        let entered = await dao.waitUntilFirstSaveEntered()
        #expect(entered)
        dao.releaseBlockedSave()

        let resultA = await taskA.value
        #expect(resultA.isLatest)
        #expect(resultA.errorMessage != nil)
        #expect(store.settings.chartIndicatorConfig == .default)

        var editB = ChartIndicatorConfig.default
        editB.subChart1 = .kdj
        editB.subChart2 = .obv
        let taskB = saveState.enqueue(editB, settingsStore: store, engine: nil)
        #expect(!saveState.isCurrentGeneration(resultA.generation))
        #expect(saveState.consumePendingFailureIfCurrent() == nil)
        #expect(saveState.hasPendingSave)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == editB)

        let resultB = await taskB.value
        #expect(resultB.isLatest)
        #expect(saveState.isCurrentGeneration(resultB.generation))
        #expect(resultB.errorMessage == nil)
        #expect(!saveState.hasPendingSave)
        #expect(store.settings.chartIndicatorConfig == editB)
        #expect(try dao.loadSettings().chartIndicatorConfig == editB)
    }

    @Test("管理页防抖阶段 stageDraft 立即顶替在途失败保存 A：屏蔽 A 过期报错且保留较新草稿 B")
    func stageDraftSupersedesInFlightFailingSaveAndKeepsNewerDraft() async throws {
        let dao = ControlledSaveSettingsDAO(remainingSaveFailures: 1, blockSaveOnce: true)
        let store = SettingsStore(settingsDAO: dao)
        let saveState = ChartIndicatorSync.state(for: store)
        let initialToken = saveState.lastFailureToken

        var editA = ChartIndicatorConfig.default
        editA.subChart1 = .rsi
        let taskA = saveState.enqueue(editA, settingsStore: store, engine: nil)
        let entered = await dao.waitUntilFirstSaveEntered()
        #expect(entered)

        var editB = ChartIndicatorConfig.default
        editB.subChart1 = .kdj
        editB.subChart2 = .obv
        let stagedGen = saveState.stageDraft(editB, engine: nil)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == editB)
        #expect(saveState.isCurrentGeneration(stagedGen))

        dao.releaseBlockedSave()
        let resultA = await taskA.value
        #expect(!resultA.isLatest)
        #expect(resultA.errorMessage == nil)
        #expect(saveState.lastFailureToken == initialToken)
        #expect(saveState.consumePendingFailureIfCurrent() == nil)
        #expect(saveState.hasPendingSave)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == editB)
        #expect(saveState.isCurrentGeneration(stagedGen))

        let taskB = saveState.enqueue(editB, settingsStore: store, engine: nil)
        let resultB = await taskB.value
        #expect(resultB.isLatest)
        #expect(resultB.errorMessage == nil)
        #expect(!saveState.hasPendingSave)
        #expect(store.settings.chartIndicatorConfig == editB)
        #expect(try dao.loadSettings().chartIndicatorConfig == editB)
    }

    @Test("重叠 pop 时管理页阶段态 B 被概览页后续修改 C 顶替：管理页迟到 flushStagedDraftIfCurrent 不得覆写 C")
    func stageDraftOverlappingPopDoesNotClobberNewerOverviewEdit() async throws {
        let dao = ControlledSaveSettingsDAO()
        let store = SettingsStore(settingsDAO: dao)
        let saveState = ChartIndicatorSync.state(for: store)

        var editB = ChartIndicatorConfig.default
        editB.subChart1 = .cci
        let stagedGen = saveState.stageDraft(editB, engine: nil)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == editB)

        // 模拟 Overview 先于 Management.onDisappear 挂载并基于 pendingDraft(B) 叠加修改 C。
        var overviewConfig = ChartIndicatorSync.effectiveConfig(settingsStore: store)
        #expect(overviewConfig == editB)
        overviewConfig.subChart2 = .wr
        let taskC = saveState.enqueue(overviewConfig, settingsStore: store, engine: nil)

        // 模拟随后触发的 Management.onDisappear 补刷：调用真实 flushStagedDraftIfCurrent，必须被世代拦截返回 nil。
        let lateFlushTask = saveState.flushStagedDraftIfCurrent(
            editB,
            stagedGeneration: stagedGen,
            settingsStore: store,
            engine: nil
        )
        #expect(lateFlushTask == nil)

        let resultC = await taskC.value
        #expect(resultC.isLatest)
        #expect(resultC.errorMessage == nil)
        #expect(dao.saveCount == 1)
        #expect(store.settings.chartIndicatorConfig == overviewConfig)
        #expect(try dao.loadSettings().chartIndicatorConfig == overviewConfig)
    }

    @Test("宿主单一失败观察者消费切页期间完成的在途失败，仅向 ToastState 投递一次提示并回滚")
    func hostFailureObserverConsumesInFlightTransitionFailureOnce() async {
        let dao = ControlledSaveSettingsDAO(shouldFailOnSave: true, blockSaveOnce: true)
        let store = SettingsStore(settingsDAO: dao)
        let saveState = ChartIndicatorSync.state(for: store)
        let initialToken = saveState.lastFailureToken
        var hostToast = ToastState()

        var editA = ChartIndicatorConfig.default
        editA.subChart1 = .obv
        let taskA = saveState.enqueue(editA, settingsStore: store, engine: nil)
        let entered = await dao.waitUntilFirstSaveEntered()
        #expect(entered)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == editA)

        dao.releaseBlockedSave()
        let resultA = await taskA.value
        #expect(resultA.isLatest)
        #expect(!(resultA.errorMessage ?? "").isEmpty)
        #expect(saveState.lastFailureToken == initialToken &+ 1)
        #expect(ChartIndicatorSync.effectiveConfig(settingsStore: store) == .default)

        if let hostConsumed = saveState.consumePendingFailureIfCurrent() {
            _ = hostToast.present(hostConsumed)
        }
        #expect(!(hostToast.message ?? "").isEmpty)
        #expect(saveState.consumePendingFailureIfCurrent() == nil)
    }

    @Test("训练快捷浮层关闭后在途保存失败，重开浮层 .onAppear 仍补报一次未持久化 Toast")
    func reopenedHostConsumesFailureThatCompletedAfterDismiss() async {
        let dao = ControlledSaveSettingsDAO(remainingSaveFailures: 2, blockSaveOnce: true)
        let store = SettingsStore(settingsDAO: dao)
        let engine = makeEngine()
        let saveState = ChartIndicatorSync.state(for: store)
        let initialToken = saveState.lastFailureToken

        var modified = ChartIndicatorConfig.default
        modified.subChart1 = .rsi
        let task = saveState.enqueue(modified, settingsStore: store, engine: engine)
        let entered = await dao.waitUntilFirstSaveEntered()
        #expect(entered)

        // 模拟用户关闭 TrainingIndicatorQuickSheet：旧宿主已卸载，在途保存随后失败并留存未消费失败令牌。
        dao.releaseBlockedSave()
        let result = await task.value
        #expect(result.isLatest)
        #expect(result.errorMessage?.contains("已临时生效（未持久化）") == true)
        #expect(engine.chartIndicatorConfig == modified)
        #expect(saveState.lastFailureToken == initialToken &+ 1)

        // 模拟用户再次打开浮层：新宿主 .onAppear 消费未消费失败令牌并展示 Toast，再次重开不重复弹窗。
        var reopenedToast = ToastState()
        if let message = saveState.consumePendingFailureIfCurrent() {
            _ = reopenedToast.present(message)
        }
        #expect(reopenedToast.message?.contains("已临时生效（未持久化）") == true)
        #expect(saveState.consumePendingFailureIfCurrent() == nil)

        // 若再次出现关闭后失败，紧接着又有更新保存成功，后续重开不得回放被顶替的旧失败。
        var secondModified = ChartIndicatorConfig.default
        secondModified.subChart2 = .kdj
        let failedTask = saveState.enqueue(secondModified, settingsStore: store, engine: engine)
        let failedResult = await failedTask.value
        #expect(failedResult.errorMessage != nil)
        let recoveryTask = saveState.enqueue(.default, settingsStore: store, engine: engine)
        let recoveryResult = await recoveryTask.value
        #expect(recoveryResult.errorMessage == nil)
        #expect(saveState.consumePendingFailureIfCurrent() == nil)
    }
}
