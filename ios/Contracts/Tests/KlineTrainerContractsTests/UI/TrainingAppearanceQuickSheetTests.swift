// ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrainingAppearanceQuickSheetTests.swift
// WP-A3：局内快捷外观切换弹窗策略、顶栏隐藏/键盘阻塞源码守卫、自适应尺寸与零状态破坏测试。

import Foundation
import Testing
@testable import KlineTrainerContracts
#if canImport(UIKit)
import UIKit
#endif

@Suite("WP-A3 局内快捷外观切换弹窗与零状态破坏")
struct TrainingAppearanceQuickSheetTests {

    private func repoRootURL(filePath: String = #filePath) -> URL {
        URL(fileURLWithPath: filePath)
            .deletingLastPathComponent() // UI
            .deletingLastPathComponent() // KlineTrainerContractsTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Contracts
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // repo root
    }

    private func readSource(_ relativePath: String) throws -> String {
        let url = repoRootURL().appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func slice(_ text: String, from startMarker: String, to endMarker: String) throws -> String {
        let start = try #require(text.range(of: startMarker)?.upperBound)
        let end = try #require(text.range(of: endMarker, range: start..<text.endIndex)?.lowerBound)
        return String(text[start..<end])
    }

    // MARK: - 策略枚举与自适应弹窗尺寸

    @Test("弹窗策略覆盖全部 4 皮肤 / 19 主图 / 7 副图 / 2 文案档位，且画线模式隐藏按钮")
    func policyCoversAllVariantsAndDrawingHideRule() {
        #expect(TrainingAppearanceQuickSheetPolicy.allSkins.count == 4)
        #expect(TrainingAppearanceQuickSheetPolicy.allMainGlyphStyles.count == 19)
        #expect(TrainingAppearanceQuickSheetPolicy.allSubChartStyles.count == 7)
        #expect(TrainingAppearanceQuickSheetPolicy.allCopyModes.count == 2)
        #expect(TrainingAppearanceQuickSheetPolicy.shouldShowTopBarButton(isDrawingActive: false))
        #expect(!TrainingAppearanceQuickSheetPolicy.shouldShowTopBarButton(isDrawingActive: true))
    }

    @Test("AdaptiveSheetSizing 为 appearanceQuick 提供 iPhone/iPad 自适应尺寸")
    func adaptiveSheetSizingSupportsAppearanceQuick() {
        #expect(AdaptiveSheetSizing.usesPresentationDetents(for: .phone))
        #expect(!AdaptiveSheetSizing.usesPresentationDetents(for: .padOrDesktop))

        let defaultSize = AdaptiveSheetSizing.preferredSize(for: .appearanceQuick, windowSize: nil)
        #expect(defaultSize == CGSize(width: 660, height: 680))

        let iPadCompactWindow = AdaptiveSheetSizing.preferredSize(
            for: .appearanceQuick,
            windowSize: CGSize(width: 700, height: 700)
        )
        #expect(iPadCompactWindow == CGSize(width: 630, height: 630))

        let iPadFullWindow = AdaptiveSheetSizing.preferredSize(
            for: .appearanceQuick,
            windowSize: CGSize(width: 1194, height: 834)
        )
        #expect(iPadFullWindow == CGSize(width: 660, height: 680))
    }

    // MARK: - 顶栏入口、画线自动收起、键盘模态阻塞与 Non-Goal 源码守卫

    @Test("TrainingView 与紧凑横屏顶栏在画线激活时隐藏外观按钮，并接入弹窗关闭与键盘阻塞")
    func topBarEntryAndModalGuardsAreWiredCorrectly() throws {
        let tv = try readSource("ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift")
        let compactBar = try readSource("ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingCompactLandscapeTopBar.swift")
        let quickSheet = try readSource("ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingAppearanceQuickSheet.swift")

        // 1. iPhone 竖屏、iPad 宽顶栏、iPhone 紧凑横屏顶栏均有 trainingAppearanceButton 且受 !isDrawingActive 约束
        let portraitControls = try slice(tv, from: "private func portraitTopBar", to: "private func wideTopBar")
        #expect(portraitControls.contains("if !isDrawingActive"))
        #expect(portraitControls.contains("trainingAppearanceButton"))
        #expect(portraitControls.contains("paintpalette"))

        let wideControls = try slice(tv, from: "private func wideTopBar", to: "private var topBarManualRotationButton")
        #expect(wideControls.contains("if !isDrawingActive"))
        #expect(wideControls.contains("trainingAppearanceButton"))
        #expect(wideControls.contains("paintpalette"))

        let compactRight = try slice(compactBar, from: "private var rightCluster", to: "#endif")
        let compactNonDrawing = try slice(compactRight, from: "if !isDrawingActive {", to: "if showsDrawingShell")
        #expect(compactNonDrawing.contains("trainingAppearanceButton"))
        #expect(compactNonDrawing.contains("paintpalette"))

        // 2. drawingModeActive onChange 保持无条件且同步关闭 showsAppearanceSheet
        let drawingOnChange = try slice(
            tv,
            from: "onChange(of: engine.drawingSession.drawingModeActive) { _, _ in",
            to: ".onChange(of: typeRowExpanded)"
        )
        #expect(drawingOnChange.contains("showsAppearanceSheet = false"))
        #expect(!drawingOnChange.contains("if "))

        // 3. toggleDrawing() 与其它顶栏弹窗互斥关闭
        let toggleBody = try slice(tv, from: "private func toggleDrawing() {", to: "engine.toggleDrawingMode()")
        #expect(toggleBody.contains("showsAppearanceSheet = false"))

        let blockingModal = try slice(tv, from: "private var hasBlockingKeyboardModal", to: "private var isKeyboardTextInputActive")
        #expect(blockingModal.contains("showsAppearanceSheet"))

        // 4. Explicit Non-Goals & 文案红线：无老板键、无 H 键、无顶栏双击、无禁止词汇
        for sourceText in [tv, compactBar, quickSheet] {
            #expect(!sourceText.contains("onTapGesture(count: 2)"))
            #expect(!sourceText.contains("老板键"))
            #expect(!sourceText.contains("防偷窥"))
            #expect(!sourceText.contains("摸鱼"))
            #expect(!sourceText.contains("stealth"))
            #expect(!sourceText.contains("Stealth"))
        }
    }

    // MARK: - 局内切换持久化 + 视口 / 进度 / 画线 / 跨局保持验证

    @Test("局内切换皮肤/形态/文案持久化至 SettingsStore，且不重置视口、画线与对局进度")
    @MainActor
    func inSessionAppearanceSwitchPersistsAndPreservesEngineState() async throws {
        let dao = InMemorySettingsDAO()
        let settingsStore = SettingsStore(settingsDAO: dao)
        let controller = ChartStyleSelectionController.shared(for: settingsStore)

        let engine = TrainingEngine.preview()
        let initialTick = engine.tick.globalTickIndex
        engine.holdOrObserve(panel: .upper)
        let activeTick = engine.tick.globalTickIndex
        #expect(activeTick > initialTick)

        // 先修改视口缩放/偏移，确保视口状态非默认
        engine.applyPinch(scale: 1.5, focusX: 160, phase: .began, panel: .upper)
        engine.applyPinch(scale: 1.5, focusX: 160, phase: .changed, panel: .upper)
        engine.applyPinch(scale: 1.5, focusX: 160, phase: .ended, panel: .upper)
        engine.beginPan(panel: .upper)
        engine.applyPanOffset(deltaPixels: 36, panel: .upper)
        engine.endPan(velocity: 0, panel: .upper)
        let upperVisibleBefore = engine.upperPanel.visibleCount
        let upperOffsetBefore = engine.upperPanel.offset
        let lowerVisibleBefore = engine.lowerPanel.visibleCount
        let lowerOffsetBefore = engine.lowerPanel.offset
        let drawingsBefore = engine.drawings
        let revisionBefore = engine.drawingsRevision

        // 通过与 TrainingAppearanceQuickSheet 相同的 ChartStyleSelectionController 串行切换全部 4 项配置
        controller.selectChartSkin(.biReport)
        controller.select(.extremeEnvelope)
        controller.selectSubChartStyle(.lollipopPins)
        controller.selectCopySanitizationMode(.neutralTerms)
        await controller.waitUntilIdle()

        // 验证 SettingsStore 与底层 DAO 已持久化（退出本局后开下一局仍保持）
        #expect(settingsStore.settings.chartSkin == .biReport)
        #expect(settingsStore.settings.candleGlyphStyle == .extremeEnvelope)
        #expect(settingsStore.settings.subChartBarStyle == .lollipopPins)
        #expect(settingsStore.settings.copySanitizationMode == .neutralTerms)
        let persisted = try dao.loadSettings()
        #expect(persisted.chartSkin == .biReport)
        #expect(persisted.copySanitizationMode == .neutralTerms)

        // 模拟 TrainingView.onChange 同步回正在进行的 engine
        engine.chartSkin = settingsStore.settings.chartSkin
        engine.candleGlyphStyle = settingsStore.settings.candleGlyphStyle
        engine.subChartBarStyle = settingsStore.settings.subChartBarStyle
        engine.copySanitizationMode = settingsStore.settings.copySanitizationMode

        // 视口、进度与画线 100% 零破坏
        #expect(engine.upperPanel.visibleCount == upperVisibleBefore)
        #expect(engine.upperPanel.offset == upperOffsetBefore)
        #expect(engine.lowerPanel.visibleCount == lowerVisibleBefore)
        #expect(engine.lowerPanel.offset == lowerOffsetBefore)
        #expect(engine.tick.globalTickIndex == activeTick)
        #expect(engine.drawings == drawingsBefore)
        #expect(engine.drawingsRevision == revisionBefore)

        // 开启新的一局（从 settingsStore 重新 seed）：不会回退成 normal / colorsOnly
        let nextSessionEngine = TrainingEngine.preview()
        nextSessionEngine.chartSkin = settingsStore.settings.chartSkin
        nextSessionEngine.candleGlyphStyle = settingsStore.settings.candleGlyphStyle
        nextSessionEngine.subChartBarStyle = settingsStore.settings.subChartBarStyle
        nextSessionEngine.copySanitizationMode = settingsStore.settings.copySanitizationMode
        #expect(nextSessionEngine.chartSkin == .biReport)
        #expect(nextSessionEngine.copySanitizationMode == .neutralTerms)

        let topBar = TrainingTopBarContent(
            totalCapital: nextSessionEngine.currentTotalCapital,
            initialCapital: nextSessionEngine.initialCapital,
            averageCost: nextSessionEngine.position.averageCost,
            shares: nextSessionEngine.position.shares,
            returnRate: nextSessionEngine.returnRate,
            positionTier: nextSessionEngine.currentPositionTier,
            stockName: nil,
            stockCode: nil,
            chartSkin: nextSessionEngine.chartSkin,
            copySanitizationMode: nextSessionEngine.copySanitizationMode
        )
        #expect(topBar.stockNameDisplay == "样本序列 · 盲测")
        #expect(!topBar.totalCapital.contains("¥"))
    }

    #if canImport(UIKit)
    @Test("UIKit 环境可构造弹窗且 KLineView 切换文案档位仅重绘而不丢失十字光标状态")
    @MainActor
    func uiKitQuickSheetInstantiationAndKLineViewCrosshairPreserved() {
        let store = SettingsStore(settingsDAO: InMemorySettingsDAO())
        _ = TrainingAppearanceQuickSheet(settings: store)

        let klineView = KLineView(frame: CGRect(x: 0, y: 0, width: 320, height: 220))
        let baseState = RenderStateBuilder.make(
            engine: TrainingEngine.preview(),
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 320, height: 220),
            crosshair: CGPoint(x: 120, y: 80)
        )
        klineView.renderState = baseState
        #expect(klineView.renderState.crosshairPoint == CGPoint(x: 120, y: 80))

        klineView.copySanitizationMode = .neutralTerms
        #expect(klineView.copySanitizationMode == .neutralTerms)
        #expect(klineView.renderState.crosshairPoint == CGPoint(x: 120, y: 80))
    }
    #endif
}
