import CoreGraphics
import Testing
@testable import KlineTrainerContracts

struct AdaptiveLayoutPolicyTests {
    @Test func homeLayoutModeMatchesResponsiveWidthBreakpoints() {
        #expect(HomeLayoutMetrics.mode(forWidth: 0) == .compactSingleColumn)
        #expect(HomeLayoutMetrics.mode(forWidth: 320) == .compactSingleColumn)
        #expect(HomeLayoutMetrics.mode(forWidth: 393) == .compactSingleColumn)
        #expect(HomeLayoutMetrics.mode(forWidth: 699) == .compactSingleColumn)
        #expect(HomeLayoutMetrics.mode(forWidth: 699).contentMaxWidth == nil)

        #expect(HomeLayoutMetrics.mode(forWidth: 700) == .centeredSingleColumn(maxWidth: 700))
        #expect(HomeLayoutMetrics.mode(forWidth: 744) == .centeredSingleColumn(maxWidth: 700))
        #expect(HomeLayoutMetrics.mode(forWidth: 959) == .centeredSingleColumn(maxWidth: 700))
        #expect(HomeLayoutMetrics.mode(forWidth: 744).contentMaxWidth == 700)

        #expect(HomeLayoutMetrics.mode(forWidth: 960) == .centeredSingleColumn(maxWidth: 840))
        #expect(HomeLayoutMetrics.mode(forWidth: 1133) == .centeredSingleColumn(maxWidth: 840))
        #expect(HomeLayoutMetrics.mode(forWidth: 1366) == .centeredSingleColumn(maxWidth: 840))
        #expect(HomeLayoutMetrics.mode(forWidth: 1133).contentMaxWidth == 840)
    }

    @Test func analyticsGridColumnsSwitchAt760pt() {
        #expect(AnalyticsLayoutMetrics.gridColumns(forWidth: 0) == 1)
        #expect(AnalyticsLayoutMetrics.gridColumns(forWidth: 320) == 1)
        #expect(AnalyticsLayoutMetrics.gridColumns(forWidth: 393) == 1)
        #expect(AnalyticsLayoutMetrics.gridColumns(forWidth: 744) == 1)
        #expect(AnalyticsLayoutMetrics.gridColumns(forWidth: 759) == 1)
        #expect(AnalyticsLayoutMetrics.gridColumns(forWidth: 760) == 2)
        #expect(AnalyticsLayoutMetrics.gridColumns(forWidth: 834) == 2)
        #expect(AnalyticsLayoutMetrics.gridColumns(forWidth: 1133) == 2)
        #expect(AnalyticsLayoutMetrics.gridColumns(forWidth: 1366) == 2)
        #expect(AnalyticsLayoutMetrics.maxContentWidth == 1160)
    }

    @Test func settlementLayoutModeMatchesResponsiveWidthBreakpoints() {
        #expect(SettlementLayoutMetrics.mode(forWidth: 320) == .compactSingleColumn)
        #expect(SettlementLayoutMetrics.mode(forWidth: 393) == .compactSingleColumn)
        #expect(SettlementLayoutMetrics.mode(forWidth: 599) == .compactSingleColumn)
        #expect(SettlementLayoutMetrics.mode(forWidth: 600) == .centeredSingleColumn(maxWidth: 640))
        #expect(SettlementLayoutMetrics.mode(forWidth: 744) == .centeredSingleColumn(maxWidth: 640))
        #expect(SettlementLayoutMetrics.mode(forWidth: 779) == .centeredSingleColumn(maxWidth: 640))
        #expect(SettlementLayoutMetrics.mode(forWidth: 780) == .twoColumn(spacing: 24))
        #expect(SettlementLayoutMetrics.mode(forWidth: 1024) == .twoColumn(spacing: 24))

        #expect(SettlementLayoutMetrics.confirmButtonMaxWidth(forWidth: 393) == nil)
        #expect(SettlementLayoutMetrics.confirmButtonMaxWidth(forWidth: 599) == nil)
        #expect(SettlementLayoutMetrics.confirmButtonMaxWidth(forWidth: 600) == 420)
        #expect(SettlementLayoutMetrics.confirmButtonMaxWidth(forWidth: 1024) == 420)
    }

    @Test func adaptiveSheetSizingClampsSafelyToWindowBounds() {
        let largePad = CGSize(width: 1366, height: 1024)
        #expect(AdaptiveSheetSizing.preferredSize(for: .settings, windowSize: largePad) == CGSize(width: 720, height: 760))
        #expect(AdaptiveSheetSizing.preferredSize(for: .cacheManagement, windowSize: largePad) == CGSize(width: 680, height: 700))
        #expect(AdaptiveSheetSizing.preferredSize(for: .periodQuick, windowSize: largePad) == CGSize(width: 600, height: 620))
        #expect(AdaptiveSheetSizing.preferredSize(for: .indicatorQuick, windowSize: largePad) == CGSize(width: 700, height: 680))
        #expect(AdaptiveSheetSizing.preferredSize(for: .settlement, windowSize: largePad) == CGSize(width: 760, height: 740))

        let tightSplit = CGSize(width: 500, height: 600)
        let clampedSettings = AdaptiveSheetSizing.preferredSize(for: .settings, windowSize: tightSplit)
        #expect(clampedSettings.width <= tightSplit.width * 0.90)
        #expect(clampedSettings.height <= tightSplit.height * 0.90)
        #expect(clampedSettings == CGSize(width: 450, height: 540))

        let nilWindow = AdaptiveSheetSizing.preferredSize(for: .settings, windowSize: nil)
        #expect(nilWindow == CGSize(width: 720, height: 760))
        #expect(AdaptiveSheetSizing.usesPresentationDetents(for: .phone) == true)
        #expect(AdaptiveSheetSizing.usesPresentationDetents(for: .padOrDesktop) == false)
    }

    @Test func optimisticDisplayModeStateSwitchesImmediatelyAndProtectsLatestSelection() {
        var state = OptimisticDisplayModeState(initialMode: .system)
        #expect(state.selectedMode == .system)
        #expect(state.select(.system) == nil)

        let t1 = state.select(.dark)
        #expect(t1 != nil)
        #expect(state.selectedMode == .dark)

        // Rapid second switch supersedes first task's failure rollback.
        let t2 = state.select(.light)
        #expect(t2 != nil)
        #expect(state.selectedMode == .light)

        if let t1 {
            state.failAndRollbackIfLatest(token: t1, storeMode: .system)
        }
        #expect(state.selectedMode == .light)

        // External store lag does not overwrite an in-flight selection.
        state.syncFromStore(.system)
        #expect(state.selectedMode == .light)

        // Latest failure rolls back cleanly to authoritative store value.
        if let t2 {
            state.failAndRollbackIfLatest(token: t2, storeMode: .system)
        }
        #expect(state.selectedMode == .system)
    }
}
