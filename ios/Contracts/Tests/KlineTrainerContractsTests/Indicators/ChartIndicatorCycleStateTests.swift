import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("B2.6 ChartIndicatorCycleState & ChartTapZoneResolver")
struct ChartIndicatorCycleStateTests {

    private func makeConfig(
        enabledMain: [MainIndicatorType],
        mainOrder: [MainIndicatorType] = MainIndicatorType.allCases,
        slots: [[SubChartIndicatorType]] = [[.vol], [.macd], [], []],
        nakedMode: Bool = false
    ) -> ChartIndicatorConfig {
        var main = MainChartIndicatorConfig.default
        main.mainOrder = mainOrder
        for t in MainIndicatorType.allCases {
            main.setMainEnabled(t, enabledMain.contains(t))
        }
        main.nakedMode = nakedMode
        return ChartIndicatorConfig(
            main: main,
            subChartSlots: slots.map { SubChartSlotConfig(items: $0) },
            subChartParams: .default
        )
    }

    @Test("N >= 2 main indicators cycle: AllOverlay -> Ind1 -> Ind2 -> ... -> Naked -> AllOverlay in mainOrder")
    func multiMainCycleOrder() {
        let customOrder: [MainIndicatorType] = [
            .boll, .ema, .ma, .wma, .tema, .hma, .bbi, .sar, .superTrend, .kc, .dc, .env, .vwap
        ]
        let config = makeConfig(enabledMain: [.ma, .boll, .ema], mainOrder: customOrder)
        var cycle = ChartIndicatorCycleState.initial(for: config)
        #expect(cycle.mainMode == .allOverlay)

        cycle.advanceMain(config: config)
        #expect(cycle.mainMode == .single(.boll))
        let effBoll = config.applying(cycleState: cycle)
        #expect(!effBoll.main.nakedMode)
        #expect(effBoll.main.isMainEnabled(.boll))
        #expect(!effBoll.main.isMainEnabled(.ma))
        #expect(!effBoll.main.isMainEnabled(.ema))

        cycle.advanceMain(config: config)
        #expect(cycle.mainMode == .single(.ema))

        cycle.advanceMain(config: config)
        #expect(cycle.mainMode == .single(.ma))

        cycle.advanceMain(config: config)
        #expect(cycle.mainMode == .naked)
        let effNaked = config.applying(cycleState: cycle)
        #expect(effNaked.main.nakedMode == true)

        cycle.advanceMain(config: config)
        #expect(cycle.mainMode == .allOverlay)
        let effAll = config.applying(cycleState: cycle)
        #expect(!effAll.main.nakedMode)
        #expect(effAll.main.isMainEnabled(.ma))
        #expect(effAll.main.isMainEnabled(.boll))
        #expect(effAll.main.isMainEnabled(.ema))
    }

    @Test("N == 1 main indicator simplifies to Single <-> Naked and N == 0 / nakedMode is no-op")
    func singleAndZeroMainCycle() {
        let singleCfg = makeConfig(enabledMain: [.ma])
        var cycle = ChartIndicatorCycleState.initial(for: singleCfg)
        #expect(cycle.mainMode == .single(.ma))

        cycle.advanceMain(config: singleCfg)
        #expect(cycle.mainMode == .naked)
        #expect(singleCfg.applying(cycleState: cycle).main.nakedMode == true)

        cycle.advanceMain(config: singleCfg)
        #expect(cycle.mainMode == .single(.ma))
        #expect(singleCfg.applying(cycleState: cycle).main.nakedMode == false)
        #expect(singleCfg.applying(cycleState: cycle).main.isMainEnabled(.ma))

        let zeroCfg = makeConfig(enabledMain: [])
        var zeroCycle = ChartIndicatorCycleState.initial(for: zeroCfg)
        zeroCycle.advanceMain(config: zeroCfg)
        #expect(zeroCycle.mainMode == .allOverlay)

        let globalNaked = makeConfig(enabledMain: [.ma, .boll], nakedMode: true)
        var globalNakedCycle = ChartIndicatorCycleState.initial(for: globalNaked)
        let before = globalNakedCycle
        globalNakedCycle.advanceMain(config: globalNaked)
        #expect(globalNakedCycle == before)
    }

