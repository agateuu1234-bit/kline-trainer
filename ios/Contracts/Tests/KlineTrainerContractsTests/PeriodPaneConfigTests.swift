import Foundation
import Testing
@testable import KlineTrainerContracts

struct PeriodPaneConfigTests {

    @Test("Default configuration uses 6 common periods in small-to-large order, dual 60m/daily, single daily")
    func defaultConfiguration() {
        let cfg = PeriodPaneConfig.default
        #expect(cfg.enabledOrder == [.m3, .m15, .m60, .daily, .weekly, .monthly])
        #expect(cfg.defaultPaneMode == .dual)
        #expect(cfg.defaultDualPair == PeriodPair(upper: .m60, lower: .daily))
        #expect(cfg.defaultSinglePeriod == .daily)
        #expect(PeriodPaneConfig.allPeriodsSmallToLarge == [.m1, .m3, .m5, .m15, .m30, .m60, .daily, .weekly, .monthly])
        #expect(PeriodPaneConfig.allPeriodsLargeToSmall == [.monthly, .weekly, .daily, .m60, .m30, .m15, .m5, .m3, .m1])
    }

    @Test("Toggling enforces minimum 2 enabled periods and blocks with Chinese notice")
    func togglingMinTwoGuard() {
        let two = PeriodPaneConfig(
            enabledOrder: [.m60, .daily],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .m60, lower: .daily),
            defaultSinglePeriod: .daily
        )
        let blocked = two.toggling(.daily)
        #expect(blocked.blockedReason == "至少保留 2 个周期")
        #expect(blocked.config == two)

        let three = two.toggling(.m15)
        #expect(three.blockedReason == nil)
        #expect(three.config.enabledOrder == [.m60, .daily, .m15])

        let removed = three.config.toggling(.m60)
        #expect(removed.blockedReason == nil)
        #expect(removed.config.enabledOrder == [.daily, .m15])
    }

    @Test("Moving reorders enabled periods cleanly and produces custom adjacent pairs including large-to-small")
    func movingAndAdjacentPairs() {
        let cfg = PeriodPaneConfig.default.sortedLargeToSmall()
        #expect(cfg.enabledOrder == PeriodPaneConfig.allPeriodsLargeToSmall)
        #expect(cfg.adjacentPairs.first == PeriodPair(upper: .monthly, lower: .weekly))
        #expect(cfg.adjacentPairs.last == PeriodPair(upper: .m3, lower: .m1))

        let base = PeriodPaneConfig(
            enabledOrder: [.m15, .m60, .daily],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .m60, lower: .daily),
            defaultSinglePeriod: .daily
        )
        let moved = base.moving(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(moved.enabledOrder == [.daily, .m15, .m60])
        #expect(moved.adjacentPairs == [
            PeriodPair(upper: .daily, lower: .m15),
            PeriodPair(upper: .m15, lower: .m60),
        ])
    }

    @Test("Quick presets populate all 9, common preset, small-to-large, and large-to-small")
    func quickPresets() {
        let custom = PeriodPaneConfig(
            enabledOrder: [.weekly, .m5, .daily],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .weekly, lower: .m5),
            defaultSinglePeriod: .m5
        )
        #expect(custom.sortedSmallToLarge().enabledOrder == [.m5, .daily, .weekly])
        #expect(custom.sortedLargeToSmall().enabledOrder == PeriodPaneConfig.allPeriodsLargeToSmall)
        #expect(custom.resetAllNine().enabledOrder == PeriodPaneConfig.allPeriodsSmallToLarge)
        #expect(custom.resetCommonPreset().enabledOrder == PeriodPaneConfig.commonPreset)
    }

    @Test("Reconcile emits gentle notice when default dual pair or single period is invalidated by edit")
    func reconcileFallbackNotices() {
        let prevDual = PeriodPaneConfig(
            enabledOrder: [.m15, .m60, .daily, .weekly],
            defaultPaneMode: .dual,
            defaultDualPair: PeriodPair(upper: .m60, lower: .daily),
            defaultSinglePeriod: .daily
        )
        // Reorder so 60m and daily are no longer adjacent
        let moved = prevDual.moving(fromOffsets: IndexSet(integer: 1), toOffset: 4)
        let dualRes = PeriodPaneConfig.reconcile(afterEditing: prevDual, candidate: moved)
        #expect(dualRes.fallbackNotice != nil)
        #expect(dualRes.config.adjacentPairs.contains(dualRes.config.defaultDualPair))

        let prevSingle = PeriodPaneConfig(
            enabledOrder: [.m15, .m60, .daily],
            defaultPaneMode: .single,
            defaultDualPair: PeriodPair(upper: .m60, lower: .daily),
            defaultSinglePeriod: .daily
        )
        let toggled = prevSingle.toggling(.daily).config
        let singleRes = PeriodPaneConfig.reconcile(afterEditing: prevSingle, candidate: toggled)
        #expect(singleRes.fallbackNotice != nil)
        #expect(singleRes.config.enabledOrder.contains(singleRes.config.defaultSinglePeriod))

        // Unchanged defaults produce nil notice
        let stableCandidate = prevDual.toggling(.m5).config
        let noNotice = PeriodPaneConfig.reconcile(afterEditing: prevDual, candidate: stableCandidate)
        #expect(noNotice.fallbackNotice == nil)
        #expect(noNotice.config.defaultDualPair == PeriodPair(upper: .m60, lower: .daily))
    }

    @Test("Tolerant JSON encode and decode handles nil, malformed JSON, duplicates, and partial corruption")
    func tolerantJsonRoundtripAndFallbacks() {
        let custom = PeriodPaneConfig(
            enabledOrder: [.monthly, .daily, .m15, .m1],
            defaultPaneMode: .single,
            defaultDualPair: PeriodPair(upper: .monthly, lower: .daily),
            defaultSinglePeriod: .m15
        )
        let encoded = custom.encodeJSONString()
        #expect(encoded != nil)
        let decoded = PeriodPaneConfig.decodeTolerant(from: encoded)
        #expect(decoded == custom)

        // Nil / empty / malformed
        #expect(PeriodPaneConfig.decodeTolerant(from: nil) == .default)
        #expect(PeriodPaneConfig.decodeTolerant(from: "   ") == .default)
        #expect(PeriodPaneConfig.decodeTolerant(from: "{bad json") == .default)
        #expect(PeriodPaneConfig.decodeTolerant(from: "[]") == .default)

        // Partial valid JSON with duplicates & invalid dual pair falls back safely per field
        let partial = """
        {"schemaVersion":1,"enabledOrder":["5m","5m","bad","15m","1m"],"defaultPaneMode":"bogus","defaultDualPair":{"upper":"monthly","lower":"weekly"},"defaultSinglePeriod":"15m"}
        """
        let partialDecoded = PeriodPaneConfig.decodeTolerant(from: partial)
        #expect(partialDecoded.enabledOrder == [.m5, .m15, .m1])
        #expect(partialDecoded.defaultPaneMode == .dual)
        #expect(partialDecoded.adjacentPairs.contains(partialDecoded.defaultDualPair))
        #expect(partialDecoded.defaultSinglePeriod == .m15)
    }
}
