import Testing
import CoreGraphics
@testable import KlineTrainerContracts

@Suite("ChartGeometry")
struct ChartGeometryTests {

    @Test("init + Equatable auto-synth")
    func initAndEquatable() {
        let a = ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2)
        let b = ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2)
        let c = ChartGeometry(candleStep: 9, candleWidth: 6, gap: 2)
        #expect(a == b)
        #expect(a != c)
    }
}

@Suite("ChartPanelFrames")
struct ChartPanelFramesTests {

    @Test("split 60/15/25 比例 + 顺序堆叠")
    func splitProportions() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 1000)
        let f = ChartPanelFrames.split(in: rect)
        #expect(f.mainChart.height == 600)
        #expect(f.volumeChart.height == 150)
        #expect(f.macdChart.height == 250)
        #expect(f.mainChart.minY == 0)
        #expect(f.volumeChart.minY == 600)
        #expect(f.macdChart.minY == 750)
    }

    @Test("非零 origin 保持偏移")
    func splitNonZeroOrigin() {
        let rect = CGRect(x: 50, y: 100, width: 400, height: 1000)
        let f = ChartPanelFrames.split(in: rect)
        #expect(f.mainChart.minX == 50)
        #expect(f.volumeChart.minX == 50)
        #expect(f.mainChart.minY == 100)
        #expect(f.volumeChart.minY == 700)
    }

    @Test("0 高度 rect 全部子 frame 高度为 0")
    func splitZeroHeight() {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 0)
        let f = ChartPanelFrames.split(in: rect)
        #expect(f.mainChart.height == 0)
        #expect(f.volumeChart.height == 0)
        #expect(f.macdChart.height == 0)
    }
}

@Suite("NonDegenerateRange")
struct NonDegenerateRangeTests {

    @Test("empty values → fallback")
    func emptyFallback() {
        let r = NonDegenerateRange.make(values: [])
        #expect(r.lower == 0.0)
        #expect(r.upper == 1.0)
        #expect(r.span == 1.0)
        #expect(r.span > 0)
    }

    @Test("全等值 → 对称 ±pad")
    func equalValues() {
        let r = NonDegenerateRange.make(values: [10.0, 10.0, 10.0])
        #expect(r.lower < 10.0)
        #expect(r.upper > 10.0)
        #expect(r.span > 0)
    }

    @Test("普通 values → span * paddingRatio pad")
    func normalSpanPad() {
        let r = NonDegenerateRange.make(values: [0.0, 100.0])
        let span = 100.0
        let pad = span * 0.02
        #expect(r.lower == -pad)
        #expect(r.upper == 100.0 + pad)
        #expect(r.span > 0)
    }

    @Test("non-default paddingRatio honored")
    func customPaddingRatio() {
        let r = NonDegenerateRange.make(values: [0.0, 100.0], paddingRatio: 0.10)
        let pad = 100.0 * 0.10
        #expect(r.lower == -pad)
        #expect(r.upper == 100.0 + pad)
        #expect(r.span > 0)
    }

    @Test("non-default fallback honored")
    func customFallback() {
        let r = NonDegenerateRange.make(values: [], fallback: -10.0...20.0)
        #expect(r.lower == -10.0)
        #expect(r.upper == 20.0)
        #expect(r.span > 0)
    }

    @Test("全 0 单值 → 1e-6 padding 兜底（防 abs(0)*ratio = 0 退化）")
    func zeroValueFallbackPad() {
        let r = NonDegenerateRange.make(values: [0.0])
        #expect(r.lower < 0.0)
        #expect(r.upper > 0.0)
        #expect(r.span > 0)
        #expect(r.span >= 2e-6)   // pad = 1e-6 on each side → total span = 2e-6
    }

    @Test("empty values + degenerate fallback (0...0) → 退化 fallback 走 single-value padding（codex R1 finding #2）")
    func emptyValuesDegenerateFallback() {
        let r = NonDegenerateRange.make(values: [], fallback: 0.0...0.0)
        #expect(r.span > 0)
        #expect(r.span >= 2e-6)
    }

    @Test("empty values + degenerate fallback (5...5) → 非零退化值也对称 padding")
    func emptyValuesDegenerateNonZeroFallback() {
        let r = NonDegenerateRange.make(values: [], fallback: 5.0...5.0)
        #expect(r.span > 0)
        #expect(r.lower < 5.0)
        #expect(r.upper > 5.0)
    }
}

