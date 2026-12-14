import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import KlineTrainerContracts

@Suite("WP-A2 主题皮肤语义色阶与零红绿泄露校验")
struct StealthSkinTests {

    private static let stealthSkins: [AppChartSkin] = [.biReport, .grafana, .inkPaper]

    // MARK: - 1. 颜色合规断言 helpers

    private static func hueDegreesAndHSLSaturation(_ rgba: AppColorRGBA) -> (hue: Double, sat: Double) {
        let maxV = max(rgba.red, rgba.green, rgba.blue)
        let minV = min(rgba.red, rgba.green, rgba.blue)
        let delta = maxV - minV
        let lightness = (maxV + minV) / 2.0
        guard delta > 1e-6 else { return (0.0, 0.0) }
        let denom = 1.0 - abs(2.0 * lightness - 1.0)
        let sat = denom > 1e-6 ? delta / denom : 0.0
        var hue: Double
        if maxV == rgba.red {
            hue = ((rgba.green - rgba.blue) / delta).truncatingRemainder(dividingBy: 6.0)
        } else if maxV == rgba.green {
            hue = (rgba.blue - rgba.red) / delta + 2.0
        } else {
            hue = (rgba.red - rgba.green) / delta + 4.0
        }
        hue *= 60.0
        if hue < 0 { hue += 360.0 }
        return (hue, sat)
    }

    private static func chromaAndHSVSaturation(_ rgba: AppColorRGBA) -> (chroma: Double, hsvSat: Double) {
        let maxV = max(rgba.red, rgba.green, rgba.blue)
        let minV = min(rgba.red, rgba.green, rgba.blue)
        let chroma = maxV - minV
        let hsvSat = maxV > 1e-6 ? chroma / maxV : 0.0
        return (chroma, hsvSat)
    }

    private static func isHighSaturationStockRedOrGreen(_ rgba: AppColorRGBA) -> Bool {
        let (hue, sat) = hueDegreesAndHSLSaturation(rgba)
        let isStockRedHue = sat >= 0.28 && (hue <= 26.0 || hue >= 334.0)
        let isRedDominant = (rgba.red - max(rgba.green, rgba.blue)) >= 0.22
        let isStockGreenHue = sat >= 0.24 && hue >= 80.0 && hue <= 172.0
        let isGreenDominant = (rgba.green - max(rgba.red, rgba.blue)) >= 0.14
        return isStockRedHue || isRedDominant || isStockGreenHue || isGreenDominant
    }

    private static func resolveSwiftUIColor(_ color: Color) -> AppColorRGBA {
        let resolved = color.resolve(in: EnvironmentValues())
        return AppColorRGBA(
            red: Double(resolved.red),
            green: Double(resolved.green),
            blue: Double(resolved.blue),
            alpha: Double(resolved.opacity)
        )
    }

    private static func assertZeroStockRedGreen(
        _ rgba: AppColorRGBA,
        context: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(
            !isHighSaturationStockRedOrGreen(rgba),
            "红绿泄露于 \(context): r=\(rgba.red), g=\(rgba.green), b=\(rgba.blue)",
            sourceLocation: sourceLocation
        )
    }

