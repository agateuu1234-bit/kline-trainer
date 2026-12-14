import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("SettingsChartStyleView", .serialized)
struct SettingsChartStyleViewTests {

    @Test("预览样例 K 线有效且 HA 切换仅改变视觉序列")
    func previewRenderInputIsolation() {
        let base = SettingsChartStyleContent.previewSampleCandles
        #expect(base.count == 28)
        for c in base {
            #expect(c.open.isFinite && c.high.isFinite && c.low.isFinite && c.close.isFinite)
            #expect(c.high >= max(c.open, c.close))
            #expect(c.low <= min(c.open, c.close))
        }

        let solidInput = SettingsChartStyleContent.previewRenderInput(
            for: .allSolid,
            size: CGSize(width: 320, height: 156)
        )
        #expect(Array(solidInput.candles) == base)

        let haInput = SettingsChartStyleContent.previewRenderInput(
            for: .heikinAshi,
            size: CGSize(width: 320, height: 156)
        )
        #expect(Array(haInput.candles) == HeikinAshiTransform.candles(from: base))
        #expect(Array(haInput.candles) != base)
        #expect(SettingsChartStyleContent.heikinAshiNote.contains("真实 K 线价格"))
    }

    @Test("分组列表覆盖全部 19 种形态且标题无违禁词")
    func groupCoverageAndNeutralCopy() {
        let allGrouped = CandleGlyphGroup.allCases.flatMap { SettingsChartStyleContent.styles(in: $0) }
        #expect(allGrouped.count == 19)
        #expect(Set(allGrouped) == Set(CandleGlyphStyle.allCases))
        #expect(SettingsChartStyleContent.pageTitle == "K 线形态")
        let forbidden = ["摸鱼", "防偷窥", "老板键", "stealth"]
        for style in CandleGlyphStyle.allCases {
            for word in forbidden {
                #expect(!style.displayName.localizedCaseInsensitiveContains(word))
                #expect(!style.shortDescription.localizedCaseInsensitiveContains(word))
            }
        }
    }

    @Test("OptimisticCandleGlyphStyleState：即时选中、并发令牌防旧失败回滚、失败回滚")
    func optimisticStateMachine() {
        var state = OptimisticCandleGlyphStyleState(initialStyle: .allSolid)
        #expect(state.select(.allSolid) == nil)

        let t1 = state.select(.roundedCapsule)
        #expect(t1 != nil)
        #expect(state.selectedStyle == .roundedCapsule)

        // 连点切换到新形态：旧令牌 t1 失败不得回滚覆盖 t2
        let t2 = state.select(.heikinAshi)
        #expect(t2 != nil && t2 != t1)
        #expect(state.selectedStyle == .heikinAshi)

        if let t1 {
            let rolledBack = state.failAndRollbackIfLatest(token: t1, storeStyle: .allSolid)
            #expect(!rolledBack)
        }
        #expect(state.selectedStyle == .heikinAshi)

        // 最新请求尚未完成前，外部 store 同步不得覆盖当前乐观选中态
        state.syncFromStore(.allSolid)
        #expect(state.selectedStyle == .heikinAshi)

        // 最新请求失败时正确回滚至 store 持久态并触发提示标志
        if let t2 {
            let rolledBack = state.failAndRollbackIfLatest(token: t2, storeStyle: .allSolid)
            #expect(rolledBack)
        }
        #expect(state.selectedStyle == .allSolid)

        // 正常完成并响应外部同步
        if let t3 = state.select(.soft3DCylinder) {
            state.completeSuccess(token: t3)
        }
        state.syncFromStore(.ohlcBar)
        #expect(state.selectedStyle == .ohlcBar)
    }

    @Test("SettingsStore 切换形态持久化与 InMemorySettingsDAO.resetCapital 保留设置")
    @MainActor
    func settingsStorePersistenceAndResetCapitalPreservation() async throws {
        let dao = InMemorySettingsDAO()
        let customPane = PeriodPaneConfig(
            enabledOrder: [.weekly, .daily, .m30, .m15, .m5],
            defaultPaneMode: .single,
            defaultDualPair: PeriodPair(upper: .daily, lower: .m30),
            defaultSinglePeriod: .daily
        )
        try dao.saveSettings(AppSettings(
            commissionRate: 0.0002,
            minCommissionEnabled: false,
            totalCapital: 500_000,
            displayMode: .dark,
            initialCapital: 500_000,
            periodPaneConfig: customPane,
            candleGlyphStyle: .stepRibbonBlocks
        ))

        let store = SettingsStore(settingsDAO: dao)
        #expect(store.settings.candleGlyphStyle == .stepRibbonBlocks)

        try await store.update { $0.candleGlyphStyle = .soft3DCylinder }
        #expect(store.settings.candleGlyphStyle == .soft3DCylinder)
        #expect(try dao.loadSettings().candleGlyphStyle == .soft3DCylinder)

        // resetCapital 不得丢失 candleGlyphStyle 与 periodPaneConfig
        _ = try dao.resetCapital()
        let afterReset = try dao.loadSettings()
        #expect(afterReset.candleGlyphStyle == .soft3DCylinder)
        #expect(afterReset.periodPaneConfig == customPane.normalized())

        // 路由枚区分性校验
        let routes: Set<SettingsRoute> = [.root, .chartIndicators, .chartStyle, .periodPane]
        #expect(routes.count == 4)
    }

