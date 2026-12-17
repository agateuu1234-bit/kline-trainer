import CoreGraphics
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import KlineTrainerContracts

@Suite("WP-A8 VPVR 皮肤色阶与界面文案消费校验")
struct VpvrSkinAndCopyTests {

    private static let stealthSkins: [AppChartSkin] = [.biReport, .grafana, .inkPaper]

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

    @Test("VpvrSkinTokens across stealth skins pass zero red/green leakage and inkPaper monochrome invariants")
    func vpvrSkinTokensStealthZeroLeakageAndInkPaperMonochrome() {
        for skin in Self.stealthSkins {
            for scheme in [AppColorScheme.light, .dark] {
                let pal = AppPalette.palette(for: scheme, skin: skin)
                let vpvr = pal.skinTokens.vpvr
                #expect(vpvr.nonVaAlphaScale > 0.0 && vpvr.nonVaAlphaScale < 1.0)

                let namedColors: [(String, AppColorRGBA)] = [
                    ("upBarFill", vpvr.upBarFill),
                    ("downBarFill", vpvr.downBarFill),
                    ("vaBandFill", vpvr.vaBandFill),
                    ("vaBoundaryLine", vpvr.vaBoundaryLine),
                    ("pocLine", vpvr.pocLine),
                    ("pocBarFill", vpvr.pocBarFill)
                ]
                for (name, rgba) in namedColors {
                    #expect(
                        !Self.isHighSaturationStockRedOrGreen(rgba),
                        "VPVR 红绿泄露于 \(skin.rawValue).\(name): r=\(rgba.red), g=\(rgba.green), b=\(rgba.blue)"
                    )
                    if skin == .inkPaper {
                        #expect(
                            abs(rgba.red - rgba.green) < 1e-6 && abs(rgba.green - rgba.blue) < 1e-6,
                            "inkPaper VPVR 非纯等通道灰阶 (\(name)): r=\(rgba.red), g=\(rgba.green), b=\(rgba.blue)"
                        )
                        let (chroma, hsvSat) = Self.chromaAndHSVSaturation(rgba)
                        #expect(
                            chroma <= 0.08 && hsvSat <= 0.20,
                            "inkPaper VPVR 色度过高 (\(name)): chroma=\(chroma), hsvSat=\(hsvSat)"
                        )
                    }
                }
            }
        }

        let normalLight = AppPalette.palette(for: .light, skin: .normal).skinTokens.vpvr
        let normalDark = AppPalette.palette(for: .dark, skin: .normal).skinTokens.vpvr
        #expect(normalLight.upBarFill != normalLight.downBarFill)
        #expect(normalDark.upBarFill != normalDark.downBarFill)
    }

    @Test("ChartIndicatorsVpvrSection.resolvedCopy and view instantiation honor CopySanitizationMode")
    @MainActor
    func vpvrSectionResolvedCopyAndViewConstruction() {
        let normalColors = ChartIndicatorsVpvrSection.resolvedCopy(skin: .normal, mode: .colorsOnly)
        #expect(normalColors.title == "筹码分布 (VPVR)")
        #expect(normalColors.subtitle.contains("成交量"))

        let normalNeutral = ChartIndicatorsVpvrSection.resolvedCopy(skin: .normal, mode: .neutralTerms)
        #expect(normalNeutral.title == "筹码分布 (VPVR)")

        let forbiddenNeutral = ["筹码", "成交量", "摸鱼", "防偷窥", "老板键"]
        for skin in Self.stealthSkins {
            let colorsOnly = ChartIndicatorsVpvrSection.resolvedCopy(skin: skin, mode: .colorsOnly)
            #expect(colorsOnly.title == "筹码分布 (VPVR)")

            let neutral = ChartIndicatorsVpvrSection.resolvedCopy(skin: skin, mode: .neutralTerms)
            #expect(neutral.title == "区间频次分布")
            #expect(neutral.subtitle == "可见范围右侧价位频次分布与峰值基准")
            for word in forbiddenNeutral {
                #expect(!neutral.title.contains(word))
                #expect(!neutral.subtitle.contains(word))
            }
        }

        let sanitizer = DisplayTextSanitizer(skin: .biReport, mode: .neutralTerms)
        #expect(sanitizer.vpvrBucketLabel(24) == "分档数：24")

        var mutated = ChartIndicatorConfig.default
        let section = ChartIndicatorsVpvrSection(
            config: mutated,
            isEditingEnabled: true,
            chartSkin: .inkPaper,
            copySanitizationMode: .neutralTerms,
            onMutate: { $0(&mutated) }
        )
        #expect(section.chartSkin == .inkPaper)
        #expect(section.copySanitizationMode == .neutralTerms)
    }

    @Test("VPVR enabled alone uses mode-independent neutral summary and is not mislabelled 裸K")
    func vpvrEnabledAloneSummaryNotMislabelledNakedK() {
        var cfg = ChartIndicatorConfig.default
        cfg.main.disableAllMainIndicators()
        cfg.main.nakedMode = false
        cfg.subChartSlots = [SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig()]

        cfg.vpvr = VPVRConfig(isEnabled: false, bucketCount: 24)
        #expect(cfg.settingsRowSummary() == "裸K · 0副图")

        cfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        let vpvrAloneSummary = cfg.settingsRowSummary()
        #expect(!vpvrAloneSummary.contains("裸K"))
        #expect(!vpvrAloneSummary.contains("筹码"))
        #expect(!vpvrAloneSummary.contains("成交量"))
        #expect(!vpvrAloneSummary.contains("VPVR"))
        #expect(vpvrAloneSummary.contains("区间分布"))

        cfg.main.nakedMode = true
        #expect(cfg.settingsRowSummary().hasPrefix("纯裸K"))
    }
}

