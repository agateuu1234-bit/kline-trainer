import CoreGraphics
import Foundation
import Testing
@testable import KlineTrainerContracts
#if canImport(UIKit)
import UIKit
#endif

@Suite("CandleGlyphStyle 12种形态与Heikin-Ashi隔离")
struct CandleGlyphStyleTests {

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
            makeCandle(index: 2, open: 10.3, high: 10.5, low: 10.1, close: 10.3, volume: 800),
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

    // MARK: - 元数据、编码与文案边界

    @Test("枚举全集 12 种、分组互斥完备、Codable 与容错解码")
    func enumMetadataAndCodable() throws {
        #expect(CandleGlyphStyle.allCases.count == 12)
        #expect(CandleGlyphStyle.default == .allSolid)

        let classic = CandleGlyphGroup.classic.styles
        let minimal = CandleGlyphGroup.minimalGeometric.styles
        #expect(classic.count == 6)
        #expect(minimal.count == 6)
        #expect(Set(classic).isDisjoint(with: Set(minimal)))
        #expect(Set(classic + minimal) == Set(CandleGlyphStyle.allCases))

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for style in CandleGlyphStyle.allCases {
            let data = try encoder.encode(style)
            let roundTripped = try decoder.decode(CandleGlyphStyle.self, from: data)
            #expect(roundTripped == style)
            #expect(CandleGlyphStyle.decodeTolerant(from: style.rawValue) == style)
            #expect(!style.displayName.isEmpty)
            #expect(!style.shortDescription.isEmpty)
        }
        #expect(CandleGlyphStyle.decodeTolerant(from: nil) == .allSolid)
        #expect(CandleGlyphStyle.decodeTolerant(from: "unknown_future_style") == .allSolid)
    }

    // MARK: - 12 种形态纯几何断言

    @Test("经典 6 种形态几何差异：全实心 / 阳空阴实 / 双空心 / 隐藏影线 / OHLC 美国线")
    func classicStylesGeometry() {
        let slice = Self.sampleCandles()[...]
        let mapper = Self.makeMapper(candles: slice, step: 12, width: 8, gap: 4)

        let solid = CandleGlyphLayout.classicGlyphs(for: slice, mapper: mapper, style: .allSolid)
        #expect(solid.count == 5)
        #expect(solid.allSatisfy { !$0.isHollow && $0.showsWick && $0.fullWick != nil })

        let hollowUp = CandleGlyphLayout.classicGlyphs(for: slice, mapper: mapper, style: .hollowUpSolidDown)
        #expect(hollowUp.count == 5)
        #expect(hollowUp[0].isUp && hollowUp[0].isHollow)
        #expect(!hollowUp[1].isUp && !hollowUp[1].isHollow)

        let allHollow = CandleGlyphLayout.classicGlyphs(for: slice, mapper: mapper, style: .allHollow)
        #expect(allHollow.allSatisfy { $0.isHollow && $0.showsWick && $0.fullWick == nil })

        let noWick = CandleGlyphLayout.classicGlyphs(for: slice, mapper: mapper, style: .bodyOnlyNoWick)
        #expect(noWick.allSatisfy { !$0.showsWick && $0.fullWick == nil && $0.upperWick == nil && $0.lowerWick == nil })

        let bars = CandleGlyphLayout.ohlcBarGlyphs(for: slice, mapper: mapper)
        #expect(bars.count == 5)
        for bar in bars {
            #expect(bar.openTick.start.x < bar.openTick.end.x)
            #expect(bar.openTick.end.x == bar.spine.start.x)
            #expect(bar.closeTick.start.x == bar.spine.start.x)
            #expect(bar.closeTick.start.x < bar.closeTick.end.x)
        }
    }

    @Test("极简 6 种形态几何语义：瀑布块紧贴 / 胶囊包含 / 哑铃 / 椭圆量能调宽 / 3D 圆柱 / 阶梯带")
    func minimalStylesGeometry() {
        let slice = Self.sampleCandles()[...]
        let mapper = Self.makeMapper(candles: slice, step: 12, width: 8, gap: 4)

        let waterfall = CandleGlyphLayout.waterfallBlockGlyphs(for: slice, mapper: mapper)
        #expect(waterfall.count == 5)
        for idx in 1..<waterfall.count {
            #expect(abs(waterfall[idx - 1].rect.maxX - waterfall[idx].rect.minX) < 1e-6)
        }

        let capsules = CandleGlyphLayout.capsuleGlyphs(for: slice, mapper: mapper)
        #expect(capsules.count == 5)
        for cap in capsules {
            #expect(cap.innerRect.minY >= cap.outerRect.minY - 1e-6)
            #expect(cap.innerRect.maxY <= cap.outerRect.maxY + 1e-6)
        }

        let dumbbells = CandleGlyphLayout.dumbbellGlyphs(for: slice, mapper: mapper)
        #expect(dumbbells.count == 5)
        for db in dumbbells {
            #expect(db.closeRadius > db.openRadius)
            #expect(db.spine.start.y <= db.spine.end.y)
        }

        let bubbles = CandleGlyphLayout.ellipseBubbleGlyphs(for: slice, mapper: mapper)
        #expect(bubbles.count == 5)
        // index 3 volume=5000 > index 2 volume=800
        #expect(bubbles[3].rect.width > bubbles[2].rect.width)

        let cylinders = CandleGlyphLayout.cylinderGlyphs(for: slice, mapper: mapper)
        #expect(cylinders.count == 5)
        #expect(cylinders.allSatisfy { $0.cornerRadius <= $0.rect.width * 0.35 + 1e-6 })

        let stepRibbon = CandleGlyphLayout.stepRibbonLayout(for: slice, mapper: mapper)
        #expect(stepRibbon.blocks.count == 5)
        #expect(stepRibbon.stepPoints.count == 10)
    }

