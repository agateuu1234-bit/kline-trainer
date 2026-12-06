import Foundation
import Testing

@Suite("看盘指标 UI 与渲染源码守卫")
struct SettingsChartIndicatorsSourceGuardTests {
    private func sourceURL(_ relativePath: String) -> URL {
        contractsDirForGuards.appendingPathComponent(relativePath)
    }

    private func rawText(_ relativePath: String) throws -> String {
        try String(contentsOfFile: sourceURL(relativePath).path, encoding: .utf8)
    }

    private func squeezed(_ relativePath: String) throws -> String {
        try squeezedSource(sourceURL(relativePath).path)
    }

    @Test("SettingsRoute 包含 case chartIndicators")
    func settingsRouteContainsChartIndicatorsCase() throws {
        let code = try squeezed("Sources/KlineTrainerContracts/UI/SettingsRoute.swift")
        #expect(code.contains("casechartIndicators"))
    }

    @Test("SettingsPanel 挂载看盘指标入口与路由且保持 < 500 行")
    func settingsPanelMountsChartIndicatorsWithinBudget() throws {
        let path = "Sources/KlineTrainerContracts/UI/SettingsPanel.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        let lineCount = raw.components(separatedBy: .newlines).count
        #expect(lineCount < 500, "SettingsPanel.swift 当前 \(lineCount) 行，须 < 500")
        #expect(code.contains("NavigationLink(value:SettingsRoute.chartIndicators)"))
        #expect(code.contains("SettingsChartIndicatorsEntryRow(settings:dependencies.settings)"))
        #expect(code.contains("case.chartIndicators:SettingsChartIndicatorsView(settings:dependencies.settings)"))
    }

    @Test("TrainingView 顶栏挂载快捷指标浮层且不改变 TrainingView.init")
    func trainingViewMountsIndicatorQuickSheet() throws {
        let path = "Sources/KlineTrainerContracts/UI/TrainingView.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        #expect(code.contains("showsIndicatorSheet"))
        #expect(code.contains("TrainingIndicatorQuickSheet(settings:lifecycle.coordinator.settings,engine:engine)"))
        #expect(raw.contains("accessibilityIdentifier(\"trainingIndicatorButton\")"))
    }

    @Test("KLineView 已退役旧 AxisGridLayout.resolve / drawVolume / drawMACD，改走 drawSubCharts / drawIndicatorLegend")
    func klineViewUsesDynamicSubChartsAndLegend() throws {
        let path = "Sources/KlineTrainerContracts/Render/KLineView.swift"
        let code = try squeezed(path)

        #expect(!code.contains("AxisGridLayout.resolve"))
        #expect(!code.contains("drawVolume("))
        #expect(!code.contains("drawMACD("))
        #expect(code.contains("drawSubCharts("))
        #expect(code.contains("drawIndicatorLegend("))
    }
}