// MARK: - Helper for PriceRange tests

private func makeCandle(low: Double, high: Double,
                       bollUpper: Double? = nil, bollLower: Double? = nil,
                       ma66: Double? = nil) -> KLineCandle {
    KLineCandle(
        period: .m15, datetime: 0,
        open: low, high: high, low: low, close: high,
        volume: 0, amount: nil, ma66: ma66,
        bollUpper: bollUpper, bollMid: nil, bollLower: bollLower,
        macdDiff: nil, macdDea: nil, macdBar: nil,
        globalIndex: nil, endGlobalIndex: 0
    )
}

@Suite("PriceRange")
struct PriceRangeTests {

    @Test("empty candles → (0, 1)")
    func emptyFallback() {
        let empty: ArraySlice<KLineCandle> = []
        let r = PriceRange.calculate(from: empty)
        #expect(r.min == 0.0)
        #expect(r.max == 1.0)
    }

    @Test("普通 candles 仅 high/low → 按可见振幅 下8%/上14% padding")
    func plainHighLow() {
        #expect(PriceRange.bottomPaddingRatio == 0.08)
        #expect(PriceRange.topPaddingRatio == 0.14)
        let candles = [makeCandle(low: 100, high: 200)]
        let r = PriceRange.calculate(from: candles[...])
        // span = 100 → bottomPad = 8, topPad = 14
        #expect(abs(r.min - 92.0) < 1e-12)
        #expect(abs(r.max - 214.0) < 1e-12)
    }

    @Test("含 bollUpper 扩 hi 后按振幅留白")
    func includesBollUpper() {
        let candles = [makeCandle(low: 100, high: 200, bollUpper: 250)]
        let r = PriceRange.calculate(from: candles[...])
        // 包络 100...250 → span = 150 → bottomPad = 12, topPad = 21
        #expect(abs(r.min - 88.0) < 1e-12)
        #expect(abs(r.max - 271.0) < 1e-12)
    }

    @Test("含 bollLower 扩 lo 后按振幅留白")
    func includesBollLower() {
        let candles = [makeCandle(low: 100, high: 200, bollLower: 80)]
        let r = PriceRange.calculate(from: candles[...])
        // 包络 80...200 → span = 120 → bottomPad = 9.6, topPad = 16.8
        #expect(abs(r.min - 70.4) < 1e-12)
        #expect(abs(r.max - 216.8) < 1e-12)
    }

    @Test("含 ma66 同时扩 lo/hi 后按振幅留白")
    func includesMA66() {
        let candlesHi = [makeCandle(low: 100, high: 200, ma66: 250)]
        let r1 = PriceRange.calculate(from: candlesHi[...])
        // 包络 100...250 → span = 150 → bottomPad = 12, topPad = 21
        #expect(abs(r1.min - 88.0) < 1e-12)
        #expect(abs(r1.max - 271.0) < 1e-12)

        let candlesLo = [makeCandle(low: 100, high: 200, ma66: 50)]
        let r2 = PriceRange.calculate(from: candlesLo[...])
        // 包络 50...200 → span = 150 → bottomPad = 12, topPad = 21
        #expect(abs(r2.min - 38.0) < 1e-12)
        #expect(abs(r2.max - 221.0) < 1e-12)
    }

    @Test("三指标全有 + 同时扩 lo/hi（reviewer test-1）")
    func allThreeIndicators() {
        let candles = [makeCandle(low: 100, high: 200, bollUpper: 240, bollLower: 90, ma66: 250)]
        let r = PriceRange.calculate(from: candles[...])
        // 包络 90...250 → span = 160 → bottomPad = 12.8, topPad = 22.4
        #expect(abs(r.min - 77.2) < 1e-12)
        #expect(abs(r.max - 272.4) < 1e-12)
    }

    @Test("单根 candle 全 nil 指标 → 仅 high/low 按振幅 下8%/上14%")
    func singleCandleNoIndicators() {
        let candles = [makeCandle(low: 50, high: 60)]
        let r = PriceRange.calculate(from: candles[...])
        // span = 10 → bottomPad = 0.8, topPad = 1.4
        #expect(abs(r.min - 49.2) < 1e-12)
        #expect(abs(r.max - 61.4) < 1e-12)
    }

