#if canImport(UIKit)
import CoreGraphics
import Testing
import UIKit
@testable import KlineTrainerContracts

private enum LegendUIKitHarness {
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
                view.draw(view.bounds)
            }
        }
        ctx.draw(try #require(image.cgImage), in: CGRect(x: 0, y: 0, width: w, height: h))
        return (data, w, h)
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
    static func verifyExpandedLegendBackdrop(candles: [KLineCandle], bounds: CGRect, bgRGBA: AppColorRGBA) throws {
        let bgColor = UIColor(rgba: bgRGBA)
        var richConfig = ChartIndicatorConfig.default
        for idx in richConfig.main.maLines.indices { richConfig.main.maLines[idx].isEnabled = true }
        for idx in richConfig.main.emaLines.indices { richConfig.main.emaLines[idx].isEnabled = true }
        richConfig.main.kc.isEnabled = true
        richConfig.subChart1 = .cci
        richConfig.subChart2 = .none
        let engine = makeEngine(candles: candles, config: richConfig)
        let colRS = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds, isMainLegendExpanded: false)
        let expRS = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds, isMainLegendExpanded: true)
        let expLegend = try #require(expRS.indicatorLegend)
        #expect(expLegend.isMainExpanded && expLegend.mainHitRect.height > expLegend.mainSafeBandHeight)

        let colView = KLineView(frame: bounds), expView = KLineView(frame: bounds)
        colView.overrideUserInterfaceStyle = .dark
        expView.overrideUserInterfaceStyle = .dark
        colView.renderState = colRS
        expView.renderState = expRS
        let (colBytes, w, h) = try renderView(colView, background: bgColor)
        let (expBytes, _, _) = try renderView(expView, background: bgColor)
        var diff = 0
        for y in (Int(expLegend.mainSafeBandHeight) + 2)..<min(h - 1, Int(expLegend.mainHitRect.maxY) - 2) {
            for x in 8..<(w - 8) {
                let c = pixelAt(bytes: colBytes, width: w, x: x, y: y)
                let e = pixelAt(bytes: expBytes, width: w, x: x, y: y)
                if abs(Int(c.r) - Int(e.r)) > 4 || abs(Int(c.g) - Int(e.g)) > 4 || abs(Int(c.b) - Int(e.b)) > 4 { diff += 1 }
            }
        }
        #expect(diff > 100)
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

    @Test("KLineView 渲染 SAR 散点与定制线宽虚线、展开态半透明图例浮层且不越过安全带")
    func klineViewRendersSARDotsStyledDashedOverlayAndExpandedLegend() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 400)
        let bgRGBA = AppPalette.dark.background
        let candles = LegendUIKitHarness.makeTrendCandles()
        try LegendUIKitHarness.verifyStyledDashedAndSARPixels(bounds: bounds, bgRGBA: bgRGBA)
        try LegendUIKitHarness.verifyExpandedLegendBackdrop(candles: candles, bounds: bounds, bgRGBA: bgRGBA)
        try LegendUIKitHarness.verifyTinySkipAndSidebarAlignment(candles: candles, bounds: bounds, bgRGBA: bgRGBA)
    }

    @Test("ChartGestureArbiter 图例点击优先级：先退远端光标，有溢出时切展开态而不误落画线锚点")
    func chartGestureArbiterLegendTapPrecedence() throws {
        let arbiter = ChartGestureArbiter()
        var crosshairExits = 0, legendTaps = 0, drawingPoints: [CGPoint] = []
        var remoteActive = true, legendConsumes = true
        arbiter.drawingMode = true
        arbiter.onShouldExitRemoteCrosshair = { remoteActive }
        arbiter.onCrosshairExit = { crosshairExits += 1 }
        arbiter.onHandleLegendTap = { _ in legendTaps += 1; return legendConsumes }
        arbiter.onTap = { drawingPoints.append($0) }

        arbiter.handleTapForTesting(at: CGPoint(x: 30, y: 10))
        #expect(crosshairExits == 1 && legendTaps == 0 && drawingPoints.isEmpty)

        remoteActive = false
        arbiter.crosshairMode = true
        arbiter.handleTapForTesting(at: CGPoint(x: 30, y: 10))
        #expect(crosshairExits == 2 && legendTaps == 0 && drawingPoints.isEmpty)

        arbiter.crosshairMode = false
        arbiter.handleTapForTesting(at: CGPoint(x: 30, y: 10))
        #expect(legendTaps == 1 && drawingPoints.isEmpty)

        legendConsumes = false
        let plotPt = CGPoint(x: 120, y: 180)
        arbiter.handleTapForTesting(at: plotPt)
        #expect(legendTaps == 2 && drawingPoints == [plotPt])

        let bounds = CGRect(x: 0, y: 0, width: 320, height: 500)
        var rich = ChartIndicatorConfig.default
        for idx in rich.main.maLines.indices { rich.main.maLines[idx].isEnabled = true }
        for idx in rich.main.emaLines.indices { rich.main.emaLines[idx].isEnabled = true }
        rich.main.kc.isEnabled = true
        let engine = LegendUIKitHarness.makeEngine(candles: LegendUIKitHarness.makeTrendCandles(), config: rich)
        engine.toggleDrawingMode()
        engine.drawingSession.clearAllShields()

        let view = KLineView(frame: bounds)
        let coord = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        coord.attach(to: view)
        coord.sync(panel: .upper, engine: engine, view: view)
        coord.rebuildRenderState(bounds: bounds)

        let collapsed = try #require(view.renderState.indicatorLegend)
        #expect(collapsed.hasMainOverflow && !collapsed.isMainExpanded)
        let hitPt = CGPoint(x: collapsed.mainHitRect.midX, y: collapsed.mainHitRect.midY)
        coord.arbiterForTesting.handleTapForTesting(at: hitPt)
        #expect(coord.isMainLegendExpanded && view.renderState.indicatorLegend?.isMainExpanded == true && engine.drawings.isEmpty)

        let expanded = try #require(view.renderState.indicatorLegend)
        coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: expanded.mainHitRect.midX, y: expanded.mainHitRect.maxY - 4))
        #expect(!coord.isMainLegendExpanded && view.renderState.indicatorLegend?.isMainExpanded == false && engine.drawings.isEmpty)

        coord.arbiterForTesting.handleTapForTesting(at: hitPt)
        #expect(coord.isMainLegendExpanded)
        engine.chartIndicatorConfig = .default
        coord.rebuildRenderState(bounds: bounds)
        #expect(!coord.isMainLegendExpanded)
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
            sourceViewport: srcVP, focalCandleIndex: 4, focalPrice: 115,
            loupeBounds: loupeBounds, magnification: 2.0, displayScale: 1.0
        ))
        let reprojected = DrawingLoupeLayout.reprojectMainOverlay(overlay, from: srcVP, to: zoomed)
        let repPt = try #require(reprojected.extraPolylines.last?.segments.first?.first)

        let loupeView = DrawingLoupeCanvasView(frame: loupeBounds)
        loupeView.state = DrawingLoupeState(
            sourcePanel: .upper, scheme: .dark, magnification: 2.0, sourceViewport: srcVP,
            visibleCandles: [], drawings: [], draggingDrawingID: nil, draggingNodeIndex: nil,
            focalCandleIndex: 4, focalPrice: 115, snapMatch: nil, showCycleVerticalGuide: false,
            displayScale: 1.0, mainOverlayData: overlay
        )
        let (lBytes, lw, lh) = try LegendUIKitHarness.renderView(loupeView, background: bgColor)
        let lx = Int(repPt.x.rounded()), ly = Int(repPt.y.rounded())
        try #require(lx >= 0 && lx < lw && ly >= 0 && ly < lh)
        #expect(LegendUIKitHarness.colorDistance(LegendUIKitHarness.pixelAt(bytes: lBytes, width: lw, x: lx, y: ly), bearExpected) < 0.15)
    }

    @Test("紧凑 320x120 KLineView 展开 25 项图例支持直接滚动与单指拖拽滚动露出末行像素且不平移 K 线图")
    func compact320x120ExpandedLegendScrollsToExposeFinalRowWithoutPanningChart() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 120)
        let bgRGBA = AppPalette.dark.background
        let bgColor = UIColor(rgba: bgRGBA)
        let items = (1...25).map { i in
            let code = String(format: "%03d", i)
            return IndicatorLegendItem(text: "EMA\(code):100.00", colorRole: .slot(i))
        }
        let mainFrame = bounds
        let band = IndicatorLegendLayout.resolveMainBand(
            items: items, mainFrame: mainFrame, expanded: true, hasPeriodLabel: true
        )
        #expect(band.rows.count == 9)
        let maxScroll = IndicatorLegendLayout.maxExpandedScrollOffset(rows: band.rows, hitRect: band.hitRect)
        #expect(maxScroll > 0)

        let expandedLegend = IndicatorLegendData(
            mainItems: items,
            subChartRows: [],
            mainRows: band.rows,
            mainSafeBandHeight: band.safeBandHeight,
            mainHitRect: band.hitRect,
            hasMainOverflow: band.hasOverflow,
            isMainExpanded: true
        )
        let renderState = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 1),
            frames: ChartPanelFrames.split(in: bounds, subChartCount: 0),
            viewport: ChartViewport(
                startIndex: 0, visibleCount: 0, pixelShift: 0,
                geometry: ChartGeometry(candleStep: 4, candleWidth: 2.8, gap: 1.2),
                priceRange: PriceRange(min: 90, max: 150), mainChartFrame: bounds
            ),
            visibleCandles: [],
            volumeRange: NonDegenerateRange.make(values: []),
            macdRange: NonDegenerateRange.make(values: []),
            markers: [], drawings: [], crosshairPoint: nil,
            indicatorLegend: expandedLegend
        )

        let view = KLineView(frame: bounds)
        view.overrideUserInterfaceStyle = .dark
        view.renderState = renderState
        #expect(view.expandedLegendScrollOffset == 0)

        let (beforeBytes, w, h) = try LegendUIKitHarness.renderView(view, background: bgColor)
        let didScroll = view.scrollExpandedLegend(by: maxScroll + 50)
        #expect(didScroll)
        #expect(abs(view.expandedLegendScrollOffset - maxScroll) < 1e-6)
        let (afterBytes, _, _) = try LegendUIKitHarness.renderView(view, background: bgColor)

        let lastRow = try #require(band.rows.last)
        let scrolledMinY = max(0, Int((lastRow.frame.minY - maxScroll).rounded(.down)))
        let scrolledMaxY = min(h - 1, Int((lastRow.frame.maxY - maxScroll).rounded(.up)))
        var diffBottomPixels = 0
        var litFinalRowPixels = 0
        for y in scrolledMinY...scrolledMaxY {
            for x in 8..<180 {
                let b = LegendUIKitHarness.pixelAt(bytes: beforeBytes, width: w, x: x, y: y)
                let a = LegendUIKitHarness.pixelAt(bytes: afterBytes, width: w, x: x, y: y)
                if abs(Int(a.r) - Int(b.r)) > 6 || abs(Int(a.g) - Int(b.g)) > 6 || abs(Int(a.b) - Int(b.b)) > 6 {
                    diffBottomPixels += 1
                }
                if LegendUIKitHarness.colorDistance(a, bgRGBA) > 0.20 {
                    litFinalRowPixels += 1
                }
            }
        }
        #expect(diffBottomPixels > 20)
        #expect(litFinalRowPixels > 30)

        // ChartContainerView.Coordinator + ChartGestureArbiter 单指拖拽在可滚动图例区内滚动且不平移 K 线图
        var rich = ChartIndicatorConfig.default
        for idx in rich.main.maLines.indices { rich.main.maLines[idx].isEnabled = true }
        for idx in rich.main.emaLines.indices { rich.main.emaLines[idx].isEnabled = true }
        for idx in rich.main.wmaLines.indices { rich.main.wmaLines[idx].isEnabled = true }
        rich.main.kc.isEnabled = true
        rich.main.dc.isEnabled = true
        let engine = LegendUIKitHarness.makeEngine(candles: LegendUIKitHarness.makeTrendCandles(), config: rich)
        let coordView = KLineView(frame: bounds)
        let coord = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        coord.attach(to: coordView)
        coord.sync(panel: .upper, engine: engine, view: coordView)
        coord.rebuildRenderState(bounds: bounds)

        let collapsedCoordLegend = try #require(coordView.renderState.indicatorLegend)
        #expect(collapsedCoordLegend.hasMainOverflow)
        coord.arbiterForTesting.handleTapForTesting(at: CGPoint(x: collapsedCoordLegend.mainHitRect.midX, y: collapsedCoordLegend.mainHitRect.midY))
        let expCoordLegend = try #require(coordView.renderState.indicatorLegend)
        #expect(expCoordLegend.isMainExpanded)
        let coordMaxScroll = IndicatorLegendLayout.maxExpandedScrollOffset(for: expCoordLegend)
        #expect(coordMaxScroll > 0)

        let initialOffset = engine.upperPanel.offset
        let dragStart = CGPoint(x: expCoordLegend.mainHitRect.midX, y: expCoordLegend.mainHitRect.midY)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .began, location: dragStart, translation: .zero)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: dragStart, translation: CGPoint(x: -20, y: -coordMaxScroll))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .ended, location: dragStart, translation: CGPoint(x: -20, y: -coordMaxScroll))
        #expect(abs(coordView.expandedLegendScrollOffset - coordMaxScroll) < 1e-6)
        #expect(engine.upperPanel.offset == initialOffset)

        coord.arbiterForTesting.handleTapForTesting(at: dragStart)
        #expect(!coord.isMainLegendExpanded)
        #expect(coordView.expandedLegendScrollOffset == 0)
    }
}
#endif
