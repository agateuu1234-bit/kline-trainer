import Foundation
import Testing

@Suite("Settings Drawing Defaults Source Guards")
struct SettingsDrawingDefaultsSourceGuardTests {
    private func sourceURL(_ relativePath: String) -> URL {
        contractsDirForGuards.appendingPathComponent(relativePath)
    }

    private func rawText(_ relativePath: String) throws -> String {
        try String(contentsOfFile: sourceURL(relativePath).path, encoding: .utf8)
    }

    private func squeezed(_ relativePath: String) throws -> String {
        try squeezedSource(sourceURL(relativePath).path)
    }

    @Test("SettingsRoute 包含 case drawingDefaults")
    func settingsRouteContainsDrawingDefaultsCase() throws {
        let code = try squeezed("Sources/KlineTrainerContracts/UI/SettingsRoute.swift")
        #expect(code.contains("casedrawingDefaults"))
    }

    @Test("SettingsPanel 挂载画线设置入口与路由且保持 < 500 行、不含禁用字样与不改 Dependencies")
    func settingsPanelMountsDrawingDefaultsWithinBudget() throws {
        let path = "Sources/KlineTrainerContracts/UI/SettingsPanel.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        let lineCount = raw.components(separatedBy: .newlines).count
        #expect(lineCount < 500, "SettingsPanel.swift 当前 \(lineCount) 行，须 < 500")
        #expect(!raw.contains("画线默认"))
        #expect(!raw.contains("P6 规划"))
        #expect(code.contains("NavigationLink(value:SettingsRoute.drawingDefaults)"))
        #expect(code.contains("SettingsDrawingDefaultsEntryRow(settings:dependencies.settings)"))
        #expect(code.contains("case.drawingDefaults:SettingsDrawingDefaultsView("))

        let depsStart = try #require(code.range(of: "publicstructSettingsPanelDependencies{"))
        let depsEnd = try #require(code.range(of: "publicstructSettingsPanelActions{"))
        let depsSlice = String(code[depsStart.lowerBound ..< depsEnd.lowerBound])
        #expect(!depsSlice.contains("drawingDefaults"))
    }

    @Test("DrawingTypeOverlay 暴露可复用的 11 工具清单与静态辅助")
    func drawingTypeOverlayExposesReusableStaticHelpers() throws {
        let code = try squeezed("Sources/KlineTrainerContracts/UI/DrawingTypeOverlay.swift")
        #expect(code.contains("staticletrow1Tools:[DrawingToolType]"))
        #expect(code.contains("staticletrow2Tools:[DrawingToolType]"))
        #expect(code.contains("staticfunctoolIcon(for"))
        #expect(code.contains("staticfunctoolAccessibilityLabel(for"))
        #expect(code.contains("staticfunctoolShortLabel(for"))
        #expect(!code.contains("privatestaticletrow1Tools"))
        #expect(!code.contains("privatestaticletrow2Tools"))
        #expect(!code.contains("privatestaticfunctoolIcon("))
        #expect(!code.contains("privatefunctoolIcon("))
        #expect(!code.contains("privatefunctoolAccessibilityLabel("))
    }

    @Test("SettingsDrawingDefaultsView 布局、并发防抖回滚与隔离守卫")
    func settingsDrawingDefaultsViewGuards() throws {
        let path = "Sources/KlineTrainerContracts/UI/SettingsDrawingDefaultsView.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        #expect(raw.contains("画线设置"))
        #expect(raw.contains("画线参数"))
        #expect(raw.contains("恢复默认"))
        #expect(raw.contains("恢复全部画线默认（含连续画线、吸附与倍率）"))
        #expect(raw.contains("已恢复「"))
        #expect(raw.contains("已恢复全部画线默认设置"))
        #expect(!raw.contains("纯净画布"))
        #expect(!raw.contains("K线背景"))
        #expect(!raw.contains("dockedBottomBar"))
        #expect(raw.contains("吸附"))
        #expect(raw.contains("画线交互与辅助"))

        // 方案 A：框 1「画线参数」内先放 6+5 工具网格、再预览画布、最后参数控件
        let gridRange = try #require(raw.range(of: "toolSelectorGrid"))
        let previewRange = try #require(raw.range(of: "SettingsDrawingPreviewCanvas("))
        let paramsRange = try #require(raw.range(of: "DrawingStyleParams("))
        #expect(gridRange.lowerBound < previewRange.lowerBound)
        #expect(previewRange.lowerBound < paramsRange.lowerBound)

        #expect(raw.contains("#if canImport(UIKit)"))
        #expect(code.contains("DrawingStyleParams("))
        #expect(code.contains("DrawingTextStyleParams("))
        #expect(code.contains("DrawingSnapLoupeControlsView("))
        #expect(code.contains("DrawingTypeOverlay.row1Tools"))
        #expect(code.contains("DrawingTypeOverlay.row2Tools"))
        #expect(code.contains("DrawingTypeOverlay.toolIcon(for:"))
        #expect(code.contains("HomeSurfaceTheme.lossColor"))

        #expect(code.contains("@StateprivatevardraftDefaults:DrawingGlobalDefaults"))
        #expect(code.contains("persistGeneration"))
        #expect(code.contains("lastDispatchedSnapshot"))
        #expect(code.contains("settings.update"))
        #expect(code.contains(".onChange(of:settings.settings.drawingGlobalDefaults)"))
        #expect(code.contains(".onDisappear"))

        for forbidden in [
            "TrainingEngine", "DrawingNodeDrag", "DrawingNodeGeometry", "DrawingNodeRenderer",
            "ChartContainerView", "KLineView", "RenderStateBuilder", "DrawingModeBar",
            "TrainingView", "HomeView", "AppRootView", "AppRouter"
        ] {
            #expect(!raw.contains(forbidden), "SettingsDrawingDefaultsView 不得引用被隔离类型 \(forbidden)")
        }
    }