    // MARK: - 极端边界安全性

    @Test("全 12 种形态极端边界安全：空序列 / 单根 / 一字板 / 极窄<2pt / 零成交量 / NaN")
    func extremeBoundarySafety() {
        let emptySlice = [KLineCandle]()[...]
        let emptyMapper = Self.makeMapper(candles: emptySlice)
        #expect(CandleGlyphLayout.classicGlyphs(for: emptySlice, mapper: emptyMapper, style: .allSolid).isEmpty)
        #expect(CandleGlyphLayout.ohlcBarGlyphs(for: emptySlice, mapper: emptyMapper).isEmpty)
        #expect(CandleGlyphLayout.waterfallBlockGlyphs(for: emptySlice, mapper: emptyMapper).isEmpty)
        #expect(CandleGlyphLayout.stepRibbonLayout(for: emptySlice, mapper: emptyMapper).blocks.isEmpty)

        let singleFlatZeroVol = [Self.makeCandle(index: 0, open: 10.0, high: 10.0, low: 10.0, close: 10.0, volume: 0)]
        let narrowMapper = Self.makeMapper(candles: singleFlatZeroVol[...], step: 1.5, width: 1.0, gap: 0.5)
        assertAllLayoutsValid(candles: singleFlatZeroVol[...], mapper: narrowMapper, expectedCount: 1)

        let nanSeries = [
            Self.makeCandle(index: 0, open: 10.0, high: 11.0, low: 9.5, close: 10.5, volume: 0),
            Self.makeCandle(index: 1, open: .nan, high: 12.0, low: 9.0, close: .infinity, volume: 0),
            Self.makeCandle(index: 2, open: 10.5, high: 10.5, low: 10.5, close: 10.5, volume: 0)
        ]
        let nanMapper = Self.makeMapper(candles: nanSeries[...], step: 1.5, width: 1.0, gap: 0.5)
        assertAllLayoutsValid(candles: nanSeries[...], mapper: nanMapper, expectedCount: 2)
    }

    private func assertAllLayoutsValid(candles: ArraySlice<KLineCandle>, mapper: CoordinateMapper, expectedCount: Int) {
        let classics = CandleGlyphLayout.classicGlyphs(for: candles, mapper: mapper, style: .hollowUpSolidDown)
        #expect(classics.count == expectedCount)
        // width < 2pt 时空心强制退化为实心防线宽压扁
        #expect(classics.allSatisfy { !$0.isHollow && isRectFinite($0.bodyRect) })
        #expect(CandleGlyphLayout.ohlcBarGlyphs(for: candles, mapper: mapper).count == expectedCount)
        #expect(CandleGlyphLayout.waterfallBlockGlyphs(for: candles, mapper: mapper).allSatisfy { isRectFinite($0.rect) })
        let capsules = CandleGlyphLayout.capsuleGlyphs(for: candles, mapper: mapper)
        #expect(capsules.allSatisfy { isRectFinite($0.outerRect) && isRectFinite($0.innerRect) })
        #expect(CandleGlyphLayout.dumbbellGlyphs(for: candles, mapper: mapper).allSatisfy { $0.closeRadius > 0 && $0.openRadius > 0 })
        #expect(CandleGlyphLayout.ellipseBubbleGlyphs(for: candles, mapper: mapper).allSatisfy { isRectFinite($0.rect) })
        #expect(CandleGlyphLayout.cylinderGlyphs(for: candles, mapper: mapper).allSatisfy { isRectFinite($0.rect) })
        let stepRibbon = CandleGlyphLayout.stepRibbonLayout(for: candles, mapper: mapper)
        #expect(stepRibbon.blocks.count == expectedCount)
        #expect(stepRibbon.stepPoints.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    private func isRectFinite(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite
            && rect.width > 0 && rect.height > 0
    }

    // MARK: - Heikin-Ashi 精度与撮合/十字星/指标/画线隔离

