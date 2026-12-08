#if canImport(UIKit)
import CoreGraphics
import Testing
import UIKit
@testable import KlineTrainerContracts

@MainActor
@Suite("UIKit 恒定单行主图图例横向滚动、零冲突手势路由与周期安全裁剪")
struct IndicatorLegendScrollUIKitTests {

    @Test("ChartGestureArbiter 图例点击优先级：退远端光标优先；融合顶栏触达 toggle，单图模式透传轮播")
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
    }

    private func makeSlimConfig() -> ChartIndicatorConfig {
        var config = ChartIndicatorConfig.default
        for idx in config.main.maLines.indices { config.main.maLines[idx].isEnabled = (idx == 0) }
        for idx in config.main.emaLines.indices { config.main.emaLines[idx].isEnabled = false }
        config.main.boll.isEnabled = false
        config.main.sar.isEnabled = false
        config.main.kc.isEnabled = false
        config.main.vwap.isEnabled = false
        return config
    }

    @Test("KLineView.scrollHorizontalLegend 横向平移恒定单行像素并钳位至 [0, maxScrollX]")
    func horizontalScrollShiftsPixelsAndClampsSafely() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 220)
        let bgColor = UIColor(rgba: AppPalette.dark.background)

        var rich = ChartIndicatorConfig.default
        for idx in rich.main.maLines.indices { rich.main.maLines[idx].isEnabled = true }
        for idx in rich.main.emaLines.indices { rich.main.emaLines[idx].isEnabled = true }
        rich.main.boll.isEnabled = true
        rich.main.vwap.isEnabled = true
        let engine = LegendUIKitHarness.makeEngine(candles: LegendUIKitHarness.makeTrendCandles(), config: rich)

        let view = KLineView(frame: bounds)
        view.overrideUserInterfaceStyle = .dark
        view.renderState = RenderStateBuilder.make(
            engine: engine, panel: .upper, bounds: bounds, topBarStyle: .legendOnly
        )
        let legend = try #require(view.renderState.indicatorLegend)
        #expect(legend.mainRows.count == 1)
        let maxScroll = IndicatorLegendLayout.maxHorizontalScrollOffset(for: legend)
        #expect(maxScroll > 40)

        let (initialBytes, w, h) = try LegendUIKitHarness.renderView(view, background: bgColor)
        #expect(view.horizontalLegendScrollOffset == 0)
        #expect(view.scrollHorizontalLegend(by: maxScroll + 80))
        #expect(abs(view.horizontalLegendScrollOffset - maxScroll) < 1e-6)
        let (endBytes, _, _) = try LegendUIKitHarness.renderView(view, background: bgColor)
        #expect(LegendUIKitHarness.countMismatches(a: initialBytes, b: endBytes, width: w, height: h, rect: legend.mainScrollRect) > 30)

        // Switching to a slim config auto-clamps horizontalLegendScrollOffset back to 0.
        engine.chartIndicatorConfig = makeSlimConfig()
        view.renderState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds, topBarStyle: .legendOnly)
        #expect(view.horizontalLegendScrollOffset == 0)
    }

    @Test("顶部图例水平拖拽滚动而不带动主 K 线平移；竖向起手回落切周期；无溢出时照常平移 K 线")
    func coordinatorRoutesHorizontalScrollVerticalSwipeAndNonOverflowChartPan() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 220)
        var rich = ChartIndicatorConfig.default
        for idx in rich.main.maLines.indices { rich.main.maLines[idx].isEnabled = true }
        for idx in rich.main.emaLines.indices { rich.main.emaLines[idx].isEnabled = true }
        rich.main.boll.isEnabled = true
        rich.main.kc.isEnabled = true

        let candlesM3 = LegendUIKitHarness.makeTrendCandles(count: 140)
        let candlesM15 = candlesM3.map {
            KLineCandle(period: .m15, datetime: $0.datetime, open: $0.open, high: $0.high, low: $0.low,
                        close: $0.close, volume: $0.volume, amount: nil, ma66: nil, bollUpper: nil,
                        bollMid: nil, bollLower: nil, macdDiff: nil, macdDea: nil, macdBar: nil,
                        globalIndex: $0.globalIndex, endGlobalIndex: $0.endGlobalIndex)
        }
        let engine = TrainingEngine(
            flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: candlesM3.count - 1),
            allCandles: [.m3: candlesM3, .m15: candlesM15],
            maxTick: candlesM3.count - 1,
            initialTick: candlesM3.count - 1,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .m3,
            initialLowerPeriod: .m15,
            decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
        )
        engine.chartIndicatorConfig = rich

        let view = KLineView(frame: bounds)
        let coord = ChartContainerView(panel: .upper, engine: engine).makeCoordinator()
        coord.attach(to: view)
        coord.sync(panel: .upper, engine: engine, view: view)
        coord.rebuildRenderState(bounds: bounds)

        let legend = try #require(view.renderState.indicatorLegend)
        let maxScroll = IndicatorLegendLayout.maxHorizontalScrollOffset(for: legend)
        #expect(maxScroll > 0)

        let startPt = CGPoint(x: legend.mainScrollRect.midX, y: legend.mainScrollRect.midY)
        let initialOffset = engine.upperPanel.offset
        let initialPeriod = engine.upperPanel.period

        // 1) Horizontal drag on legend band scrolls legend left/right without panning chart or switching period.
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .began, location: startPt, translation: .zero)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: startPt, translation: CGPoint(x: -50, y: 1))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .ended, location: startPt, translation: CGPoint(x: -50, y: 1))
        #expect(abs(view.horizontalLegendScrollOffset - min(50, maxScroll)) < 1e-6)
        #expect(engine.upperPanel.offset == initialOffset)
        #expect(engine.upperPanel.period == initialPeriod)

        // 2) Crosshair active suppresses legend pan completely.
        coord.arbiterForTesting.crosshairMode = true
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .began, location: startPt, translation: .zero)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: startPt, translation: CGPoint(x: -40, y: 0))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .ended, location: startPt, translation: CGPoint(x: -40, y: 0))
        #expect(abs(view.horizontalLegendScrollOffset - min(50, maxScroll)) < 1e-6)
        coord.arbiterForTesting.crosshairMode = false

        // 3) Vertical drag starting inside mainScrollRect falls through .legendCandidate -> .chart vertical period switch!
        var verticalSwipes: [SwipeDirection] = []
        coord.arbiterForTesting.onVerticalSwipe = { verticalSwipes.append($0) }
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .began, location: startPt, translation: .zero)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: CGPoint(x: startPt.x, y: startPt.y - 16), translation: CGPoint(x: 1, y: -16))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .ended, location: CGPoint(x: startPt.x, y: startPt.y - 60), translation: CGPoint(x: 1, y: -60))
        #expect(verticalSwipes == [.up])
        #expect(abs(view.horizontalLegendScrollOffset - min(50, maxScroll)) < 1e-6)

        // 4) Non-overflow legend (single MA indicator) lets horizontal drag pass to chart pan.
        engine.chartIndicatorConfig = makeSlimConfig()
        coord.rebuildRenderState(bounds: bounds)
        let slimLegend = try #require(view.renderState.indicatorLegend)
        #expect(slimLegend.maxHorizontalScrollOffset == 0)
        let panPt = CGPoint(x: slimLegend.mainScrollRect.midX, y: slimLegend.mainScrollRect.midY)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .began, location: panPt, translation: .zero)
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: panPt, translation: CGPoint(x: 12, y: 0))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .changed, location: panPt, translation: CGPoint(x: 52, y: 0))
        coord.arbiterForTesting.handleSinglePanForTesting(phase: .ended, location: panPt, translation: CGPoint(x: 52, y: 0))
        #expect(view.horizontalLegendScrollOffset == 0)
        #expect(engine.upperPanel.offset != initialOffset)
    }

    @Test("B2.6.1-UIKit-PeriodBadge: 单行横向滚动主图图例在零滚动与非零滚动下均严格裁剪且不遮挡旧周期角标")
    func horizontalScrollPreservesPeriodBadgeVisibilityAndClipBounds() throws {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 120)
        let bgRGBA = AppPalette.dark.background
        let bgColor = UIColor(rgba: bgRGBA)
        let badge = CGRect(x: 320 - 44, y: 4, width: 36, height: 14)
        let paddedBadge = badge.insetBy(dx: -2, dy: -2)
        let wideItems = [
            IndicatorLegendItem(text: "MA5:123456.78", colorRole: .text),
            IndicatorLegendItem(text: "MA10:234567.89", colorRole: .slot(1)),
            IndicatorLegendItem(text: "MA20:345678.90", colorRole: .slot(2)),
            IndicatorLegendItem(text: "MA60:456789.01", colorRole: .slot(3))
        ]
        let band = IndicatorLegendLayout.resolveMainBand(
            items: wideItems, mainFrame: bounds, hasPeriodLabel: true, topBarStyle: .legacyTrailingPeriod
        )
        #expect(band.maxHorizontalScrollOffset > 0)

        let legend = IndicatorLegendData(
            mainItems: wideItems, subChartRows: [], mainRows: band.rows,
            mainSafeBandHeight: band.safeBandHeight, mainHitRect: band.hitRect,
            mainScrollRect: band.mainScrollRect, mainContentWidth: band.mainContentWidth,
            maxHorizontalScrollOffset: band.maxHorizontalScrollOffset, hasMainOverflow: true
        )
        let view = KLineView(frame: bounds)
        view.overrideUserInterfaceStyle = .dark
        view.showsLegacyPeriodBadge = true
        view.renderState = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 1),
            frames: ChartPanelFrames.split(in: bounds, subChartCount: 0),
            viewport: ChartViewport(startIndex: 0, visibleCount: 0, pixelShift: 0,
                                      geometry: ChartGeometry(candleStep: 4, candleWidth: 2.8, gap: 1.2),
                                      priceRange: PriceRange(min: 90, max: 150), mainChartFrame: bounds),
            visibleCandles: [], volumeRange: NonDegenerateRange.make(values: []), macdRange: NonDegenerateRange.make(values: []),
            markers: [], drawings: [], crosshairPoint: nil, indicatorLegend: legend
        )

        let emptyView = KLineView(frame: bounds)
        emptyView.overrideUserInterfaceStyle = .dark
        emptyView.showsLegacyPeriodBadge = true
        emptyView.renderState = KLineRenderState(
            panel: PanelViewState(period: .m3, interactionMode: .autoTracking, visibleCount: 0, offset: 0, revision: 1),
            frames: ChartPanelFrames.split(in: bounds, subChartCount: 0),
            viewport: view.renderState.viewport,
            visibleCandles: [], volumeRange: NonDegenerateRange.make(values: []), macdRange: NonDegenerateRange.make(values: []),
            markers: [], drawings: [], crosshairPoint: nil, indicatorLegend: nil
        )

        let (emptyBytes, w, h) = try LegendUIKitHarness.renderView(emptyView, background: bgColor)
        let (zeroBytes, _, _) = try LegendUIKitHarness.renderView(view, background: bgColor)
        #expect(view.scrollHorizontalLegend(by: min(32, band.maxHorizontalScrollOffset)))
        let (scrolledBytes, _, _) = try LegendUIKitHarness.renderView(view, background: bgColor)
        #expect(LegendUIKitHarness.countMismatches(a: emptyBytes, b: zeroBytes, width: w, height: h, rect: paddedBadge) == 0)
        #expect(LegendUIKitHarness.countMismatches(a: emptyBytes, b: scrolledBytes, width: w, height: h, rect: paddedBadge) == 0)
    }
}
#endif