#if canImport(UIKit)
@Suite("WP-A8 VPVR UIKit 离屏渲染与隐身合规")
@MainActor
struct VpvrUIKitRenderTests {

    private static let fees = FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: true)
    private static let defaultBounds = CGRect(x: 0, y: 0, width: 390, height: 320)

    private static func makeDataset(flatPrice: Double? = nil) -> [Period: [KLineCandle]] {
        let m1: [KLineCandle] = (0..<40).map { idx in
            let price = flatPrice ?? (50.0 + sin(Double(idx) * 0.25) * 4.0)
            let high = flatPrice ?? (price + 0.6)
            let low = flatPrice ?? (price - 0.6)
            let open = flatPrice ?? (idx.isMultiple(of: 2) ? price - 0.25 : price + 0.25)
            let close = flatPrice ?? (idx.isMultiple(of: 2) ? price + 0.35 : price - 0.35)
            return KLineCandle(
                period: .m1,
                datetime: Int64(1_700_000_000 + idx * 60),
                open: open,
                high: high,
                low: low,
                close: close,
                volume: Int64(1_000 + (idx % 10) * 300),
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
        return [.m1: m1, .daily: m1]
    }

    private func rasterize(_ view: KLineView, bounds: CGRect, fillBackground: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { ctx in
            fillBackground.setFill()
            ctx.fill(CGRect(origin: .zero, size: bounds.size))
            view.draw(bounds)
        }
    }

    private func countDifferingPixels(lhs: UIImage, rhs: UIImage, in rect: CGRect) throws -> Int {
        let lcg = try #require(lhs.cgImage)
        let rcg = try #require(rhs.cgImage)
        #expect(lcg.width == rcg.width && lcg.height == rcg.height)
        let ldata = try #require(lcg.dataProvider?.data)
        let rdata = try #require(rcg.dataProvider?.data)
        let lptr = try #require(CFDataGetBytePtr(ldata))
        let rptr = try #require(CFDataGetBytePtr(rdata))
        let bpr = lcg.bytesPerRow
        let bpp = max(4, lcg.bitsPerPixel / 8)
        let minX = max(0, Int(floor(rect.minX)))
        let maxX = min(lcg.width - 1, Int(ceil(rect.maxX)) - 1)
        let minY = max(0, Int(floor(rect.minY)))
        let maxY = min(lcg.height - 1, Int(ceil(rect.maxY)) - 1)
        guard minX <= maxX, minY <= maxY else { return 0 }
        var diffCount = 0
        for y in minY...maxY {
            for x in minX...maxX {
                let off = y * bpr + x * bpp
                if lptr[off] != rptr[off] || lptr[off + 1] != rptr[off + 1] || lptr[off + 2] != rptr[off + 2] {
                    diffCount += 1
                }
            }
        }
        return diffCount
    }

    private func samplePixels(in image: UIImage, rect: CGRect) throws -> [AppColorRGBA] {
        let cg = try #require(image.cgImage)
        let data = try #require(cg.dataProvider?.data)
        let ptr = try #require(CFDataGetBytePtr(data))
        let bpr = cg.bytesPerRow
        let bpp = max(4, cg.bitsPerPixel / 8)
        let minX = max(0, Int(floor(rect.minX)))
        let maxX = min(cg.width - 1, Int(ceil(rect.maxX)) - 1)
        let minY = max(0, Int(floor(rect.minY)))
        let maxY = min(cg.height - 1, Int(ceil(rect.maxY)) - 1)
        guard minX <= maxX, minY <= maxY else { return [] }
        var samples: [AppColorRGBA] = []
        samples.reserveCapacity((maxX - minX + 1) * (maxY - minY + 1))
        for y in minY...maxY {
            for x in minX...maxX {
                let off = y * bpr + x * bpp
                // CGImageRenderer default format is BGRA on little-endian iOS/macOS; check channel order via bitmapInfo.
                let isBGRA = cg.bitmapInfo.contains(.byteOrder32Little)
                let r = Double(ptr[off + (isBGRA ? 2 : 0)]) / 255.0
                let g = Double(ptr[off + 1]) / 255.0
                let b = Double(ptr[off + (isBGRA ? 0 : 2)]) / 255.0
                let a = Double(ptr[off + 3]) / 255.0
                samples.append(AppColorRGBA(red: r, green: g, blue: b, alpha: a))
            }
        }
        return samples
    }

    private static func isHighSaturationRedOrGreen(_ rgba: AppColorRGBA) -> Bool {
        let maxV = max(rgba.red, rgba.green, rgba.blue)
        let minV = min(rgba.red, rgba.green, rgba.blue)
        let delta = maxV - minV
        guard delta > 1e-6 else { return false }
        let lightness = (maxV + minV) / 2.0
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
        let isStockRedHue = sat >= 0.28 && (hue <= 26.0 || hue >= 334.0)
        let isRedDominant = (rgba.red - max(rgba.green, rgba.blue)) >= 0.22
        let isStockGreenHue = sat >= 0.24 && hue >= 80.0 && hue <= 172.0
        let isGreenDominant = (rgba.green - max(rgba.red, rgba.blue)) >= 0.14
        return isStockRedHue || isRedDominant || isStockGreenHue || isGreenDominant
    }

    @Test("KLineView renders VPVR pixels when enabled and suppresses them when disabled or in intraday mode")
    func kLineViewVpvrPixelDiffAndIntradaySuppression() throws {
        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 39),
            allCandles: Self.makeDataset(),
            initialTick: 39,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .daily],
            initialPaneMode: .single(.upper)
        )
        engine.recordRenderBounds(Self.defaultBounds, panel: .upper)

        var cfg = ChartIndicatorConfig.default
        cfg.main.disableAllMainIndicators()
        cfg.subChartSlots = [SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig()]
        cfg.vpvr = VPVRConfig(isEnabled: false, bucketCount: 24)
        engine.chartIndicatorConfig = cfg

        let disabledState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(disabledState.vpvrState == nil)

        let view = KLineView(frame: Self.defaultBounds)
        view.renderState = disabledState
        let bgColor = UIColor(rgba: AppPalette.palette(for: .light, skin: .normal).background)
        let disabledImg = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)

        // Enable VPVR -> right padding band (last 13pt inside mainChartFrame) must gain VPVR pixels
        cfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        engine.chartIndicatorConfig = cfg
        let enabledState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(enabledState.vpvrState != nil)
        view.renderState = enabledState
        let enabledImg = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)

        let plotRect = enabledState.viewport.mainChartFrame
        let rightPaddingBand = CGRect(
            x: plotRect.maxX - 13.0,
            y: plotRect.minY + 2.0,
            width: 11.0,
            height: plotRect.height - 4.0
        )
        let diff = try countDifferingPixels(lhs: disabledImg, rhs: enabledImg, in: rightPaddingBand)
        #expect(diff > 20)

        // Intraday mode suppresses VPVR completely
        engine.setIntradayMode(.oneDay, for: .upper)
        let intradayWithVpvr = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(intradayWithVpvr.intradayState != nil)
        #expect(intradayWithVpvr.vpvrState == nil)

        view.renderState = intradayWithVpvr
        let intradayImgA = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)

        cfg.vpvr = VPVRConfig(isEnabled: false, bucketCount: 24)
        engine.chartIndicatorConfig = cfg
        view.renderState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        let intradayImgB = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)

        let intradayDiff = try countDifferingPixels(lhs: intradayImgA, rhs: intradayImgB, in: Self.defaultBounds)
        #expect(intradayDiff == 0)
    }

    @Test("All 4 skins render VPVR safely with zero red/green pixel leakage on stealth skins")
    func allFourSkinsRenderAndStealthPixelCompliance() throws {
        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 39),
            allCandles: Self.makeDataset(),
            initialTick: 39,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .daily],
            initialPaneMode: .single(.upper)
        )
        engine.recordRenderBounds(Self.defaultBounds, panel: .upper)

        var cfg = ChartIndicatorConfig.default
        cfg.main.disableAllMainIndicators()
        cfg.subChartSlots = [SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig()]
        cfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        engine.chartIndicatorConfig = cfg

        let view = KLineView(frame: Self.defaultBounds)

        for skin in AppChartSkin.allCases {
            engine.chartSkin = skin
            let state = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
            view.renderState = state
            let effective = skin.effectiveColorScheme(for: .light)
            let bgColor = UIColor(rgba: AppPalette.palette(for: effective, skin: skin).background)
            let img = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)
            #expect(img.size == Self.defaultBounds.size)

            let plotRect = state.viewport.mainChartFrame
            let rightPaddingBand = CGRect(
                x: plotRect.maxX - 13.0,
                y: plotRect.minY + 2.0,
                width: 11.0,
                height: plotRect.height - 4.0
            )
            let pixels = try samplePixels(in: img, rect: rightPaddingBand)
            #expect(!pixels.isEmpty)

            if skin != .normal {
                for px in pixels {
                    let leakMsg = "UIKit VPVR 像素红绿泄露 (\(skin.rawValue)): r=\(px.red), g=\(px.green), b=\(px.blue)"
                    #expect(!Self.isHighSaturationRedOrGreen(px), Comment(rawValue: leakMsg))
                    if skin == .inkPaper {
                        let chroma = max(px.red, px.green, px.blue) - min(px.red, px.green, px.blue)
                        let chromaMsg = "inkPaper UIKit VPVR 像素色度过高: chroma=\(chroma)"
                        #expect(chroma <= 0.05, Comment(rawValue: chromaMsg))
                    }
                }
            }
        }

        // Verify .inkPaper drawVpvr rendered directly over pure equal-RGB white canvas has zero warm tint
        engine.chartSkin = .inkPaper
        let inkState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        view.renderState = inkState
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let neutralImg = UIGraphicsImageRenderer(size: Self.defaultBounds.size, format: format).image { rendererCtx in
            UIColor.white.setFill()
            rendererCtx.fill(CGRect(origin: .zero, size: Self.defaultBounds.size))
            view.drawVpvr(ctx: rendererCtx.cgContext, state: inkState, scale: 1.0)
        }
        let inkPlotRect = inkState.viewport.mainChartFrame
        let inkBand = CGRect(
            x: inkPlotRect.maxX - 13.0,
            y: inkPlotRect.minY + 2.0,
            width: 11.0,
            height: inkPlotRect.height - 4.0
        )
        let inkNeutralPixels = try samplePixels(in: neutralImg, rect: inkBand)
        let drawnPixels = inkNeutralPixels.filter { $0.red < 0.99 || $0.green < 0.99 || $0.blue < 0.99 }
        #expect(drawnPixels.count > 20)
        for px in drawnPixels {
            let chroma = max(px.red, px.green, px.blue) - min(px.red, px.green, px.blue)
            let msg = "inkPaper drawVpvr 中性白底出现暖色偏: r=\(px.red), g=\(px.green), b=\(px.blue)"
            #expect(chroma <= 0.02, Comment(rawValue: msg))
        }
    }

    @Test("Degenerate flat-price and compact <60x40 bounds render safely without crash or out-of-bounds pixels")
    func degenerateFlatPriceAndCompactBoundsSafety() throws {
        // 1. Flat-price dataset renders a visible 4pt strip inside right VPVR band
        let flatEngine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 39),
            allCandles: Self.makeDataset(flatPrice: 25.0),
            initialTick: 39,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .daily],
            initialPaneMode: .single(.upper)
        )
        flatEngine.recordRenderBounds(Self.defaultBounds, panel: .upper)
        var cfg = ChartIndicatorConfig.default
        cfg.main.disableAllMainIndicators()
        cfg.subChartSlots = [SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig()]
        cfg.vpvr = VPVRConfig(isEnabled: false, bucketCount: 24)
        flatEngine.chartIndicatorConfig = cfg

        let flatView = KLineView(frame: Self.defaultBounds)
        let bgColor = UIColor(rgba: AppPalette.palette(for: .light, skin: .normal).background)
        flatView.renderState = RenderStateBuilder.make(engine: flatEngine, panel: .upper, bounds: Self.defaultBounds)
        let flatOffImg = rasterize(flatView, bounds: Self.defaultBounds, fillBackground: bgColor)

        cfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        flatEngine.chartIndicatorConfig = cfg
        let flatOnState = RenderStateBuilder.make(engine: flatEngine, panel: .upper, bounds: Self.defaultBounds)
        #expect(flatOnState.vpvrState?.buckets.count == 1)
        flatView.renderState = flatOnState
        let flatOnImg = rasterize(flatView, bounds: Self.defaultBounds, fillBackground: bgColor)

        let plotRect = flatOnState.viewport.mainChartFrame
        let rightBand = CGRect(x: plotRect.maxX - 13.0, y: plotRect.minY, width: 12.0, height: plotRect.height)
        #expect(try countDifferingPixels(lhs: flatOffImg, rhs: flatOnImg, in: rightBand) > 10)

        // 2. Compact bounds (< 60x40) skip VPVR drawing safely
        let tinyBounds = CGRect(x: 0, y: 0, width: 55, height: 35)
        let normalEngine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 39),
            allCandles: Self.makeDataset(),
            initialTick: 39,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .daily],
            initialPaneMode: .single(.upper)
        )
        normalEngine.recordRenderBounds(tinyBounds, panel: .upper)
        var tinyCfg = ChartIndicatorConfig.default
        tinyCfg.main.disableAllMainIndicators()
        tinyCfg.subChartSlots = [SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig()]
        tinyCfg.vpvr = VPVRConfig(isEnabled: false, bucketCount: 24)
        normalEngine.chartIndicatorConfig = tinyCfg

        let tinyView = KLineView(frame: tinyBounds)
        tinyView.renderState = RenderStateBuilder.make(engine: normalEngine, panel: .upper, bounds: tinyBounds)
        let tinyOffImg = rasterize(tinyView, bounds: tinyBounds, fillBackground: bgColor)

        tinyCfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        normalEngine.chartIndicatorConfig = tinyCfg
        tinyView.renderState = RenderStateBuilder.make(engine: normalEngine, panel: .upper, bounds: tinyBounds)
        let tinyOnImg = rasterize(tinyView, bounds: tinyBounds, fillBackground: bgColor)

        #expect(try countDifferingPixels(lhs: tinyOffImg, rhs: tinyOnImg, in: tinyBounds) == 0)
    }

    @Test("ChartContainerView.Coordinator RenderInputFingerprint invalidates when toggling or resizing VPVR")
    func coordinatorFingerprintInvalidatesOnVpvrChange() throws {
        let engine = try TrainingEngine.make(
            .normal(fees: Self.fees, maxTick: 39),
            allCandles: Self.makeDataset(),
            initialTick: 39,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .daily],
            initialPaneMode: .single(.upper)
        )
        engine.recordRenderBounds(Self.defaultBounds, panel: .upper)

        let view = KLineView(frame: Self.defaultBounds)
        let coord = ChartContainerView(
            panel: .upper,
            engine: engine,
            crosshairOwner: .constant(nil),
            drawingTapBridge: nil,
            onTogglePane: {}
        ).makeCoordinator()
        coord.attach(to: view)
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {})
        coord.rebuildRenderState(bounds: Self.defaultBounds)

        let initialBuilds = coord.renderBuildCountForTesting
        #expect(view.renderState.vpvrState == nil)

        // Unchanged sync/rebuild must hit fingerprint cache
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {})
        coord.rebuildRenderState(bounds: Self.defaultBounds)
        #expect(coord.renderBuildCountForTesting == initialBuilds)

        // Enabling VPVR must invalidate fingerprint and rebuild vpvrState
        engine.chartIndicatorConfig.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {})
        coord.rebuildRenderState(bounds: Self.defaultBounds)
        #expect(coord.renderBuildCountForTesting == initialBuilds + 1)
        #expect(view.renderState.vpvrState?.buckets.count == 24)

        // Changing bucketCount must also invalidate fingerprint
        engine.chartIndicatorConfig.vpvr = VPVRConfig(isEnabled: true, bucketCount: 48)
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {})
        coord.rebuildRenderState(bounds: Self.defaultBounds)
        #expect(coord.renderBuildCountForTesting == initialBuilds + 2)
        #expect(view.renderState.vpvrState?.buckets.count == 48)
    }

    private static func makeEngine(flatPrice: Double? = nil, bounds: CGRect = defaultBounds) throws -> TrainingEngine {
        let engine = try TrainingEngine.make(
            .normal(fees: fees, maxTick: 39),
            allCandles: makeDataset(flatPrice: flatPrice),
            initialTick: 39,
            initialCapital: 100_000,
            initialCashBalance: 100_000,
            initialUpperPeriod: .daily,
            initialLowerPeriod: .m1,
            initialSessionPeriodOrder: [.m1, .daily],
            initialPaneMode: .single(.upper)
        )
        engine.recordRenderBounds(bounds, panel: .upper)
        return engine
    }

    private static func rightPaddingBand(for state: KLineRenderState) -> CGRect {
        let plotRect = state.viewport.mainChartFrame
        return CGRect(
            x: plotRect.maxX - 13.0,
            y: plotRect.minY + 2.0,
            width: 11.0,
            height: plotRect.height - 4.0
        )
    }

    @Test("Explicit and cycled Naked K hides VPVR even when enabled, and leaving Naked K restores it")
    func nakedModeHidesVpvrAndLeavingRestoresIt() throws {
        let engine = try Self.makeEngine()

        let view = KLineView(frame: Self.defaultBounds)
        let bgColor = UIColor(rgba: AppPalette.palette(for: .light, skin: .normal).background)

        // Baseline: explicit Naked K with VPVR disabled
        var cfg = ChartIndicatorConfig.default
        cfg.main.disableAllMainIndicators()
        cfg.main.setMainEnabled(.ma, true)
        cfg.subChartSlots = [SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig()]
        cfg.main.nakedMode = true
        cfg.vpvr = VPVRConfig(isEnabled: false, bucketCount: 24)
        engine.chartIndicatorConfig = cfg
        let nakedOffState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(nakedOffState.vpvrState == nil)
        view.renderState = nakedOffState
        let nakedOffImg = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)

        // 1. Explicit Naked K with VPVR enabled must hide VPVR completely
        cfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        engine.chartIndicatorConfig = cfg
        let nakedOnState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(nakedOnState.vpvrState == nil)
        view.renderState = nakedOnState
        let nakedOnImg = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)
        #expect(try countDifferingPixels(lhs: nakedOffImg, rhs: nakedOnImg, in: Self.defaultBounds) == 0)

        // 2. Leaving explicit Naked K must restore VPVR
        cfg.main.nakedMode = false
        cfg.vpvr = VPVRConfig(isEnabled: false, bucketCount: 24)
        engine.chartIndicatorConfig = cfg
        view.renderState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        let nonNakedOffImg = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)

        cfg.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        engine.chartIndicatorConfig = cfg
        let restoredState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(restoredState.vpvrState != nil)
        view.renderState = restoredState
        let restoredImg = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)
        let rightPaddingBand = Self.rightPaddingBand(for: restoredState)
        #expect(try countDifferingPixels(lhs: nonNakedOffImg, rhs: restoredImg, in: rightPaddingBand) > 20)

        // 3. Tap-to-cycle Naked K (.naked) also hides VPVR while active, and cycling back restores it
        #expect(engine.indicatorCycleState.mainMode == .single(.ma))
        engine.cycleMainIndicator()
        #expect(engine.indicatorCycleState.mainMode == .naked)
        let cycledNakedState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(cycledNakedState.vpvrState == nil)
        view.renderState = cycledNakedState
        let cycledNakedImg = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)
        #expect(try countDifferingPixels(lhs: nakedOffImg, rhs: cycledNakedImg, in: Self.defaultBounds) == 0)

        engine.cycleMainIndicator()
        #expect(engine.indicatorCycleState.mainMode == .single(.ma))
        let cycledRestoredState = RenderStateBuilder.make(engine: engine, panel: .upper, bounds: Self.defaultBounds)
        #expect(cycledRestoredState.vpvrState != nil)
        view.renderState = cycledRestoredState
        let cycledRestoredImg = rasterize(view, bounds: Self.defaultBounds, fillBackground: bgColor)
        #expect(try countDifferingPixels(lhs: nonNakedOffImg, rhs: cycledRestoredImg, in: rightPaddingBand) > 20)
    }

    @Test("VPVR enable and bucketCount changes preserve PanelIndicatorCache hits while redrawing VPVR, and main indicator changes still miss")
    func vpvrChangesPreserveIndicatorCacheWhileRedrawingAndMainChangesMiss() throws {
        let engine = try Self.makeEngine()

        var cfg = ChartIndicatorConfig.default
        cfg.main.disableAllMainIndicators()
        cfg.main.nakedMode = false
        cfg.subChartSlots = [SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig(), SubChartSlotConfig()]
        cfg.vpvr = VPVRConfig(isEnabled: false, bucketCount: 24)
        engine.chartIndicatorConfig = cfg
        engine.indicatorCache.reset()

        let view = KLineView(frame: Self.defaultBounds)
        let coord = ChartContainerView(
            panel: .upper,
            engine: engine,
            crosshairOwner: .constant(nil),
            drawingTapBridge: nil,
            onTogglePane: {}
        ).makeCoordinator()
        coord.attach(to: view)
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {})
        coord.rebuildRenderState(bounds: Self.defaultBounds)

        let baseBuilds = coord.renderBuildCountForTesting
        let baseMisses = engine.indicatorCache.cacheMissCount
        let baseHits = engine.indicatorCache.cacheHitCount
        #expect(baseBuilds >= 1)
        #expect(baseMisses == 1)
        #expect(baseHits == 0)
        #expect(view.renderState.vpvrState == nil)

        // Enabling VPVR must redraw VPVR without invalidating full-history PanelIndicatorCache
        engine.chartIndicatorConfig.vpvr = VPVRConfig(isEnabled: true, bucketCount: 24)
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {})
        coord.rebuildRenderState(bounds: Self.defaultBounds)
        #expect(coord.renderBuildCountForTesting == baseBuilds + 1)
        #expect(view.renderState.vpvrState?.buckets.count == 24)
        #expect(engine.indicatorCache.cacheMissCount == baseMisses)
        #expect(engine.indicatorCache.cacheHitCount == baseHits + 1)

        // Changing VPVR bucketCount must redraw VPVR without invalidating PanelIndicatorCache
        engine.chartIndicatorConfig.vpvr = VPVRConfig(isEnabled: true, bucketCount: 48)
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {})
        coord.rebuildRenderState(bounds: Self.defaultBounds)
        #expect(coord.renderBuildCountForTesting == baseBuilds + 2)
        #expect(view.renderState.vpvrState?.buckets.count == 48)
        #expect(engine.indicatorCache.cacheMissCount == baseMisses)
        #expect(engine.indicatorCache.cacheHitCount == baseHits + 2)

        // Enabling another main indicator must still invalidate PanelIndicatorCache and rebuild
        engine.chartIndicatorConfig.main.setMainEnabled(.boll, true)
        coord.sync(panel: .upper, engine: engine, view: view, onTogglePane: {})
        coord.rebuildRenderState(bounds: Self.defaultBounds)
        #expect(coord.renderBuildCountForTesting == baseBuilds + 3)
        #expect(engine.indicatorCache.cacheMissCount == baseMisses + 1)
        #expect(engine.indicatorCache.cacheHitCount == baseHits + 2)
    }
}
#endif
