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
}
