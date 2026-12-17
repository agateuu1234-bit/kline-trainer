import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("SettingsPositionPresetsView", .serialized)
struct SettingsPositionPresetsViewTests {

    private static let configA = TradePositionPresetsConfig(presets: [
        .ratio(0.25), .amount(50_000), .shares(500)
    ])
    private static let configB = TradePositionPresetsConfig(presets: [
        .ratio(0.1), .amount(20_000), .shares(1_000), .ratio(1.0)
    ])
    private static let configC = TradePositionPresetsConfig(presets: [
        .ratio(0.3), .shares(800)
    ])

    @Test("路由包含 positionPresets 且按 SettingsStore 实例隔离共享控制器")
    @MainActor
    func routeDistinctAndControllerScopedPerStore() {
        let routes: Set<SettingsRoute> = [
            .root, .cache, .server, .capital, .commission,
            .drawingDefaults, .chartIndicators, .chartStyle, .periodPane, .positionPresets
        ]
        #expect(routes.count == 10)

        let store1 = SettingsStore(settingsDAO: InMemorySettingsDAO())
        let store2 = SettingsStore(settingsDAO: InMemorySettingsDAO())
        #expect(PositionPresetsEditorController.shared(for: store1) === PositionPresetsEditorController.shared(for: store1))
        #expect(PositionPresetsEditorController.shared(for: store1) !== PositionPresetsEditorController.shared(for: store2))
    }

    @Test("挂起保存期间离开并重进：单飞防重入并在放行排空后写次数严格为 1")
    @MainActor
    func suspendedSaveSurvivesReopenWithoutQueuedDuplicateWrite() async throws {
        var initial = AppSettings.default
        initial.positionPresetsConfig = Self.configA
        let dao = LockedGatedPositionPresetsDAO(initial: initial)
        let store = SettingsStore(settingsDAO: dao)

        let firstPage = PositionPresetsEditorController.shared(for: store)
        firstPage.onAppear()
        #expect(firstPage.draft == Self.configA)

        dao.armGate(failNextSave: false)
        firstPage.replaceDraft(Self.configB)
        #expect(firstPage.submit() == true)
        await dao.waitUntilEnteredGate()

        #expect(firstPage.isSubmitting == true)
        #expect(firstPage.isInteractionDisabled == true)

        // 模拟保存未完成时离开并重新进入设置页
        let reopenedPage = PositionPresetsEditorController.shared(for: store)
        #expect(reopenedPage === firstPage)
        reopenedPage.onAppear()
        #expect(reopenedPage.draft == Self.configB)
        #expect(reopenedPage.isSubmitting == true)
        #expect(reopenedPage.isInteractionDisabled == true)

        // 重进后再次修改、提交或恢复默认必须被单飞锁定忽略，不得排队产生第二次写库
        reopenedPage.replaceDraft(Self.configC)
        #expect(reopenedPage.draft == Self.configB)
        #expect(reopenedPage.submit() == false)
        #expect(reopenedPage.resetToDefault() == false)

        dao.releaseGate()
        await reopenedPage.waitUntilIdle()

        #expect(reopenedPage.isSubmitting == false)
        #expect(reopenedPage.isInteractionDisabled == false)
        #expect(reopenedPage.inFlightTarget == nil)
        #expect(reopenedPage.draft == Self.configB)
        #expect(store.settings.positionPresetsConfig == Self.configB)
        #expect(try dao.loadSettings().positionPresetsConfig == Self.configB)
        #expect(dao.saveCallCount == 1)
        #expect(dao.savedHistory.count == 1)
    }

