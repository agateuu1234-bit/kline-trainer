#if canImport(UIKit)
import Foundation
import Testing
import UIKit
@testable import KlineTrainerContracts

@MainActor
private final class FakeAppearanceWindowTarget: AppearanceWindowTarget {
    var overrideUserInterfaceStyle: UIUserInterfaceStyle = .unspecified
    var rootViewController: UIViewController?
}

@Suite("WindowAppearanceSync UIKit 回归")
@MainActor
struct WindowAppearanceSyncUIKitTests {

    @Test("WindowAppearanceApplier：夜间切回跟随系统时清除多窗口与导航子控制器残留暗色并同步 KLineView")
    func darkToSystemClearsMultiWindowAndNavigationOverridesAndSyncsKLineView() {
        let leafChild = UIViewController()
        leafChild.overrideUserInterfaceStyle = .dark
        let settingsVC = UIViewController()
        settingsVC.overrideUserInterfaceStyle = .dark
        settingsVC.addChild(leafChild)
        let navController = UINavigationController(rootViewController: settingsVC)
        navController.overrideUserInterfaceStyle = .dark

        let mainWindow = FakeAppearanceWindowTarget()
        mainWindow.rootViewController = navController

        let sheetRoot = UIViewController()
        sheetRoot.overrideUserInterfaceStyle = .dark
        let secondaryWindow = FakeAppearanceWindowTarget()
        secondaryWindow.rootViewController = sheetRoot

        let klineView = KLineView(frame: CGRect(x: 0, y: 0, width: 390, height: 300))

        let baselineSystemScheme: AppColorScheme =
            (klineView.traitCollection.userInterfaceStyle == .dark) ? .dark : .light

        // 1) 初始跟随系统：窗口设为 .unspecified，导航/子控制器残留被清理，KLineView 跟随基准系统外观
        WindowAppearanceApplier.apply(displayMode: .system, to: [mainWindow, secondaryWindow])
        #expect(mainWindow.overrideUserInterfaceStyle == .unspecified)
        #expect(secondaryWindow.overrideUserInterfaceStyle == .unspecified)
        #expect(navController.overrideUserInterfaceStyle == .unspecified)
        #expect(settingsVC.overrideUserInterfaceStyle == .unspecified)
        #expect(leafChild.overrideUserInterfaceStyle == .unspecified)
        #expect(sheetRoot.overrideUserInterfaceStyle == .unspecified)
        klineView.overrideUserInterfaceStyle = mainWindow.overrideUserInterfaceStyle
        #expect(klineView.resolvedColorScheme == baselineSystemScheme)

        // 2) 切到夜间模式：窗口设为 .dark，KLineView 同步暗色；模拟设置页/弹窗被 SwiftUI 写入残留 .dark
        WindowAppearanceApplier.apply(displayMode: .dark, to: [mainWindow, secondaryWindow])
        #expect(mainWindow.overrideUserInterfaceStyle == .dark)
        #expect(secondaryWindow.overrideUserInterfaceStyle == .dark)
        klineView.overrideUserInterfaceStyle = mainWindow.overrideUserInterfaceStyle
        #expect(klineView.resolvedColorScheme == .dark)

        settingsVC.overrideUserInterfaceStyle = .dark
        sheetRoot.overrideUserInterfaceStyle = .dark

        // 3) 直接从夜间模式切回跟随系统：主副窗口回归 .unspecified，残留 .dark 被清零，KLineView 恢复系统外观
        WindowAppearanceApplier.apply(displayMode: .system, to: [mainWindow, secondaryWindow])
        #expect(mainWindow.overrideUserInterfaceStyle == .unspecified)
        #expect(secondaryWindow.overrideUserInterfaceStyle == .unspecified)
        #expect(navController.overrideUserInterfaceStyle == .unspecified)
        #expect(settingsVC.overrideUserInterfaceStyle == .unspecified)
        #expect(leafChild.overrideUserInterfaceStyle == .unspecified)
        #expect(sheetRoot.overrideUserInterfaceStyle == .unspecified)
        klineView.overrideUserInterfaceStyle = mainWindow.overrideUserInterfaceStyle
        #expect(klineView.resolvedColorScheme == baselineSystemScheme)

        // 4) 切到日间模式再切回跟随系统：先明确 .light 再恢复 .unspecified
        WindowAppearanceApplier.apply(displayMode: .light, to: [mainWindow, secondaryWindow])
        #expect(mainWindow.overrideUserInterfaceStyle == .light)
        #expect(secondaryWindow.overrideUserInterfaceStyle == .light)
        klineView.overrideUserInterfaceStyle = mainWindow.overrideUserInterfaceStyle
        #expect(klineView.resolvedColorScheme == .light)

        WindowAppearanceApplier.apply(displayMode: .system, to: [mainWindow, secondaryWindow])
        #expect(mainWindow.overrideUserInterfaceStyle == .unspecified)
        #expect(secondaryWindow.overrideUserInterfaceStyle == .unspecified)
        klineView.overrideUserInterfaceStyle = mainWindow.overrideUserInterfaceStyle
        #expect(klineView.resolvedColorScheme == baselineSystemScheme)

        // 5) 未挂到窗口的 WindowAppearanceProbeView 在各种状态变更下安全无崩溃
        let detachedProbe = WindowAppearanceProbeView()
        detachedProbe.displayMode = .dark
        detachedProbe.displayMode = .system
        detachedProbe.displayMode = .light
        detachedProbe.didMoveToWindow()
    }

    @Test("AppRootView 源码守卫：根视图与 sheet 均通过 WindowAppearanceBridge 同步窗口样式而非 .preferredColorScheme")
    func appRootViewUsesWindowAppearanceBridgeInsteadOfPreferredColorScheme() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFile
            .deletingLastPathComponent() // App
            .deletingLastPathComponent() // KlineTrainerContractsTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Contracts
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // repo root
        let appRootURL = repoRoot.appendingPathComponent("ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift")
        let source = try String(contentsOf: appRootURL, encoding: .utf8)

        let bridgeMatches = source.components(separatedBy: "WindowAppearanceBridge(displayMode:").count - 1
        #expect(bridgeMatches == 2)
        #expect(!source.contains(".preferredColorScheme("))
    }
}
#endif
