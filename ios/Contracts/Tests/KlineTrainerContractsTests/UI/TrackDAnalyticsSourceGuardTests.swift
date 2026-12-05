// ios/Contracts/Tests/KlineTrainerContractsTests/UI/TrackDAnalyticsSourceGuardTests.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.3 & §5

import Foundation
import Testing

@Suite("Track D Analytics Source Guards")
struct TrackDAnalyticsSourceGuardTests {

    private func rawText(_ relativePath: String) throws -> String {
        let url = contractsDirForGuards.appendingPathComponent(relativePath)
        return try String(contentsOfFile: url.path, encoding: .utf8)
    }

    private func squeezed(_ relativePath: String) throws -> String {
        let url = contractsDirForGuards.appendingPathComponent(relativePath)
        return try squeezedSource(url.path)
    }

    private func containsForceUnwrapOrTryBang(_ code: String) -> Bool {
        // 仅检查真实强解包与强转/强 try，排除布尔前缀 !expr 与 !=
        let patterns = [
            #"\btry!"#,
            #"\bas!"#,
            #"[A-Za-z0-9_\)\]]![\.\,\)\]\n\r\s;:]"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               regex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil {
                return true
            }
        }
        return false
    }

    @Test("纯逻辑统计与诊断引擎仅 import Foundation，无 SwiftUI/UIKit 与未完成对局字段")
    func pureEnginesStayFoundationOnlyAndSpoilerFree() throws {
        let engineFiles = [
            "Sources/KlineTrainerContracts/UI/AnalyticsContent.swift",
            "Sources/KlineTrainerContracts/UI/AnalyticsFormatting.swift",
            "Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnostics.swift"
        ]
        for file in engineFiles {
            let code = try squeezed(file)
            let raw = try rawText(file)
            #expect(code.contains("importFoundation"), "\(file) 必须 import Foundation")
            #expect(!code.contains("importSwiftUI"), "\(file) 不得 import SwiftUI")
            #expect(!code.contains("importUIKit"), "\(file) 不得 import UIKit")
            #expect(!raw.contains("pending_training"), "\(file) 严禁提及 pending_training")
            #expect(!raw.contains("pending_replay"), "\(file) 严禁提及 pending_replay")
            #expect(!containsForceUnwrapOrTryBang(raw), "\(file) 严禁使用 ! 强解包")
        }
    }

    @Test("AppRouter+Analytics 仅调用批量只读查询，不读 pending 表，无强解包")
    func routerAnalyticsStaysSpoilerFreeAndForceUnwrapFree() throws {
        let path = "Sources/KlineTrainerContracts/App/AppRouter+Analytics.swift"
        let code = try squeezed(path)
        let raw = try rawText(path)
        #expect(code.contains("loadTradeOperations("))
        #expect(!raw.contains("pending_training"))
        #expect(!raw.contains("pending_replay"))
        #expect(!containsForceUnwrapOrTryBang(raw))
    }

    @Test("AppRootView 升级多级 NavigationStack(path:) 同时保留 .training 防侧滑返回及既有一致性守卫")
    func appRootViewMultiLevelNavigationPreservesTrainingAndSheetInvariants() throws {
        let path = "Sources/KlineTrainerContracts/App/AppRootView.swift"
        let code = try squeezed(path)
        #expect(code.contains("NavigationStack(path:"))
        #expect(code.contains("AppNavigationDestination"))
        #expect(code.contains(".analytics"))
        #expect(code.contains(".training"))
        #expect(code.contains(".navigationBarBackButtonHidden(true)"))
        #expect(code.contains("onDismiss:"))
        #expect(code.contains("HistoryDialogPresentation.shouldReloadHomeOnSheetDismiss("))
        #expect(!code.contains(".popover("))
    }

    @Test("首页资产卡片挂载战绩分析胶囊入口且不影响设置菜单")
    func homeAssetCardExposesAnalyticsCapsule() throws {
        let path = "Sources/KlineTrainerContracts/UI/HomeAssetCardView.swift"
        let raw = try rawText(path)
        #expect(raw.contains("战绩分析"))
        #expect(raw.contains("onOpenAnalytics"))
    }

    @Test("全部 6 个 Analytics SwiftUI 视图纯 SwiftUI 原生绘制，无 UIKit/Charts 与强解包")
    func allAnalyticsSwiftUIViewsStayPureAndForceUnwrapFree() throws {
        let views = [
            "Sources/KlineTrainerContracts/UI/AnalyticsView.swift",
            "Sources/KlineTrainerContracts/UI/AnalyticsEquityCardView.swift",
            "Sources/KlineTrainerContracts/UI/AnalyticsDistributionCardView.swift",
            "Sources/KlineTrainerContracts/UI/AnalyticsDisciplineCardView.swift",
            "Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnosticsCardView.swift",
            "Sources/KlineTrainerContracts/UI/AnalyticsExtremesCardView.swift",
        ]
        for file in views {
            let code = try squeezed(file)
            let raw = try rawText(file)
            #expect(code.contains("importSwiftUI"), "\(file) 必须 import SwiftUI")
            #expect(!code.contains("importUIKit"), "\(file) 不得 import UIKit")
            #expect(!code.contains("importCharts"), "\(file) 不得引入 Charts")
            #expect(code.contains("HomeSurfaceTheme"), "\(file) 必须使用 HomeSurfaceTheme")
            #expect(!containsForceUnwrapOrTryBang(raw), "\(file) 不得使用 ! 强解包")
        }

        let analyticsViewCode = try squeezed("Sources/KlineTrainerContracts/UI/AnalyticsView.swift")
        #expect(analyticsViewCode.contains(".navigationBarBackButtonHidden(true)"))
        #expect(try squeezed("Sources/KlineTrainerContracts/UI/AnalyticsEquityCardView.swift").contains(".monospacedDigit()"))
        #expect(try squeezed("Sources/KlineTrainerContracts/UI/AnalyticsTradeDiagnosticsCardView.swift").contains(".monospacedDigit()"))
    }
}
