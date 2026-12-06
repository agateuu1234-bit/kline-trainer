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

    private var indicatorUIFilePaths: [String] {
        [
            "Sources/KlineTrainerContracts/UI/IndicatorNumericInputRow.swift",
            "Sources/KlineTrainerContracts/UI/IndicatorLineStylePicker.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsDetailView.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsMainEditor.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsSubChartEditor.swift",
            "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsSubChartEditorExtra.swift",
            "Sources/KlineTrainerContracts/UI/TrainingIndicatorQuickSheet.swift",
            "Sources/KlineTrainerContracts/UI/ChartIndicatorSync.swift"
        ]
    }

    @Test("全部看盘指标 UI 文件均存在且严格 < 500 行")
    func allIndicatorUIFilesAreUnder500Lines() throws {
        for path in indicatorUIFilePaths {
            let fullPath = sourceURL(path).path
            #expect(FileManager.default.fileExists(atPath: fullPath), "缺少指标 UI 文件：\(path)")
            let raw = try rawText(path)
            let lineCount = raw.components(separatedBy: .newlines).count
            #expect(lineCount < 500, "\(path) 当前 \(lineCount) 行，须 < 500")
        }
    }

    @Test("Swift 6.1.2 Binding 安全守卫：禁止向 Binding(get:set:) 直接传 View/@MainActor 方法引用")
    func noMainActorMethodReferencePassedToBindingGetSet() throws {
        for path in indicatorUIFilePaths {
            let code = try squeezed(path)
            let segments = code.components(separatedBy: "Binding")
            for segment in segments.dropFirst() {
                guard segment.hasPrefix("(") || segment.hasPrefix("<") else { continue }
                if segment.contains("get:") {
                    #expect(
                        segment.contains("get:{"),
                        "\(path) 中 Binding(get:) 必须使用内联闭包 `{ ... }`，禁止直接传递方法引用"
                    )
                    #expect(
                        segment.contains("set:{"),
                        "\(path) 中 Binding(get:set:) 的 set 必须使用内联闭包 `{ ... }`，禁止直接传递方法引用"
                    )
                }
            }
        }
    }

    @Test("SettingsChartIndicatorsView 保持入口兼容、读取 IndicatorRegistry 并实现分栏管理")
    func settingsChartIndicatorsViewPreservesCompatAndUsesRegistry() throws {
        let viewPath = "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsView.swift"
        let viewRaw = try rawText(viewPath)
        let viewCode = try squeezed(viewPath)

        #expect(viewCode.contains("structSettingsChartIndicatorsEntryRow:View"))
        #expect(viewCode.contains("publicinit(settings:SettingsStore,engine:TrainingEngine?=nil)"))
        #expect(viewCode.contains("IndicatorRegistry.mainDescriptors"))
        #expect(viewCode.contains("IndicatorRegistry.subChartDescriptors"))
        #expect(viewCode.contains("GeometryReader"))
        #expect(viewCode.contains("520"))
        #expect(viewCode.contains("176"))
        #expect(viewCode.contains("84"))
        #expect(viewRaw.contains("恢复全部默认"))
        #expect(viewCode.contains("ChartIndicatorSync"))

        let detailPath = "Sources/KlineTrainerContracts/UI/SettingsChartIndicatorsDetailView.swift"
        let detailRaw = try rawText(detailPath)
        let detailCode = try squeezed(detailPath)
        #expect(detailRaw.contains("指标说明 / 公式含义"))
        #expect(detailRaw.contains("恢复默认"))
        #expect(detailCode.contains("descriptor.summary"))
        #expect(detailCode.contains("resetMainIndicator"))
        #expect(detailCode.contains("resetSubChartIndicator"))
    }

    @Test("TrainingIndicatorQuickSheet 使用 NavigationStack、读取 IndicatorRegistry 并导航至管理专页")
    func trainingIndicatorQuickSheetUsesNavigationStackRegistryAndSync() throws {
        let path = "Sources/KlineTrainerContracts/UI/TrainingIndicatorQuickSheet.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        #expect(code.contains("NavigationStack"))
        #expect(code.contains("IndicatorRegistry.mainDescriptors"))
        #expect(code.contains("IndicatorRegistry.subChartDescriptors"))
        #expect(code.contains("NavigationLink"))
        #expect(code.contains("SettingsChartIndicatorsView(settings:settings,engine:engine)"))
        #expect(code.contains("ChartIndicatorSync"))
        #expect(raw.contains("纯裸 K 模式"))
        #expect(raw.contains("管理全部指标与参数"))
    }

    @Test("旧 IndicatorIntStepperRow 与 MainChartIndicatorEditorSection 已彻底移除，无残留死代码")
    func legacyIndicatorIntStepperRowIsDeleted() throws {
        for filePath in try allSwiftFilesUnderSources() {
            let code = try squeezedSource(filePath)
            #expect(!code.contains("IndicatorIntStepperRow"), "\(filePath) 仍残留旧 IndicatorIntStepperRow")
            #expect(!code.contains("MainChartIndicatorEditorSection"), "\(filePath) 仍残留旧 MainChartIndicatorEditorSection")
        }
    }
}
