import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("WP-A6 Per-Orientation x Row-Count SubChartCapacityPolicy")
struct PadSubChartCapacityTests {

    @Test("All 6 orientation x row groups override auto on iPad when explicitly configured 0...4")
    func manualLimitsAcrossSixGroups() {
        var config = PadSubChartCapacityConfig.default
        config.portrait1Row = .zero
        config.portrait2Rows = .four
        config.portrait3Rows = .three
        config.landscape1Row = .one
        config.landscape2Rows = .two
        config.landscape3Rows = .four

        // Portrait 1 row (.single or 1x2)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .single(.upper),
            orientation: .portrait,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 900,
            customConfig: config,
            dualPaneAxis: .vertical
        ) == 0)

        // Portrait 2 rows (.dual vertical or 2x2)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .multiGrid(.grid2x2),
            orientation: .portrait,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 200,
            customConfig: config,
            dualPaneAxis: .vertical
        ) == 4)

        // Portrait 3 rows (3x2 / 3x3)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .multiGrid(.grid3x2),
            orientation: .portrait,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 190,
            customConfig: config,
            dualPaneAxis: .vertical
        ) == 3)

        // Landscape 1 row (.dual horizontal or 1x2)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .dual,
            orientation: .landscape,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 700,
            customConfig: config,
            dualPaneAxis: .horizontal
        ) == 1)

        // Landscape 2 rows (2x3)
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .multiGrid(.grid2x3),
            orientation: .landscape,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 310,
            customConfig: config,
            dualPaneAxis: .horizontal
        ) == 2)

        // Landscape 3 rows (3x3) even with compact cell height
        #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
            paneMode: .multiGrid(.grid3x3),
            orientation: .landscape,
            formFactor: .largeTabletOrDesktop,
            panelHeight: 180,
            customConfig: config,
            dualPaneAxis: .horizontal
        ) == 4)
    }

    @Test("Auto preference preserves WP-A5 height-based dynamic degradation verbatim")
    func autoPreservesDynamicDegradation() {
        let config = PadSubChartCapacityConfig.default
        let heights: [CGFloat] = [180, 220, 300, 380, 440]
        for orientation in [SubChartCapacityPolicy.ScreenOrientation.portrait, .landscape] {
            for template in MultiGridTemplate.allCases {
                for h in heights {
                    let expected = SubChartCapacityPolicy.maxVisibleSubCharts(
                        paneMode: .multiGrid(template),
                        orientation: orientation,
                        formFactor: .largeTabletOrDesktop,
                        panelHeight: h
                    )
                    let actual = SubChartCapacityPolicy.maxVisibleSubCharts(
                        paneMode: .multiGrid(template),
                        orientation: orientation,
                        formFactor: .largeTabletOrDesktop,
                        panelHeight: h,
                        customConfig: config
                    )
                    #expect(actual == expected)
                }
            }
        }
    }

    @Test("iPhone compactPhone completely ignores PadSubChartCapacityConfig (100% zero regression)")
    func iPhoneIgnoresPadSubChartConfig() {
        let extremeZero = PadSubChartCapacityConfig(
            portrait1Row: .zero, portrait2Rows: .zero, portrait3Rows: .zero,
            landscape1Row: .zero, landscape2Rows: .zero, landscape3Rows: .zero
        )
        let extremeFour = PadSubChartCapacityConfig(
            portrait1Row: .four, portrait2Rows: .four, portrait3Rows: .four,
            landscape1Row: .four, landscape2Rows: .four, landscape3Rows: .four
        )

        for cfg in [extremeZero, extremeFour] {
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .single(.upper),
                orientation: .portrait,
                formFactor: .compactPhone,
                panelHeight: 600,
                customConfig: cfg,
                dualPaneAxis: .vertical
            ) == 4)
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .portrait,
                formFactor: .compactPhone,
                panelHeight: 300,
                customConfig: cfg,
                dualPaneAxis: .vertical
            ) == 2)
            #expect(SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .landscape,
                formFactor: .compactPhone,
                panelHeight: 300,
                customConfig: cfg,
                dualPaneAxis: .horizontal
            ) == 2)
        }
    }

    @Test("RenderStateBuilder fallback respects formFactorOverride and orientationOverride for iPad single/dual")
    @MainActor
    func renderStateBuilderSingleDualRespectsFormFactorOverride() {
        let now: Int64 = 1_700_000_000
        let count = 120
        let m1Candles = (0..<count).map { i in
            KLineCandle(
                period: .m1,
                datetime: now + Int64(i) * 60,
                open: 100, high: 104, low: 96, close: 101, volume: 1000,
                amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: i, endGlobalIndex: i
            )
        }
        let dailyCandles = (0..<count).map { i in
            KLineCandle(
                period: .daily,
                datetime: now + Int64(i) * 86400,
                open: 100, high: 104, low: 96, close: 101, volume: 1000,
                amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: nil, endGlobalIndex: i
            )
        }
        let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
        let engine = TrainingEngine(
            flow: NormalFlow(fees: fees, maxTick: count - 1),
            allCandles: [.m1: m1Candles, .daily: dailyCandles],
            maxTick: count - 1,
            initialTick: count - 1,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .daily],
            initialPaneMode: .single(.upper)
        )
        var subConfig = ChartIndicatorConfig.default
        subConfig.setSubChartSlot(0, items: [.vol])
        subConfig.setSubChartSlot(1, items: [.macd])
        subConfig.setSubChartSlot(2, items: [.rsi])
        engine.chartIndicatorConfig = subConfig
        engine.padSubChartCapacityConfig = PadSubChartCapacityConfig(landscape1Row: .zero)

        let padSingleZero = RenderStateBuilder.make(
            engine: engine,
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 900, height: 600),
            crosshairInput: CrosshairRenderInput(),
            options: RenderBuildOptions(
                formFactorOverride: .largeTabletOrDesktop,
                orientationOverride: .landscape
            )
        )
        #expect(!padSingleZero.visibleCandles.isEmpty)
        #expect(padSingleZero.frames.subCharts.isEmpty)

        let phoneSingle = RenderStateBuilder.make(
            engine: engine,
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 900, height: 600),
            crosshairInput: CrosshairRenderInput(),
            options: RenderBuildOptions(
                formFactorOverride: .compactPhone,
                orientationOverride: .landscape
            )
        )
        #expect(!phoneSingle.visibleCandles.isEmpty)
        #expect(phoneSingle.frames.subCharts.count == 3)
    }
}
