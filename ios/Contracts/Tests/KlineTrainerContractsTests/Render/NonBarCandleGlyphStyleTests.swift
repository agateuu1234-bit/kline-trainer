import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts
#if canImport(UIKit)
import UIKit
#endif

@Suite("NonBarCandleGlyphStyle 7种非柱状形态与边界验证")
struct NonBarCandleGlyphStyleTests {

    private static let nonBarStyles: [CandleGlyphStyle] = [
        .extremeEnvelope,
        .openCloseRibbon,
        .closeLineExtremeDots,
        .ecgPathLine,
        .statisticalErrorBar,
        .horizontalDash,
        .directionalChevron
    ]

    private static func makeCandle(
        index: Int,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Int64 = 1000
    ) -> KLineCandle {
        KLineCandle(
            period: .daily,
            datetime: Int64(1_770_000_000 + index * 86_400),
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            amount: nil,
            ma66: nil,
            bollUpper: nil,
            bollMid: nil,
            bollLower: nil,
            macdDiff: nil,
            macdDea: nil,
            macdBar: nil,
            globalIndex: index,
            endGlobalIndex: index
        )
    }

    private static func sampleCandles() -> [KLineCandle] {
        [
            makeCandle(index: 0, open: 10.0, high: 11.2, low: 9.6, close: 10.8, volume: 1200),
            makeCandle(index: 1, open: 10.8, high: 11.6, low: 10.2, close: 10.3, volume: 3600),
            makeCandle(index: 2, open: 10.3, high: 10.3, low: 10.3, close: 10.3, volume: 800),
            makeCandle(index: 3, open: 10.3, high: 12.0, low: 10.0, close: 11.8, volume: 5000),
            makeCandle(index: 4, open: 11.8, high: 12.1, low: 11.1, close: 11.2, volume: 2200)
        ]
    }

    private static func makeMapper(
        candles: ArraySlice<KLineCandle>,
        step: CGFloat = 12,
        width: CGFloat = 8,
        gap: CGFloat = 4
    ) -> CoordinateMapper {
        let range = PriceRange.calculate(from: candles)
        let viewport = ChartViewport(
            startIndex: candles.startIndex,
            visibleCount: candles.count,
            pixelShift: 20,
            geometry: ChartGeometry(candleStep: step, candleWidth: width, gap: gap),
            priceRange: range,
            mainChartFrame: CGRect(x: 0, y: 10, width: 320, height: 220)
        )
        return CoordinateMapper(viewport: viewport, displayScale: 2.0)
    }

    @Test("telemetryAndDots 分组含全部 7 种非柱状形态且文案中性")
    func groupAndNeutralCopy() {
        let group = CandleGlyphGroup.telemetryAndDots
        #expect(group.title == "流线与点云")
        #expect(group.styles == Self.nonBarStyles)
        #expect(Set(group.styles).count == 7)

        let forbidden = ["摸鱼", "防偷窥", "老板键", "stealth", "boss"]
        for style in Self.nonBarStyles {
            #expect(style.group == .telemetryAndDots)
            let combined = "\(style.displayName) \(style.shortDescription)".lowercased()
            for word in forbidden {
                #expect(!combined.contains(word))
            }
            #expect(style != .heikinAshi)
        }
    }

