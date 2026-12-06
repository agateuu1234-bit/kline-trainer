import Testing
@testable import KlineTrainerContracts

@Suite("IndicatorColorPalette 配色池与 WCAG 对比度门禁")
struct IndicatorColorPaletteTests {

    @Test("深浅两套主题 6 均线槽位及 BOLL/MACD/KDJ/ATR/OBV 全部满足 WCAG >= 3.0 对比度")
    func wcagContrastForDarkAndLightSchemes() {
        for scheme in [AppColorScheme.dark, AppColorScheme.light] {
            let bg = scheme == .dark ? AppPalette.dark.background : AppPalette.light.background
            let slotColors = (0..<6).map { IndicatorColorPalette.slotColor(index: $0, scheme: scheme) }
            #expect(Set(slotColors.map { "\($0.red)-\($0.green)-\($0.blue)" }).count == 6)

            for color in slotColors {
                #expect(IndicatorColorPalette.contrastRatio(color, bg) >= 3.0)
            }
            for color in [
                IndicatorColorPalette.bollUpper(scheme: scheme),
                IndicatorColorPalette.bollMid(scheme: scheme),
                IndicatorColorPalette.bollLower(scheme: scheme),
                IndicatorColorPalette.macdDIF(scheme: scheme),
                IndicatorColorPalette.macdDEA(scheme: scheme),
                IndicatorColorPalette.kdjK(scheme: scheme),
                IndicatorColorPalette.kdjD(scheme: scheme),
                IndicatorColorPalette.kdjJ(scheme: scheme),
                IndicatorColorPalette.atr(scheme: scheme),
                IndicatorColorPalette.obv(scheme: scheme),
                IndicatorColorPalette.obvMA(scheme: scheme)
            ] {
                #expect(IndicatorColorPalette.contrastRatio(color, bg) >= 3.0)
            }
        }
    }

    @Test("16 色调色板保留 B2 前 6 槽位原值，全部 32 组色满足 WCAG >= 3.0 且越界取模")
    func sixteenColorPaletteAndBackwardCompatibility() {
        #expect(IndicatorColorPalette.paletteCount == 16)

        let expectedB2Dark: [AppColorRGBA] = [
            AppColorRGBA(red: 0.98, green: 0.78, blue: 0.24),
            AppColorRGBA(red: 0.34, green: 0.80, blue: 0.98),
            AppColorRGBA(red: 0.78, green: 0.56, blue: 1.00),
            AppColorRGBA(red: 0.99, green: 0.50, blue: 0.62),
            AppColorRGBA(red: 0.96, green: 0.68, blue: 0.28),
            AppColorRGBA(red: 0.36, green: 0.88, blue: 0.62)
        ]
        let expectedB2Light: [AppColorRGBA] = [
            AppColorRGBA(red: 0.68, green: 0.38, blue: 0.02),
            AppColorRGBA(red: 0.02, green: 0.44, blue: 0.68),
            AppColorRGBA(red: 0.44, green: 0.18, blue: 0.76),
            AppColorRGBA(red: 0.75, green: 0.14, blue: 0.32),
            AppColorRGBA(red: 0.72, green: 0.32, blue: 0.04),
            AppColorRGBA(red: 0.03, green: 0.48, blue: 0.32)
        ]

        for idx in 0..<6 {
            #expect(IndicatorColorPalette.slotColor(index: idx, scheme: .dark) == expectedB2Dark[idx])
            #expect(IndicatorColorPalette.slotColor(index: idx, scheme: .light) == expectedB2Light[idx])
        }

        for scheme in [AppColorScheme.dark, AppColorScheme.light] {
            let bg = scheme == .dark ? AppPalette.dark.background : AppPalette.light.background
            let colors = (0..<IndicatorColorPalette.paletteCount).map {
                IndicatorColorPalette.slotColor(index: $0, scheme: scheme)
            }
            #expect(Set(colors.map { "\($0.red)-\($0.green)-\($0.blue)" }).count == 16)
            for color in colors {
                #expect(IndicatorColorPalette.contrastRatio(color, bg) >= 3.0)
            }
            #expect(IndicatorColorPalette.slotColor(index: -1, scheme: scheme) == IndicatorColorPalette.slotColor(index: 15, scheme: scheme))
            #expect(IndicatorColorPalette.slotColor(index: 16, scheme: scheme) == IndicatorColorPalette.slotColor(index: 0, scheme: scheme))
        }
    }