    @Test("SettingsDrawingPreviewCanvas 复用 DrawingStyleIconSpec 与真实工具几何且零 UIKit 耦合")
    func settingsDrawingPreviewCanvasGuards() throws {
        let path = "Sources/KlineTrainerContracts/UI/SettingsDrawingPreviewCanvas.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        #expect(code.contains("DrawingStyleIconSpec.dashPattern(for:"))
        #expect(code.contains("DrawingStyleIconSpec.iconLineWidth(forThickness:"))
        #expect(code.contains("DrawingColorResolver.resolve("))
        #expect(code.contains("lineCap:.butt"))
        #expect(code.contains("WaveRulerTool"))
        #expect(code.contains("GoldenRatioTool"))
        #expect(code.contains("TextTool.filledForegroundRGBA"))
        #expect(code.contains("ChannelTool.fillOpacity"))
        #expect(code.contains("RectTool.fillOpacity"))
        #expect(!raw.contains("UIKit"))
    }

    @Test("DrawingGlobalDefaults 与 DrawingSession 源码守卫（全称名称/G5/G7/T2b/non-public mutator）")
    func modelAndSessionGuards() throws {
        let modelPath = "Sources/KlineTrainerContracts/Models/DrawingGlobalDefaults.swift"
        let modelRaw = try rawText(modelPath)
        let modelCode = try squeezed(modelPath)
        #expect(modelRaw.contains("\"斐波那契序列\""))
        #expect(!modelCode.contains("1...5"), "G5：DrawingGlobalDefaults 不得硬编码 1...5")
        #expect(!modelCode.contains("JSONDecoder().decode(DrawingDefaultStyle"), "G7：不得绕过逐字段解码")
        #expect(!modelCode.contains("isRenderableSubType("), "T2b：不得直接调用 isRenderableSubType")

        let sessionCode = try squeezed("Sources/KlineTrainerContracts/Drawing/DrawingSession.swift")
        #expect(modelCode.contains("publicvarsnapTargets:DrawingSnapTargets"))
        #expect(modelCode.contains("publicvarloupeMagnification:CGFloat"))
        #expect(modelCode.contains("publicvarcontinuousDrawingEnabled:Bool"))
        #expect(sessionCode.contains("publicprivate(set)varsnapEnabled:Bool=true"))
        #expect(sessionCode.contains("publicprivate(set)varsnapTargets:DrawingSnapTargets=.all"))
        #expect(sessionCode.contains("publicprivate(set)varloupeMagnification:CGFloat=DrawingDragSnap.defaultLoupeMagnification"))
        #expect(sessionCode.contains("publicprivate(set)varcontinuousDrawingEnabled:Bool=true"))
        #expect(sessionCode.contains("funcseedGlobalDefaults(_defaults:DrawingGlobalDefaults)"))
        #expect(sessionCode.contains("funcsetSnapEnabled(_enabled:Bool)"))
        #expect(sessionCode.contains("funcsetSnapTargets(_targets:DrawingSnapTargets)"))
        #expect(sessionCode.contains("funcsetLoupeMagnification(_magnification:CGFloat)"))
        #expect(sessionCode.contains("funcsetContinuousDrawingEnabled(_enabled:Bool)"))
        #expect(!sessionCode.contains("publicfuncseedGlobalDefaults("))
        #expect(!sessionCode.contains("publicfuncsetSnapEnabled("))
        #expect(!sessionCode.contains("publicfuncsetSnapTargets("))
        #expect(!sessionCode.contains("publicfuncsetLoupeMagnification("))
        #expect(!sessionCode.contains("publicfuncsetContinuousDrawingEnabled("))

        let controlsRaw = try rawText("Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift")
        let controlsCode = try squeezed("Sources/KlineTrainerContracts/UI/DrawingSnapLoupeControlsView.swift")
        #expect(controlsRaw.contains("连续画线"))
        #expect(controlsCode.contains("continuousDrawingEnabled"))
        #expect(controlsCode.contains("onSetContinuousDrawingEnabled"))
    }
}
