// ios/Contracts/Tests/KlineTrainerContractsTests/Render/CrosshairSyncRenderTests.swift

import Foundation
import CoreGraphics
import Testing
@testable import KlineTrainerContracts
#if canImport(UIKit)
import UIKit
#endif

private func makeRenderCandles(period: Period = .m60, count: Int = 80) -> [KLineCandle] {
    let base: Int64 = 1_735_689_600
    return (0..<count).map { i in
        let close = 100.0 + Double(i % 10)
        return KLineCandle(
            period: period,
            datetime: base + Int64(i) * 3_600,
            open: close - 0.5,
            high: close + 1.2,
            low: close - 1.2,
            close: close,
            volume: 1_000 + Int64(i * 10),
            amount: nil,
            ma66: close,
            bollUpper: close + 2.0,
            bollMid: close,
            bollLower: close - 2.0,
            macdDiff: Double(i % 5) * 0.1,
            macdDea: Double(i % 4) * 0.08,
            macdBar: 0.04,
            globalIndex: i,
            endGlobalIndex: i
        )
    }
}

@MainActor
private func makeTestEngine(
    candles: [KLineCandle],
    tick: Int = 79,
    subCharts: [SubChartIndicatorType] = [.vol, .macd]
) -> TrainingEngine {
    let atomicM3 = candles.map { c in
        KLineCandle(
            period: .m3, datetime: c.datetime, open: c.open, high: c.high, low: c.low, close: c.close,
            volume: c.volume, amount: c.amount, ma66: c.ma66, bollUpper: c.bollUpper, bollMid: c.bollMid,
            bollLower: c.bollLower, macdDiff: c.macdDiff, macdDea: c.macdDea, macdBar: c.macdBar,
            globalIndex: c.globalIndex, endGlobalIndex: c.endGlobalIndex
        )
    }
    let engine = TrainingEngine(
        flow: NormalFlow(fees: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true), maxTick: candles.count - 1),
        allCandles: [.m3: atomicM3, .m60: candles],
        maxTick: candles.count - 1,
        initialTick: tick,
        initialCapital: 100_000,
        initialCashBalance: 100_000,
        initialUpperPeriod: .m60,
        initialLowerPeriod: .m60,
        decelerationDriverFactory: { FakeFrameDriver(onTick: $0) }
    )
    var cfg = ChartIndicatorConfig.default
    cfg.subChart1 = subCharts.indices.contains(0) ? subCharts[0] : .none
    cfg.subChart2 = subCharts.indices.contains(1) ? subCharts[1] : .none
    engine.chartIndicatorConfig = cfg
    return engine
}

@Suite("CrosshairLayout.resolveSynced 跨屏几何与区间带")
struct CrosshairSyncLayoutTests {

    private func makeSyncedLayoutFixture(
        totalCount: Int = 40,
        visibleRange: Range<Int>,
        size: CGSize,
        subChartCount: Int
    ) -> (slice: ArraySlice<KLineCandle>, frames: ChartPanelFrames, mapper: CoordinateMapper) {
        let candles = makeRenderCandles(count: totalCount)
        let slice = candles[visibleRange]
        let geom = ChartGeometry(candleStep: 10, candleWidth: 7, gap: 3)
        let frames = ChartPanelFrames.split(in: CGRect(origin: .zero, size: size), subChartCount: subChartCount)
        let vp = ChartViewport(
            startIndex: visibleRange.lowerBound,
            visibleCount: visibleRange.count,
            pixelShift: 0,
            geometry: geom,
            priceRange: PriceRange(min: 90, max: 120),
            mainChartFrame: frames.mainChart
        )
        return (slice, frames, CoordinateMapper(viewport: vp, displayScale: 2))
    }

