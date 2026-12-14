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

    @Test("分组列表覆盖全部 12 种形态且标题无违禁词")
    func groupCoverageAndNeutralCopy() {
        let allGrouped = CandleGlyphGroup.allCases.flatMap { SettingsChartStyleContent.styles(in: $0) }
        #expect(allGrouped.count == 12)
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

    @Test("快速连续发起多次异步 update 时以最后一次点选为准落盘")
    @MainActor
    func rapidSequentialUpdatesPersistLastSelection() async throws {
        let dao = InMemorySettingsDAO()
        let store = SettingsStore(settingsDAO: dao)
        let sequence: [CandleGlyphStyle] = [
            .allSolid, .roundedCapsule, .dumbbell, .soft3DCylinder, .heikinAshi
        ]
        var tasks: [Task<Void, Error>] = []
        for style in sequence {
            tasks.append(Task {
                try await store.update { $0.candleGlyphStyle = style }
            })
        }
        for task in tasks {
            try await task.value
        }
        #expect(store.settings.candleGlyphStyle == .heikinAshi)
        #expect(try dao.loadSettings().candleGlyphStyle == .heikinAshi)
    }
}