    @Test("7 种非柱状形态纯几何输出有限且单根/极窄槽宽不崩溃")
    func nonBarPureGeometryAndNarrowSlot() {
        let normal = Self.sampleCandles()[...]
        let narrowMapper = Self.makeMapper(candles: normal, step: 1.5, width: 1.0, gap: 0.5)
        let single = [Self.makeCandle(index: 0, open: 10, high: 10, low: 10, close: 10)][...]
        let singleMapper = Self.makeMapper(candles: single, step: 8, width: 5, gap: 3)

        for sliceMapper in [(normal, narrowMapper, 5), (single, singleMapper, 1)] {
            let (slice, mapper, expectedCount) = sliceMapper
            let envRuns = CandleGlyphLayout.extremeEnvelopeRuns(for: slice, mapper: mapper)
            #expect(envRuns.flatMap(\.samples).count == expectedCount)
            #expect(envRuns.flatMap(\.samples).allSatisfy { $0.yHigh.isFinite && $0.yLow.isFinite && $0.yClose.isFinite })

            let ribRuns = CandleGlyphLayout.openCloseRibbonRuns(for: slice, mapper: mapper)
            #expect(ribRuns.flatMap(\.samples).count == expectedCount)
            #expect(ribRuns.flatMap(\.samples).allSatisfy { $0.yOpen.isFinite && $0.yClose.isFinite && $0.extremeDotRadius > 0 })

            let dotRuns = CandleGlyphLayout.closeLineExtremeDotRuns(for: slice, mapper: mapper)
            #expect(dotRuns.flatMap(\.samples).count == expectedCount)

            let ecgBars = CandleGlyphLayout.ecgPathBars(for: slice, mapper: mapper)
            #expect(ecgBars.count == expectedCount)

            let errorBars = CandleGlyphLayout.statisticalErrorBarGlyphs(for: slice, mapper: mapper)
            #expect(errorBars.count == expectedCount)

            let dashes = CandleGlyphLayout.horizontalDashGlyphs(for: slice, mapper: mapper)
            #expect(dashes.count == expectedCount)

            let chevrons = CandleGlyphLayout.directionalChevronGlyphs(for: slice, mapper: mapper)
            #expect(chevrons.count == expectedCount)
        }
    }

    @Test("NaN 坏点分段隔离与心电路径方向校验")
    func nanRunSplittingAndEcgOrder() {
        let withBad = [
            Self.makeCandle(index: 0, open: 10, high: 11, low: 9.5, close: 10.6),
            Self.makeCandle(index: 1, open: 10.6, high: 11.2, low: 10.1, close: 10.2),
            Self.makeCandle(index: 2, open: .nan, high: 12, low: 9, close: 11),
            Self.makeCandle(index: 3, open: 11, high: 12.2, low: 10.5, close: 11.9)
        ][...]
        let mapper = Self.makeMapper(candles: withBad)

        let envRuns = CandleGlyphLayout.extremeEnvelopeRuns(for: withBad, mapper: mapper)
        #expect(envRuns.count == 2)
        #expect(envRuns[0].samples.count == 2)
        #expect(envRuns[1].samples.count == 1)

        let ecg = CandleGlyphLayout.ecgPathBars(for: withBad, mapper: mapper)
        #expect(ecg.count == 3)
        // index 0 阳线: O -> L -> H -> C，屏幕坐标 lower price has larger y
        #expect(ecg[0].previousCloseEnd == nil)
        #expect(ecg[0].firstExtremePoint.y >= ecg[0].secondExtremePoint.y)
        // index 1 阴线: O -> H -> L -> C
        #expect(ecg[1].previousCloseEnd == ecg[0].closePoint)
        #expect(ecg[1].firstExtremePoint.y <= ecg[1].secondExtremePoint.y)
        // index 2 为 NaN 断开，index 3 为新起点
        #expect(ecg[2].previousCloseEnd == nil)
    }

    @Test("空切片返回空集合")
    func emptySliceSafe() {
        let normal = Self.sampleCandles()[...]
        let mapper = Self.makeMapper(candles: normal)
        let empty: ArraySlice<KLineCandle> = []
        #expect(CandleGlyphLayout.extremeEnvelopeRuns(for: empty, mapper: mapper).isEmpty)
        #expect(CandleGlyphLayout.openCloseRibbonRuns(for: empty, mapper: mapper).isEmpty)
        #expect(CandleGlyphLayout.closeLineExtremeDotRuns(for: empty, mapper: mapper).isEmpty)
        #expect(CandleGlyphLayout.ecgPathBars(for: empty, mapper: mapper).isEmpty)
        #expect(CandleGlyphLayout.statisticalErrorBarGlyphs(for: empty, mapper: mapper).isEmpty)
        #expect(CandleGlyphLayout.horizontalDashGlyphs(for: empty, mapper: mapper).isEmpty)
        #expect(CandleGlyphLayout.directionalChevronGlyphs(for: empty, mapper: mapper).isEmpty)
    }