    @Test("同步竖线严格贯穿主图至最底副图（0..2 副图）并生成合规时间标签")
    func verticalLineSpansMainAndSubCharts() {
        let fix = makeSyncedLayoutFixture(
            visibleRange: 0..<40,
            size: CGSize(width: 400, height: 400),
            subChartCount: 2
        )
        let resolved = CrosshairLayout.resolveSynced(
            target: SyncedCrosshairTarget(snappedIndex: 15, highlightIndexRange: 10...15),
            mapper: fix.mapper,
            candles: fix.slice,
            frames: fix.frames,
            subCharts: []
        )
        #expect(resolved != nil)
        if let resolved {
            #expect(resolved.snappedIndex == 15)
            #expect(resolved.verticalLine.from.y == fix.frames.mainChart.minY)
            #expect(resolved.verticalLine.to.y == fix.frames.contentBottomY)
            #expect(resolved.timeLabel.rect.maxY == fix.frames.contentBottomY)
            #expect(resolved.highlightBandRect != nil)
            if let band = resolved.highlightBandRect {
                #expect(abs(band.minY - fix.frames.mainChart.minY) < 1e-6)
                #expect(abs(band.maxY - fix.frames.contentBottomY) < 1e-6)
                #expect(band.width > 0)
            }
        }
    }

    @Test("highlightBandRect 支持左右视口裁切且单根高亮区间为 nil")
    func highlightBandClipsAndOmitsSingleBar() {
        let fix = makeSyncedLayoutFixture(
            visibleRange: 10..<30,
            size: CGSize(width: 200, height: 300),
            subChartCount: 1
        )
        let clipped = CrosshairLayout.resolveSynced(
            target: SyncedCrosshairTarget(snappedIndex: 15, highlightIndexRange: 5...15),
            mapper: fix.mapper,
            candles: fix.slice,
            frames: fix.frames,
            subCharts: []
        )
        #expect(clipped?.highlightBandRect?.minX == fix.frames.mainChart.minX)

        let single = CrosshairLayout.resolveSynced(
            target: SyncedCrosshairTarget(snappedIndex: 15, highlightIndexRange: nil),
            mapper: fix.mapper,
            candles: fix.slice,
            frames: fix.frames,
            subCharts: []
        )
        #expect(single?.highlightBandRect == nil)
    }

    @Test("越界索引安全返回 nil")
    func outOfRangeIndexReturnsNil() {
        let fix = makeSyncedLayoutFixture(
            totalCount: 20,
            visibleRange: 0..<20,
            size: CGSize(width: 200, height: 200),
            subChartCount: 0
        )
        let resolved = CrosshairLayout.resolveSynced(
            target: SyncedCrosshairTarget(snappedIndex: 25, highlightIndexRange: nil),
            mapper: fix.mapper,
            candles: fix.slice,
            frames: fix.frames,
            subCharts: []
        )
        #expect(resolved == nil)
    }
}

@MainActor
@Suite("RenderStateBuilder 跨屏联动与图例聚焦")
struct CrosshairSyncRenderBuilderTests {

    @Test("syncedCrosshair 注入主图与副图图例聚焦索引且不破坏 8 参数公开接口")
    func syncedTargetDrivesLegendFocusAndPublicApi() {
        let candles = makeRenderCandles(count: 80)
        let engine = makeTestEngine(candles: candles)
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 420)
        let target = SyncedCrosshairTarget(snappedIndex: 12, highlightIndexRange: 10...12)

        let syncedState = RenderStateBuilder.make(
            engine: engine,
            panel: .lower,
            bounds: bounds,
            crosshairInput: CrosshairRenderInput(primaryPoint: nil, syncedTarget: target),
            options: RenderBuildOptions()
        )
        #expect(syncedState.syncedCrosshair == target)
        #expect(syncedState.crosshairPoint == nil)

        let publicDefault = RenderStateBuilder.make(
            engine: engine,
            panel: .lower,
            bounds: bounds,
            crosshair: nil
        )
        #expect(publicDefault.syncedCrosshair == nil)

        let overriddenByPrimary = RenderStateBuilder.make(
            engine: engine,
            panel: .lower,
            bounds: bounds,
            crosshairInput: CrosshairRenderInput(
                primaryPoint: CGPoint(x: 150, y: 120),
                syncedTarget: target
            ),
            options: RenderBuildOptions()
        )
        #expect(overriddenByPrimary.syncedCrosshair == nil)
    }
}

@Suite("Theme & CrosshairSidebarContent 4皮肤双脱敏联动适配")
struct CrosshairSyncSkinSanitizationTests {