    @Test("12 标准预设色 + 4 扩展兼容色覆盖全 16 槽位，互异且全通过 WCAG >= 3.0")
    func standardTwelvePresetsAndCustomHex() {
        let presets = IndicatorColorPalette.standardPresets
        let supplementary = IndicatorColorPalette.supplementaryPresets
        #expect(presets.count == 12)
        #expect(supplementary.count == 4)
        let allSlots = Set(presets.map(\.slotIndex) + supplementary.map(\.slotIndex))
        #expect(allSlots == Set(0..<IndicatorColorPalette.paletteCount))
        #expect(presets.contains { $0.slotIndex == 0 })
        #expect(presets.contains { $0.slotIndex == 6 && $0.darkName == "纯白" && $0.lightName == "墨黑" })

        for scheme in [AppColorScheme.dark, AppColorScheme.light] {
            let bg = scheme == .dark ? AppPalette.dark.background : AppPalette.light.background
            for preset in presets + supplementary {
                #expect((0..<IndicatorColorPalette.paletteCount).contains(preset.slotIndex))
                let color = IndicatorColorPalette.slotColor(index: preset.slotIndex, scheme: scheme)
                #expect(IndicatorColorPalette.contrastRatio(color, bg) >= 3.0)
            }
        }

        let parsed = IndicatorColorPalette.parseHex(" #ff5500 ")
        #expect(parsed != nil)
        #expect(IndicatorColorPalette.normalizeHex("ff5500") == "#FF5500")
        #expect(IndicatorColorPalette.normalizeHex("#12345") == nil)
        #expect(IndicatorColorPalette.normalizeHex("#GG0000") == nil)

        if let rgba = parsed {
            #expect(IndicatorColorRole.custom(rgba).rgba(for: .dark) == rgba)
            #expect(IndicatorColorRole.custom(rgba).rgba(for: .light) == rgba)
            #expect(IndicatorColorPalette.hexString(from: rgba) == "#FF5500")
        }
    }

    @Test("7 档线宽、点径档位与 6 种虚实线型像素对齐模式校验（保留 legacy dashed=[4,4]）")
    func lineAndPointStyleValueTypes() {
        #expect(IndicatorLineWidth.minRaw == 0)
        #expect(IndicatorLineWidth.maxRaw == 6)
        #expect(IndicatorLineWidth.allCases.map(\.lineWidthPt) == [0.75, 1.0, 1.5, 2.0, 2.5, 3.0, 4.0])
        #expect(IndicatorLineWidth(rawValue: 1)?.lineWidthPt == 1.0)
        #expect(IndicatorLineWidth(rawValue: 4)?.lineWidthPt == 2.5)

        #expect(IndicatorPointSizeTier.allCases.map(\.radiusPt) == [1.5, 2.0, 2.5, 3.0])

        #expect(IndicatorLineDashStyle.allCases.count == 6)
        #expect(IndicatorLineDashStyle.solid.dashPattern(displayScale: 2) == nil)
        #expect(IndicatorLineDashStyle.dashed.dashPattern(displayScale: 2) == [4, 4])
        #expect(IndicatorLineDashStyle.longDashed.dashPattern(displayScale: 2) == [8, 4])
        #expect(IndicatorLineDashStyle.dotted.dashPattern(displayScale: 2) == [1.5, 3])
        #expect(IndicatorLineDashStyle.dashDot.dashPattern(displayScale: 2) == [7, 3, 1.5, 3])
        #expect(IndicatorLineDashStyle.dashDotDot.dashPattern(displayScale: 2) == [7, 2.5, 1.5, 2.5, 1.5, 3])
        #expect(IndicatorLineDashStyle.dashed.dashPattern(displayScale: 0) == [4, 4])

        let patterns = IndicatorLineDashStyle.allCases.map { $0.dashPattern(displayScale: 2) ?? [] }
        #expect(Set(patterns.map { $0.description }).count == 6)

        let lineStyle = IndicatorLineStyle(
            colorIndex: -2,
            customColorHex: " #33aaff ",
            lineWidth: .heavy,
            dashStyle: .dashDotDot
        ).normalized()
        #expect(lineStyle.colorIndex == 14)
        #expect(lineStyle.customColorHex == "#33AAFF")
        #expect(lineStyle.lineWidth == .heavy)
        #expect(lineStyle.dashStyle == .dashDotDot)

        let pointDefault = IndicatorPointStyle.default
        #expect(pointDefault.bullishColorIndex == 7)
        #expect(pointDefault.bearishColorIndex == 5)
        #expect(pointDefault.sizeTier == .standard)

        let pointNorm = IndicatorPointStyle(
            bullishColorIndex: 17,
            bearishColorIndex: -1,
            bullishCustomColorHex: "ab12cd",
            bearishCustomColorHex: "invalid",
            sizeTier: .large
        ).normalized()
        #expect(pointNorm.bullishColorIndex == 1)
        #expect(pointNorm.bearishColorIndex == 15)
        #expect(pointNorm.bullishCustomColorHex == "#AB12CD")
        #expect(pointNorm.bearishCustomColorHex == nil)
        #expect(pointNorm.sizeTier == .large)
    }
}
