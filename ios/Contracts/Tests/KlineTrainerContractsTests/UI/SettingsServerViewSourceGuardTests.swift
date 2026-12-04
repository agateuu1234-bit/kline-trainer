import Foundation
import Testing

@Suite("Settings Server View Source Guards")
struct SettingsServerViewSourceGuardTests {
    private func sourceURL(_ relativePath: String) -> URL {
        contractsDirForGuards.appendingPathComponent(relativePath)
    }

    private func rawText(_ relativePath: String) throws -> String {
        try String(contentsOfFile: sourceURL(relativePath).path, encoding: .utf8)
    }

    private func squeezed(_ relativePath: String) throws -> String {
        try squeezedSource(sourceURL(relativePath).path)
    }

    @Test("SettingsRoute 包含 case server")
    func settingsRouteContainsServerCase() throws {
        let code = try squeezed("Sources/KlineTrainerContracts/UI/SettingsRoute.swift")
        #expect(code.contains("caseserver"))
    }

    @Test("SettingsPanel 挂载服务器地址入口与路由且保持 < 500 行、不改 Dependencies 签名")
    func settingsPanelMountsServerRouteWithinLineBudget() throws {
        let path = "Sources/KlineTrainerContracts/UI/SettingsPanel.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        let lineCount = raw.components(separatedBy: .newlines).count
        #expect(lineCount < 500, "SettingsPanel.swift 当前 \(lineCount) 行，须 < 500")
        #expect(code.contains("NavigationLink(value:SettingsRoute.server)"))
        #expect(code.contains("SettingsServerEntryRow("))
        #expect(code.contains("dependencies.apias?anyBackendHealthChecking"))

        let depsStart = try #require(code.range(of: "publicstructSettingsPanelDependencies{"))
        let depsEnd = try #require(code.range(of: "publicstructSettingsPanelActions{"))
        let depsSlice = String(code[depsStart.lowerBound ..< depsEnd.lowerBound])
        #expect(!depsSlice.contains("healthChecker:"))
    }

    @Test("SettingsServerView 键盘配置、预填、草稿提示与生命周期取消守卫")
    func settingsServerViewGuards() throws {
        let path = "Sources/KlineTrainerContracts/UI/SettingsServerView.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)

        #expect(raw.contains("服务器地址"))
        #expect(raw.contains("当前测试的是尚未保存的输入地址，请点击保存生效"))
        #expect(raw.contains("已保存服务器地址，立即生效"))
        #expect(raw.contains("已恢复默认服务器地址"))

        #expect(code.contains(".autocorrectionDisabled(true)"))
        #expect(raw.contains("#if canImport(UIKit)"))
        #expect(code.contains(".keyboardType(.URL)"))
        #expect(code.contains(".textInputAutocapitalization(.never)"))
        #expect(code.contains(".textContentType(.URL)"))

        #expect(code.contains(".onAppear"))
        #expect(code.contains("settings.settings.backendBaseURL"))
        #expect(code.contains(".textSelection(.enabled)"))

        #expect(code.contains(".onChange(of:urlInput)"))
        #expect(code.contains("healthCheckTask?.cancel()"))
        #expect(code.contains(".onDisappear{healthCheckTask?.cancel()}"))

        #expect(code.contains("actionErrorMessage="))
        #expect(code.contains("presentToast("))

        #expect(code.contains("HomeSurfaceTheme.canvasBackground"))
        #expect(code.contains("HomeSurfaceTheme.cardBackground"))
        #expect(code.contains("HomeSurfaceTheme.warningColor"))
        #expect(code.contains("HomeSurfaceTheme.warningSoftBackground"))
        #expect(code.contains("HomeSurfaceTheme.accentGradient"))

        for forbidden in ["HomeView", "AppRootView", "AppRouter", "SettlementView", "TrainingView"] {
            #expect(!raw.contains(forbidden))
        }
    }
}
