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

    @Test("枚举全集 19 种、分组互斥完备、Codable 与容错解码")
    func enumMetadataAndCodable() throws {
        #expect(CandleGlyphStyle.allCases.count == 19)
        #expect(CandleGlyphStyle.default == .allSolid)

        let classic = CandleGlyphGroup.classic.styles
        let minimal = CandleGlyphGroup.minimalGeometric.styles
        let telemetry = CandleGlyphGroup.telemetryAndDots.styles
        #expect(classic.count == 6)
        #expect(minimal.count == 6)
        #expect(telemetry.count == 7)
        #expect(Set(classic).isDisjoint(with: Set(minimal)))
        #expect(Set(classic).isDisjoint(with: Set(telemetry)))
        #expect(Set(minimal).isDisjoint(with: Set(telemetry)))
        #expect(Set(classic + minimal + telemetry) == Set(CandleGlyphStyle.allCases))

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for style in CandleGlyphStyle.allCases {
            try assertCodableAndMetadata(style, encoder: encoder, decoder: decoder)
        }
        #expect(CandleGlyphStyle.decodeTolerant(from: nil) == .allSolid)
        #expect(CandleGlyphStyle.decodeTolerant(from: "unknown_future_style") == .allSolid)
    }

    private func assertCodableAndMetadata(
        _ style: CandleGlyphStyle,
        encoder: JSONEncoder,
        decoder: JSONDecoder
    ) throws {
        let data = try encoder.encode(style)
        let roundTripped = try decoder.decode(CandleGlyphStyle.self, from: data)
        #expect(roundTripped == style)
        #expect(CandleGlyphStyle.decodeTolerant(from: style.rawValue) == style)
        #expect(!style.displayName.isEmpty)
        #expect(!style.shortDescription.isEmpty)
    }

    // MARK: - 12 种形态纯几何断言

    @Test("经典 6 种形态几何差异：全实心 / 阳空阴实 / 双空心 / 隐藏影线 / OHLC 美国线")
    func classicStylesGeometry() {
        let slice = Self.sampleCandles()[...]
        let mapper = Self.makeMapper(candles: slice, step: 12, width: 8, gap: 4)

        let solid = CandleGlyphLayout.classicGlyphs(for: slice, mapper: mapper, style: .allSolid)
        assertClassicGlyphs(solid, expectedCount: 5, allHollow: false, showsWick: true, hasFullWick: true)

        let hollowUp = CandleGlyphLayout.classicGlyphs(for: slice, mapper: mapper, style: .hollowUpSolidDown)
        #expect(hollowUp.count == 5)
        #expect(hollowUp[0].isUp && hollowUp[0].isHollow)
        #expect(!hollowUp[1].isUp && !hollowUp[1].isHollow)

        let allHollow = CandleGlyphLayout.classicGlyphs(for: slice, mapper: mapper, style: .allHollow)
        assertClassicGlyphs(allHollow, expectedCount: 5, allHollow: true, showsWick: true, hasFullWick: false)

        let noWick = CandleGlyphLayout.classicGlyphs(for: slice, mapper: mapper, style: .bodyOnlyNoWick)
        assertClassicGlyphs(noWick, expectedCount: 5, allHollow: false, showsWick: false, hasFullWick: false)
        #expect(noWick.allSatisfy { $0.upperWick == nil && $0.lowerWick == nil })

        let bars = CandleGlyphLayout.ohlcBarGlyphs(for: slice, mapper: mapper)
        #expect(bars.count == 5)
        for bar in bars {
            #expect(bar.openTick.start.x < bar.openTick.end.x)
            #expect(bar.openTick.end.x == bar.spine.start.x)
            #expect(bar.closeTick.start.x == bar.spine.start.x)
            #expect(bar.closeTick.start.x < bar.closeTick.end.x)
        }
    }

    private func assertClassicGlyphs(
        _ glyphs: [ClassicCandleGlyph],
        expectedCount: Int,
        allHollow: Bool,
        showsWick: Bool,
        hasFullWick: Bool
    ) {
        #expect(glyphs.count == expectedCount)
        #expect(glyphs.allSatisfy { $0.isHollow == allHollow })
        #expect(glyphs.allSatisfy { $0.showsWick == showsWick })
        #expect(glyphs.allSatisfy { ($0.fullWick != nil) == hasFullWick })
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
        let nanStepRibbon = CandleGlyphLayout.stepRibbonLayout(for: nanSeries[...], mapper: nanMapper)
        #expect(nanStepRibbon.blocks.count == 2)
        // NaN 断档前后必须拆成 2 条独立折线 run，避免跨坏点连线
        #expect(nanStepRibbon.stepRuns.count == 2)
        #expect(nanStepRibbon.stepRuns.allSatisfy { $0.count == 2 })

        let narrowVolSeries = [
            Self.makeCandle(index: 0, open: 10.0, high: 11.0, low: 9.5, close: 10.6, volume: 100),
            Self.makeCandle(index: 1, open: 10.6, high: 12.0, low: 10.2, close: 11.5, volume: 5000)
        ]
        let narrowVolMapper = Self.makeMapper(candles: narrowVolSeries[...], step: 1.5, width: 1.0, gap: 0.5)
        let narrowBubbles = CandleGlyphLayout.ellipseBubbleGlyphs(for: narrowVolSeries[...], mapper: narrowVolMapper)
        #expect(narrowBubbles.count == 2)
        #expect(narrowBubbles[1].rect.width > narrowBubbles[0].rect.width)
        #expect(narrowBubbles[0].rect.maxX <= narrowBubbles[1].rect.minX + 1e-6)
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

    #if canImport(UIKit)
    @Test("UIKit 12 种 K 线形态与浅深双色渲染像素差异校验")
    @MainActor
    func uiKitRenderAll12StylesSmoke() throws {
        let slice = Self.sampleCandles()[...]
        let haSlice = HeikinAshiTransform.visibleSlice(from: slice, visibleRange: slice.startIndex..<slice.endIndex)
        let mapper = Self.makeMapper(candles: slice, step: 14, width: 9, gap: 5)
        let lightBlank = Self.renderBitmap(slice: slice, mapper: mapper, palette: .light, style: nil)
        let darkBlank = Self.renderBitmap(slice: slice, mapper: mapper, palette: .dark, style: nil)

        var darkBitmaps: [CandleGlyphStyle: [UInt8]] = [:]
        var lightBitmaps: [CandleGlyphStyle: [UInt8]] = [:]
        for style in CandleGlyphStyle.allCases {
            let drawSlice = (style == .heikinAshi) ? haSlice : slice
            let lightPixels = Self.renderBitmap(slice: drawSlice, mapper: mapper, palette: .light, style: style)
            let darkPixels = Self.renderBitmap(slice: drawSlice, mapper: mapper, palette: .dark, style: style)
            let lightGlyphOnly = Self.renderBitmap(
                slice: drawSlice, mapper: mapper, palette: .light, style: style, fillBackground: false
            )
            let darkGlyphOnly = Self.renderBitmap(
                slice: drawSlice, mapper: mapper, palette: .dark, style: style, fillBackground: false
            )
            #expect(lightPixels != lightBlank)
            #expect(darkPixels != darkBlank)
            // 排除背景色填充影响，直接验证同一形态在浅/深双色下前景像素色阶不同
            #expect(lightGlyphOnly != darkGlyphOnly)
            lightBitmaps[style] = lightPixels
            darkBitmaps[style] = darkPixels
        }

        // 全 12 种形态在同一数据与调色板下均应呈现可区分的视觉输出
        let uniqueDarkCount = Set(darkBitmaps.values).count
        let uniqueLightCount = Set(lightBitmaps.values).count
        #expect(uniqueDarkCount == CandleGlyphStyle.allCases.count)
        #expect(uniqueLightCount == CandleGlyphStyle.allCases.count)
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
