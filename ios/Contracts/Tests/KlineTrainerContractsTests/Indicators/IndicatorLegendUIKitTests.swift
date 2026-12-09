#if canImport(UIKit)
import CoreGraphics
import Testing
import UIKit
@testable import KlineTrainerContracts

enum LegendUIKitHarness {
    struct PixelRGB { let r, g, b, a: UInt8 }

    static func makeTrendCandles(count: Int = 80) -> [KLineCandle] {
        (0..<count).map { i in
            let close = i < 40 ? (140.0 - Double(i) * 1.2) : (92.0 + Double(i - 40) * 1.6)
            return KLineCandle(
                period: .m3,
                datetime: Int64(1_700_000_000 + i * 180),
                open: close - 0.4, high: close + 2.0, low: close - 2.0, close: close,
                volume: 1_000 + Int64(i * 30), amount: nil,
                ma66: nil, bollUpper: nil, bollMid: nil, bollLower: nil,
                macdDiff: nil, macdDea: nil, macdBar: nil,
                globalIndex: i, endGlobalIndex: i
            )
        }
    }

    @MainActor
    static func makeEngine(candles: [KLineCandle], config: ChartIndicatorConfig) -> TrainingEngine {
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: candles.count - 1),
            allCandles: [.m3: candles],
            maxTick: candles.count - 1,
            initialTick: candles.count - 1,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m3,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )
        engine.chartIndicatorConfig = config
        return engine
    }

    @MainActor
    static func renderView(_ view: UIView, background: UIColor) throws -> (bytes: [UInt8], width: Int, height: Int) {
        try rasterize(view: view, background: background) { _ in
            view.draw(view.bounds)
        }
    }

    @MainActor
    static func renderUnclippedLegendReference(view: KLineView, background: UIColor) throws -> (bytes: [UInt8], width: Int, height: Int) {
        try rasterize(view: view, background: background) { ctx in
            let mapper = CoordinateMapper(viewport: view.renderState.viewport, displayScale: view.traitCollection.displayScale)
            let priceTicks = AxisGridLayout.priceTicks(mapper: mapper)
            let timeTicks = AxisGridLayout.timeTicks(
                mapper: mapper, candles: view.renderState.visibleCandles,
                period: view.renderState.panel.period, frames: view.renderState.frames
            )
            let axisGrid = AxisGridResolved(
                gridLines: priceTicks.gridLines + timeTicks.gridLines,
                priceLabels: priceTicks.labels,
                timeLabels: timeTicks.labels,
                volumeLabel: nil,
                macdZeroLabel: nil,
                periodLabel: AxisGridLayout.periodLabel(period: view.renderState.panel.period, frames: view.renderState.frames)
            )
            view.drawGridLines(ctx: ctx, resolved: axisGrid)
            view.drawAxisLabels(ctx: ctx, resolved: axisGrid)
            view.drawIndicatorLegend(
                ctx: ctx, legend: view.renderState.indicatorLegend,
                mainFrame: view.renderState.frames.mainChart,
                periodBadgeRect: nil, scheme: view.resolvedColorScheme
            )
        }
    }

    @MainActor
    private static func rasterize(
        view: UIView, background: UIColor, _ drawBlock: (CGContext) -> Void
    ) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let w = Int(view.bounds.width), h = Int(view.bounds.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.preferredRange = .standard
        let resolvedTrait = view.overrideUserInterfaceStyle == .unspecified
            ? view.traitCollection
            : view.traitCollection.modifyingTraits { $0.userInterfaceStyle = view.overrideUserInterfaceStyle }
        let image = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { rendererCtx in
            background.setFill()
            rendererCtx.fill(view.bounds)
            resolvedTrait.performAsCurrent {
                drawBlock(rendererCtx.cgContext)
            }
        }
        ctx.draw(try #require(image.cgImage), in: CGRect(x: 0, y: 0, width: w, height: h))
        return (data, w, h)
    }

    static func countLitPixels(
        bytes: [UInt8], width: Int, height: Int, bgRGBA: AppColorRGBA, rect: CGRect
    ) -> Int {
        let x0 = max(0, Int(rect.minX.rounded(.down))), x1 = min(width, Int(rect.maxX.rounded(.up)))
        let y0 = max(0, Int(rect.minY.rounded(.down))), y1 = min(height, Int(rect.maxY.rounded(.up)))
        guard x0 < x1, y0 < y1 else { return 0 }
        var lit = 0
        for y in y0..<y1 {
            for x in x0..<x1 where colorDistance(pixelAt(bytes: bytes, width: width, x: x, y: y), bgRGBA) > 0.20 {
                lit += 1
            }
        }
        return lit
    }

    static func countMismatches(
        a: [UInt8], b: [UInt8], width: Int, height: Int, rect: CGRect
    ) -> Int {
        let x0 = max(0, Int(rect.minX.rounded(.down))), x1 = min(width, Int(rect.maxX.rounded(.up)))
        let y0 = max(0, Int(rect.minY.rounded(.down))), y1 = min(height, Int(rect.maxY.rounded(.up)))
        guard x0 < x1, y0 < y1 else { return 0 }
        var mismatches = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let pa = pixelAt(bytes: a, width: width, x: x, y: y)
                let pb = pixelAt(bytes: b, width: width, x: x, y: y)
                let diff = max(abs(Int(pa.r) - Int(pb.r)), max(abs(Int(pa.g) - Int(pb.g)), abs(Int(pa.b) - Int(pb.b))))
                if diff > 8 { mismatches += 1 }
            }
        }
        return mismatches
    }

    static func pixelAt(bytes: [UInt8], width: Int, x: Int, y: Int) -> PixelRGB {
        let offset = (y * width + x) * 4
        return PixelRGB(r: bytes[offset], g: bytes[offset + 1], b: bytes[offset + 2], a: bytes[offset + 3])
    }

    static func colorDistance(_ p: PixelRGB, _ rgba: AppColorRGBA) -> Double {
        let dr = Double(p.r) / 255.0 - rgba.red
        let dg = Double(p.g) / 255.0 - rgba.green
        let db = Double(p.b) / 255.0 - rgba.blue
        return sqrt(dr * dr + dg * dg + db * db)
    }

    @MainActor
    static func verifyStyledDashedAndSARPixels(bounds: CGRect, bgRGBA: AppColorRGBA) throws {
        let overlay = MainChartOverlayData(
            maPolylines: [], emaPolylines: [], bollPolylines: [],
            extraPolylines: [
                MainOverlayPolyline(
                    label: "ST", colorRole: .slot(9),
                    segments: [[CGPoint(x: 20, y: 120), CGPoint(x: 280, y: 120)]],
                    lineWidthPt: IndicatorLineWidth.bold.lineWidthPt,
                    dashPattern: IndicatorLineDashStyle.dashed.dashPattern(displayScale: 2.0)
                )
            ],
            scatterGroups: [
                MainOverlayScatterGroup(
                    label: "SAR",
                    points: [
                        MainOverlayScatterPoint(center: CGPoint(x: 100, y: 200), colorRole: .slot(7)),
                        MainOverlayScatterPoint(center: CGPoint(x: 160, y: 220), colorRole: .slot(8))
                    ],
                    radiusPt: IndicatorPointSizeTier.large.radiusPt
                )
            ],
            allOverlayFiniteValues: []
        )
        let state = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 1),
            frames: ChartPanelFrames.split(in: bounds, subChartCount: 0),
            viewport: ChartViewport(
                startIndex: 0, visibleCount: 0, pixelShift: 0,
                geometry: ChartGeometry(candleStep: 4, candleWidth: 2.8, gap: 1.2),
                priceRange: PriceRange(min: 90, max: 150), mainChartFrame: bounds
            ),
            visibleCandles: [], volumeRange: NonDegenerateRange.make(values: []),
            macdRange: NonDegenerateRange.make(values: []), markers: [], drawings: [],
            crosshairPoint: nil, mainOverlayData: overlay
        )
        let view = KLineView(frame: bounds)
        view.overrideUserInterfaceStyle = .dark
        view.renderState = state
        let (bytes, w, _) = try renderView(view, background: UIColor(rgba: bgRGBA))
        var hits = 0, gaps = 0, boldHits = 0
        for x in 30..<260 {
            let hit = colorDistance(pixelAt(bytes: bytes, width: w, x: x, y: 120), bgRGBA) > 0.15
            if hit {
                hits += 1
                if colorDistance(pixelAt(bytes: bytes, width: w, x: x, y: 119), bgRGBA) > 0.10 { boldHits += 1 }
            } else {
                gaps += 1
            }
        }
        #expect(hits > 40 && gaps > 40 && boldHits > 20)
        let bullExpected = IndicatorColorPalette.slotColor(index: 7, scheme: .dark)
        let bearExpected = IndicatorColorPalette.slotColor(index: 8, scheme: .dark)
        #expect(colorDistance(pixelAt(bytes: bytes, width: w, x: 100, y: 200), bullExpected) < 0.15)
        #expect(colorDistance(pixelAt(bytes: bytes, width: w, x: 160, y: 220), bearExpected) < 0.15)
        #expect(colorDistance(pixelAt(bytes: bytes, width: w, x: 100, y: 206), bgRGBA) < 0.05)
    }

    @MainActor
    static func verifySingleRowHorizontalLegendScroll(candles: [KLineCandle], bounds: CGRect, bgRGBA: AppColorRGBA) throws {
        let bgColor = UIColor(rgba: bgRGBA)
        var richConfig = ChartIndicatorConfig.default
        for idx in richConfig.main.maLines.indices { richConfig.main.maLines[idx].isEnabled = true }
        for idx in richConfig.main.emaLines.indices { richConfig.main.emaLines[idx].isEnabled = true }
        richConfig.main.kc.isEnabled = true
        richConfig.subChart1 = .cci
        richConfig.subChart2 = .none
        let engine = makeEngine(candles: candles, config: richConfig)
        let state = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds)
        let legend = try #require(state.indicatorLegend)
        #expect(legend.mainRows.count == 1)
        #expect(legend.maxHorizontalScrollOffset > 0)

        let zeroView = KLineView(frame: bounds), scrolledView = KLineView(frame: bounds)
        zeroView.overrideUserInterfaceStyle = .dark
        scrolledView.overrideUserInterfaceStyle = .dark
        zeroView.renderState = state
        scrolledView.renderState = state
        #expect(scrolledView.scrollHorizontalLegend(by: min(40, legend.maxHorizontalScrollOffset)))
        let (zeroBytes, w, h) = try renderView(zeroView, background: bgColor)
        let (scrolledBytes, _, _) = try renderView(scrolledView, background: bgColor)
        let band = legend.mainScrollRect
        var bandDiff = 0
        for y in max(0, Int(band.minY))..<min(h, Int(band.maxY)) {
            for x in max(0, Int(band.minX))..<min(w, Int(band.maxX)) {
                let c = pixelAt(bytes: zeroBytes, width: w, x: x, y: y)
                let e = pixelAt(bytes: scrolledBytes, width: w, x: x, y: y)
                if abs(Int(c.r) - Int(e.r)) > 4 || abs(Int(c.g) - Int(e.g)) > 4 || abs(Int(c.b) - Int(e.b)) > 4 { bandDiff += 1 }
            }
        }
        #expect(bandDiff > 20)
        // Below legend safe band stays untouched by horizontal legend scroll
        var canvasDiff = 0
        for y in Int(legend.mainSafeBandHeight) + 2 ..< min(h - 1, Int(legend.mainSafeBandHeight) + 18) {
            for x in 8..<(w - 8) {
                let c = pixelAt(bytes: zeroBytes, width: w, x: x, y: y)
                let e = pixelAt(bytes: scrolledBytes, width: w, x: x, y: y)
                if abs(Int(c.r) - Int(e.r)) > 4 || abs(Int(c.g) - Int(e.g)) > 4 || abs(Int(c.b) - Int(e.b)) > 4 { canvasDiff += 1 }
            }
        }
        #expect(canvasDiff == 0)
    }

    @MainActor
    static func verifyTinySkipAndSidebarAlignment(candles: [KLineCandle], bounds: CGRect, bgRGBA: AppColorRGBA) throws {
        let bgColor = UIColor(rgba: bgRGBA)
        var naked = ChartIndicatorConfig.default
        naked.subChart1 = .none
        naked.subChart2 = .none
        naked.main.nakedMode = true
        let tinyBounds = CGRect(x: 0, y: 0, width: 320, height: 60)
        let tinyRS = RenderStateBuilder.make(engine: makeEngine(candles: candles, config: naked), panel: .upper, bounds: tinyBounds)
        #expect(tinyRS.indicatorLegend?.mainSafeBandHeight == 0)
        #expect(tinyRS.indicatorLegend?.mainRows.isEmpty == true)
        let tinyLegendGuard = IndicatorLegendData(
            mainItems: [IndicatorLegendItem(text: "裸K", colorRole: .text)],
            subChartRows: [],
            mainRows: [IndicatorLegendRow(
                items: [IndicatorLegendItem(text: "裸K", colorRole: .text)],
                frame: CGRect(x: 6, y: 4, width: 100, height: 14)
            )],
            mainSafeBandHeight: 13
        )
        let tinyState = KLineRenderState(
            panel: tinyRS.panel, frames: tinyRS.frames,
            viewport: ChartViewport(
                startIndex: 0, visibleCount: 0, pixelShift: 0,
                geometry: tinyRS.viewport.geometry, priceRange: PriceRange(min: 0, max: 0), mainChartFrame: tinyBounds
            ),
            visibleCandles: [], volumeRange: tinyRS.volumeRange, macdRange: tinyRS.macdRange,
            markers: [], drawings: [], crosshairPoint: nil, indicatorLegend: tinyLegendGuard
        )
        let tinyView = KLineView(frame: tinyBounds)
        tinyView.overrideUserInterfaceStyle = .dark
        tinyView.renderState = tinyState
        let (tBytes, tw, _) = try renderView(tinyView, background: bgColor)
        let topNonBg = (4..<12).flatMap { y in (6..<40).map { x in pixelAt(bytes: tBytes, width: tw, x: x, y: y) } }
            .filter { colorDistance($0, bgRGBA) > 0.25 }
        #expect(topNonBg.isEmpty)

        let sbEngine = makeEngine(candles: candles, config: naked)
        let probeRS = RenderStateBuilder.make(engine: sbEngine, panel: .upper, bounds: bounds)
        let safeBand = try #require(probeRS.indicatorLegend?.mainSafeBandHeight)
        let chRS = RenderStateBuilder.make(
            engine: sbEngine, panel: .upper, bounds: bounds,
            crosshair: CGPoint(x: bounds.width * 0.8, y: safeBand + 80)
        )
        let chView = KLineView(frame: bounds)
        chView.overrideUserInterfaceStyle = .dark
        chView.renderState = chRS
        let (chBytes, cw, _) = try renderView(chView, background: bgColor)
        let cardPx = pixelAt(bytes: chBytes, width: cw, x: 12, y: Int(safeBand) + 12)
        let safePx = pixelAt(bytes: chBytes, width: cw, x: 90, y: 12)
        #expect(cardPx.r < 12 && cardPx.g < 12 && cardPx.b < 15)
        #expect(colorDistance(safePx, bgRGBA) < 0.08)
    }
}

