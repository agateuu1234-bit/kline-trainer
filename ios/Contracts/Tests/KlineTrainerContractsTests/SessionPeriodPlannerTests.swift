import Foundation
import Testing
@testable import KlineTrainerContracts

struct SessionPeriodPlannerTests {

    private func makeCandles(_ periods: [Period]) -> [Period: [KLineCandle]] {
        var result: [Period: [KLineCandle]] = [:]
        for period in periods {
            result[period] = [
                KLineCandle(
                    period: period, datetime: 1, open: 10, high: 11, low: 9, close: 10.5,
                    volume: 100, amount: nil, ma66: nil,
                    bollUpper: nil, bollMid: nil, bollLower: nil,
                    macdDiff: nil, macdDea: nil, macdBar: nil,
                    globalIndex: 0, endGlobalIndex: 0
                )
            ]
        }
        return result
    }

    private var allNineCandles: [Period: [KLineCandle]] {
        makeCandles(PeriodPaneConfig.allPeriodsSmallToLarge)
    }

    private var v2Candles: [Period: [KLineCandle]] {
        makeCandles([.m3, .m15, .m60, .daily, .weekly, .monthly])
    }

    @Test("PaneDisplayMode encodes and decodes dual and single cases cleanly")
    func paneDisplayModeCodable() throws {
        let cases: [PaneDisplayMode] = [.dual, .single(.upper), .single(.lower)]
        for mode in cases {
            let data = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(PaneDisplayMode.self, from: data)
            #expect(decoded == mode)
        }
        let singleUpperData = try JSONEncoder().encode(PaneDisplayMode.single(.upper))
        let dict = try JSONSerialization.jsonObject(with: singleUpperData) as? [String: Any]
        #expect(dict?["kind"] as? String == "single")
        #expect(dict?["panel"] as? String == "upper")
    }

    @Test("v2 dataset filters missing 1m/5m/30m while preserving user custom relative order")
    func v2DegradationPreservesCustomOrder() {
        let userCustomLargeToSmall = PeriodPaneConfig.allPeriodsLargeToSmall
        let available = SessionPeriodPlanner.availableOrder(from: userCustomLargeToSmall, allCandles: v2Candles)
        #expect(available == [.monthly, .weekly, .daily, .m60, .m15, .m3])
    }

    @Test("pairForReturningToDual respects edges, return side, reversed orders, and single-period nil guard")
    func pairForReturningToDualRules() {
        let order: [Period] = [.monthly, .daily, .m60, .m15]
        // First index always pairs (0, 1) on .upper
        let first = SessionPeriodPlanner.pairForReturningToDual(currentPeriod: .monthly, preferredSide: .lower, order: order)
        #expect(first?.pair == PeriodPair(upper: .monthly, lower: .daily))
        #expect(first?.landedPanel == .upper)

        // Last index always pairs (n-2, n-1) on .lower
        let last = SessionPeriodPlanner.pairForReturningToDual(currentPeriod: .m15, preferredSide: .upper, order: order)
        #expect(last?.pair == PeriodPair(upper: .m60, lower: .m15))
        #expect(last?.landedPanel == .lower)

        // Middle honors preferredSide == .upper vs .lower
        let midUpper = SessionPeriodPlanner.pairForReturningToDual(currentPeriod: .daily, preferredSide: .upper, order: order)
        #expect(midUpper?.pair == PeriodPair(upper: .daily, lower: .m60))
        #expect(midUpper?.landedPanel == .upper)

        let midLower = SessionPeriodPlanner.pairForReturningToDual(currentPeriod: .daily, preferredSide: .lower, order: order)
        #expect(midLower?.pair == PeriodPair(upper: .monthly, lower: .daily))
        #expect(midLower?.landedPanel == .lower)

        // < 2 periods returns nil
        #expect(SessionPeriodPlanner.pairForReturningToDual(currentPeriod: .daily, preferredSide: .upper, order: [.daily]) == nil)
    }