    @Test("7 种非柱状形态严守真实 OHLC 撮合、十字光标与指标隔离")
    @MainActor
    func realOHLCIsolationAcrossAll7Styles() throws {
        let engine = TrainingEngine.preview()
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 420)

        engine.candleGlyphStyle = .allSolid
        let baselineState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds)
        let expectedPrice = engine.currentPrice

        for style in Self.nonBarStyles {
            engine.candleGlyphStyle = style
            let state = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds)
            #expect(state.candleGlyphStyle == style)
            #expect(state.visualCandles == nil)
            #expect(Array(state.visibleCandles) == Array(baselineState.visibleCandles))
            #expect(state.mainOverlayData == baselineState.mainOverlayData)
            #expect(state.subCharts == baselineState.subCharts)
            #expect(abs(engine.currentPrice - expectedPrice) < 1e-12)
        }

        engine.candleGlyphStyle = .extremeEnvelope
        let buy = engine.buy(panel: .upper, shares: 100)
        guard case .success(let op) = buy else {
            Issue.record("Expected buy to succeed with non-bar style active, got: \(buy)")
            return
        }
        #expect(abs(op.price - expectedPrice) < 1e-12)
    }

    #if canImport(UIKit)
    @Test("UIKit 7 种非柱状形态在正常与极窄/单根/一字板边界均无崩溃且各异")
    @MainActor
    func uiKitRenderNonBarStylesAndBoundaries() {
        let slice = Self.sampleCandles()[...]
        let mapper = Self.makeMapper(candles: slice, step: 14, width: 9, gap: 5)
        let blankDark = Self.renderBitmap(slice: slice, mapper: mapper, palette: .dark, style: nil)

        var darkBitmaps: Set<[UInt8]> = []
        for style in Self.nonBarStyles {
            let darkPixels = Self.renderBitmap(slice: slice, mapper: mapper, palette: .dark, style: style)
            let lightGlyph = Self.renderBitmap(slice: slice, mapper: mapper, palette: .light, style: style, fillBackground: false)
            let darkGlyph = Self.renderBitmap(slice: slice, mapper: mapper, palette: .dark, style: style, fillBackground: false)
            #expect(darkPixels != blankDark)
            #expect(lightGlyph != darkGlyph)
            darkBitmaps.insert(darkPixels)
        }
        #expect(darkBitmaps.count == Self.nonBarStyles.count)

        let flatSingle = [Self.makeCandle(index: 0, open: 10, high: 10, low: 10, close: 10)][...]
        let narrowMapper = Self.makeMapper(candles: flatSingle, step: 1.5, width: 1.0, gap: 0.5)
        for style in Self.nonBarStyles {
            let singlePixels = Self.renderBitmap(slice: flatSingle, mapper: narrowMapper, palette: .dark, style: style)
            #expect(singlePixels != blankDark)
        }
    }

    @MainActor
    private static func renderBitmap(
        slice: ArraySlice<KLineCandle>,
        mapper: CoordinateMapper,
        palette: UIChartPalette,
        style: CandleGlyphStyle?,
        fillBackground: Bool = true
    ) -> [UInt8] {
        let width = 320
        let height = 240
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return
            }
            if fillBackground {
                ctx.setFillColor(palette.background.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
            if let style {
                KLineView.drawCandles(ctx: ctx, mapper: mapper, candles: slice, palette: palette, style: style)
            }
        }
        return pixels
    }
    #endif
}
