import Testing
import CoreGraphics
@testable import KlineTrainerContracts

private func geoCandle(
    _ index: Int,
    low: Double = 9,
    high: Double = 11,
    close: Double = 10,
    ma66: Double? = nil,
    bollUpper: Double? = nil,
    bollLower: Double? = nil
) -> KLineCandle {
    KLineCandle(
        period: .m3,
        datetime: Int64(index) * 180,
        open: close,
        high: high,
        low: low,
        close: close,
        volume: 100,
        amount: nil,
        ma66: ma66,
        bollUpper: bollUpper,
        bollMid: nil,
        bollLower: bollLower,
        macdDiff: nil,
        macdDea: nil,
        macdBar: nil,
        globalIndex: index,
        endGlobalIndex: index
    )
}

@Suite("动态 0/1/2 副图几何与指标包络 PriceRange")
struct DynamicChartGeometryTests {

    @Test("ChartPanelFrames.split 支持 0/1/2 副图动态比例且向后兼容默认2副图")
    func splitSupportsZeroOneTwoSubCharts() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 1000)

        let zero = ChartPanelFrames.split(in: rect, subChartCount: 0)
        #expect(zero.mainChart == rect)
        #expect(zero.volumeChart.height == 0)
        #expect(zero.volumeChart.minY == rect.maxY)
        #expect(zero.macdChart.height == 0)
        #expect(zero.macdChart.maxY == rect.maxY)

        let one = ChartPanelFrames.split(in: rect, subChartCount: 1)
        #expect(abs(one.mainChart.height - 750) < 1e-6)
        #expect(abs(one.volumeChart.height - 250) < 1e-6)
        #expect(abs(one.volumeChart.minY - one.mainChart.maxY) < 1e-6)
        #expect(one.macdChart.height == 0)
        #expect(one.macdChart.maxY == rect.maxY)

        let two = ChartPanelFrames.split(in: rect, subChartCount: 2)
        let compat = ChartPanelFrames.split(in: rect)
        #expect(two == compat)
        #expect(abs(two.mainChart.height - 600) < 1e-6)
        #expect(abs(two.volumeChart.height - 150) < 1e-6)
        #expect(abs(two.macdChart.height - 250) < 1e-6)
        #expect(two.subCharts.count == 2)
        #expect(two.contentBottomY == rect.maxY)

        let three = ChartPanelFrames.split(in: rect, subChartCount: 3)
        #expect(three.subCharts.count == 3)
        #expect(abs(three.mainChart.height - 460) < 1e-6)
        for frame in three.subCharts {
            #expect(abs(frame.height - 180) < 1e-6)
        }
        #expect(three.subCharts[0].minY == three.mainChart.maxY)
        #expect(three.subCharts[1].minY == three.subCharts[0].maxY)
        #expect(three.subCharts[2].minY == three.subCharts[1].maxY)
        #expect(abs(three.contentBottomY - rect.maxY) < 1e-6)

        let four = ChartPanelFrames.split(in: rect, subChartCount: 4)
        #expect(four.subCharts.count == 4)
        #expect(abs(four.mainChart.height - 400) < 1e-6)
        for frame in four.subCharts {
            #expect(abs(frame.height - 150) < 1e-6)
        }
        #expect(four.subCharts[0].minY == four.mainChart.maxY)
        #expect(four.subCharts[3].maxY == rect.maxY)
        #expect(abs(four.contentBottomY - rect.maxY) < 1e-6)

        // >4 clamps safely to 4
        #expect(ChartPanelFrames.split(in: rect, subChartCount: 6) == four)
    }

    @Test("PriceRange.calculate(from:overlayValues:) 忽略蜡烛遗留 ma66/boll 字段并仅由传入叠加值扩展包络")
    func priceRangeIgnoresLegacyFieldsAndExpandsWithOverlays() {
        let bars = [
            geoCandle(0, low: 98, high: 102, close: 100, ma66: 250, bollUpper: 300, bollLower: 20),
            geoCandle(1, low: 99, high: 103, close: 101, ma66: 260, bollUpper: 310, bollLower: 15)
        ]

        let nakedRange = PriceRange.calculate(from: bars[...], overlayValues: [])
        // 蜡烛高低 98...103，加 5% 边距绝不可能被遗留 ma66=260/bollUpper=310 拉爆
        #expect(nakedRange.min >= 95 && nakedRange.min <= 98)
        #expect(nakedRange.max >= 103 && nakedRange.max <= 106)

        let withOverlay = PriceRange.calculate(from: bars[...], overlayValues: [90.0, 120.0, .nan, .infinity])
        #expect(withOverlay.min < 90.0)
        #expect(withOverlay.max > 120.0)

        // 窄振幅日内（如 6.128...6.20）叠加 ENV ±6%（5.79, 6.53）时，限幅保护须确保蜡烛占据超过 50% 纵轴高度
        let tightBars = [
            geoCandle(0, low: 6.128, high: 6.165, close: 6.15),
            geoCandle(1, low: 6.155, high: 6.200, close: 6.18)
        ]
        let bounded = PriceRange.calculate(
            from: tightBars[...],
            overlayValues: [5.79, 6.53, .nan, .infinity],
            maxOverlayExpansionRatio: PriceRange.defaultMainOverlayExpansionRatio
        )
        let candleSpan = 6.200 - 6.128
        let totalSpan = bounded.max - bounded.min
        #expect(candleSpan / totalSpan > 0.50)
        #expect(bounded.min < 6.128)
        #expect(bounded.max > 6.200)
    }

    @Test("IndicatorPolylineBuilder 与全量 22 种副图几何构建均不崩溃且零除/全 nil 安全")
    func polylineSegmentsAndAllSubChartRenderBuilds() {
        let segments = IndicatorPolylineBuilder.segments(
            indices: 0..<5,
            valueAt: { [nil, 10.0, 12.0, nil, 15.0][$0] },
            xAt: { CGFloat($0) * 10 },
            yAt: { CGFloat(100 - $0) }
        )
        #expect(segments.count == 2)
        #expect(segments[0].count == 2)
        #expect(segments[1].count == 1)

        let bars = (0..<60).map { i in
            geoCandle(i, low: 9 + Double(i % 2), high: 12 + Double(i % 3), close: 10 + Double(i % 4))
        }
        var cfg = ChartIndicatorConfig.default
        cfg.main.emaLines[0].isEnabled = true

        let frames1 = ChartPanelFrames.split(in: CGRect(x: 0, y: 0, width: 320, height: 400), subChartCount: 1)
        let geom = ChartGeometry(candleStep: 5, candleWidth: 3.5, gap: 1.5)
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 60,
            pixelShift: 0,
            geometry: geom,
            priceRange: PriceRange.calculate(from: bars[...], overlayValues: []),
            mainChartFrame: frames1.mainChart
        )

        let allSubTypes = SubChartIndicatorType.allCases.filter { $0 != .none }
        #expect(allSubTypes.count == 22)
        let expectedBand = IndicatorLegendLayout.subSafeBandHeight(for: frames1.volumeChart.height)
        for subType in allSubTypes {
            cfg.subChart1 = subType
            cfg.subChart2 = .none
            let snap = IndicatorCalculator.computeAll(bars[...], config: cfg)
            let renderData = IndicatorRenderDataBuilder.buildSubCharts(
                snapshot: snap,
                config: cfg,
                candles: bars[...],
                viewport: vp,
                panelFrames: frames1,
                displayScale: 2.0
            )
            #expect(renderData.count == 1)
            #expect(renderData[0].type == subType)
            #expect(renderData[0].frame == frames1.volumeChart)
            #expect(abs(renderData[0].plotFrame.minY - (frames1.volumeChart.minY + expectedBand)) < 1e-6)
            #expect(abs(renderData[0].plotFrame.height - (frames1.volumeChart.height - expectedBand)) < 1e-6)
            #expect(renderData[0].valueRange.span > 0)
        }
    }

    @Test("0/1/2 副图下 AxisGridLayout.timeTicks 竖向网格与 CrosshairLayout.resolve 十字星竖线均贯穿全高")
    func timeGridAndCrosshairSpanFullHeightAcrossAllSubChartCounts() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 1000)
        let bars = (0..<20).map { i in geoCandle(i, low: 98, high: 102, close: 100) }
        let geo = ChartGeometry(candleStep: 12, candleWidth: 8, gap: 4)

        for subCount in [0, 1, 2] {
            let frames = ChartPanelFrames.split(in: rect, subChartCount: subCount)
            let viewport = ChartViewport(
                startIndex: 0,
                visibleCount: bars.count,
                pixelShift: 0,
                geometry: geo,
                priceRange: PriceRange.calculate(from: bars[...], overlayValues: []),
                mainChartFrame: frames.mainChart
            )
            let mapper = CoordinateMapper(viewport: viewport, displayScale: 2)

            let ticks = AxisGridLayout.timeTicks(
                mapper: mapper,
                candles: bars[...],
                period: .m3,
                frames: frames
            )
            #expect(!ticks.gridLines.isEmpty)
            for line in ticks.gridLines {
                #expect(abs(line.from.y - rect.minY) < 1e-6)
                #expect(abs(line.to.y - rect.maxY) < 1e-6)
            }
            for label in ticks.labels {
                #expect(abs(label.rect.maxY - rect.maxY) < 1e-6)
            }

            let resolved = CrosshairLayout.resolve(
                at: CGPoint(x: 120, y: 200),
                mapper: mapper,
                candles: bars[...],
                frames: frames
            )
            #expect(resolved != nil)
            if let resolved {
                #expect(abs(resolved.lines.vertical.from.y - rect.minY) < 1e-6)
                #expect(abs(resolved.lines.vertical.to.y - rect.maxY) < 1e-6)
                #expect(abs(resolved.timeLabel.rect.maxY - rect.maxY) < 1e-6)
            }
        }
    }

    @Test("AxisGridLayout.priceTicks 将边界刻度标签 Y 钳制在 [frame.minY+2, frame.maxY-labelH-2]")
    func priceTicksClampLabelsInsideFrame() {
        let plotFrame = CGRect(x: 0, y: 37, width: 320, height: 200)
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 20,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 12, candleWidth: 8, gap: 4),
            priceRange: PriceRange(min: 10.0, max: 20.0),
            mainChartFrame: plotFrame
        )
        let mapper = CoordinateMapper(viewport: vp, displayScale: 2.0)
        let (labels, _) = AxisGridLayout.priceTicks(mapper: mapper)
        #expect(!labels.isEmpty)
        for label in labels {
            #expect(label.rect.minY >= plotFrame.minY + 2)
            #expect(label.rect.maxY <= plotFrame.maxY - 2)
        }
    }

    @MainActor
    @Test("RenderStateBuilder 4 步管线：mainPlotFrame 隔离安全带、价轴/角标/副图/十字星零重叠、展开态不压缩主图")
    func renderStateBuilderPipelineZeroOverlapAcrossSubChartCounts() {
        let bars = (0..<120).map { i in
            geoCandle(i, low: 95 + Double(i % 3), high: 105 + Double(i % 4), close: 100 + Double(i % 5))
        }
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: bars.count - 1),
            allCandles: [.m3: bars],
            maxTick: bars.count - 1,
            initialTick: 119,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )

        var cfg = ChartIndicatorConfig.default
        for idx in cfg.main.maLines.indices { cfg.main.maLines[idx].isEnabled = true }
        for idx in cfg.main.emaLines.indices { cfg.main.emaLines[idx].isEnabled = true }
        cfg.main.kc.isEnabled = true
        let subConfigs: [(SubChartIndicatorType, SubChartIndicatorType)] = [
            (.none, .none),
            (.cci, .none),
            (.dmi, .stochRSI)
        ]
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 500)

        for (sub1, sub2) in subConfigs {
            cfg.subChart1 = sub1
            cfg.subChart2 = sub2
            engine.chartIndicatorConfig = cfg
            assertZeroOverlap(engine: engine, bounds: bounds)
        }
    }

    @MainActor
    private func assertZeroOverlap(engine: TrainingEngine, bounds: CGRect) {
        let probeX: CGFloat = 160
        let state = RenderStateBuilder.make(
            engine: engine, panel: .upper, bounds: bounds,
            crosshair: CGPoint(x: probeX, y: 200)
        )
        guard let legend = state.indicatorLegend else {
            Issue.record("缺少 indicatorLegend")
            return
        }

        let safeBand = legend.mainSafeBandHeight
        #expect(safeBand > 0)
        #expect(abs(state.viewport.mainChartFrame.minY - (state.frames.mainChart.minY + safeBand)) < 1e-6)
        #expect(abs(state.viewport.mainChartFrame.maxY - state.frames.mainChart.maxY) < 1e-6)
        #expect(legend.mainRows.count == 1)
        #expect(legend.hasMainOverflow)
        #expect(legend.maxHorizontalScrollOffset > 0)

        let legendBandRect = CGRect(
            x: state.frames.mainChart.minX,
            y: state.frames.mainChart.minY,
            width: state.frames.mainChart.width,
            height: safeBand
        )
        let mapper = CoordinateMapper(viewport: state.viewport, displayScale: 2.0)
        let priceTicks = AxisGridLayout.priceTicks(mapper: mapper)
        #expect(!priceTicks.labels.isEmpty)
        for label in priceTicks.labels {
            #expect(label.rect.minY >= state.viewport.mainChartFrame.minY)
            #expect(!label.rect.intersects(legendBandRect))
        }

        let period = AxisGridLayout.periodLabel(period: .m3, frames: state.frames)
        #expect(abs(period.rect.minY - (state.frames.mainChart.minY + 4)) < 1e-6)

        for sub in state.subCharts {
            for axisLabel in sub.axisLabels {
                #expect(axisLabel.position.y >= sub.plotFrame.minY)
            }
        }

        let insidePlotY = state.viewport.mainChartFrame.minY + 20
        let resolvedInside = CrosshairLayout.resolve(
            at: CGPoint(x: probeX, y: insidePlotY),
            mapper: mapper, candles: state.visibleCandles, frames: state.frames
        )
        #expect(resolvedInside != nil)
        if let pill = resolvedInside?.priceLabel {
            #expect(pill.rect.minY >= state.viewport.mainChartFrame.minY)
            #expect(!pill.rect.intersects(legendBandRect))
        }

        let insideLegendY = state.frames.mainChart.minY + min(5, safeBand * 0.5)
        let resolvedInLegend = CrosshairLayout.resolve(
            at: CGPoint(x: probeX, y: insideLegendY),
            mapper: mapper, candles: state.visibleCandles, frames: state.frames
        )
        #expect(resolvedInLegend == nil)
    }
}