    @Test("Heikin-Ashi 递推公式精度与视口滚动不漂移")
    func heikinAshiPrecisionAndScrollInvariance() {
        let raw = [
            Self.makeCandle(index: 0, open: 10.0, high: 12.0, low: 9.0, close: 11.0),
            Self.makeCandle(index: 1, open: 11.0, high: 13.0, low: 10.5, close: 12.5),
            Self.makeCandle(index: 2, open: 12.5, high: 13.2, low: 11.8, close: 12.0)
        ]
        let ha = HeikinAshiTransform.candles(from: raw)
        #expect(ha.count == 3)

        // Bar 0: haClose = (10+12+9+11)/4 = 10.5, haOpen = (10+11)/2 = 10.5, haHigh = 12, haLow = 9
        #expect(abs(ha[0].close - 10.5) < 1e-12)
        #expect(abs(ha[0].open - 10.5) < 1e-12)
        #expect(abs(ha[0].high - 12.0) < 1e-12)
        #expect(abs(ha[0].low - 9.0) < 1e-12)

        // Bar 1: haClose = (11+13+10.5+12.5)/4 = 11.75, haOpen = (10.5+10.5)/2 = 10.5
        #expect(abs(ha[1].close - 11.75) < 1e-12)
        #expect(abs(ha[1].open - 10.5) < 1e-12)

        // Scroll invariance: slicing 1..<3 matches full[1..<3] and keeps startIndex == 1
        let sliced = HeikinAshiTransform.visibleSlice(from: raw[...], visibleRange: 1..<3)
        #expect(sliced.startIndex == 1)
        #expect(sliced.endIndex == 3)
        #expect(sliced[1] == ha[1])
        #expect(sliced[2] == ha[2])
    }

    @Test("Heikin-Ashi 隔离：撮合价、RenderState 真实序列、十字光标与画线吸附绝不失真")
    @MainActor
    func heikinAshiStrictExecutionAndDataIsolation() throws {
        let engine = TrainingEngine.preview()
        engine.holdOrObserve(panel: .upper)
        engine.holdOrObserve(panel: .upper)
        engine.candleGlyphStyle = .heikinAshi

        let rawTickCandles = try #require(engine.allCandles[.m3])
        let tick = engine.tick.globalTickIndex
        let rawClose = rawTickCandles[tick].close
        let haOfM3 = HeikinAshiTransform.candles(from: rawTickCandles)
        #expect(abs(engine.currentPrice - rawClose) < 1e-12)
        #expect(abs(haOfM3[tick].close - rawClose) > 1e-4)

        let buyResult = engine.buy(panel: .upper, shares: 100)
        guard case .success(let tradeOp) = buyResult else {
            Issue.record("Expected buy to succeed with .heikinAshi visual style active")
            return
        }
        #expect(abs(tradeOp.price - rawClose) < 1e-12)

        let bounds = CGRect(x: 0, y: 0, width: 640, height: 420)
        let rs = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds)
        #expect(rs.candleGlyphStyle == .heikinAshi)
        let visual = try #require(rs.visualCandles)
        #expect(visual.count == rs.visibleCandles.count)
        let firstIdx = rs.visibleCandles.startIndex
        // visibleCandles 严格保留真实 OHLC；visualCandles 为平均 K 线
        #expect(rs.visibleCandles[firstIdx].close != visual[firstIdx].close)

        let sidebar = CrosshairSidebarContent.make(
            candle: rs.visibleCandles[firstIdx],
            previousClose: nil,
            cursorPrice: rs.visibleCandles[firstIdx].close,
            snappedX: 100,
            mainChartMidX: 320
        )
        #expect(sidebar.cursorPriceText == String(format: "%.2f", rs.visibleCandles[firstIdx].close))
        #expect(sidebar.rows.first(where: { $0.label == "收" })?.value == String(format: "%.2f", rs.visibleCandles[firstIdx].close))

        let mapper = CoordinateMapper(viewport: rs.viewport, displayScale: 2.0)
        let targetPt = CGPoint(
            x: mapper.indexToX(firstIdx),
            y: mapper.priceToY(rs.visibleCandles[firstIdx].high)
        )
        let snap = DrawingDragSnap.nearestPriceSnap(
            targetPoint: targetPt,
            visibleCandles: rs.visibleCandles,
            startIndex: firstIdx,
            mapper: mapper,
            targets: .all
        )
        #expect(snap?.price == rs.visibleCandles[firstIdx].high)
    }

    #if canImport(UIKit)
    @Test("UIKit 12 种 K 线形态与浅深双色渲染冒烟")
    @MainActor
    func uiKitRenderAll12StylesSmoke() throws {
        let slice = Self.sampleCandles()[...]
        let mapper = Self.makeMapper(candles: slice, step: 14, width: 9, gap: 5)
        let width = 320
        let height = 240
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        for scheme in [AppColorScheme.light, AppColorScheme.dark] {
            let palette = UIChartPalette.forScheme(scheme)
            for style in CandleGlyphStyle.allCases {
                var pixels = [UInt8](repeating: 0, count: width * height * 4)
                let ctx = try #require(CGContext(
                    data: &pixels,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                KLineView.drawCandles(
                    ctx: ctx,
                    mapper: mapper,
                    candles: slice,
                    palette: palette,
                    style: style
                )
                #expect(pixels.contains(where: { $0 != 0 }))
            }
        }
    }
    #endif
}
