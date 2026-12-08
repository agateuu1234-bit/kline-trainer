import CoreGraphics
import Testing
@testable import KlineTrainerContracts

@Suite("B2.6 Visual Polish: Wick, Doji, Crosshair & Unified Sub-Chart Bar Width")
struct ChartVisualPolishTests {

    private func makeCandles(count: Int) -> [KLineCandle] {
        (0..<count).map { idx in
            let base = 100.0 + Double(idx % 5)
            return KLineCandle(
                period: .daily,
                datetime: Int64(1_700_000_000 + idx * 86_400),
                open: base,
                high: base + 3.0,
                low: base - 3.0,
                close: idx.isMultiple(of: 2) ? base + 1.5 : base - 1.5,
                volume: Int64(10_000 + idx * 1_000),
                amount: nil,
                ma66: nil,
                bollUpper: nil,
                bollMid: nil,
                bollLower: nil,
                macdDiff: nil,
                macdDea: nil,
                macdBar: nil,
                globalIndex: idx,
                endGlobalIndex: idx
            )
        }
    }

    @Test("Wick stroke and doji minBody are both 1.0pt at 2x and 3x scales")
    func wickAndDojiAreOnePoint() {
        #expect(MainChartLayout.wickLineWidthPt == 1.0)
        #expect(MainChartLayout.minDojiBodyHeightPt == 1.0)

        let doji = KLineCandle(
            period: .daily,
            datetime: 1_700_000_000,
            open: 10.0,
            high: 12.0,
            low: 8.0,
            close: 10.0,
            volume: 1_000,
            amount: nil,
            ma66: nil,
            bollUpper: nil,
            bollMid: nil,
            bollLower: nil,
            macdDiff: nil,
            macdDea: nil,
            macdBar: nil,
            globalIndex: 0,
            endGlobalIndex: 0
        )
        let geom = ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3)
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 1,
            pixelShift: 5,
            geometry: geom,
            priceRange: PriceRange(min: 0, max: 20),
            mainChartFrame: CGRect(x: 0, y: 0, width: 200, height: 200)
        )
        for scale in [CGFloat(2.0), CGFloat(3.0)] {
            let mapper = CoordinateMapper(viewport: vp, displayScale: scale)
            let shapes = MainChartLayout.candleShapes(for: [doji][0..<1], mapper: mapper)
            #expect(shapes.count == 1)
            #expect(shapes[0].bodyRect.height == 1.0)
        }
    }

    @Test("Crosshair constants sharpen hairline while preserving subordinate alpha")
    func crosshairConstantsAreSharper() {
        #expect(CrosshairLayout.lineWidthPt == 0.75)
        #expect(CrosshairLayout.lineAlpha == 0.85)
    }

    @Test("VOL and MACD sub-chart bars share candleWidth and 1.0pt min bar height at 3x")
    func volAndMacdBarsShareCandleWidthAndOnePointMinHeight() throws {
        let candles = makeCandles(count: 40)
        let slice = candles[0..<40]
        let config = ChartIndicatorConfig(
            main: .default,
            subChart1: .vol,
            subChart2: .macd,
            subChartParams: .default
        )
        let snapshot = IndicatorCalculator.computeAll(slice, config: config)
        let geom = ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3)
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 400)
        let frames = ChartPanelFrames.split(in: bounds, subChartCount: 2)
        let vp = ChartViewport(
            startIndex: 0,
            visibleCount: 40,
            pixelShift: 5,
            geometry: geom,
            priceRange: PriceRange(min: 95, max: 110),
            mainChartFrame: frames.mainChart
        )

        let built = IndicatorRenderDataBuilder.buildSubCharts(
            snapshot: snapshot,
            config: config,
            candles: slice,
            viewport: vp,
            panelFrames: frames,
            displayScale: 3.0
        )
        #expect(built.count == 2)
        let volChart = try #require(built.first { $0.type == .vol })
        let macdChart = try #require(built.first { $0.type == .macd })

        #expect(!volChart.bars.isEmpty)
        #expect(!macdChart.bars.isEmpty)
        #expect(volChart.bars.allSatisfy { abs($0.rect.width - geom.candleWidth) < 1e-6 && $0.rect.height >= 1.0 })
        #expect(macdChart.bars.allSatisfy { abs($0.rect.width - geom.candleWidth) < 1e-6 && $0.rect.height >= 1.0 })

        // Verify zero-value MACD bar specifically gets 1.0pt min height even at 3x scale.
        var zeroCandles = Array(slice)
        for i in zeroCandles.indices {
            zeroCandles[i] = KLineCandle(
                period: .daily,
                datetime: Int64(1_700_000_000 + i * 86_400),
                open: 100, high: 100, low: 100, close: 100,
                volume: 0, amount: nil, ma66: nil,
                bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: i, endGlobalIndex: i
            )
        }
        let flatSnap = IndicatorCalculator.computeAll(zeroCandles[0..<40], config: config)
        let flatBuilt = IndicatorRenderDataBuilder.buildSubCharts(
            snapshot: flatSnap,
            config: config,
            candles: zeroCandles[0..<40],
            viewport: vp,
            panelFrames: frames,
            displayScale: 3.0
        )
        let flatVol = try #require(flatBuilt.first { $0.type == .vol })
        let flatMacd = try #require(flatBuilt.first { $0.type == .macd })
        #expect(flatVol.bars.allSatisfy { abs($0.rect.height - 1.0) < 1e-6 })
        #expect(flatMacd.bars.allSatisfy { abs($0.rect.height - 1.0) < 1e-6 })
        #expect(IndicatorRenderDataBuilder.subChartMinBarHeightPt == 1.0)
    }
}