    private static func assertPaletteTokensZeroLeakage(
        _ pal: AppPalette,
        skin: AppChartSkin,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let namedTokens: [(String, AppColorRGBA)] = [
            ("candleUp", pal.candleUp), ("candleDown", pal.candleDown),
            ("ma66", pal.ma66), ("bollLine", pal.bollLine),
            ("macdDIF", pal.macdDIF), ("macdDEA", pal.macdDEA),
            ("macdBarPositive", pal.macdBarPositive), ("macdBarNegative", pal.macdBarNegative),
            ("profitRed", pal.profitRed), ("lossGreen", pal.lossGreen),
            ("background", pal.background), ("text", pal.text),
            ("candles.upStroke", pal.skinTokens.candles.upStroke),
            ("candles.upFill", pal.skinTokens.candles.upFill),
            ("candles.downStroke", pal.skinTokens.candles.downStroke),
            ("candles.downFill", pal.skinTokens.candles.downFill),
            ("candles.hollowDownFill", pal.skinTokens.candles.hollowDownFill),
            ("chrome.surfaceSecondary", pal.skinTokens.chrome.surfaceSecondary),
            ("chrome.activePanelAccent", pal.skinTokens.chrome.activePanelAccent),
            ("chrome.buyButtonTint", pal.skinTokens.chrome.buyButtonTint),
            ("chrome.sellButtonTint", pal.skinTokens.chrome.sellButtonTint),
            ("chrome.destructiveActionTint", pal.skinTokens.chrome.destructiveActionTint),
            ("chrome.snapAccent", pal.skinTokens.chrome.snapAccent),
            ("markers.buyFill", pal.skinTokens.markers.buyFill),
            ("markers.buyText", pal.skinTokens.markers.buyText),
            ("markers.sellFill", pal.skinTokens.markers.sellFill),
            ("markers.sellText", pal.skinTokens.markers.sellText),
            ("crosshairCard.background", pal.skinTokens.crosshairCard.background),
            ("crosshairCard.label", pal.skinTokens.crosshairCard.label),
            ("crosshairCard.flat", pal.skinTokens.crosshairCard.flat),
            ("crosshairCard.neutral", pal.skinTokens.crosshairCard.neutral)
        ]
        for (name, rgba) in namedTokens {
            assertZeroStockRedGreen(rgba, context: "\(skin.rawValue).\(name)", sourceLocation: sourceLocation)
        }
    }

    private static func assertIndicatorsAndDrawingsZeroLeakage(
        skin: AppChartSkin,
        scheme: AppColorScheme,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let effective = skin.effectiveColorScheme(for: scheme)
        let allRoles: [IndicatorColorRole] = [
            .macdBarPositive, .macdBarNegative, .candleUp, .candleDown, .text,
            .macdDIF, .macdDEA, .bollUpper, .bollMid, .bollLower,
            .kdjK, .obv, .kdjD, .atr, .kdjJ, .obvMA,
            .custom(AppColorRGBA(red: 1.0, green: 0.12, blue: 0.12)),
            .custom(AppColorRGBA(red: 0.08, green: 0.85, blue: 0.25))
        ]
        for idx in 0..<16 {
            let slot = IndicatorColorPalette.slotColor(index: idx, scheme: effective, skin: skin)
            assertZeroStockRedGreen(slot, context: "\(skin.rawValue).slot(\(idx))", sourceLocation: sourceLocation)
        }
        assertZeroStockRedGreen(
            IndicatorColorPalette.bollUpper(scheme: effective, skin: skin),
            context: "\(skin.rawValue).bollUpper",
            sourceLocation: sourceLocation
        )
        assertZeroStockRedGreen(
            IndicatorColorPalette.bollMid(scheme: effective, skin: skin),
            context: "\(skin.rawValue).bollMid",
            sourceLocation: sourceLocation
        )
        assertZeroStockRedGreen(
            IndicatorColorPalette.bollLower(scheme: effective, skin: skin),
            context: "\(skin.rawValue).bollLower",
            sourceLocation: sourceLocation
        )
        for role in allRoles {
            assertZeroStockRedGreen(
                role.rgba(for: scheme, skin: skin),
                context: "\(skin.rawValue).role(\(role))",
                sourceLocation: sourceLocation
            )
        }
        for token in DrawingColorToken.allCases {
            let resolved = DrawingColorResolver.resolve(token, scheme: effective, skin: skin)
            assertZeroStockRedGreen(
                resolved,
                context: "\(skin.rawValue).drawing(\(token.rawValue))",
                sourceLocation: sourceLocation
            )
        }
        let settlement = SettlementTheme.forScheme(effective == .dark, skin: skin)
        for (label, color) in [
            ("profit", settlement.profit), ("loss", settlement.loss),
            ("accent", settlement.accent), ("warn", settlement.warn), ("indigo", settlement.indigo)
        ] {
            assertZeroStockRedGreen(
                resolveSwiftUIColor(color),
                context: "\(skin.rawValue).settlement.\(label)",
                sourceLocation: sourceLocation
            )
        }
    }

