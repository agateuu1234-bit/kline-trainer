import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@MainActor
@Suite("RenderStateBuilder 动态指标装配、缓存命中与 0/1/2 副图压缩")
struct RenderStateBuilderIndicatorTests {

    private static let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)

    private static func makeCandles(
        period: Period = .m3,
        count: Int = 200,
        legacyExtremeOverlay: Bool = false,
        offScreenSpikeAt: Int? = nil
    ) -> [KLineCandle] {
        (0..<count).map { i in
            let isSpike = (i == offScreenSpikeAt)
            let close = isSpike ? 5000.0 : (100.0 + sin(Double(i) * 0.2) * 2.0)
            let high = isSpike ? 5005.0 : (close + 1.0)
            let low = isSpike ? 4995.0 : (close - 1.0)
            return KLineCandle(
                period: period,
                datetime: Int64(i) * 180,
                open: close,
                high: high,
                low: low,
                close: close,
                volume: 1000 + Int64(i),
                amount: nil,
                ma66: legacyExtremeOverlay ? 9999.0 : nil,
                bollUpper: legacyExtremeOverlay ? 9999.0 : nil,
                bollMid: legacyExtremeOverlay ? 5000.0 : nil,
                bollLower: legacyExtremeOverlay ? 1.0 : nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: i,
                endGlobalIndex: i
            )
        }
    }

    private static func makeEngine(candles: [KLineCandle], tick: Int = 180) -> TrainingEngine {
        TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: candles.count - 1),
            allCandles: [.m3: candles],
            maxTick: candles.count - 1,
            initialTick: tick,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )
    }

    @Test("对称压缩：subChart1=.none 且 subChart2=.kdj 自动向上折叠为 75%/25% 1副图")
    func subChartCompactionZeroOneTwo() {
        let engine = Self.makeEngine(candles: Self.makeCandles())

        // 0 副图 -> 100% 主图
        var cfg0 = ChartIndicatorConfig.default
        cfg0.subChart1 = .none
        cfg0.subChart2 = .none
        engine.chartIndicatorConfig = cfg0
        let rs0 = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(rs0.frames.mainChart.height == 600)
        #expect(rs0.frames.volumeChart.height == 0)
        #expect(rs0.frames.macdChart.height == 0)
        #expect(abs(rs0.frames.macdChart.maxY - Self.bounds.maxY) < 1e-6)
        #expect(rs0.subCharts.isEmpty)

        // subChart1 == .none && subChart2 == .kdj -> 1 副图 75%/25% 落在 volumeChart 区域
        var cfg1 = ChartIndicatorConfig.default
        cfg1.subChart1 = .none
        cfg1.subChart2 = .kdj
        engine.chartIndicatorConfig = cfg1
        let rs1 = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(abs(rs1.frames.mainChart.height - 450) < 1e-6)
        #expect(abs(rs1.frames.volumeChart.height - 150) < 1e-6)
        #expect(rs1.frames.macdChart.height == 0)
        #expect(abs(rs1.frames.macdChart.maxY - Self.bounds.maxY) < 1e-6)
        #expect(rs1.subCharts.count == 1)
        #expect(rs1.subCharts[0].type == .kdj)
        #expect(rs1.subCharts[0].frame == rs1.frames.volumeChart)

        // 2 副图 -> 60%/15%/25%
        var cfg2 = ChartIndicatorConfig.default
        cfg2.subChart1 = .rsi
        cfg2.subChart2 = .wr
        engine.chartIndicatorConfig = cfg2
        let rs2 = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(rs2.subCharts.count == 2)
        #expect(rs2.subCharts.map(\.type) == [.rsi, .wr])
        #expect(abs(rs2.frames.mainChart.height - 360) < 1e-6)
    }

    @Test("裸K模式（含非 partial 历史路径）彻底清除遗留 candle.ma66/bollUpper 撑高且 mainOverlayData==.empty")
    func nakedModeNonPartialIgnoresLegacyFields() {
        let engine = Self.makeEngine(candles: Self.makeCandles(legacyExtremeOverlay: true))
        var cfg = ChartIndicatorConfig.default
        cfg.main.nakedMode = true
        engine.chartIndicatorConfig = cfg

        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(rs.mainOverlayData == .empty)
        #expect(rs.viewport.priceRange.max < 120.0)
        #expect(rs.viewport.priceRange.min > 80.0)
        #expect(rs.indicatorLegend?.mainItems.first?.text == "裸K")
    }

    @Test("屏外历史极值 MA/BOLL 不撑爆当前可见视口 PriceRange")
    func offScreenSpikeIsolatedFromVisiblePriceRange() {
        let engine = Self.makeEngine(candles: Self.makeCandles(count: 200, offScreenSpikeAt: 20), tick: 199)
        var cfg = ChartIndicatorConfig.default
        cfg.main.nakedMode = false
        cfg.main.maLines[0].isEnabled = true // MA5
        engine.chartIndicatorConfig = cfg

        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(rs.viewport.startIndex > 50)
        #expect(rs.viewport.priceRange.max < 130.0)
    }

    @Test("PanelIndicatorCache 同帧命中且随配置与 partial 更新立即失效重算")
    func indicatorCacheHitAndInvalidation() {
        let m3 = Self.makeCandles(count: 100)
        let m15 = (0..<25).map { i in
            KLineCandle(
                period: .m15,
                datetime: m3[i * 4 + 3].datetime,
                open: 100,
                high: 102,
                low: 98,
                close: 101,
                volume: 4000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: nil,
                endGlobalIndex: i * 4 + 3
            )
        }
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: 99),
            allCandles: [.m3: m3, .m15: m15],
            maxTick: 99,
            initialTick: 80,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m15,
            initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )

        _ = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(engine.indicatorCache.cacheMissCount == 1)
        #expect(engine.indicatorCache.cacheHitCount == 0)

        _ = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(engine.indicatorCache.cacheHitCount == 1)

        engine.chartIndicatorConfig.subChart1 = .atr
        _ = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(engine.indicatorCache.cacheMissCount == 2)
    }

    @Test("RSI 与 WR 值域具备 5% 上下留白，且 SubChartRenderData 保留外框 frame 并拆分安全带 plotFrame")
    func rsiAndWRFivePercentPaddingAndPlotFrame() {
        let engine = Self.makeEngine(candles: Self.makeCandles())
        var cfg = ChartIndicatorConfig.default
        cfg.subChart1 = .rsi
        cfg.subChart2 = .wr
        engine.chartIndicatorConfig = cfg

        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(rs.subCharts.count == 2)
        #expect(rs.subCharts[0].frame == rs.frames.volumeChart)
        #expect(rs.subCharts[1].frame == rs.frames.macdChart)

        for chart in rs.subCharts {
            #expect(chart.valueRange.lower < 0.0)
            #expect(chart.valueRange.upper > 100.0)
            #expect(abs(chart.valueRange.lower - (-5.0)) < 1e-6)
            #expect(abs(chart.valueRange.upper - 105.0) < 1e-6)
            let expectedBand = IndicatorLegendLayout.subSafeBandHeight(for: chart.frame.height)
            #expect(expectedBand == 15.0)
            #expect(abs(chart.plotFrame.minY - (chart.frame.minY + expectedBand)) < 1e-6)
            #expect(abs(chart.plotFrame.maxY - chart.frame.maxY) < 1e-6)
        }
        #expect(IndicatorLegendLayout.subSafeBandHeight(for: 0) == 0)
        #expect(IndicatorLegendLayout.subSafeBandHeight(for: -20) == 0)
        #expect(IndicatorLegendLayout.subSafeBandHeight(for: 30) == 9.0)
    }

    @Test("KC / ENV / SuperTrend / SAR 等全量 13 主图可见值扩展 PriceRange 且屏外极值仍隔离")
    func all13MainOverlaysSweepPriceRangeAndIsolateOffScreen() {
        let candles = Self.makeCandles(count: 200, offScreenSpikeAt: 10)
        let engine = Self.makeEngine(candles: candles, tick: 199)

        var nakedCfg = ChartIndicatorConfig.default
        nakedCfg.main.nakedMode = true
        engine.chartIndicatorConfig = nakedCfg
        let nakedRS = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)

        var wideCfg = ChartIndicatorConfig.default
        wideCfg.main.kc = KCConfig(isEnabled: true, emaPeriod: 10, atrPeriod: 10, multiplier: 5.0)
        wideCfg.main.env = ENVConfig(isEnabled: true, period: 10, shiftPercent: 25.0, useEMA: false)
        wideCfg.main.superTrend = SuperTrendConfig(isEnabled: true, atrPeriod: 10, multiplier: 6.0)
        wideCfg.main.sar = SARConfig(isEnabled: true, afStep: 0.02, afMax: 0.20)
        wideCfg.main.wmaLines[0].isEnabled = true
        wideCfg.main.temaLines[0].isEnabled = true
        wideCfg.main.hmaLines[0].isEnabled = true
        wideCfg.main.bbi.isEnabled = true
        wideCfg.main.dc.isEnabled = true
        wideCfg.main.vwap.isEnabled = true
        engine.chartIndicatorConfig = wideCfg

        let wideRS = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        #expect(wideRS.viewport.priceRange.max > nakedRS.viewport.priceRange.max)
        #expect(wideRS.viewport.priceRange.min < nakedRS.viewport.priceRange.min)
        #expect(wideRS.viewport.priceRange.max < 250.0)

        let sarPoints = (0..<200).map { idx in
            SARPoint(value: idx == 150 ? 220.0 : (idx == 10 ? 9999.0 : nil), isBullish: true)
        }
        let sarOnlySnap = PanelIndicatorSnapshot(
            mainMA: [], mainEMA: [], boll: nil,
            sar: SARIndicatorSeries(afStep: 0.02, afMax: 0.2, pointStyle: .default, points: sarPoints),
            subChart1: nil, subChart2: nil
        )
        let swept = IndicatorRenderDataBuilder.collectVisibleMainOverlayValues(
            snapshot: sarOnlySnap, config: wideCfg, visibleIndices: 120..<200
        )
        #expect(swept == [220.0])
    }

    @Test("SuperTrend 按多空方向分段着色且 SAR 生成带点径与多空色彩角色的 scatterGroups")
    func superTrendSegmentationAndSARScatterGroups() {
        let candles = (0..<80).map { i -> KLineCandle in
            let close = i < 40 ? (150.0 - Double(i) * 1.5) : (90.0 + Double(i - 40) * 2.0)
            return KLineCandle(
                period: .m3, datetime: Int64(i) * 180,
                open: close - 0.5, high: close + 2.0, low: close - 2.0, close: close,
                volume: 1000, amount: nil, ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil, globalIndex: i, endGlobalIndex: i
            )
        }
        let engine = Self.makeEngine(candles: candles, tick: 79)
        var cfg = ChartIndicatorConfig.default
        cfg.main.maLines[4].isEnabled = false
        cfg.main.boll.isEnabled = false
        cfg.main.superTrend = SuperTrendConfig(
            isEnabled: true, atrPeriod: 10, multiplier: 2.0,
            upStyle: IndicatorLineStyle(colorIndex: 9, lineWidth: .bold, dashStyle: .solid),
            downStyle: IndicatorLineStyle(colorIndex: 11, lineWidth: .thin, dashStyle: .dashed)
        )
        cfg.main.sar = SARConfig(
            isEnabled: true, afStep: 0.02, afMax: 0.20,
            pointStyle: IndicatorPointStyle(bullishColorIndex: 8, bearishColorIndex: 13, sizeTier: .large)
        )
        engine.chartIndicatorConfig = cfg

        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        let extras = rs.mainOverlayData?.extraPolylines ?? []
        let upLine = extras.first { $0.colorRole == .slot(9) }
        let downLine = extras.first { $0.colorRole == .slot(11) }
        #expect(upLine != nil)
        #expect(downLine != nil)
        #expect(upLine?.lineWidthPt == 2.5)
        #expect(upLine?.dashPattern == nil)
        #expect(downLine?.lineWidthPt == 1.0)
        #expect(downLine?.dashPattern != nil)
        if let upSegs = upLine?.segments, let downSegs = downLine?.segments {
            let upXs = Set(upSegs.flatMap { $0.map(\.x) })
            let downXs = Set(downSegs.flatMap { $0.map(\.x) })
            #expect(upXs.isDisjoint(with: downXs))
        }

        let groups = rs.mainOverlayData?.scatterGroups ?? []
        #expect(groups.count == 1)
        #expect(groups[0].radiusPt == 3.0)
        #expect(groups[0].points.contains { $0.colorRole == .slot(8) })
        #expect(groups[0].points.contains { $0.colorRole == .slot(13) })
    }

    @Test("单一色彩真相：MACD 默认 DIF=.slot(6)/DEA=.slot(0)，BOLL 默认 4/1/2 且自定义线型生效")
    func singleColorTruthMACDAndBOLLDefaultsAndCustomStyles() {
        let engine = Self.makeEngine(candles: Self.makeCandles())
        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)

        let bollPolys = rs.mainOverlayData?.bollPolylines ?? []
        #expect(bollPolys.map(\.colorRole) == [.slot(4), .slot(1), .slot(2)])
        #expect(bollPolys.map(\.lineWidthPt) == [1.5, 1.5, 1.5])
        #expect(bollPolys[0].dashPattern != nil)
        #expect(bollPolys[1].dashPattern == nil)
        #expect(bollPolys[2].dashPattern != nil)

        #expect(rs.subCharts.count == 2)
        let macdPolys = rs.subCharts[1].polylines
        #expect(macdPolys.map(\.colorRole) == [.slot(6), .slot(0)])

        var custom = ChartIndicatorConfig.default
        custom.subChartParams.macd.difStyle = IndicatorLineStyle(colorIndex: 14, lineWidth: .bold, dashStyle: .dotted)
        custom.main.maLines[4].lineWidth = .medium
        custom.main.maLines[4].dashStyle = .dashed
        engine.chartIndicatorConfig = custom
        let customRS = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
        let customDif = customRS.subCharts[1].polylines.first
        #expect(customDif?.colorRole == .slot(14))
        #expect(customDif?.lineWidth == 2.5)
        #expect(customDif?.dashPattern != nil)
        let customMA = customRS.mainOverlayData?.maPolylines.first
        #expect(customMA?.lineWidthPt == 2.0)
        #expect(customMA?.dashPattern != nil)
    }

    @Test("SubChartAxisLayout 为全部 15 种新增副图生成正确参考线与标签，且 StochRSI/MFI/PSY 按 5% 留白")
    func subChartAxisLayoutForAllNewSubCharts() {
        let frame = CGRect(x: 0, y: 200, width: 320, height: 100)
        let expectedRefs: [(SubChartIndicatorType, ClosedRange<Double>, [String])] = [
            (.cci, -150...150, ["-100", "100"]),
            (.dmi, 0...100, ["20"]),
            (.stochRSI, -5...105, ["20", "80"]),
            (.mfi, -5...105, ["20", "80"]),
            (.vr, 0...200, ["100"]),
            (.arbr, 0...200, ["100"]),
            (.cr, 0...200, ["100"]),
            (.psy, -5...105, ["25", "75"]),
            (.cmf, -1...1, ["0"]),
            (.bias, -5...5, ["0"]),
            (.dma, -5...5, ["0"]),
            (.trix, -5...5, ["0"]),
            (.mtm, -5...5, ["0"]),
            (.roc, -5...5, ["0"]),
            (.emv, -5...5, ["0"])
        ]
        for (type, fallbackRange, expectedLabels) in expectedRefs {
            let range = NonDegenerateRange.make(values: [], fallback: fallbackRange)
            let lines = SubChartAxisLayout.referenceLines(for: type, frame: frame, range: range, displayScale: 2.0)
            let labels = SubChartAxisLayout.axisLabels(for: type, frame: frame, range: range, displayScale: 2.0)
            #expect(lines.map(\.label) == expectedLabels)
            #expect(labels.map(\.text) == expectedLabels)
        }

        let engine = Self.makeEngine(candles: Self.makeCandles())
        for subType in [SubChartIndicatorType.stochRSI, .mfi, .psy] {
            var cfg = ChartIndicatorConfig.default
            cfg.subChart1 = subType
            cfg.subChart2 = .none
            engine.chartIndicatorConfig = cfg
            let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)
            #expect(abs(rs.subCharts[0].valueRange.lower - (-5.0)) < 1e-6)
            #expect(abs(rs.subCharts[0].valueRange.upper - 105.0) < 1e-6)
        }
    }

    @Test("SuperTrend 单根多→空→多反转在 buildMainOverlay 中保留单点 segment")
    func superTrendSingleCandleReversalPreservesSingletonSegment() throws {
        let stSeries = SuperTrendIndicatorSeries(
            atrPeriod: 2,
            multiplier: 2.0,
            values: [nil, 95.0, 96.0, 112.0, 98.0, 99.0],
            isBullish: [true, true, true, false, true, true],
            upStyle: IndicatorLineStyle(colorIndex: 9, lineWidth: .standard, dashStyle: .solid),
            downStyle: IndicatorLineStyle(colorIndex: 11, lineWidth: .bold, dashStyle: .solid)
        )
        let snap = PanelIndicatorSnapshot(
            mainMA: [], mainEMA: [], boll: nil,
            superTrend: stSeries,
            subChart1: nil, subChart2: nil
        )
        var cfg = ChartIndicatorConfig.default
        cfg.main.maLines[4].isEnabled = false
        cfg.main.boll.isEnabled = false
        cfg.main.superTrend.isEnabled = true

        let viewport = ChartViewport(
            startIndex: 0, visibleCount: 6, pixelShift: 0,
            geometry: ChartGeometry(candleStep: 20, candleWidth: 12, gap: 8),
            priceRange: PriceRange(min: 90, max: 120),
            mainChartFrame: CGRect(x: 0, y: 20, width: 200, height: 200)
        )
        let mapper = CoordinateMapper(viewport: viewport, displayScale: 2.0)
        let overlay = IndicatorRenderDataBuilder.buildMainOverlay(
            snapshot: snap, config: cfg, visibleIndices: 0..<6, mapper: mapper, displayScale: 2.0
        )
        let upLine = try #require(overlay.extraPolylines.first { $0.label == "SuperTrend+" })
        let downLine = try #require(overlay.extraPolylines.first { $0.label == "SuperTrend-" })
        #expect(upLine.segments.map(\.count) == [2, 2])
        #expect(downLine.segments.map(\.count) == [1])
        #expect(abs(downLine.segments[0][0].x - mapper.indexToX(3)) < 1e-6)
        #expect(abs(downLine.segments[0][0].y - mapper.priceToY(112.0)) < 1e-6)
    }

    @Test("B2.6 单屏竖屏全显 4 副图、双屏竖屏自动仅显前 2 个，且引擎生效配置响应 cycleState")
    func fourSubChartsCapacityAndEffectiveCycleConfig() {
        let candlesM3 = Self.makeCandles(period: .m3)
        let candlesM15 = Self.makeCandles(period: .m15)
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: candlesM3.count - 1),
            allCandles: [.m3: candlesM3, .m15: candlesM15],
            maxTick: candlesM3.count - 1,
            initialTick: 180,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m15,
            initialPaneMode: .dual,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )
        var cfg = ChartIndicatorConfig(
            main: .default,
            subChartSlots: [
                SubChartSlotConfig(items: [.vol, .obv]),
                SubChartSlotConfig(items: [.macd]),
                SubChartSlotConfig(items: [.kdj]),
                SubChartSlotConfig(items: [.rsi])
            ],
            subChartParams: .default
        )
        cfg.main.boll.isEnabled = true
        cfg.main.maLines[4].isEnabled = true
        engine.chartIndicatorConfig = cfg

        // 竖屏单屏全屏 -> 4 副图全显
        let enterOutcome = engine.togglePaneMode(for: .upper)
        #expect(enterOutcome == .switched(.single(.upper)))
        let portraitBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        let singleState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: portraitBounds)
        #expect(singleState.subCharts.count == 4)
        #expect(singleState.subCharts.map(\.type) == [.vol, .macd, .kdj, .rsi])
        #expect(singleState.frames.subCharts.count == 4)

        // 切回竖屏双屏 -> 自动仅显前 2 个
        let exitOutcome = engine.togglePaneMode(for: .upper)
        #expect(exitOutcome == .switched(.dual))
        let dualState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: CGRect(x: 0, y: 0, width: 390, height: 360))
        #expect(dualState.subCharts.count == 2)
        #expect(dualState.subCharts.map(\.type) == [.vol, .macd])

        // 轮播切换主图与第 0 槽位副图（并同步检查双屏生效配置一致）
        engine.indicatorCycleState.advanceMain(config: engine.chartIndicatorConfig) // -> .single(.ma)
        engine.indicatorCycleState.advanceSubSlot(0, config: engine.chartIndicatorConfig) // -> .obv
        let cycledUpper = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: CGRect(x: 0, y: 0, width: 390, height: 360))
        let cycledLower = RenderStateBuilder.make(engine: engine, panel: .lower, bounds: CGRect(x: 0, y: 0, width: 390, height: 360))
        #expect(cycledUpper.subCharts.first?.type == .obv)
        #expect(cycledLower.subCharts.first?.type == .obv)
        #expect(cycledUpper.mainOverlayData?.maPolylines.isEmpty == false)
        #expect(cycledUpper.mainOverlayData?.bollPolylines.isEmpty == true)

        engine.indicatorCycleState.advanceMain(config: engine.chartIndicatorConfig) // -> .single(.boll)
        let bollState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: CGRect(x: 0, y: 0, width: 390, height: 360))
        #expect(bollState.mainOverlayData?.bollPolylines.isEmpty == false)
        #expect(bollState.mainOverlayData?.maPolylines.isEmpty == true)
    }

    @Test("窄振幅日内全开 13 主图指标（含 ENV ±6%）不把 K 线压缩成细绳")
    func tightIntradayWithAll13MainOverlaysPreservesCandleVerticalLegibility() {
        let count = 180
        let tightCandles: [KLineCandle] = (0..<count).map { i in
            let wave = sin(Double(i) * 0.15)
            let close = 6.164 + wave * 0.018
            let low = max(6.128, close - 0.014)
            let high = min(6.200, close + 0.014)
            return KLineCandle(
                period: .m1,
                datetime: Int64(i) * 60,
                open: close,
                high: high,
                low: low,
                close: close,
                volume: 1000,
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: i,
                endGlobalIndex: i
            )
        }
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: count - 1),
            allCandles: [.m1: tightCandles],
            maxTick: count - 1,
            initialTick: count - 1,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m1,
            initialLowerPeriod: .m1,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )

        var nakedCfg = ChartIndicatorConfig.default
        nakedCfg.main.disableAllMainIndicators()
        nakedCfg.main.nakedMode = true
        engine.chartIndicatorConfig = nakedCfg
        let nakedRS = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)

        var allEnabledCfg = ChartIndicatorConfig.default
        allEnabledCfg.main.nakedMode = false
        for type in MainIndicatorType.allCases {
            allEnabledCfg.main.setMainEnabled(type, true)
        }
        engine.chartIndicatorConfig = allEnabledCfg
        let allRS = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.bounds)

        let visibleLow = allRS.visibleCandles.map(\.low).min() ?? 0
        let visibleHigh = allRS.visibleCandles.map(\.high).max() ?? 0
        let candleSpan = visibleHigh - visibleLow
        let totalSpan = allRS.viewport.priceRange.max - allRS.viewport.priceRange.min
        #expect(candleSpan > 0)
        #expect(candleSpan / totalSpan > 0.50)
        #expect(allRS.viewport.priceRange.max > nakedRS.viewport.priceRange.max)
        #expect(allRS.viewport.priceRange.min < nakedRS.viewport.priceRange.min)
    }

    @Test("D1.6.1: Landscape single-pane renders 3~4 readable sub-charts with non-clipped labels, crosshair readings & tap-to-cycle")
    func landscapeSinglePaneFourSubChartsReadabilityAndInteraction() throws {
        let engine = Self.makeEngine(candles: Self.makeCandles())
        var cfg = ChartIndicatorConfig.default
        cfg.subChartSlots = [
            SubChartSlotConfig(items: [.vol, .obv]),
            SubChartSlotConfig(items: [.macd, .atr]),
            SubChartSlotConfig(items: [.kdj, .cci]),
            SubChartSlotConfig(items: [.rsi, .wr])
        ]
        engine.chartIndicatorConfig = cfg

        let landscapeSizes: [CGSize] = [
            CGSize(width: 667, height: 281),  // iPhone SE compact landscape single-pane
            CGSize(width: 793, height: 287),  // iPhone 15 compact landscape single-pane
            CGSize(width: 873, height: 324)   // iPhone 15 Pro Max compact landscape single-pane
        ]

        for size in landscapeSizes {
            let maxSingle = SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .single(.upper),
                orientation: .landscape,
                formFactor: .compactPhone
            )
            let maxDual = SubChartCapacityPolicy.maxVisibleSubCharts(
                paneMode: .dual,
                orientation: .landscape,
                formFactor: .compactPhone
            )
            #expect(maxSingle == 4)
            #expect(maxDual == 2)

            let bounds = CGRect(origin: .zero, size: size)
            let rs4 = RenderStateBuilder.make(
                engine: engine,
                panel: .upper,
                bounds: bounds,
                topBarStyle: .legendOnly,
                maxVisibleSubCharts: maxSingle
            )
            #expect(rs4.subCharts.count == 4)
            #expect(rs4.frames.mainChart.height >= 90)

            let mapper = CoordinateMapper(viewport: rs4.viewport, displayScale: 3.0)
            let visibleSlice = rs4.visibleCandles[...]
            for (slotIdx, sub) in rs4.subCharts.enumerated() {
                #expect(sub.plotFrame.minY - sub.frame.minY >= 12)
                #expect(sub.plotFrame.height > 16)
                #expect(sub.plotFrame.maxY <= sub.frame.maxY + 1e-6)

                // Every axis label stays inside plotFrame and never collides pairwise
                for label in sub.axisLabels {
                    #expect(label.position.y >= sub.plotFrame.minY)
                    #expect(label.position.y + 14 <= sub.plotFrame.maxY)
                }
                for i in sub.axisLabels.indices {
                    for j in (i + 1)..<sub.axisLabels.count {
                        #expect(abs(sub.axisLabels[i].position.y - sub.axisLabels[j].position.y) >= 14)
                    }
                }

                // Crosshair probing inside each sub-chart 0..3 produces valid readings
                let probe = CGPoint(x: sub.plotFrame.midX, y: sub.plotFrame.midY)
                let resolved = try #require(CrosshairLayout.resolve(
                    at: probe,
                    mapper: mapper,
                    candles: visibleSlice,
                    frames: rs4.frames,
                    subCharts: rs4.subCharts
                ))
                if case .subChart(let hoverSlot, let hoverType, _, _) = resolved.hoverZone {
                    #expect(hoverSlot == slotIdx)
                    #expect(hoverType == sub.type)
                } else {
                    Issue.record("Expected .subChart hoverZone for slot \(slotIdx), got \(resolved.hoverZone)")
                }
                #expect(!resolved.cursorReadingText.isEmpty)

                // Tap zone resolves all 4 sub-chart slots
                #expect(ChartTapZoneResolver.resolve(at: probe, frames: rs4.frames, subCharts: rs4.subCharts) == .subChart(configuredSlotIndex: slotIdx))
            }
        }

        // All 7 reference-line & compact indicator families obey bounds & non-overlap at compact 32pt height, while tall 100pt keeps all KDJ levels
        let compactPlot = CGRect(x: 0, y: 0, width: 793, height: 32)
        let compactTests: [(SubChartIndicatorType, ClosedRange<Double>)] = [
            (.vol, 0...10_000), (.macd, -2...2), (.kdj, 0...100),
            (.rsi, 0...100), (.cci, -150...150), (.atr, 0...10), (.obv, 0...50_000)
        ]
        for (type, fallback) in compactTests {
            let labels = SubChartAxisLayout.axisLabels(
                for: type,
                frame: compactPlot,
                range: NonDegenerateRange.make(values: [], fallback: fallback),
                displayScale: 3.0
            )
            #expect(!labels.isEmpty)
            for label in labels {
                #expect(label.position.y >= compactPlot.minY)
                #expect(label.position.y + 14 <= compactPlot.maxY)
            }
            for i in labels.indices {
                for j in (i + 1)..<labels.count {
                    #expect(abs(labels[i].position.y - labels[j].position.y) >= 14)
                }
            }
        }
        let tallKDJ = SubChartAxisLayout.axisLabels(
            for: .kdj,
            frame: CGRect(x: 0, y: 0, width: 400, height: 100),
            range: NonDegenerateRange.make(values: [], fallback: 0...100),
            displayScale: 2.0
        )
        #expect(tallKDJ.map(\.text) == ["20", "50", "80"])

        // 3 active sub-charts (when 4th slot is disabled/.none) and tap-to-cycle across all 4 configured slots
        var cfg3 = cfg
        cfg3.subChartSlots[3] = SubChartSlotConfig(items: [.none])
        engine.chartIndicatorConfig = cfg3
        let rs3 = RenderStateBuilder.make(
            engine: engine,
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 793, height: 287),
            topBarStyle: .legendOnly,
            maxVisibleSubCharts: 4
        )
        #expect(rs3.subCharts.count == 3)

        engine.chartIndicatorConfig = cfg
        let expectedNext: [SubChartIndicatorType] = [.obv, .atr, .cci, .wr]
        for slotIdx in 0..<4 {
            engine.cycleSubChartIndicator(configuredSlotIndex: slotIdx)
        }
        let cycledRS = RenderStateBuilder.make(
            engine: engine,
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 793, height: 287),
            topBarStyle: .legendOnly,
            maxVisibleSubCharts: 4
        )
        #expect(cycledRS.subCharts.map(\.type) == expectedNext)
    }
}