    @Test("挂起保存期间并发修改无关字段：放行排空后保留无关设置且无重复预设写库")
    @MainActor
    func suspendedSavePreservesConcurrentUnrelatedUpdates() async throws {
        var initial = AppSettings.default
        initial.commissionRate = 0.0001
        initial.positionPresetsConfig = Self.configA
        let dao = LockedGatedPositionPresetsDAO(initial: initial)
        let store = SettingsStore(settingsDAO: dao)

        let firstPage = PositionPresetsEditorController.shared(for: store)
        firstPage.onAppear()

        dao.armGate(failNextSave: false)
        firstPage.replaceDraft(Self.configB)
        #expect(firstPage.submit() == true)
        await dao.waitUntilEnteredGate()

        let reopenedPage = PositionPresetsEditorController.shared(for: store)
        reopenedPage.onAppear()
        #expect(reopenedPage.draft == Self.configB)
        #expect(reopenedPage.submit() == false)

        let releaseTask = Task { @MainActor in
            #expect(reopenedPage.isSubmitting == true)
            #expect(dao.saveCallCount == 1)
            dao.releaseGate()
        }
        try await store.update { $0.commissionRate = 0.0005 }
        await releaseTask.value
        await reopenedPage.waitUntilIdle()

        #expect(reopenedPage.draft == Self.configB)
        #expect(store.settings.positionPresetsConfig == Self.configB)
        #expect(store.settings.commissionRate == 0.0005)
        let persisted = try dao.loadSettings()
        #expect(persisted.positionPresetsConfig == Self.configB)
        #expect(persisted.commissionRate == 0.0005)
        #expect(dao.saveCallCount == 2)
        #expect(dao.savedHistory.map(\.positionPresetsConfig) == [Self.configB, Self.configB])
        #expect(dao.savedHistory.map(\.commissionRate) == [0.0001, 0.0005])
    }

    @Test("重进页期间延迟写失败回滚至持久化态、再次重进不保留失败草稿且重试成功")
    @MainActor
    func delayedFailureOnReopenRollsBackAndAllowsRetry() async throws {
        var initial = AppSettings.default
        initial.positionPresetsConfig = Self.configA
        let dao = LockedGatedPositionPresetsDAO(initial: initial)
        let store = SettingsStore(settingsDAO: dao)

        let firstPage = PositionPresetsEditorController.shared(for: store)
        firstPage.onAppear()

        dao.armGate(failNextSave: true)
        firstPage.replaceDraft(Self.configB)
        #expect(firstPage.submit() == true)
        await dao.waitUntilEnteredGate()

        let reopenedPage = PositionPresetsEditorController.shared(for: store)
        reopenedPage.onAppear()
        #expect(reopenedPage.draft == Self.configB)

        dao.releaseGate()
        await reopenedPage.waitUntilIdle()

        #expect(reopenedPage.isSubmitting == false)
        #expect(reopenedPage.inFlightTarget == nil)
        #expect(reopenedPage.draft == Self.configA)
        #expect(reopenedPage.errorMessage != nil)
        #expect(reopenedPage.failureSequence == 1)
        #expect(store.settings.positionPresetsConfig == Self.configA)
        #expect(try dao.loadSettings().positionPresetsConfig == Self.configA)

        // 离开并再次打开仍为持久化值 A，绝不保留失败草稿 B
        let reopenedAfterFailure = PositionPresetsEditorController.shared(for: store)
        reopenedAfterFailure.onAppear()
        #expect(reopenedAfterFailure.draft == Self.configA)
        #expect(reopenedAfterFailure.consumePendingFailure() != nil)

        reopenedAfterFailure.clearError()
        reopenedAfterFailure.replaceDraft(Self.configC)
        #expect(reopenedAfterFailure.submit() == true)
        await reopenedAfterFailure.waitUntilIdle()

        #expect(reopenedAfterFailure.draft == Self.configC)
        #expect(reopenedAfterFailure.errorMessage == nil)
        #expect(store.settings.positionPresetsConfig == Self.configC)
        #expect(try dao.loadSettings().positionPresetsConfig == Self.configC)
        #expect(dao.saveCallCount == 2)
    }

    @Test("离开页面后后台写失败再重进：同步恢复至持久化态并暴露待消费失败提示")
    @MainActor
    func delayedFailureWhileAwaySurfacesOnReopen() async throws {
        var initial = AppSettings.default
        initial.positionPresetsConfig = Self.configA
        let dao = LockedGatedPositionPresetsDAO(initial: initial)
        let store = SettingsStore(settingsDAO: dao)

        let firstPage = PositionPresetsEditorController.shared(for: store)
        firstPage.onAppear()

        dao.armGate(failNextSave: true)
        firstPage.replaceDraft(Self.configB)
        #expect(firstPage.submit() == true)
        await dao.waitUntilEnteredGate()

        // 在离开页面期间后台失败
        dao.releaseGate()
        await firstPage.waitUntilIdle()

        let reopenedPage = PositionPresetsEditorController.shared(for: store)
        reopenedPage.onAppear()
        #expect(reopenedPage.isSubmitting == false)
        #expect(reopenedPage.draft == Self.configA)
        #expect(reopenedPage.errorMessage != nil)
        #expect(reopenedPage.consumePendingFailure() != nil)
        #expect(reopenedPage.consumePendingFailure() == nil)
        #expect(dao.saveCallCount == 1)
    }

