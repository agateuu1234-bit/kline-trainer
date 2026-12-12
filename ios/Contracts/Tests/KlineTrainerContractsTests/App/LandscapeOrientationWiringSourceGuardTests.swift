import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts

struct LandscapeOrientationWiringSourceGuardTests {
    private var contractsDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func contractsSource(_ rel: String) throws -> String {
        try String(contentsOf: contractsDir.appendingPathComponent(rel), encoding: .utf8)
    }

    private func iosFile(_ rel: String) throws -> String {
        let iosDir = contractsDir.deletingLastPathComponent()
        return try String(contentsOf: iosDir.appendingPathComponent(rel), encoding: .utf8)
    }

    @Test func appRootViewWiresDesiredOrientationScopeOnAppearAndOnChange() throws {
        let code = try contractsSource("Sources/KlineTrainerContracts/App/AppRootView.swift")
        #expect(code.contains("desiredOrientationScope: AppOrientationScope"))
        #expect(code.contains("AppOrientationPolicy.scope("))
        #expect(code.contains("isTrainingActive: router.activeTraining != nil"))
        #expect(code.contains("isAnalyticsPresented: router.isAnalyticsPresented"))
        #expect(code.contains("hasActiveModal: router.activeModal != nil"))
        #expect(code.contains("AppOrientationController.shared.apply(scope: desiredOrientationScope)"))
        #expect(code.contains(".onChange(of: desiredOrientationScope)"))
        #expect(code.contains("AppOrientationController.shared.apply(scope: newScope)"))
    }

    @Test func chartContainerViewResolvesWindowBoundsForSubChartCapacityAndForwardsDualAxis() throws {
        let code = try contractsSource("Sources/KlineTrainerContracts/Render/ChartContainerView.swift")
        #expect(code.contains("view.window?.bounds.size"))
        #expect(code.contains("SubChartCapacityPolicy.orientation(boundsSize: referenceSize)"))
        #expect(code.contains("dualAxis: dualPaneAxis"))
    }

    @Test func appTargetAndPbxprojEnableLandscapeStrictlyForIPhoneWithDelegateIsolation() throws {
        let pbxproj = try iosFile("KlineTrainer/KlineTrainer.xcodeproj/project.pbxproj")
        let expectedIPhone = [
            "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone = \"UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight\";"
        ].joined(separator: " ")
        let expectedIPad = [
            "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = \"UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight\";"
        ].joined(separator: " ")
        let expectedRequiresFullScreen = "INFOPLIST_KEY_UIRequiresFullScreen = YES;"
        let phoneMatches = pbxproj.components(separatedBy: expectedIPhone).count - 1
        let padMatches = pbxproj.components(separatedBy: expectedIPad).count - 1
        let fullScreenMatches = pbxproj.components(separatedBy: expectedRequiresFullScreen).count - 1
        #expect(phoneMatches == 2)
        #expect(padMatches == 2)
        #expect(fullScreenMatches == 2)

        let appCode = try iosFile("KlineTrainer/KlineTrainer/KlineTrainerApp.swift")
        #expect(appCode.contains("#if canImport(UIKit) && !targetEnvironment(macCatalyst)"))
        #expect(appCode.contains("KlineTrainerAppDelegate"))
        #expect(appCode.contains("UIApplicationDelegateAdaptor(KlineTrainerAppDelegate.self)"))
        #expect(appCode.contains("AppOrientationController.shared.supportedInterfaceOrientations"))
    }

    @Test func landscapeWindowBoundsAllowFourSubChartsInSinglePaneAndCapDualAtTwo() {
        let landscapeWindowSize = CGSize(width: 852, height: 393)
        let narrowHalfPaneSize = CGSize(width: 274, height: 297)

        let windowOrientation = SubChartCapacityPolicy.orientation(boundsSize: landscapeWindowSize)
        #expect(windowOrientation == .landscape)
        #expect(SubChartCapacityPolicy.orientation(boundsSize: narrowHalfPaneSize) == .portrait)

        let capacity = SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .dual,
            orientation: windowOrientation,
            formFactor: .compactPhone
        )
        #expect(capacity == 2)

        let singleLandscapeCapacity = SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .single(.upper),
            orientation: windowOrientation,
            formFactor: .compactPhone
        )
        #expect(singleLandscapeCapacity == 4)
    }
}