@MainActor
@Suite("UIKit 指标渲染、图例防重叠、展开交互与放大镜重投影")
struct IndicatorLegendUIKitTests {

    @Test("measureTextWidth 对常见中英文图例字符串保守 >= UIKit 实测宽度")
    func measureTextWidthConservativeAgainstUIKit() {
        let font = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        for sample in ["MA5:1234.56", "SuperTrend:99.50", "裸K", "布林:100.25"] {
            let uiKitWidth = (sample as NSString).size(withAttributes: attrs).width
            let estimated = IndicatorLegendLayout.measureTextWidth(sample, fontSize: 10)
            #expect(estimated >= uiKitWidth, "\(sample): estimated \(estimated) < UIKit \(uiKitWidth)")
        }
    }

    @Test("KLineView 渲染 SAR 散点与定制线宽虚线、恒定单行横向滚动图例且不越过安全带")
    func klineViewRendersSARDotsStyledDashedOverlayAndHorizontalLegend() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 400)
        let bgRGBA = AppPalette.dark.background
        let candles = LegendUIKitHarness.makeTrendCandles()
        try LegendUIKitHarness.verifyStyledDashedAndSARPixels(bounds: bounds, bgRGBA: bgRGBA)
        try LegendUIKitHarness.verifySingleRowHorizontalLegendScroll(candles: candles, bounds: bounds, bgRGBA: bgRGBA)
        try LegendUIKitHarness.verifyTinySkipAndSidebarAlignment(candles: candles, bounds: bounds, bgRGBA: bgRGBA)
    }

    @Test("DrawingLoupeLayout 重投影 extraPolylines（线宽/虚线）与 SAR 散点")
    func drawingLoupeReprojectsExtraPolylinesAndSARScatterGroups() throws {
        let srcVP = ChartViewport(
            startIndex: 10, visibleCount: 30, pixelShift: 4,
            geometry: ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3),
            priceRange: PriceRange(min: 90, max: 130), mainChartFrame: CGRect(x: 0, y: 21, width: 320, height: 220)
        )
        let loupeBounds = CGRect(x: 0, y: 0, width: 378, height: 137)
        let zoomed = try #require(DrawingLoupeLayout.zoomedMapper(
            sourceViewport: srcVP, focalCandleIndex: 20, focalPrice: 110,
            loupeBounds: loupeBounds, magnification: 2.5, displayScale: 1.0
        ))
        let srcMapper = CoordinateMapper(viewport: srcVP, displayScale: 1.0)
        let overlay = MainChartOverlayData(
            maPolylines: [], emaPolylines: [], bollPolylines: [],
            extraPolylines: [
                MainOverlayPolyline(
                    label: "SuperTrend+", colorRole: .slot(9),
                    segments: [[CGPoint(x: srcMapper.indexToX(18), y: srcMapper.priceToY(108)),
                                CGPoint(x: srcMapper.indexToX(22), y: srcMapper.priceToY(112))]],
                    lineWidthPt: 2.5, dashPattern: [4, 4]
                )
            ],
            scatterGroups: [
                MainOverlayScatterGroup(
                    label: "SAR",
                    points: [MainOverlayScatterPoint(
                        center: CGPoint(x: srcMapper.indexToX(19), y: srcMapper.priceToY(108)),
                        colorRole: .slot(7)
                    )],
                    radiusPt: 3.0
                )
            ],
            allOverlayFiniteValues: [108, 112]
        )

        let reprojected = DrawingLoupeLayout.reprojectMainOverlay(overlay, from: srcVP, to: zoomed)
        let line = try #require(reprojected.extraPolylines.first)
        #expect(line.lineWidthPt == 2.5 && line.dashPattern == [4, 4] && line.colorRole == .slot(9))
        #expect(abs(line.segments[0][0].x - zoomed.indexToX(18)) <= 1.0 && abs(line.segments[0][0].y - zoomed.priceToY(108)) <= 1.0)
        #expect(abs(line.segments[0][1].x - zoomed.indexToX(22)) <= 1.0 && abs(line.segments[0][1].y - zoomed.priceToY(112)) <= 1.0)

        let group = try #require(reprojected.scatterGroups.first)
        #expect(group.radiusPt == 3.0 && group.points.first?.colorRole == .slot(7))
        #expect(abs(group.points[0].center.x - zoomed.indexToX(19)) <= 1.0)
        #expect(abs(group.points[0].center.y - zoomed.priceToY(108)) <= 1.0)

        let loupeView = DrawingLoupeCanvasView(frame: loupeBounds)
        loupeView.state = DrawingLoupeState(
            sourcePanel: .upper, scheme: .dark, magnification: 2.5, sourceViewport: srcVP,
            visibleCandles: [], drawings: [], draggingDrawingID: nil, draggingNodeIndex: nil,
            focalCandleIndex: 20, focalPrice: 110, snapMatch: nil, showCycleVerticalGuide: false,
            displayScale: 1.0, mainOverlayData: overlay
        )
        let (lBytes, lw, lh) = try LegendUIKitHarness.renderView(loupeView, background: UIColor(rgba: AppPalette.dark.background))
        let px = Int(group.points[0].center.x.rounded())
        let py = Int(group.points[0].center.y.rounded())
        try #require(px >= 0 && px < lw && py >= 0 && py < lh)
        let sarPx = LegendUIKitHarness.pixelAt(bytes: lBytes, width: lw, x: px, y: py)
        #expect(LegendUIKitHarness.colorDistance(sarPx, IndicatorColorPalette.slotColor(index: 7, scheme: .dark)) < 0.15)
    }

    @Test("SuperTrend 单点反转段在 KLineView 与 DrawingLoupeCanvasView 上均绘制空头色转向点")
    func superTrendSingletonSegmentRendersOnKLineViewAndLoupe() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 240)
        let bgRGBA = AppPalette.dark.background
        let bgColor = UIColor(rgba: bgRGBA)
        let srcVP = ChartViewport(
            startIndex: 0, visibleCount: 10, pixelShift: 0,
            geometry: ChartGeometry(candleStep: 20, candleWidth: 12, gap: 8),
            priceRange: PriceRange(min: 90, max: 130),
            mainChartFrame: CGRect(x: 0, y: 20, width: 320, height: 220)
        )
        let srcMapper = CoordinateMapper(viewport: srcVP, displayScale: 1.0)
        let singletonPt = CGPoint(x: srcMapper.indexToX(4), y: srcMapper.priceToY(115))
        let overlay = MainChartOverlayData(
            maPolylines: [], emaPolylines: [], bollPolylines: [],
            extraPolylines: [
                MainOverlayPolyline(
                    label: "SuperTrend+", colorRole: .slot(9),
                    segments: [
                        [CGPoint(x: srcMapper.indexToX(2), y: srcMapper.priceToY(100)),
                         CGPoint(x: srcMapper.indexToX(3), y: srcMapper.priceToY(101))],
                        [CGPoint(x: srcMapper.indexToX(5), y: srcMapper.priceToY(102)),
                         CGPoint(x: srcMapper.indexToX(6), y: srcMapper.priceToY(103))]
                    ],
                    lineWidthPt: 2.0, dashPattern: nil
                ),
                MainOverlayPolyline(
                    label: "SuperTrend-", colorRole: .slot(11),
                    segments: [[singletonPt]],
                    lineWidthPt: 2.0, dashPattern: [4, 4]
                )
            ],
            scatterGroups: [],
            allOverlayFiniteValues: [100, 101, 102, 103, 115]
        )

        let state = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 1),
            frames: ChartPanelFrames.split(in: bounds, subChartCount: 0),
            viewport: srcVP,
            visibleCandles: [],
            volumeRange: NonDegenerateRange.make(values: []),
            macdRange: NonDegenerateRange.make(values: []),
            markers: [], drawings: [], crosshairPoint: nil,
            mainOverlayData: overlay
        )
        let klineView = KLineView(frame: bounds)
        klineView.overrideUserInterfaceStyle = .dark
        klineView.renderState = state
        let (kBytes, kw, kh) = try LegendUIKitHarness.renderView(klineView, background: bgColor)
        let kx = Int(singletonPt.x.rounded()), ky = Int(singletonPt.y.rounded())
        try #require(kx >= 0 && kx < kw && ky >= 0 && ky < kh)
        let bearExpected = IndicatorColorPalette.slotColor(index: 11, scheme: .dark)
        #expect(LegendUIKitHarness.colorDistance(LegendUIKitHarness.pixelAt(bytes: kBytes, width: kw, x: kx, y: ky), bearExpected) < 0.15)

        let loupeBounds = CGRect(x: 0, y: 0, width: 320, height: 140)
        let zoomed = try #require(DrawingLoupeLayout.zoomedMapper(
            sourceViewport: srcVP, focalCandleIndex: 5, focalPrice: 118,
            loupeBounds: loupeBounds, magnification: 2.0, displayScale: 1.0
        ))
        let reprojected = DrawingLoupeLayout.reprojectMainOverlay(overlay, from: srcVP, to: zoomed)
        let repPt = try #require(reprojected.extraPolylines.last?.segments.first?.first)

        let loupeView = DrawingLoupeCanvasView(frame: loupeBounds)
        loupeView.state = DrawingLoupeState(
            sourcePanel: .upper, scheme: .dark, magnification: 2.0, sourceViewport: srcVP,
            visibleCandles: [], drawings: [], draggingDrawingID: nil, draggingNodeIndex: nil,
            focalCandleIndex: 5, focalPrice: 118, snapMatch: nil, showCycleVerticalGuide: false,
            displayScale: 1.0, mainOverlayData: overlay
        )
        let (lBytes, lw, lh) = try LegendUIKitHarness.renderView(loupeView, background: bgColor)
        let lx = Int(repPt.x.rounded()), ly = Int(repPt.y.rounded())
        try #require(lx >= 0 && lx < lw && ly >= 0 && ly < lh)
        #expect(LegendUIKitHarness.colorDistance(LegendUIKitHarness.pixelAt(bytes: lBytes, width: lw, x: lx, y: ly), bearExpected) < 0.15)

        // 日间模式下槽位 0（明黄 #B88800）点线：单笔绘制（无深色描边护套），中心线呈现黄色点与浅底空隙，且不产生外缘暗色轮廓
        let lightBg = AppPalette.light.background
        let lightYellow = IndicatorColorPalette.slotColor(index: 0, scheme: .light)
        let dottedDash = IndicatorLineDashStyle.dotted.dashPattern(displayScale: 1.0, lineWidthPt: 1.5)
        let lightOverlay = MainChartOverlayData(
            maPolylines: [], emaPolylines: [], bollPolylines: [],
            extraPolylines: [
                MainOverlayPolyline(
                    label: "MA5", colorRole: .slot(0),
                    segments: [[CGPoint(x: 40, y: 120.5), CGPoint(x: 240, y: 120.5)]],
                    lineWidthPt: 1.5, dashPattern: dottedDash
                )
            ],
            scatterGroups: [],
            allOverlayFiniteValues: []
        )
        let lightState = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 1),
            frames: ChartPanelFrames.split(in: bounds, subChartCount: 0),
            viewport: ChartViewport(
                startIndex: 0, visibleCount: 0, pixelShift: 0,
                geometry: ChartGeometry(candleStep: 4, candleWidth: 2.8, gap: 1.2),
                priceRange: PriceRange(min: 90, max: 150), mainChartFrame: bounds
            ),
            visibleCandles: [], volumeRange: NonDegenerateRange.make(values: []),
            macdRange: NonDegenerateRange.make(values: []), markers: [], drawings: [],
            crosshairPoint: nil, mainOverlayData: lightOverlay
        )
        let lightView = KLineView(frame: bounds)
        lightView.overrideUserInterfaceStyle = .light
        lightView.renderState = lightState
        let (lightBytes, lightW, _) = try LegendUIKitHarness.renderView(lightView, background: UIColor(rgba: lightBg))
        var yellowDotHits = 0, backgroundGapHits = 0, casingCapHits = 0, casingRimHits = 0
        for x in 44..<236 {
            let centerPx = LegendUIKitHarness.pixelAt(bytes: lightBytes, width: lightW, x: x, y: 120)
            if LegendUIKitHarness.colorDistance(centerPx, lightYellow) < 0.25 {
                yellowDotHits += 1
            } else if LegendUIKitHarness.colorDistance(centerPx, lightBg) < 0.12 {
                backgroundGapHits += 1
            } else if centerPx.r < 175 && abs(Int(centerPx.r) - Int(centerPx.b)) < 25 {
                // 不应出现中性深色护套端帽像素（单笔绘制仅在 #B88800 与 #FAFAFC 之间抗锯齿插值）
                casingCapHits += 1
            }
            let rimPx = LegendUIKitHarness.pixelAt(bytes: lightBytes, width: lightW, x: x, y: 119)
            if rimPx.r < 175 && rimPx.g < 140 {
                // 不应出现比前景色 #B88800 (184, 136, 0) 更暗的深色护套外缘轮廓
                casingRimHits += 1
            }
        }
        #expect(yellowDotHits >= 20, "日间明黄点线黄色中心点过少: \(yellowDotHits)")
        #expect(backgroundGapHits >= 20, "日间明黄点线浅底空隙过少: \(backgroundGapHits)")
        #expect(casingCapHits == 0, "日间明黄点线中心轴仍存在深色护套端帽像素: \(casingCapHits)")
        #expect(casingRimHits == 0, "日间明黄点线外缘仍存在深色护套描边像素: \(casingRimHits)")
    }
}
#endif