    @Test("未提交修改离开后重进丢弃本地草稿，且重复档位阻断提交")
    @MainActor
    func uncommittedDraftDiscardedOnReopenAndDuplicateBlocked() async throws {
        var initial = AppSettings.default
        initial.positionPresetsConfig = Self.configA
        let dao = LockedGatedPositionPresetsDAO(initial: initial)
        let store = SettingsStore(settingsDAO: dao)

        let firstPage = PositionPresetsEditorController.shared(for: store)
        firstPage.onAppear()
        firstPage.replaceDraft(Self.configB)
        #expect(firstPage.draft == Self.configB)

        // 未保存退出再重进：必须从 store 重新初始化，不保留已取消草稿
        let reopenedPage = PositionPresetsEditorController.shared(for: store)
        reopenedPage.onAppear()
        #expect(reopenedPage.isSubmitting == false)
        #expect(reopenedPage.draft == Self.configA)
        #expect(dao.saveCallCount == 0)

        reopenedPage.replaceDraft(TradePositionPresetsConfig(presets: [.ratio(0.25), .ratio(0.25)]))
        #expect(reopenedPage.submit() == false)
        #expect(reopenedPage.errorMessage == SettingsPanelContent.duplicatePositionPresetsErrorMessage)
        #expect(reopenedPage.isSubmitting == false)
        #expect(dao.saveCallCount == 0)
    }

    @Test("loadError 非 nil 时阻断编辑、保存与恢复默认，dao.saveSettings 调用计数严格为 0")
    @MainActor
    func loadErrorBlocksAllWritesAndEdits() async throws {
        let dao = LockedGatedPositionPresetsDAO(
            initial: .default,
            loadError: .persistence(.ioError("disk_locked"))
        )
        let store = SettingsStore(settingsDAO: dao)
        #expect(store.loadError != nil)

        let controller = PositionPresetsEditorController.shared(for: store)
        controller.onAppear()
        #expect(controller.isInteractionDisabled == true)

        let originalDraft = controller.draft
        controller.replaceDraft(Self.configB)
        #expect(controller.draft == originalDraft)

        #expect(controller.submit() == false)
        #expect(controller.errorMessage != nil)
        #expect(controller.failureSequence == 1)
        #expect(controller.resetToDefault() == false)
        #expect(dao.saveCallCount == 0)
    }

    @Test("空闲健康态恢复默认 5 档并持久化")
    @MainActor
    func resetToDefaultPersistsDefaultConfig() async throws {
        var initial = AppSettings.default
        initial.positionPresetsConfig = Self.configA
        let dao = LockedGatedPositionPresetsDAO(initial: initial)
        let store = SettingsStore(settingsDAO: dao)

        let controller = PositionPresetsEditorController.shared(for: store)
        controller.onAppear()
        #expect(controller.resetToDefault() == true)
        await controller.waitUntilIdle()

        #expect(controller.draft == .default)
        #expect(store.settings.positionPresetsConfig == .default)
        #expect(try dao.loadSettings().positionPresetsConfig == .default)
        #expect(dao.saveCallCount == 1)
    }

    @Test("本地快速输入、重复草稿与挂起期间阻断不推进 syncSequence，仅外部同步/保存/显式重置推动")
    @MainActor
    func syncSequenceIgnoresTransientLocalEditsAndTracksAuthoritativeTransitions() async throws {
        var initial = AppSettings.default
        initial.positionPresetsConfig = Self.configA
        let dao = LockedGatedPositionPresetsDAO(initial: initial)
        let store = SettingsStore(settingsDAO: dao)

        let controller = PositionPresetsEditorController.shared(for: store)
        controller.onAppear()
        let baseSync = controller.syncSequence

        // 连续本地输入及重复草稿：不得推进 syncSequence 覆盖编辑行
        controller.replaceDraft(Self.configB)
        #expect(controller.syncSequence == baseSync)
        controller.replaceDraft(TradePositionPresetsConfig(presets: [.ratio(0.2), .ratio(0.2)]))
        #expect(controller.syncSequence == baseSync)
        #expect(controller.submit() == false)
        #expect(controller.syncSequence == baseSync)

        // 挂起提交中：重复重置被阻断，syncSequence 不推进；放行成功后推进一次
        dao.armGate(failNextSave: false)
        controller.replaceDraft(Self.configB)
        #expect(controller.submit() == true)
        await dao.waitUntilEnteredGate()
        #expect(controller.resetToDefault() == false)
        #expect(controller.syncSequence == baseSync)

        dao.releaseGate()
        await controller.waitUntilIdle()
        #expect(controller.syncSequence == baseSync + 1)

        // 外部提交变更同步推进 syncSequence
        try await store.update { $0.positionPresetsConfig = Self.configC }
        controller.syncFromStore(store.settings.positionPresetsConfig)
        #expect(controller.draft == Self.configC)
        #expect(controller.syncSequence == baseSync + 2)

        // 延迟失败回滚推进 syncSequence
        dao.armGate(failNextSave: true)
        controller.replaceDraft(Self.configB)
        #expect(controller.submit() == true)
        await dao.waitUntilEnteredGate()
        dao.releaseGate()
        await controller.waitUntilIdle()
        #expect(controller.draft == Self.configC)
        #expect(controller.syncSequence == baseSync + 3)
    }

