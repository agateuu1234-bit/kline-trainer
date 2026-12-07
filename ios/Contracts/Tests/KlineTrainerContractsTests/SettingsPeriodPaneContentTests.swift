// ios/Contracts/Tests/KlineTrainerContractsTests/SettingsPeriodPaneContentTests.swift

import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("SettingsPeriodPaneContentTests")
struct SettingsPeriodPaneContentTests {

    @Test("Summary subtitle formats dual pair and single period cleanly")
    func summarySubtitleFormatting() {
        let dualCfg = PeriodPaneConfig.default
        #expect(SettingsPeriodPaneContent.summarySubtitle(for: dualCfg) == "双屏 · 60分 / 日线")

        var singleCfg = PeriodPaneConfig.default
        singleCfg.defaultPaneMode = .single
        singleCfg.defaultSinglePeriod = .weekly
        #expect(SettingsPeriodPaneContent.summarySubtitle(for: singleCfg) == "单屏 · 周线")
    }

    @Test("Disabling down to 1 period is rejected with minimum-2 toast message")
    func minTwoToastRejection() {
        let twoOnly = PeriodPaneConfig(
            enabledOrder: [.m60, .daily],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .m60, lower: .daily),
            defaultSinglePeriod: .daily
        )
        let res = SettingsPeriodPaneContent.togglePeriod(.m60, in: twoOnly)
        #expect(res.config == twoOnly.normalized())
        #expect(res.toastMessage == PeriodPaneConfig.minimumEnabledBlockedMessage)
    }

    @Test("Removing active default period emits gentle fallback notice and repairs defaults")
    func fallbackNoticeOnDisable() {
        var singleCfg = PeriodPaneConfig(
            enabledOrder: [.m15, .m60, .daily],
            defaultPaneMode: .single,
            defaultDualPair: PeriodPair(upper: .m15, lower: .m60),
            defaultSinglePeriod: .m15
        )
        let singleRes = SettingsPeriodPaneContent.togglePeriod(.m15, in: singleCfg)
        #expect(singleRes.config.enabledOrder == [.m60, .daily])
        #expect(singleRes.config.defaultSinglePeriod == .daily)
        #expect(singleRes.toastMessage == "默认单屏周期已自动调整为 日线")

        singleCfg.defaultPaneMode = .dual
        singleCfg.defaultDualPair = PeriodPair(upper: .m15, lower: .m60)
        let dualRes = SettingsPeriodPaneContent.togglePeriod(.m15, in: singleCfg)
        #expect(dualRes.config.defaultDualPair == PeriodPair(upper: .m60, lower: .daily))
        #expect(dualRes.toastMessage == "默认双屏组合已自动调整为 60分 / 日线")
    }

    @Test("PeriodListRowID separates enabled, disabled, and unavailable buckets for identical Period")
    func periodListRowIDDistinctBuckets() {
        let enabled = PeriodListRowID(bucket: .enabled, period: .m5)
        let disabled = PeriodListRowID(bucket: .disabled, period: .m5)
        let unavailable = PeriodListRowID(bucket: .unavailable, period: .m5)
        #expect(enabled != disabled)
        #expect(disabled != unavailable)
        #expect(Set([enabled, disabled, unavailable]).count == 3)
    }

    @Test("Quick sheet helper filters unavailable v2 periods and enforces toggle guards")
    func quickSheetV2FilteringHelpers() {
        let v2Available: Set<Period> = [.m3, .m15, .m60, .daily, .weekly, .monthly]
        let missing = TrainingPeriodQuickSheetContent.unavailablePeriods(availableInSet: v2Available)
        #expect(missing == [.m1, .m5, .m30])

        let disabled = TrainingPeriodQuickSheetContent.disabledAvailablePeriods(
            enabledOrder: [.weekly, .daily, .m60],
            availableInSet: v2Available
        )
        #expect(disabled == [.m3, .m15, .monthly])

        let blocked = TrainingPeriodQuickSheetContent.togglePeriod(
            .m5,
            enabledOrder: [.m60, .daily],
            availableInSet: v2Available
        )
        #expect(blocked.nextOrder == [.m60, .daily])
        #expect(blocked.toastMessage == "当前训练组无数据")
    }

    @Test("D1.5: Period settings and quick sheet remove presets/mode switch, update title+icon, and separate sections")
    func periodListsSeparateSectionsAndRemovePresetsSourceGuard() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let panelCode = try String(
            contentsOf: root.appendingPathComponent("Sources/KlineTrainerContracts/UI/SettingsPanel.swift"),
            encoding: .utf8
        )
        let settingsCode = try String(
            contentsOf: root.appendingPathComponent("Sources/KlineTrainerContracts/UI/SettingsPeriodPaneView.swift"),
            encoding: .utf8
        )
        let quickSheetCode = try String(
            contentsOf: root.appendingPathComponent("Sources/KlineTrainerContracts/UI/TrainingPeriodQuickSheet.swift"),
            encoding: .utf8
        )
        for forbidden in ["小→大", "大→小", "全 9 周期", "常用预设", "全可用", "presetStrip", "func applyPreset("] {
            #expect(!settingsCode.contains(forbidden))
            #expect(!quickSheetCode.contains(forbidden))
        }
        #expect(panelCode.contains("Text(\"周期与视图\")"))
        #expect(panelCode.contains("systemName: \"timer\""))
        #expect(!panelCode.contains("周期与单双屏"))
        #expect(settingsCode.contains(".navigationTitle(\"周期与视图\")"))
        #expect(!settingsCode.contains("周期与单双屏"))
        #expect(settingsCode.contains("PeriodListRowID(bucket: .enabled, period:"))
        #expect(settingsCode.contains("PeriodListRowID(bucket: .disabled, period:"))
        #expect(settingsCode.contains(".onMove"))

        #expect(!quickSheetCode.contains("本局模式"))
        #expect(!quickSheetCode.contains("setSessionLayoutMode"))
        #expect(quickSheetCode.contains("PeriodListRowID(bucket: .enabled, period:"))
        #expect(quickSheetCode.contains("PeriodListRowID(bucket: .disabled, period:"))
        #expect(quickSheetCode.contains("PeriodListRowID(bucket: .unavailable, period:"))
    }
}