    @Test("日内小振幅回归（000001.SZ 3m 实测 10.9292~11.0489）→ 纵轴按振幅展开不被压扁")
    func intradaySmallAmplitude() {
        let lo = 10.9292
        let hi = 11.0489
        let span = hi - lo
        let candles = [makeCandle(low: lo, high: hi)]
        let r = PriceRange.calculate(from: candles[...])
        #expect(abs(r.min - (lo - span * 0.08)) < 1e-9)
        #expect(abs(r.max - (hi + span * 0.14)) < 1e-9)
        let occupancy = span / (r.max - r.min)
        #expect(occupancy > 0.80)
    }

    @Test("BOLL 与 MA66 包络宽于 K 线时按指标包络留白且全员落在可见区间内")
    func indicatorWiderEnvelopePadding() {
        let candles = [makeCandle(low: 10.95, high: 11.05, bollUpper: 11.20, bollLower: 10.80, ma66: 11.30)]
        let r = PriceRange.calculate(from: candles[...])
        // 包络 10.80...11.30 → span = 0.50 → bottomPad = 0.04, topPad = 0.07
        #expect(abs(r.min - 10.76) < 1e-12)
        #expect(abs(r.max - 11.37) < 1e-12)
        #expect(r.min < 10.80 && r.min < 10.95)
        #expect(r.max > 11.30 && r.max > 11.20 && r.max > 11.05)
    }

    @Test("退化正价区间（hi == lo 一字板/平盘）→ 对称展开且价格刻度与坐标映射正常")
    func degenerateFlatPositivePrice() {
        let single = [makeCandle(low: 11.0, high: 11.0)]
        let multiple = [makeCandle(low: 11.0, high: 11.0), makeCandle(low: 11.0, high: 11.0)]
        for candles in [single, multiple] {
            let r = PriceRange.calculate(from: candles[...])
            #expect(r.min < 11.0 && r.max > 11.0)
            #expect(abs((11.0 - r.min) - (r.max - 11.0)) < 1e-12)
            #expect(abs((11.0 - r.min) - 11.0 * 0.08) < 1e-12)

            let vp = ChartViewport(
                startIndex: 0, visibleCount: candles.count, pixelShift: 0,
                geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
                priceRange: r,
                mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
            )
            let mapper = CoordinateMapper(viewport: vp, displayScale: 2)
            let y = mapper.priceToY(11.0)
            #expect(y.isFinite && y == 300)
            #expect(!AxisGridLayout.priceTicks(mapper: mapper).labels.isEmpty)
        }
    }

    @Test("退化全零价（hi == lo == 0）→ 1e-6 对称兜底且 priceToY 有限非 NaN")
    func degenerateZeroPrice() {
        let candles = [makeCandle(low: 0.0, high: 0.0)]
        let r = PriceRange.calculate(from: candles[...])
        #expect(r.min == -1e-6)
        #expect(r.max == 1e-6)
        #expect(r.max > r.min)

        let vp = ChartViewport(
            startIndex: 0, visibleCount: 1, pixelShift: 0,
            geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
            priceRange: r,
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
        )
        let mapper = CoordinateMapper(viewport: vp, displayScale: 2)
        #expect(mapper.priceToY(0.0).isFinite)
    }

    @Test("低价 0.01 平盘含浮点舍入微差叠加值 → 视作平盘并按 ±8% 展开为 0.0092...0.0108")
    func degenerateFlatPennyPriceWithFloatNoiseOverlays() {
        let candles = [makeCandle(low: 0.01, high: 0.01), makeCandle(low: 0.01, high: 0.01)]
        let ulpNoisyOverlays = [0.009999999999999998, 0.010000000000000002]
        let r = PriceRange.calculate(
            from: candles[...],
            overlayValues: ulpNoisyOverlays,
            maxOverlayExpansionRatio: PriceRange.defaultMainOverlayExpansionRatio
        )
        #expect(abs(r.min - 0.0092) < 1e-9)
        #expect(abs(r.max - 0.0108) < 1e-9)
    }