    @Test("Reconcile converges safely when enabled main indicators or order change")
    func reconcileMainCycleOnConfigChange() {
        let cfg2 = makeConfig(enabledMain: [.ma, .boll])
        var cycle = ChartIndicatorCycleState(mainMode: .single(.boll), subSlotActiveTypes: [.vol, .macd, .none, .none])

        // Removing .boll leaves N == 1 (.ma) -> converges to .single(.ma)
        let cfg1 = makeConfig(enabledMain: [.ma])
        cycle = cycle.reconciled(to: cfg1)
        #expect(cycle.mainMode == .single(.ma))

        // Removing .boll when N == 2 (.ma, .ema) -> converges to .allOverlay
        let cfg2Other = makeConfig(enabledMain: [.ma, .ema])
        var cycleRemoved = ChartIndicatorCycleState(mainMode: .single(.boll), subSlotActiveTypes: [.vol, .macd, .none, .none])
        cycleRemoved = cycleRemoved.reconciled(to: cfg2Other)
        #expect(cycleRemoved.mainMode == .allOverlay)

        // Downgrading N=2 .allOverlay -> N=1 converts .allOverlay to .single(ind1)
        var overlayCycle = ChartIndicatorCycleState.initial(for: cfg2)
        overlayCycle = overlayCycle.reconciled(to: cfg1)
        #expect(overlayCycle.mainMode == .single(.ma))
    }

    @Test("Sub-chart slot cycles independently within slot's multi-select list; count <= 1 is no-op")
    func subChartSlotCycleAndReconcile() {
        let cfg = makeConfig(
            enabledMain: [.ma],
            slots: [[.macd, .vol, .rsi], [.kdj], [.cci, .atr], []]
        )
        var cycle = ChartIndicatorCycleState.initial(for: cfg)
        #expect(cycle.subSlotActiveTypes == [.macd, .kdj, .cci, .none])

        // Slot 0 cycles .macd -> .vol -> .rsi -> .macd
        cycle.advanceSubSlot(0, config: cfg)
        #expect(cycle.subSlotActiveTypes[0] == .vol)
        #expect(cfg.applying(cycleState: cycle).subChartSlots[0].activeType == .vol)

        cycle.advanceSubSlot(0, config: cfg)
        #expect(cycle.subSlotActiveTypes[0] == .rsi)

        cycle.advanceSubSlot(0, config: cfg)
        #expect(cycle.subSlotActiveTypes[0] == .macd)

        // Slot 1 has 1 item -> no-op
        cycle.advanceSubSlot(1, config: cfg)
        #expect(cycle.subSlotActiveTypes[1] == .kdj)

        // Slot 2 cycles .cci <-> .atr without touching slot 0/1
        cycle.advanceSubSlot(2, config: cfg)
        #expect(cycle.subSlotActiveTypes[2] == .atr)
        #expect(cycle.subSlotActiveTypes[0] == .macd)

        // Slot 3 empty -> no-op
        cycle.advanceSubSlot(3, config: cfg)
        #expect(cycle.subSlotActiveTypes[3] == .none)

        // Reconcile when .rsi is removed while currently on .rsi
        cycle.advanceSubSlot(0, config: cfg) // .vol
        cycle.advanceSubSlot(0, config: cfg) // .rsi
        let shrunk = makeConfig(enabledMain: [.ma], slots: [[.macd, .vol], [.kdj], [.cci, .atr], []])
        let reconciled = cycle.reconciled(to: shrunk)
        #expect(reconciled.subSlotActiveTypes[0] == .macd)
    }