    @Test("ChartStyleSelectionController 挂起首笔写入下快速连点保证最后点击胜出且失败隔离")
    @MainActor
    func chartStyleSelectionControllerCoalescesRapidTapsUnderSuspendedSave() async throws {
        let dao = LockedGatedSettingsDAO()
        let store = SettingsStore(settingsDAO: dao)
        let controller = ChartStyleSelectionController(settings: store)

        // (a) 首笔 save 在后台阻塞期间，同步连点 roundedCapsule -> heikinAshi；释放后最终落盘必为 heikinAshi
        dao.armGate(failNextSave: false)
        controller.select(.dumbbell)
        await dao.waitUntilEnteredGate()
        controller.select(.roundedCapsule)
        controller.select(.heikinAshi)
        #expect(controller.selectedStyle == .heikinAshi)
        dao.releaseGate()
        await controller.waitUntilIdle()
        #expect(controller.selectedStyle == .heikinAshi)
        #expect(store.settings.candleGlyphStyle == .heikinAshi)
        #expect(try dao.loadSettings().candleGlyphStyle == .heikinAshi)
        #expect(controller.failureSequence == 0)

        // (b) 首笔 save 失败但已被后续点击 soft3DCylinder 取代：不得回滚也不得报错
        dao.armGate(failNextSave: true)
        controller.select(.ohlcBar)
        await dao.waitUntilEnteredGate()
        controller.select(.soft3DCylinder)
        dao.releaseGate()
        await controller.waitUntilIdle()
        #expect(controller.selectedStyle == .soft3DCylinder)
        #expect(try dao.loadSettings().candleGlyphStyle == .soft3DCylinder)
        #expect(controller.failureSequence == 0)

        // (c) 单次末笔写入失败：正确回滚至已保存的 soft3DCylinder 并递增失败计数触发提示
        dao.setNextError(.persistence(.dbCorrupted))
        controller.select(.ellipseBubble)
        await controller.waitUntilIdle()
        #expect(controller.selectedStyle == .soft3DCylinder)
        #expect(controller.failureSequence == 1)
    }

    @Test("挂起保存期间退出重进设置页共享同一 store 协调器，后续点击覆盖旧挂起目标")
    @MainActor
    func chartStyleSelectionControllerSharedPerStoreSurvivesViewReopenUnderSuspendedSave() async throws {
        let dao = LockedGatedSettingsDAO()
        let store = SettingsStore(settingsDAO: dao)
        let firstPage = ChartStyleSelectionController.shared(for: store)

        dao.armGate(failNextSave: false)
        firstPage.select(.dumbbell)
        await dao.waitUntilEnteredGate()
        firstPage.select(.roundedCapsule)

        // 模拟在首个写入尚未完成时离开并重新打开 SettingsChartStyleView(settings: store)
        let reopenedPage = ChartStyleSelectionController.shared(for: store)
        #expect(reopenedPage === firstPage)
        #expect(reopenedPage.selectedStyle == .roundedCapsule)

        reopenedPage.select(.heikinAshi)
        dao.releaseGate()
        await reopenedPage.waitUntilIdle()

        #expect(reopenedPage.selectedStyle == .heikinAshi)
        #expect(store.settings.candleGlyphStyle == .heikinAshi)
        #expect(try dao.loadSettings().candleGlyphStyle == .heikinAshi)
        #expect(reopenedPage.failureSequence == 0)

        let store2 = SettingsStore(settingsDAO: InMemorySettingsDAO())
        #expect(ChartStyleSelectionController.shared(for: store2) !== firstPage)
    }
}

private final class LockedGatedSettingsDAO: SettingsDAO, @unchecked Sendable {
    private struct SaveControl {
        let gate: DispatchSemaphore?
        let entered: DispatchSemaphore?
        let fail: Bool
        let oneShot: AppError?
    }

    private let lock = NSLock()
    private var stored = AppSettings.default
    private var armedGate: DispatchSemaphore?
    private var activeGate: DispatchSemaphore?
    private var enteredSemaphore: DispatchSemaphore?
    private var failGatedSave = false
    private var queuedError: AppError?

    func loadSettings() throws -> AppSettings {
        lock.withLock { stored }
    }

    func armGate(failNextSave: Bool) {
        lock.withLock {
            let sem = DispatchSemaphore(value: 0)
            armedGate = sem
            activeGate = sem
            enteredSemaphore = DispatchSemaphore(value: 0)
            failGatedSave = failNextSave
        }
    }

    func waitUntilEnteredGate() async {
        let entered = lock.withLock { enteredSemaphore }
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
            return current
        }
        gate?.signal()
    }

    func setNextError(_ error: AppError?) {
        lock.withLock { queuedError = error }
    }

    func saveSettings(_ settings: AppSettings) throws {
        let control: SaveControl = lock.withLock {
            let state = SaveControl(
                gate: armedGate,
                entered: enteredSemaphore,
                fail: failGatedSave,
                oneShot: queuedError
            )
            armedGate = nil
            enteredSemaphore = nil
            failGatedSave = false
            queuedError = nil
            return state
        }
        if let gate = control.gate {
            control.entered?.signal()
            gate.wait()
            if control.fail {
                throw AppError.persistence(.dbCorrupted)
            }
        }
        if let err = control.oneShot {
            throw err
        }
        lock.withLock { stored = settings }
    }

    func resetCapital() throws {}
    func repairAllToDefaults() throws { lock.withLock { stored = .default } }
}