    @Test("极大有限值 1e308 / greatestFiniteMagnitude / 相邻窄跨度不会因 mid 溢出产生 inf，且端点有界非退化")
    func giantFiniteFlatAndAdjacentRangesStayBoundedAndFinite() {
        let hugeFlat = [makeCandle(low: 1e308, high: 1e308)]
        let rHuge = PriceRange.calculate(from: hugeFlat[...])
        #expect(rHuge.min.isFinite && rHuge.max.isFinite)
        #expect(rHuge.min < 1e308 && rHuge.max > 1e308)
        #expect(rHuge.max - rHuge.min > 0)

        let hugeAdj = [makeCandle(low: 1e308, high: (1e308 as Double).nextUp)]
        let rAdj = PriceRange.calculate(from: hugeAdj[...])
        #expect(rAdj.min.isFinite && rAdj.max.isFinite)
        #expect(rAdj.min < rAdj.max)

        let maxFinite = Double.greatestFiniteMagnitude
        let rMax = PriceRange.calculate(from: [makeCandle(low: maxFinite, high: maxFinite)][...])
        #expect(rMax.min.isFinite && rMax.max.isFinite)
        #expect(rMax.min < rMax.max)
        #expect(rMax.max == maxFinite)
        #expect((rMax.max - rMax.min).isFinite)

        let rNegMax = PriceRange.calculate(from: [makeCandle(low: -maxFinite, high: -maxFinite)][...])
        #expect(rNegMax.min.isFinite && rNegMax.max.isFinite)
        #expect(rNegMax.min < rNegMax.max)
        #expect(rNegMax.min == -maxFinite)
        #expect((rNegMax.max - rNegMax.min).isFinite)
    }

    @MainActor
    @Test("日内小振幅下 CoordinateMapper 往返精度与 DrawingNodeDrag.anchorDelta 映射正常")
    func intradayCoordinateMapperAndDrawingNodeDrag() {
        let candles = [makeCandle(low: 10.9292, high: 11.0489)]
        let r = PriceRange.calculate(from: candles[...])
        let vp = ChartViewport(
            startIndex: 0, visibleCount: 1, pixelShift: 0,
            geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
            priceRange: r,
            mainChartFrame: CGRect(x: 0, y: 0, width: 390, height: 200)
        )
        let mapper = CoordinateMapper(viewport: vp, displayScale: 3)
        for p in [10.9292, 10.989, 11.0489] {
            let roundTripped = mapper.yToPrice(mapper.priceToY(p))
            #expect(abs(roundTripped - p) < 1e-3)
        }
        let delta = DrawingNodeDrag.anchorDelta(translation: CGPoint(x: 8, y: -20), mapper: mapper)
        #expect(delta != nil)
        #expect(delta?.index == 1)
        #expect(delta?.price.isFinite == true)
        #expect((delta?.price ?? 0) > 0)
    }
}

@Suite("ChartViewport")
struct ChartViewportTests {

    private func makeViewport(startIndex: Int = 0, mainChartFrame: CGRect = CGRect(x: 0, y: 0, width: 400, height: 600)) -> ChartViewport {
        ChartViewport(
            startIndex: startIndex,
            visibleCount: 100,
            pixelShift: 0,
            geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
            priceRange: PriceRange(min: 100, max: 200),
            mainChartFrame: mainChartFrame
        )
    }

    @Test("init 6 字段全保留")
    func initFields() {
        let v = makeViewport(startIndex: 50)
        #expect(v.startIndex == 50)
        #expect(v.visibleCount == 100)
        #expect(v.pixelShift == 0)
        #expect(v.geometry.candleStep == 8)
        #expect(v.priceRange.min == 100)
        #expect(v.mainChartFrame.width == 400)
    }

    @Test("Equatable 同字段 ==")
    func equatableSame() {
        let a = makeViewport()
        let b = makeViewport()
        #expect(a == b)
    }

    @Test("Equatable 跨 frame 不同 !=")
    func equatableDifferentFrame() {
        let a = makeViewport(mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let b = makeViewport(mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 800))
        #expect(a != b)
    }
}

@Suite("CoordinateMapper")
struct CoordinateMapperTests {

    private func makeMapper(displayScale: CGFloat = 2,
                           startIndex: Int = 0,
                           candleStep: CGFloat = 8,
                           mainChartFrame: CGRect = CGRect(x: 0, y: 0, width: 400, height: 600),
                           priceMin: Double = 100, priceMax: Double = 200) -> CoordinateMapper {
        CoordinateMapper(
            viewport: ChartViewport(
                startIndex: startIndex, visibleCount: 100, pixelShift: 0,
                geometry: ChartGeometry(candleStep: candleStep, candleWidth: 6, gap: 2),
                priceRange: PriceRange(min: priceMin, max: priceMax),
                mainChartFrame: mainChartFrame
            ),
            displayScale: displayScale
        )
    }

