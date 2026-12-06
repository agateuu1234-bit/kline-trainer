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
}