    private static func makeSyntheticCandles(count: Int = 12) -> [KLineCandle] {
        (0..<count).map { idx in
            let base = 100.0 + Double(idx % 5) * 1.6
            let isUp = idx.isMultiple(of: 2)
            let open = isUp ? base : base + 1.2
            let close = isUp ? base + 1.4 : base - 0.8
            return KLineCandle(
                period: .daily,
                datetime: Int64(20260101 + idx),
                open: open,
                high: max(open, close) + 0.9,
                low: min(open, close) - 0.7,
                close: close,
                volume: Int64(1000 + idx * 150),
                amount: 100_000,
                ma66: base,
                bollUpper: base + 3.0,
                bollMid: base,
                bollLower: base - 3.0,
                macdDiff: isUp ? 0.8 : -0.6,
                macdDea: 0.2,
                macdBar: isUp ? 0.9 : -0.7,
                globalIndex: idx,
                endGlobalIndex: idx
            )
        }
    }

    // MARK: - 2. 正常红绿盘回归一致 + 明暗基底策略

    @Test("正常皮肤与 AppPalette.light / .dark 逐字段一致且遵循 DisplayMode")
    func normalSkinMatchesLegacyPalettesAndRespectsDisplayMode() {
        #expect(AppChartSkin.normal.fixedColorScheme == nil)
        #expect(AppChartSkin.normal.effectiveColorScheme(for: .light) == .light)
        #expect(AppChartSkin.normal.effectiveColorScheme(for: .dark) == .dark)

        #expect(AppChartSkin.biReport.effectiveColorScheme(for: .light) == .light)
        #expect(AppChartSkin.biReport.effectiveColorScheme(for: .dark) == .light)
        #expect(AppChartSkin.inkPaper.effectiveColorScheme(for: .light) == .light)
        #expect(AppChartSkin.inkPaper.effectiveColorScheme(for: .dark) == .light)
        #expect(AppChartSkin.grafana.effectiveColorScheme(for: .light) == .dark)
        #expect(AppChartSkin.grafana.effectiveColorScheme(for: .dark) == .dark)

        for scheme in [AppColorScheme.light, .dark] {
            let legacy = AppPalette.forScheme(scheme)
            let resolved = AppPalette.palette(for: scheme, skin: .normal)
            #expect(resolved.candleUp == legacy.candleUp)
            #expect(resolved.candleDown == legacy.candleDown)
            #expect(resolved.ma66 == legacy.ma66)
            #expect(resolved.bollLine == legacy.bollLine)
            #expect(resolved.macdDIF == legacy.macdDIF)
            #expect(resolved.macdDEA == legacy.macdDEA)
            #expect(resolved.macdBarPositive == legacy.macdBarPositive)
            #expect(resolved.macdBarNegative == legacy.macdBarNegative)
            #expect(resolved.profitRed == legacy.profitRed)
            #expect(resolved.lossGreen == legacy.lossGreen)
            #expect(resolved.background == legacy.background)
            #expect(resolved.gridLine == legacy.gridLine)
            #expect(resolved.text == legacy.text)
            #expect(resolved.skinTokens.candles.usesMonochromeDistinction == false)
            #expect(resolved.skinTokens.crosshairCard.background == AppColorRGBA(white: 0.0, alpha: 0.82))
            #expect(resolved.skinTokens.crosshairCard.border == AppColorRGBA(white: 1.0, alpha: 0.25))
            #expect(resolved.skinTokens.crosshairCard.label == AppColorRGBA(white: 0.55))
            #expect(resolved.skinTokens.crosshairCard.flat == AppColorRGBA(white: 1.0))
            #expect(resolved.skinTokens.crosshairCard.neutral == AppColorRGBA(red: 0.94, green: 0.82, blue: 0.23))
        }
    }

    // MARK: - 3. 3 套非正常皮肤全端零红绿泄露