    @Test("indexToX 起点 = 0")
    func indexToXStart() {
        let m = makeMapper(displayScale: 1, startIndex: 0)
        #expect(m.indexToX(0) == 0)
    }

    @Test("indexToX 偏移 N step")
    func indexToXOffset() {
        let m = makeMapper(displayScale: 1, startIndex: 0, candleStep: 8)
        #expect(m.indexToX(10) == 80)
    }

    @Test("priceToY 上界 priceMax → frame.minY")
    func priceToYUpper() {
        let m = makeMapper(priceMin: 100, priceMax: 200)
        // ratio = 1 → raw = maxY - height = 0
        #expect(m.priceToY(200) == 0)
    }

    @Test("priceToY 下界 priceMin → frame.maxY")
    func priceToYLower() {
        let m = makeMapper(mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600),
                          priceMin: 100, priceMax: 200)
        // ratio = 0 → raw = maxY = 600
        #expect(m.priceToY(100) == 600)
    }

    @Test("priceToY 退化 PriceRange(min==max) → NaN（document residual #10 R1 抢答）")
    func priceToYDegenerateRange() {
        // PriceRange.init 不强制 min < max；calculate 路径天然不退化，
        // 但 caller 直接 init 传 min==max 时 (price-min)/0 = NaN，最终输出 NaN。
        // 此 test 显式 character 此行为，抢答 codex push "为啥 PriceRange.init 不验证"。
        // 归 caller side（residual #10）；不加 precondition。
        let m = makeMapper(priceMin: 100, priceMax: 100)
        #expect(m.priceToY(100).isNaN)
    }

    @Test("xToIndex floor 行为（向 -∞ 取整）")
    func xToIndexFloor() {
        let m = makeMapper(startIndex: 0, candleStep: 8)
        #expect(m.xToIndex(0) == 0)
        #expect(m.xToIndex(7.9) == 0)         // floor(7.9/8) = 0
        #expect(m.xToIndex(8) == 1)
        #expect(m.xToIndex(15.9) == 1)        // floor(15.9/8) = 1
    }

    @Test("nearestIndex 就近吸附 K 线中心（左右对称、中心点等距偏向较小 index）")
    func nearestIndexSnapsToNearestCandleCenter() {
        let m = makeMapper(startIndex: 0, candleStep: 10)
        // index 2 中心 x=20：左侧 [15.1, 20) 与右侧 (20, 24.9] 均吸附到 2
        #expect(m.nearestIndex(forX: 19.9) == 2)
        #expect(m.nearestIndex(forX: 15.1) == 2)
        #expect(m.nearestIndex(forX: 20.0) == 2)
        #expect(m.nearestIndex(forX: 24.9) == 2)
        // 精确中点 x=15 距 index 1(10) 与 index 2(20) 均 5pt，严格 < 保留较小 index 1
        #expect(m.nearestIndex(forX: 15.0) == 1)
        // round-trip 覆盖分数 step / shift / displayScale
        for step in [CGFloat(8.2), 10.0, 12.6] {
            for shift in [CGFloat(0), 0.4, -0.3] {
                for scale in [CGFloat(1), 2, 3] {
                    let vp = ChartViewport(
                        startIndex: 5, visibleCount: 80, pixelShift: shift,
                        geometry: ChartGeometry(candleStep: step, candleWidth: step * 0.7, gap: step * 0.3),
                        priceRange: PriceRange(min: 100, max: 200),
                        mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
                    )
                    let mapper = CoordinateMapper(viewport: vp, displayScale: scale)
                    for i in [5, 6, 12, 50] {
                        let cx = mapper.indexToX(i)
                        #expect(mapper.nearestIndex(forX: cx) == i)
                        #expect(mapper.nearestIndex(forX: cx - 0.1) == i)
                    }
                }
            }
        }
    }

    @Test("pixelShift > 0 平移 indexToX 输出（codex R2 finding #1 收敛）")
    func pixelShiftAppliedToIndexToX() {
        // pixelShift 符号契约：pixelShift > 0 = candles 右移
        // indexToX(10) = (10-0)*8 + 4 = 84
        let viewport = ChartViewport(
            startIndex: 0, visibleCount: 100, pixelShift: 4,
            geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
            priceRange: PriceRange(min: 100, max: 200),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
        )
        let m = CoordinateMapper(viewport: viewport, displayScale: 1)
        #expect(m.indexToX(10) == 84)
    }

    @Test("pixelShift round-trip indexToX → xToIndex（symmetric）")
    func pixelShiftRoundTrip() {
        // pixelShift=4: indexToX(5) = 5*8+4 = 44; xToIndex(44) 需返回 5
        let viewport = ChartViewport(
            startIndex: 0, visibleCount: 100, pixelShift: 4,
            geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
            priceRange: PriceRange(min: 100, max: 200),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
        )
        let m = CoordinateMapper(viewport: viewport, displayScale: 1)
        let x = m.indexToX(5)
        #expect(x == 44)
        #expect(m.xToIndex(x) == 5)
    }

    @Test("pixelShift 负值 = candles 左移")
    func pixelShiftNegative() {
        // pixelShift=-3: indexToX(2) = 2*8 + (-3) = 13
        let viewport = ChartViewport(
            startIndex: 0, visibleCount: 100, pixelShift: -3,
            geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
            priceRange: PriceRange(min: 100, max: 200),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
        )
        let m = CoordinateMapper(viewport: viewport, displayScale: 1)
        #expect(m.indexToX(2) == 13)
    }

    @Test("fractional pixelShift round-trip displayScale=1（codex R3 抢答）")
    func fractionalPixelShiftRoundTripScale1() {
        // codex R3 case: pixelShift=0.4, candleStep=8, displayScale=1
        // indexToX(5) = round(40.4) = 40; xToIndex(40) 必须返回 5
        let viewport = ChartViewport(
            startIndex: 0, visibleCount: 100, pixelShift: 0.4,
            geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
            priceRange: PriceRange(min: 100, max: 200),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
        )
        let m = CoordinateMapper(viewport: viewport, displayScale: 1)
        let x = m.indexToX(5)
        #expect(x == 40)
        #expect(m.xToIndex(x) == 5)   // 不修复时 floor((40-0.4)/8) = 4
    }

    @Test("fractional pixelShift round-trip displayScale=2 全 5 个 index 都对称")
    func fractionalPixelShiftRoundTripScale2() {
        let viewport = ChartViewport(
            startIndex: 0, visibleCount: 100, pixelShift: 0.4,
            geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
            priceRange: PriceRange(min: 100, max: 200),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
        )
        let m = CoordinateMapper(viewport: viewport, displayScale: 2)
        for i in [0, 1, 5, 10, 50] {
            let x = m.indexToX(i)
            #expect(m.xToIndex(x) == i)
        }
    }

    @Test("near-half-pixel boundary fractional pixelShift round-trip（drift 兜底）")
    func nearHalfPixelShiftRoundTrip() {
        // pixelShift = 0.49（< 0.5/displayScale*step 但接近边界）
        let viewport = ChartViewport(
            startIndex: 0, visibleCount: 100, pixelShift: 0.49,
            geometry: ChartGeometry(candleStep: 8, candleWidth: 6, gap: 2),
            priceRange: PriceRange(min: 100, max: 200),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
        )
        let m = CoordinateMapper(viewport: viewport, displayScale: 1)
        for i in [0, 1, 3, 7, 12] {
            let x = m.indexToX(i)
            #expect(m.xToIndex(x) == i)
        }
    }

    @Test("fractional candleStep round-trip（codex R4 case + 网格扫描）")
    func fractionalCandleStepRoundTrip() {
        // codex R4 case: candleStep=8.2 pixelShift=0 displayScale=1，indexToX(1)=8 但旧 xToIndex(8)=0
        for step in [CGFloat(8.0), 8.2, 8.5, 8.7, 9.3, 12.6] {
            for shift in [CGFloat(0), 0.4, -0.3, 0.49, 0.51, -0.51] {
                for scale in [CGFloat(1), 2, 3] {
                    let viewport = ChartViewport(
                        startIndex: 0, visibleCount: 100, pixelShift: shift,
                        geometry: ChartGeometry(candleStep: step, candleWidth: 6, gap: 2),
                        priceRange: PriceRange(min: 100, max: 200),
                        mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
                    )
                    let m = CoordinateMapper(viewport: viewport, displayScale: scale)
                    for i in [0, 1, 5, 25, 99] {
                        let x = m.indexToX(i)
                        #expect(m.xToIndex(x) == i,
                            "round-trip 破: step=\(step) shift=\(shift) scale=\(scale) i=\(i) x=\(x) xToIndex=\(m.xToIndex(x))")
                    }
                }
            }
        }
    }

    @Test("yToPrice 反向 priceToY")
    func yToPriceInverse() {
        let m = makeMapper(mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600),
                          priceMin: 100, priceMax: 200)
        let y = m.priceToY(150)
        let price = m.yToPrice(y)
        #expect(abs(price - 150) < 0.01)
    }

    @Test("sub-pixel scale=1 不改变整数 raw")
    func subPixelScale1() {
        let m = makeMapper(displayScale: 1, startIndex: 0, candleStep: 8)
        // raw = 80 → 80 * 1 = 80 → rounded(80) / 1 = 80
        #expect(m.indexToX(10) == 80)
    }

    @Test("sub-pixel scale=2 raw=0.25 → 0.5（.toNearestOrAwayFromZero 抢答 banker's drift, reviewer test-3）")
    func subPixelScale2HalfBoundary() {
        // raw = candleStep * (1 - 0) = 0.25; raw * scale = 0.5
        // .toNearestOrAwayFromZero(0.5) = 1.0 → 1.0 / 2 = 0.5
        // .rounded() (banker's = .toNearestOrEven) would give 0 → 0/2 = 0 (drift)
        // 此 test 验证选 .toNearestOrAwayFromZero 而非默认 banker's
        let m = makeMapper(displayScale: 2, startIndex: 0, candleStep: 0.25)
        #expect(m.indexToX(1) == 0.5)
    }

    @Test("sub-pixel scale=3 不同于 scale=1")
    func subPixelScale3() {
        let m1 = makeMapper(displayScale: 1, startIndex: 0, candleStep: 0.4)
        let m3 = makeMapper(displayScale: 3, startIndex: 0, candleStep: 0.4)
        // m1: raw = 0.4 → rounded(0.4) = 0 → 0/1 = 0
        // m3: raw = 0.4 → 0.4*3 = 1.2 → rounded(1.2) = 1 → 1/3 ≈ 0.333
        #expect(m1.indexToX(1) == 0)
        #expect(abs(m3.indexToX(1) - (1.0/3.0)) < 1e-9)
    }

    @Test("B1：少根数右对齐大 pixelShift 下 CoordinateMapper 往返恒等且与 IndicatorMapper 对齐")
    func rightAlignedLargePixelShiftRoundTripAndIndicatorAlignment() {
        for count in [1, 10, 79] {
            let cs = (0..<count).map { i in
                KLineCandle(period: .monthly, datetime: Int64(i) * 86400,
                            open: 10, high: 11, low: 9, close: 10.5,
                            volume: 100, amount: nil, ma66: nil,
                            bollUpper: nil, bollMid: nil, bollLower: nil,
                            macdDiff: nil, macdDea: nil, macdBar: nil,
                            globalIndex: i, endGlobalIndex: i)
            }
            let ps = PanelViewState(period: .monthly, interactionMode: .autoTracking,
                                    visibleCount: 80, offset: 0, revision: 0)
            for width in [CGFloat(840), 800, 390, 375] {
                let bounds = CGRect(x: 0, y: 0, width: width, height: 600)
                let frames = ChartPanelFrames.split(in: bounds)
                let vp = RenderStateBuilder.makeViewport(panelState: ps, candles: cs, tick: count - 1, bounds: bounds)
                let expectedStep = RenderStateBuilder.candleStep(mainFrameWidth: width, targetVisibleCount: 80)
                let expectedRightMargin = RenderStateBuilder.rightMargin(mainFrameWidth: width, targetVisibleCount: 80)
                #expect(abs(vp.geometry.candleStep - expectedStep) < 1e-9)
                for scale in [CGFloat(1), 2, 3] {
                    let coord = CoordinateMapper(viewport: vp, displayScale: scale)
                    let ind = IndicatorMapper(frame: frames.volumeChart,
                                              valueRange: .make(values: [0, 100]),
                                              geometry: vp.geometry, viewport: vp, displayScale: scale)
                    for i in [0, count / 2, count - 1] {
                        let x = coord.indexToX(i)
                        #expect(coord.xToIndex(x) == i)
                        #expect(coord.nearestIndex(forX: x) == i)
                        #expect(ind.indexToX(i) == x)
                    }
                    #expect(abs(coord.indexToX(count - 1) - (width - expectedRightMargin)) <= (0.5 / scale) + 1e-6)
                }
            }
        }
    }
}

