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

    @Test("Large-to-small preset reverses enabled set only without force-enabling disabled periods")
    func largeToSmallPreservesEnabledSubset() {
        let subset = PeriodPaneConfig(
            enabledOrder: [.m5, .m60, .daily],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .m60, lower: .daily),
            defaultSinglePeriod: .daily
        )
        let sorted = SettingsPeriodPaneContent.applyPreset(.largeToSmall, to: subset)
        #expect(sorted.config.enabledOrder == [.daily, .m60, .m5])
        #expect(SettingsPeriodPaneContent.disabledPeriods(for: sorted.config).count == 6)

        let allNine = SettingsPeriodPaneContent.applyPreset(.allNine, to: subset)
        #expect(allNine.config.enabledOrder == PeriodPaneConfig.allPeriodsSmallToLarge)
        #expect(SettingsPeriodPaneContent.disabledPeriods(for: allNine.config).isEmpty)
    }

    @Test("Quick sheet helper disables unavailable v2 periods and filters presets safely")
    func quickSheetV2FilteringHelpers() {
        let v2Available: Set<Period> = [.m3, .m15, .m60, .daily, .weekly, .monthly]
        let missing = TrainingPeriodQuickSheetContent.unavailablePeriods(availableInSet: v2Available)
        #expect(missing == [.m1, .m5, .m30])

        let preset = TrainingPeriodQuickSheetContent.applyPreset(
            .commonPreset,
            enabledOrder: [.weekly, .daily, .m60],
            availableInSet: v2Available
        )
        #expect(!preset.contains(.m5))
        #expect(!preset.contains(.m30))
        #expect(!preset.contains(.m1))
    }
}