    @Test("3 套低调主题全量语义色阶 100% 零高饱和股票红绿泄露")
    func nonNormalSkinsHaveZeroStockRedGreenLeakage() {
        for skin in Self.stealthSkins {
            for scheme in [AppColorScheme.light, .dark] {
                let pal = AppPalette.palette(for: scheme, skin: skin)
                Self.assertPaletteTokensZeroLeakage(pal, skin: skin)
                Self.assertIndicatorsAndDrawingsZeroLeakage(skin: skin, scheme: scheme)
            }
        }
    }

    // MARK: - 4. 墨水屏纯灰阶、空心/实心区别与 WCAG 对比度

    @Test("墨水屏风满足纯灰阶低色度与 WCAG 文字对比度 ≥ 4.5")
    func inkPaperMonochromeSaturationAndWCAGContrast() {
        let ink = AppPalette.palette(for: .light, skin: .inkPaper)
        #expect(ink.skinTokens.candles.usesMonochromeDistinction == true)
        #expect(ink.skinTokens.candles.upFill != ink.skinTokens.candles.downFill)
        #expect(ink.skinTokens.markers.buyFill != ink.skinTokens.markers.sellFill)

        var checkList: [AppColorRGBA] = [
            ink.candleUp, ink.candleDown, ink.ma66, ink.bollLine,
            ink.macdDIF, ink.macdDEA, ink.macdBarPositive, ink.macdBarNegative,
            ink.profitRed, ink.lossGreen, ink.background, ink.text,
            ink.skinTokens.chrome.buyButtonTint, ink.skinTokens.chrome.sellButtonTint,
            ink.skinTokens.markers.buyFill, ink.skinTokens.markers.sellFill
        ]
        checkList += (0..<16).map { IndicatorColorPalette.slotColor(index: $0, scheme: .light, skin: .inkPaper) }
        checkList += DrawingColorToken.allCases.map {
            DrawingColorResolver.resolve($0, scheme: .light, skin: .inkPaper)
        }
        checkList.append(IndicatorColorPalette.sanitizeCustomColor(
            AppColorRGBA(red: 1.0, green: 0.0, blue: 0.0),
            scheme: .light,
            skin: .inkPaper
        ))

        for rgba in checkList {
            let (chroma, hsvSat) = Self.chromaAndHSVSaturation(rgba)
            #expect(chroma <= 0.08 && hsvSat <= 0.20, "墨水屏色度过高: chroma=\(chroma), hsvSat=\(hsvSat)")
        }

        for skin in Self.stealthSkins {
            let effective = skin.effectiveColorScheme(for: .light)
            let pal = AppPalette.palette(for: effective, skin: skin)
            #expect(IndicatorColorPalette.contrastRatio(pal.text, pal.background) >= 4.5)
            #expect(IndicatorColorPalette.contrastRatio(pal.crosshairCardFlat, pal.crosshairCardBackground) >= 4.5)
            #expect(IndicatorColorPalette.contrastRatio(pal.skinTokens.markers.buyText, pal.skinTokens.markers.buyFill) >= 4.5)
            #expect(IndicatorColorPalette.contrastRatio(pal.skinTokens.markers.sellText, pal.skinTokens.markers.sellFill) >= 4.5)
        }
        let biSnap = AppPalette.palette(for: .light, skin: .biReport).skinTokens.chrome.snapAccent
        #expect(IndicatorColorPalette.contrastRatio(biSnap, AppColorRGBA(white: 1.0)) >= 4.5)
    }

    // MARK: - 5. 文案中性化与解码容错

    @Test("4 套皮肤展示文案中性克制且支持未知值容错回退 .normal")
    func neutralUiCopyAndTolerantDecoding() {
        let forbiddenWords = ["摸鱼", "防偷窥", "老板键", "stealth", "Stealth"]
        for skin in AppChartSkin.allCases {
            let combined = "\(skin.displayName) \(skin.shortName) \(skin.shortDescription)"
            for word in forbiddenWords {
                #expect(!combined.contains(word))
            }
        }
        #expect(AppChartSkin.decodeTolerant(from: "\"biReport\"") == .biReport)
        #expect(AppChartSkin.decodeTolerant(from: "\"unknown_future_skin\"") == .normal)
        #expect(AppChartSkin.decodeTolerant(from: "") == .normal)
    }