@Suite("IndicatorMapper")
struct IndicatorMapperTests {

    private func makeViewport(candleStep: CGFloat = 8, startIndex: Int = 0) -> ChartViewport {
        ChartViewport(
            startIndex: startIndex, visibleCount: 100, pixelShift: 0,
            geometry: ChartGeometry(candleStep: candleStep, candleWidth: 6, gap: 2),
            priceRange: PriceRange(min: 100, max: 200),
            mainChartFrame: CGRect(x: 0, y: 0, width: 400, height: 600)
        )
    }

    private func makeMapper(displayScale: CGFloat = 2,
                           candleStep: CGFloat = 8,
                           startIndex: Int = 0,
                           valueRange: NonDegenerateRange = .make(values: [0, 100]),
                           frame: CGRect = CGRect(x: 0, y: 600, width: 400, height: 150)) -> IndicatorMapper {
        let v = makeViewport(candleStep: candleStep, startIndex: startIndex)
        return IndicatorMapper(
            frame: frame,
            valueRange: valueRange,
            geometry: v.geometry,
            viewport: v,
            displayScale: displayScale
        )
    }

    @Test("indexToX(i) === CoordinateMapper.indexToX(i) 共享 viewport/scale/geometry（reviewer test-2）")
    func indexToXConsistent() {
        let v = makeViewport(candleStep: 8, startIndex: 0)
        let coord = CoordinateMapper(viewport: v, displayScale: 2)
        let ind = IndicatorMapper(
            frame: CGRect(x: 0, y: 600, width: 400, height: 150),
            valueRange: .make(values: [0, 100]),
            geometry: v.geometry,
            viewport: v,
            displayScale: 2
        )
        for i in [0, 1, 5, 10, 50] {
            #expect(coord.indexToX(i) == ind.indexToX(i))
        }
    }