    @Test("已为默认配置时显式恢复默认仍推进 syncSequence 并落盘持久化")
    @MainActor
    func explicitResetWhenAlreadyDefaultPersistsAndAdvancesSyncSequence() async throws {
        let dao = LockedGatedPositionPresetsDAO(initial: .default)
        let store = SettingsStore(settingsDAO: dao)

        let controller = PositionPresetsEditorController.shared(for: store)
        controller.onAppear()
        let syncBeforeReset = controller.syncSequence

        #expect(controller.resetToDefault() == true)
        #expect(controller.syncSequence == syncBeforeReset + 1)
        await controller.waitUntilIdle()

        #expect(controller.draft == .default)
        #expect(controller.syncSequence == syncBeforeReset + 2)
        #expect(dao.saveCallCount == 1)
    }
}

private final class LockedGatedPositionPresetsDAO: SettingsDAO, @unchecked Sendable {
    private struct SaveControl {
        let gate: DispatchSemaphore?
        let entered: DispatchSemaphore?
        let fail: Bool
    }

    private let lock = NSLock()
    private let loadError: AppError?
    private var stored: AppSettings
    private var armedGate: DispatchSemaphore?
    private var activeGate: DispatchSemaphore?
    private var armedEntered: DispatchSemaphore?
    private var activeEntered: DispatchSemaphore?
    private var failGatedSave = false
    private var _saveCallCount = 0
    private var _savedHistory: [AppSettings] = []

    init(initial: AppSettings = .default, loadError: AppError? = nil) {
        self.stored = initial
        self.loadError = loadError
    }

    var saveCallCount: Int {
        lock.withLock { _saveCallCount }
    }

    var savedHistory: [AppSettings] {
        lock.withLock { _savedHistory }
    }

    func loadSettings() throws -> AppSettings {
        if let loadError { throw loadError }
        return lock.withLock { stored }
    }

    func armGate(failNextSave: Bool) {
        lock.withLock {
            let gate = DispatchSemaphore(value: 0)
            let entered = DispatchSemaphore(value: 0)
            armedGate = gate
            activeGate = gate
            armedEntered = entered
            activeEntered = entered
            failGatedSave = failNextSave
        }
    }

    func waitUntilEnteredGate() async {
        let entered = lock.withLock { activeEntered }
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                entered?.wait()
                continuation.resume()
            }
        }
    }

    func releaseGate() {
        let gate: DispatchSemaphore? = lock.withLock {
            let current = activeGate
            activeGate = nil
            activeEntered = nil
            return current
        }
        gate?.signal()
    }

    func saveSettings(_ settings: AppSettings) throws {
        let control: SaveControl = lock.withLock {
            _saveCallCount += 1
            let state = SaveControl(
                gate: armedGate,
                entered: armedEntered,
                fail: failGatedSave
            )
            armedGate = nil
            armedEntered = nil
            failGatedSave = false
            return state
        }
        if let gate = control.gate {
            control.entered?.signal()
            gate.wait()
            if control.fail {
                throw AppError.persistence(.dbCorrupted)
            }
        }
        lock.withLock {
            stored = settings
            _savedHistory.append(settings)
        }
    }

    func resetCapital() throws {}

    func repairAllToDefaults() throws {
        lock.withLock { stored = .default }
    }
}
