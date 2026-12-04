// ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrackDUIViewSourceGuardTests.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.2–§4.6
// 代码标识断言经 SourceGuardScanner.squeezedSource 验证；中文文案断言直接读取原始 UTF-8 文件内容。

import Foundation
import Testing

@Suite("Track D UI View Source Guards")
struct TrackDUIViewSourceGuardTests {

    private func sourceURL(_ relativePath: String) -> URL {
        contractsDirForGuards.appendingPathComponent(relativePath)
    }

    private func rawText(_ relativePath: String) throws -> String {
        try String(contentsOfFile: sourceURL(relativePath).path, encoding: .utf8)
    }

    private func squeezed(_ relativePath: String) throws -> String {
        try squeezedSource(sourceURL(relativePath).path)
    }

    @Test("决策 2A：HomeView 隐私态仅内存 @State 且不落盘 UserDefaults / settings.update")
    func homeViewPrivacyStateIsSessionOnly() throws {
        let code = try squeezed("Sources/KlineTrainerContracts/UI/HomeView.swift")
        #expect(!code.isEmpty)
        #expect(code.contains("@StateprivatevarisPrivacyHidden=false"))
        #expect(!code.contains("UserDefaults"))
        #expect(!code.contains("settings.update"))
    }

    @Test("决策 3A：SettingsPanel 不含 P6 画线默认占位行")
    func settingsPanelHasNoDrawingPlaceholder() throws {
        let raw = try rawText("Sources/KlineTrainerContracts/UI/SettingsPanel.swift")
        #expect(!raw.isEmpty)
        #expect(raw.contains("显示模式"))
        #expect(!raw.contains("画线默认"))
        #expect(!raw.contains("P6 规划"))
    }

    @Test("Review Focus #4b：cacheService == nil 时 fail-closed 展示提示并禁用单删与清空全部")
    func cacheViewFailClosedWhenServiceMissing() throws {
        let path = "Sources/KlineTrainerContracts/UI/SettingsCacheManagementView.swift"
        let raw = try rawText(path)
        let code = try squeezed(path)
        #expect(raw.contains("未接入对局占用保护服务，暂禁清理"))
        #expect(code.contains("ifcacheService==nil"))
        let disabledMissingServiceCount = code.components(separatedBy: ".disabled(cacheService==nil").count - 1
        #expect(disabledMissingServiceCount >= 2, "单删与清空全部按钮在 cacheService == nil 时均必须禁用")
    }

    @Test("Review Focus #5：SettingsCacheManagementView.onDisappear 取消下载，AppRootView 用 Sheet 并清理 Popover")
    func sheetLifecycleAndPopoverCleanupGuards() throws {
        let cacheCode = try squeezed("Sources/KlineTrainerContracts/UI/SettingsCacheManagementView.swift")
        #expect(cacheCode.contains(".onDisappear{downloadTask?.cancel()}"))

        let appRootCode = try squeezed("Sources/KlineTrainerContracts/App/AppRootView.swift")
        #expect(appRootCode.contains("onDismiss:"))
        #expect(appRootCode.contains("HistoryDialogPresentation.shouldReloadHomeOnSheetDismiss("))
        #expect(!appRootCode.contains("settingsPopoverBinding"))
        #expect(!appRootCode.contains(".popover("))

        let homeCode = try squeezed("Sources/KlineTrainerContracts/UI/HomeView.swift")
        #expect(!homeCode.contains("isSettingsPresented"))
        #expect(!homeCode.contains(".popover("))
    }

    @Test("性能守卫：SettingsPanel 不在 body 计算期同步调用 cache.listAvailable()")
    func settingsPanelAvoidsSyncCacheListInBody() throws {
        let path = "Sources/KlineTrainerContracts/UI/SettingsPanel.swift"
        let raw = try rawText(path)
        let settingsCode = try squeezed(path)
        #expect(!raw.contains("dependencies.cache.listAvailable()"))
        #expect(settingsCode.contains("Task.detached(priority:.utility)"))
        #expect(settingsCode.contains(".task(id:path.isEmpty)"))
    }
}
