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

@MainActor
@Suite("ChartIndicatorSync 双向同步与容错持久化")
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
}