    @Test("valueToY 上界 valueRange.upper → frame.minY")
    func valueToYUpper() {
        let r = NonDegenerateRange.make(values: [0, 100])
        let m = makeMapper(valueRange: r, frame: CGRect(x: 0, y: 600, width: 400, height: 150))
        // ratio = 1 → raw = maxY - height = 600
        #expect(m.valueToY(r.upper) == 600)
    }

    @Test("valueToY 下界 valueRange.lower → frame.maxY")
    func valueToYLower() {
        let r = NonDegenerateRange.make(values: [0, 100])
        let m = makeMapper(valueRange: r, frame: CGRect(x: 0, y: 600, width: 400, height: 150))
        // ratio = 0 → raw = maxY = 750
        #expect(m.valueToY(r.lower) == 750)
    }

    @Test("sub-pixel rounding 与 CoordinateMapper 同 rule")
    func subPixelConsistent() {
        let m = makeMapper(displayScale: 3, candleStep: 0.4)
        // raw = 0.4 * 3 = 1.2 → .toNearestOrAwayFromZero(1.2) = 1.0 → 1/3
        #expect(abs(m.indexToX(1) - (1.0/3.0)) < 1e-9)
    }

    @Test("valueRange.span > 0 不除零（.make 任何分支 post-condition）")
    func spanNonZero() {
        let m1 = makeMapper(valueRange: .make(values: []))            // empty fallback
        let m2 = makeMapper(valueRange: .make(values: [42, 42, 42]))  // 全等值
        let m3 = makeMapper(valueRange: .make(values: [0]))           // 单 0 值
        // 都不应崩；valueToY 任何输入应产生有限 CGFloat
        #expect(m1.valueToY(0).isFinite)
        #expect(m2.valueToY(42).isFinite)
        #expect(m3.valueToY(0).isFinite)
    }

    @Test("yToValue 与 valueToY 互逆（上界/下界/中点及零高守卫）")
    func yToValueRoundTrip() {
        let r = NonDegenerateRange.make(values: [-50, 150])
        let frame = CGRect(x: 0, y: 600, width: 400, height: 200)
        let m = makeMapper(valueRange: r, frame: frame)
        #expect(abs(m.yToValue(frame.minY) - r.upper) < 1e-6)
        #expect(abs(m.yToValue(frame.maxY) - r.lower) < 1e-6)
        let sample = 62.5
        let y = m.valueToY(sample)
        #expect(abs(m.yToValue(y) - sample) < 1.0)

        let zeroMapper = makeMapper(valueRange: r, frame: CGRect(x: 0, y: 600, width: 400, height: 0))
        #expect(zeroMapper.yToValue(600) == r.lower)
    }
}