    private func assertPaletteNeutrality(skin: AppChartSkin, scheme: AppColorScheme) {
        let p = AppPalette.palette(for: scheme, skin: skin)
        #expect(p.syncedCrosshairLine == p.text.withAlpha(0.75))
        #expect(p.syncedCrosshairTimeLabelText == p.text)
        #expect(p.syncedCrosshairHighlightBandFill == p.text.blended(with: p.background, fraction: 0.25).withAlpha(0.10))
        #expect(p.syncedCrosshairHighlightBandBorder == p.text.blended(with: p.background, fraction: 0.35).withAlpha(0.22))
        let derivedTokens = [
            p.syncedCrosshairLine,
            p.syncedCrosshairTimeLabelText,
            p.syncedCrosshairHighlightBandFill,
            p.syncedCrosshairHighlightBandBorder
        ]
        for color in derivedTokens {
            #expect(color.alpha > 0 && color.alpha <= 1.0)
            #expect(skin != .normal || (color != p.candleUp && color != p.candleDown))
        }
    }

    @Test("4 套皮肤日/夜间模式联动配色均从单色 text/background 派生、零红绿泄露")
    func syncedPaletteTokensAreMonochromeNeutralAcrossAllSkins() {
        for skin in AppChartSkin.allCases {
            assertPaletteNeutrality(skin: skin, scheme: .light)
            assertPaletteNeutrality(skin: skin, scheme: .dark)
        }
    }

    @Test("联动 OHLC 信息栏全皮肤与两档脱敏语义一致")
    func sidebarContentFollowsSkinAndSanitization() {
        let candle = makeRenderCandles(period: .m60, count: 5)[3]
        for skin in AppChartSkin.allCases {
            for mode in [CopySanitizationMode.default, CopySanitizationMode.neutralTerms] {
                let content = CrosshairSidebarContent.make(
                    candle: candle,
                    previousClose: 102.0,
                    cursorPrice: candle.close,
                    snappedX: 300,
                    mainChartMidX: 200,
                    cursorReadingOverride: nil,
                    chartSkin: skin,
                    copySanitizationMode: mode
                )
                #expect(!content.cursorPriceText.isEmpty)
                #expect(!content.rows.isEmpty)
            }
        }
    }
}

#if canImport(UIKit)
@MainActor
@Suite("KLineView 联动渲染与脱敏重绘 (UIKit)")
struct KLineViewSyncedRenderUIKitTests {

    private struct RenderedSyncedFixture {
        let view: KLineView
        let state: KLineRenderState
        let image: UIImage
        let bounds: CGRect
    }

    private func renderSyncedKLineView(
        snappedIndex: Int,
        highlightRange: ClosedRange<Int>?
    ) -> RenderedSyncedFixture {
        let candles = makeRenderCandles(count: 60)
        let engine = makeTestEngine(candles: candles, tick: 59)
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 320)
        let syncedState = RenderStateBuilder.make(
            engine: engine,
            panel: .lower,
            bounds: bounds,
            crosshairInput: CrosshairRenderInput(
                primaryPoint: nil,
                syncedTarget: SyncedCrosshairTarget(snappedIndex: snappedIndex, highlightIndexRange: highlightRange)
            ),
            options: RenderBuildOptions()
        )
        let view = KLineView(frame: bounds)
        view.renderState = syncedState
        let renderer = UIGraphicsImageRenderer(size: bounds.size)
        let image = renderer.image { ctx in
            view.layer.render(in: ctx.cgContext)
        }
        return RenderedSyncedFixture(view: view, state: syncedState, image: image, bounds: bounds)
    }

    @Test("WP-A4-4 renderBand: KLineView 绘制联动竖线、大→小区间高亮带与主控十字星均不崩溃")
    func rendersPrimarySyncedAndHighlightBand() {
        let result = renderSyncedKLineView(snappedIndex: 42, highlightRange: 38...42)
        #expect(result.image.size == result.bounds.size)
    }

    @Test("WP-A4-5 sanitizeRedraw: copySanitizationMode 变更在仅存在 syncedCrosshair 时触发重绘且保留联动状态")
    func sanitizationChangeInvalidatesDisplayWhenSyncedActive() {
        let result = renderSyncedKLineView(snappedIndex: 40, highlightRange: nil)
        result.view.copySanitizationMode = .neutralTerms
        #expect(result.view.layer.needsDisplay())
        #expect(result.view.renderState.syncedCrosshair == result.state.syncedCrosshair)
    }
}
#endif