    @Test("resolveInitialSessionState handles fresh dual, fresh single, <2 available, legacy nil resume, and D1 saved resume")
    func resolveInitialSessionStateAllPaths() {
        // 1. Fresh dual with v2 filtering
        let allNineCfg = PeriodPaneConfig.default.resetAllNine()
        let freshDual = SessionPeriodPlanner.resolveInitialSessionState(
            config: allNineCfg,
            allCandles: v2Candles,
            savedPending: nil,
            isResume: false,
            fallbackUpper: .m60,
            fallbackLower: .daily
        )
        #expect(freshDual.state.paneMode == .dual)
        #expect(freshDual.state.activePanel == .lower)
        #expect(freshDual.state.periodOrder == [.m3, .m15, .m60, .daily, .weekly, .monthly])
        #expect(freshDual.upper == .m60)
        #expect(freshDual.lower == .daily)

        // 2. Fresh single deterministic hidden lower
        var singleCfg = PeriodPaneConfig(
            enabledOrder: [.m15, .m60, .daily],
            defaultPaneMode: .single,
            defaultDualPair: PeriodPair(upper: .m60, lower: .daily),
            defaultSinglePeriod: .daily
        )
        let freshSingle = SessionPeriodPlanner.resolveInitialSessionState(
            config: singleCfg,
            allCandles: allNineCandles,
            savedPending: nil,
            isResume: false,
            fallbackUpper: .m60,
            fallbackLower: .daily
        )
        #expect(freshSingle.state.paneMode == .single(.upper))
        #expect(freshSingle.state.activePanel == .upper)
        #expect(freshSingle.state.singlePaneReturnSide == .upper)
        #expect(freshSingle.upper == .daily)
        #expect(freshSingle.lower == .m60)

        // 3. Only 1 non-empty candle period forces .single(.upper)
        singleCfg.defaultPaneMode = .dual
        let onlyOne = SessionPeriodPlanner.resolveInitialSessionState(
            config: singleCfg,
            allCandles: makeCandles([.weekly]),
            savedPending: nil,
            isResume: false,
            fallbackUpper: .m60,
            fallbackLower: .daily
        )
        #expect(onlyOne.state.paneMode == .single(.upper))
        #expect(onlyOne.state.periodOrder == [.weekly])
        #expect(onlyOne.upper == .weekly)
        #expect(onlyOne.lower == .weekly)

        // 4. Legacy resume (isResume == true, savedPending == nil) keeps unpaired fallback cleanly in .dual
        let legacyUnpaired = SessionPeriodPlanner.resolveInitialSessionState(
            config: PeriodPaneConfig.default,
            allCandles: v2Candles,
            savedPending: nil,
            isResume: true,
            fallbackUpper: .m3,
            fallbackLower: .monthly
        )
        #expect(legacyUnpaired.state.paneMode == .dual)
        #expect(legacyUnpaired.upper == .m3)
        #expect(legacyUnpaired.lower == .monthly)

        // 5. D1 resume restores exact saved order, single mode, active panel, and return side
        let saved = SessionPeriodPaneState(
            periodOrder: [.weekly, .daily, .m15],
            paneMode: .single(.lower),
            activePanel: .lower,
            singlePaneReturnSide: .lower
        )
        let d1Resume = SessionPeriodPlanner.resolveInitialSessionState(
            config: PeriodPaneConfig.default,
            allCandles: v2Candles,
            savedPending: saved,
            isResume: true,
            fallbackUpper: .daily,
            fallbackLower: .m15
        )
        #expect(d1Resume.state == saved)
        #expect(d1Resume.upper == .daily)
        #expect(d1Resume.lower == .m15)
    }

    @Test("stepDual and stepSingle follow custom order and return nil cleanly at boundaries or non-adjacent pairs")
    func stepDualAndSingle() {
        let customOrder: [Period] = [.monthly, .daily, .m15, .m3]
        // Swiping up (.toLarger in gesture mapper = +1 along order) moves right along customOrder
        let nextDual = SessionPeriodPlanner.stepDual(
            currentUpper: .monthly,
            currentLower: .daily,
            direction: .toLarger,
            order: customOrder,
            allCandles: v2Candles
        )
        #expect(nextDual == PeriodPair(upper: .daily, lower: .m15))

        // Boundary returns nil
        #expect(SessionPeriodPlanner.stepDual(
            currentUpper: .monthly,
            currentLower: .daily,
            direction: .toSmaller,
            order: customOrder,
            allCandles: v2Candles
        ) == nil)
        #expect(SessionPeriodPlanner.stepDual(
            currentUpper: .m15,
            currentLower: .m3,
            direction: .toLarger,
            order: customOrder,
            allCandles: v2Candles
        ) == nil)

        // Non-adjacent pair returns nil (strict no-op)
        #expect(SessionPeriodPlanner.stepDual(
            currentUpper: .monthly,
            currentLower: .m3,
            direction: .toLarger,
            order: customOrder,
            allCandles: v2Candles
        ) == nil)

        // Single step
        #expect(SessionPeriodPlanner.stepSingle(
            current: .daily,
            direction: .toLarger,
            order: customOrder,
            allCandles: v2Candles
        ) == .m15)
        #expect(SessionPeriodPlanner.stepSingle(
            current: .m3,
            direction: .toLarger,
            order: customOrder,
            allCandles: v2Candles
        ) == nil)
    }
}