    // MARK: - 6. 19 主图 × 4 皮肤 & 7 副图 × 4 皮肤无崩溃渲染冒烟

    @MainActor
    @Test("19 种主图形态 × 4 皮肤与 7 种副图形态 × 4 皮肤预览画布构造安全")
    func previewCanvasSmokeAcrossAll4Skins() {
        for skin in AppChartSkin.allCases {
            for mainStyle in CandleGlyphStyle.allCases {
                let preview = HostCandleGlyphPreviewCanvas(
                    style: mainStyle,
                    subChartStyle: .classicBars,
                    scheme: .light,
                    chartSkin: skin
                )
                #expect(preview.style == mainStyle)
            }
            for subStyle in SubChartBarStyle.allCases {
                let preview = CandleGlyphPreviewCanvas(
                    style: .allSolid,
                    subChartStyle: subStyle,
                    scheme: .dark,
                    chartSkin: skin
                )
                #expect(preview.subChartStyle == subStyle)
            }
        }
    }

    #if canImport(UIKit)
    @MainActor
    @Test("UIKit 19 主图 × 4 皮肤与 7 副图 × 4 皮肤渲染冒烟")
    func renderSmokeAll19MainAnd7SubChartStylesAcrossAll4Skins() {
        let candles = Self.makeSyntheticCandles()
        let geometry = ChartGeometry(candleStep: 12, candleWidth: 8, gap: 4)
        let mainRect = CGRect(x: 0, y: 0, width: 180, height: 120)
        let viewport = ChartViewport(
            startIndex: 0, visibleCount: candles.count, pixelShift: 0,
            geometry: geometry, priceRange: PriceRange(min: 95, max: 115), mainChartFrame: mainRect
        )
        let mapper = CoordinateMapper(viewport: viewport, displayScale: 2.0)
        let subRect = CGRect(x: 0, y: 124, width: 180, height: 60)
        let bars: [SubChartBarItem] = (0..<candles.count).map { idx in
            let isPos = idx.isMultiple(of: 2)
            let x = CGFloat(idx) * 12 + 2
            return SubChartBarItem(
                rect: CGRect(x: x, y: isPos ? 136 : 154, width: 8, height: 18),
                colorRole: isPos ? .macdBarPositive : .macdBarNegative,
                slotMinX: CGFloat(idx) * 12, slotMaxX: CGFloat(idx + 1) * 12,
                numericValue: isPos ? 1.2 : -1.1, barIndex: idx
            )
        }
        let subRenderData = SubChartRenderData(
            slotIndex: 0, type: .macd, frame: subRect, plotFrame: subRect,
            valueRange: NonDegenerateRange.make(values: [-1.5, 1.5]), zeroLineY: 154,
            referenceLines: [], bars: bars, polylines: [], axisLabels: []
        )
        for skin in AppChartSkin.allCases {
            let effective = skin.effectiveColorScheme(for: .light)
            let palette = UIChartPalette.palette(for: effective, skin: skin)
            for mainStyle in CandleGlyphStyle.allCases {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 120)).image { ctx in
                    CandleGlyphUIKitRenderer.draw(
                        ctx: ctx.cgContext, mapper: mapper, candles: candles[...], palette: palette, style: mainStyle
                    )
                }
                #expect(image.size.width == 180)
            }
            for subStyle in SubChartBarStyle.allCases {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 184)).image { ctx in
                    SubChartBarUIKitRenderer.draw(
                        ctx: ctx.cgContext, slot: subRenderData, style: subStyle,
                        palette: palette, scheme: effective, skin: skin, displayScale: 2.0
                    )
                }
                #expect(image.size.height == 184)
            }
        }
    }
    #endif
}