    @Test("ChartTapZoneResolver maps tap points to main chart or configured sub-chart slot index")
    func tapZoneResolverMapsCorrectly() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 1000)
        let frames = ChartPanelFrames.split(in: bounds, subChartCount: 2)
        let fakeRange = NonDegenerateRange.make(values: [0, 10])
        // Simulate slot 0 disabled, slot 1 = .kdj (at frames.subCharts[0]), slot 3 = .rsi (at frames.subCharts[1])
        let subCharts = [
            SubChartRenderData(
                slotIndex: 1,
                type: .kdj,
                frame: frames.subCharts[0],
                valueRange: fakeRange,
                zeroLineY: nil,
                referenceLines: [],
                bars: [],
                polylines: [],
                axisLabels: []
            ),
            SubChartRenderData(
                slotIndex: 3,
                type: .rsi,
                frame: frames.subCharts[1],
                valueRange: fakeRange,
                zeroLineY: nil,
                referenceLines: [],
                bars: [],
                polylines: [],
                axisLabels: []
            )
        ]

        #expect(ChartTapZoneResolver.resolve(at: CGPoint(x: 100, y: 200), frames: frames, subCharts: subCharts) == .mainChart)
        #expect(ChartTapZoneResolver.resolve(at: CGPoint(x: 100, y: frames.subCharts[0].midY), frames: frames, subCharts: subCharts) == .subChart(configuredSlotIndex: 1))
        #expect(ChartTapZoneResolver.resolve(at: CGPoint(x: 100, y: frames.subCharts[1].midY), frames: frames, subCharts: subCharts) == .subChart(configuredSlotIndex: 3))
        #expect(ChartTapZoneResolver.resolve(at: CGPoint(x: -5, y: 200), frames: frames, subCharts: subCharts) == nil)
    }

    @Test("TrainingEngine.cycleMainIndicator & cycleSubChartIndicator mutate session state without mutating activePanel or persisted config")
    @MainActor
    func trainingEngineCyclesMainAndSubChartIndependently() {
        let engine = TrainingEngine.preview()
        var config = ChartIndicatorConfig.default
        config.main.setMainEnabled(.ma, true)
        config.main.setMainEnabled(.boll, true)
        config.main.mainOrder = [.ma, .boll] + MainIndicatorType.allCases.filter { $0 != .ma && $0 != .boll }
        config.subChartSlots = [
            SubChartSlotConfig(items: [.vol, .macd]),
            SubChartSlotConfig(),
            SubChartSlotConfig(items: [.kdj, .rsi]),
            SubChartSlotConfig()
        ]
        engine.chartIndicatorConfig = config
        engine.setActivePanel(.upper)

        #expect(engine.indicatorCycleState.mainMode == .allOverlay)
        engine.cycleMainIndicator()
        #expect(engine.indicatorCycleState.mainMode == .single(.ma))
        #expect(engine.effectiveChartIndicatorConfig.main.enabledMainTypesInOrder == [.ma])
        #expect(engine.chartIndicatorConfig.main.enabledMainTypesInOrder == [.ma, .boll])

        engine.cycleMainIndicator()
        #expect(engine.indicatorCycleState.mainMode == .single(.boll))
        engine.cycleMainIndicator()
        #expect(engine.indicatorCycleState.mainMode == .naked)
        #expect(engine.chartIndicatorConfig.main.nakedMode == false)
        engine.cycleMainIndicator()
        #expect(engine.indicatorCycleState.mainMode == .allOverlay)

        engine.cycleSubChartIndicator(configuredSlotIndex: 2)
        #expect(engine.indicatorCycleState.subSlotActiveTypes[2] == .rsi)
        #expect(engine.effectiveChartIndicatorConfig.subChartSlots[2].activeType == .rsi)
        #expect(engine.chartIndicatorConfig.subChartSlots[2].activeType == .kdj)
        #expect(engine.activePanel == .upper)
    }
}
