import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("IndicatorColorPalette 配色池与视觉区分度门禁")
struct IndicatorColorPaletteTests {

    @Test("深浅两套主题 6 均线槽位、语义色及低对比描边/图例文字全部满足 >= 3.0 可读性门槛")
    func wcagContrastForDarkAndLightSchemes() {
        for scheme in [AppColorScheme.dark, AppColorScheme.light] {
            let bg = scheme == .dark ? AppPalette.dark.background : AppPalette.light.background
            let slotColors = (0..<6).map { IndicatorColorPalette.slotColor(index: $0, scheme: scheme) }
            #expect(Set(slotColors.map { "\($0.red)-\($0.green)-\($0.blue)" }).count == 6)

            for (idx, color) in slotColors.enumerated() {
                if scheme == .dark || idx != 0 {
                    // 夜间全槽位与日间非明黄槽位（1..<6）均直接满足 WCAG >= 3.0，且不触发冗余描边护套
                    #expect(IndicatorColorPalette.contrastRatio(color, bg) >= 3.0)
                    #expect(IndicatorColorPalette.contrastCasingRGBA(for: color, scheme: scheme) == nil)
                } else {
                    // 日间槽位 0 保持直观亮明黄，同时触发 >= 3.0 的描边护套与 10pt 可读文字调整
                    let casing = IndicatorColorPalette.contrastCasingRGBA(for: color, scheme: .light)
                    #expect(casing != nil)
                    if let casing {
                        let composited = IndicatorColorPalette.compositeOver(casing, background: bg)
                        #expect(IndicatorColorPalette.contrastRatio(composited, bg) >= 3.0)
                    }
                }
                let textRGBA = IndicatorColorPalette.legibleTextRGBA(for: color, scheme: scheme)
                #expect(IndicatorColorPalette.contrastRatio(textRGBA, bg) >= 3.0)
            }

            let semanticColors = [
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
            ]
            for color in semanticColors {
                if scheme == .dark {
                    #expect(IndicatorColorPalette.contrastRatio(color, bg) >= 3.0)
                } else {
                    let legible = IndicatorColorPalette.legibleTextRGBA(for: color, scheme: .light)
                    #expect(IndicatorColorPalette.contrastRatio(legible, bg) >= 3.0)
                }
            }
            for semantic in [
                IndicatorColorPalette.bollUpper(scheme: .light),
                IndicatorColorPalette.bollMid(scheme: .light),
                IndicatorColorPalette.bollLower(scheme: .light),
                IndicatorColorPalette.macdDIF(scheme: .light),
                IndicatorColorPalette.macdDEA(scheme: .light)
            ] {
                #expect(IndicatorColorPalette.contrastRatio(semantic, AppPalette.light.background) >= 3.0)
            }
        }
    }

    @Test("16 色调色板（15/16 日间原生 >=3.0 + 夜间全 >=3.5 + 兼容旧槽位 13/14 原值 + 低对比护套/图例文字）")
    func sixteenColorPaletteAndBackwardCompatibility() {
        #expect(IndicatorColorPalette.paletteCount == 16)

        // 验证日间模式关键常规色直观显色（非暗沉棕/墨绿/深藏青/暗酒红）
        let lightYellow = IndicatorColorPalette.slotColor(index: 0, scheme: .light)
        #expect(lightYellow.red > 0.85 && lightYellow.green > 0.65 && lightYellow.blue < 0.15)
        let lightSkyBlue = IndicatorColorPalette.slotColor(index: 1, scheme: .light)
        #expect(lightSkyBlue.blue > 0.85 && lightSkyBlue.green > 0.50)
        let lightPink = IndicatorColorPalette.slotColor(index: 3, scheme: .light)
        #expect(lightPink.red > 0.90 && lightPink.green < 0.40 && lightPink.blue > 0.50)
        let lightGreen = IndicatorColorPalette.slotColor(index: 5, scheme: .light)
        #expect(lightGreen.green > 0.60 && lightGreen.red < 0.15)
        // 槽位 6：日间墨黑 <-> 夜间纯白自适应
        #expect(IndicatorColorPalette.hexString(from: IndicatorColorPalette.slotColor(index: 6, scheme: .light)) == "#181A20")
        #expect(IndicatorColorPalette.hexString(from: IndicatorColorPalette.slotColor(index: 6, scheme: .dark)) == "#F7F8FA")

        // 保留旧兼容槽位 13（冰蓝）/ 14（淡紫）原值
        #expect(IndicatorColorPalette.slotColor(index: 13, scheme: .dark) == AppColorRGBA(red: 0.58, green: 0.88, blue: 1.00))
        #expect(IndicatorColorPalette.slotColor(index: 13, scheme: .light) == AppColorRGBA(red: 0.06, green: 0.36, blue: 0.58))
        #expect(IndicatorColorPalette.slotColor(index: 14, scheme: .dark) == AppColorRGBA(red: 0.86, green: 0.72, blue: 1.00))
        #expect(IndicatorColorPalette.slotColor(index: 14, scheme: .light) == AppColorRGBA(red: 0.50, green: 0.26, blue: 0.68))

        for scheme in [AppColorScheme.dark, AppColorScheme.light] {
            let bg = scheme == .dark ? AppPalette.dark.background : AppPalette.light.background
            let colors = (0..<IndicatorColorPalette.paletteCount).map {
                IndicatorColorPalette.slotColor(index: $0, scheme: scheme)
            }
            #expect(Set(colors.map { "\($0.red)-\($0.green)-\($0.blue)" }).count == 16)
            for (idx, color) in colors.enumerated() {
                if scheme == .dark {
                    #expect(IndicatorColorPalette.contrastRatio(color, bg) >= 3.5)
                    #expect(IndicatorColorPalette.contrastCasingRGBA(for: color, scheme: .dark) == nil)
                } else if idx == 0 {
                    let casing = IndicatorColorPalette.contrastCasingRGBA(for: color, scheme: .light)
                    #expect(casing != nil)
                    if let casing {
                        let composited = IndicatorColorPalette.compositeOver(casing, background: bg)
                        #expect(IndicatorColorPalette.contrastRatio(composited, bg) >= 3.0)
                    }
                } else {
                    #expect(IndicatorColorPalette.contrastRatio(color, bg) >= 3.0)
                    #expect(IndicatorColorPalette.contrastCasingRGBA(for: color, scheme: .light) == nil)
                }
                let textRGBA = IndicatorColorPalette.legibleTextRGBA(for: color, scheme: scheme)
                #expect(IndicatorColorPalette.contrastRatio(textRGBA, bg) >= 3.0)
            }
            #expect(IndicatorColorPalette.slotColor(index: -1, scheme: scheme) == IndicatorColorPalette.slotColor(index: 15, scheme: scheme))
            #expect(IndicatorColorPalette.slotColor(index: 16, scheme: scheme) == IndicatorColorPalette.slotColor(index: 0, scheme: scheme))
        }

        // 极端自定义色（浅底亮黄/纯白、深底极暗黑）均能生成 >= 3.0 描边护套；
        // 且所有 16 个内置槽位与全部极端自定义色在 .dark/.light 双外观、minContrast = 3.0/4.5（10pt 图例 WCAG AA）
        // 与展开态 88% 半透明浮层（含黑/白/红/绿K线底透）全矩阵下均达标。
        func assertLegibleMatrix(for rgba: AppColorRGBA) {
            for scheme in [AppColorScheme.dark, .light] {
                let palette = AppPalette.forScheme(scheme)
                let bg = palette.background
                let translucentBg = AppColorRGBA(red: bg.red, green: bg.green, blue: bg.blue, alpha: 0.88)
                let underlays = [
                    AppColorRGBA(red: 0, green: 0, blue: 0),
                    AppColorRGBA(red: 1, green: 1, blue: 1),
                    palette.candleUp,
                    palette.candleDown
                ]
                let legible3 = IndicatorColorPalette.legibleTextRGBA(for: rgba, scheme: scheme)
                #expect(IndicatorColorPalette.contrastRatio(legible3, bg) >= 3.0)

                let legibleAA = IndicatorColorPalette.legibleTextRGBA(
                    for: rgba,
                    scheme: scheme,
                    minContrast: 4.5
                )
                #expect(IndicatorColorPalette.contrastRatio(legibleAA, bg) >= 4.5)

                let expandedAA = IndicatorColorPalette.legibleTextRGBA(
                    for: rgba,
                    scheme: scheme,
                    minContrast: 4.5,
                    backdropOpacity: 0.88
                )
                #expect(IndicatorColorPalette.contrastRatio(expandedAA, bg) >= 4.5)
                for underlay in underlays {
                    let composited = IndicatorColorPalette.compositeOver(translucentBg, background: underlay)
                    #expect(IndicatorColorPalette.contrastRatio(expandedAA, composited) >= 4.5)
                }
            }
        }

        for scheme in [AppColorScheme.dark, .light] {
            for idx in 0..<IndicatorColorPalette.paletteCount {
                assertLegibleMatrix(for: IndicatorColorPalette.slotColor(index: idx, scheme: scheme))
            }
        }
        for hex in ["#FFFF00", "#FFFFFF", "#111111"] {
            assertLegibleMatrix(for: IndicatorColorPalette.parseHex(hex)!)
        }
        for (hex, scheme) in [("#FFFF00", AppColorScheme.light), ("#FFFFFF", .light), ("#111111", .dark)] {
            let rgba = IndicatorColorPalette.parseHex(hex)!
            let bg = AppPalette.forScheme(scheme).background
            let casing = IndicatorColorPalette.contrastCasingRGBA(for: rgba, scheme: scheme)
            #expect(casing != nil)
            if let casing {
                let composited = IndicatorColorPalette.compositeOver(casing, background: bg)
                #expect(IndicatorColorPalette.contrastRatio(composited, bg) >= 3.0)
            }
        }
    }

    @Test("casedDashPattern 在护套线宽与圆头线帽下仍保持净可视间隔并处理奇数元素虚线数组")
    func casedDashPatternPreservesVisualGaps() throws {
        for dashStyle in IndicatorLineDashStyle.allCases where dashStyle != .solid {
            for lineWidth in IndicatorLineWidth.allCases {
                let widthPt = lineWidth.lineWidthPt
                let casingWidth = widthPt + 1.5
                let rawDash = try #require(dashStyle.dashPattern(displayScale: 1.0, lineWidthPt: widthPt))
                #expect(!rawDash.isEmpty && rawDash.count.isMultiple(of: 2))

                let adjusted = IndicatorColorPalette.casedDashPattern(rawDash, casingWidth: casingWidth)
                #expect(adjusted.count == rawDash.count)
                for (index, length) in adjusted.enumerated() {
                    if index.isMultiple(of: 2) {
                        // 线段实画段长度保持不变，避免主副色相与原虚线模式错位
                        #expect(length == rawDash[index])
                    } else {
                        // 圆头护套两端共外延 casingWidth，净空白 gap = adjusted[i] - casingWidth >= 2.0
                        #expect(length - casingWidth >= 2.0)
                    }
                }
            }
        }

        // 奇数元素数组按 CoreGraphics 规则展开为双倍长度后再补偿全部间隔位
        let oddPattern = IndicatorColorPalette.casedDashPattern([2.0, 2.0, 5.0], casingWidth: 3.0)
        #expect(oddPattern == [2.0, 5.0, 5.0, 5.0, 2.0, 5.0])
    }

    @Test("14 标准预设色（2×7 赤橙黄绿青蓝紫+粉/天蓝/黑白）全直显、ΔE>=25 互异、全内置主副图默认匹配与旧槽位还原往返")
    func standardFourteenPresetsAndCustomHex() {
        let presets = IndicatorColorPalette.standardPresets
        #expect(presets.count == 14)
        let slotSet = Set(presets.map(\.slotIndex))
        #expect(slotSet.count == 14)
        #expect(slotSet.allSatisfy { (0..<IndicatorColorPalette.paletteCount).contains($0) })

        // 第 1 排严格对应赤橙黄绿青蓝紫
        let firstRowNames = presets.prefix(7).map { $0.displayName(for: .light) }
        #expect(firstRowNames == ["赤红", "亮橙", "明黄", "翠绿", "青色", "正蓝", "亮紫"])
        // 第 2 排含粉色、天蓝与自适应黑白（槽位 6）
        #expect(presets.contains { $0.lightName == "粉色" })
        #expect(presets.contains { $0.lightName == "天蓝" })
        #expect(presets.contains { $0.slotIndex == 6 && $0.darkName == "纯白" && $0.lightName == "墨黑" })

        // CIELAB ΔE 感知色差校验：14 枚可见预设色在深浅主题下任意两枚 ΔE >= 25.0（无近似重复色）
        for scheme in [AppColorScheme.dark, AppColorScheme.light] {
            let colors = presets.map { IndicatorColorPalette.slotColor(index: $0.slotIndex, scheme: scheme) }
            for i in 0..<colors.count {
                for j in (i + 1)..<colors.count {
                    #expect(Self.deltaE(colors[i], colors[j]) >= 25.0)
                }
            }
        }

        // 所有内置主图 + 副图默认样式（含 SAR 多空散点）均可直接在 14 枚预设色中高亮选中且无 customColorHex 覆盖
        let defaults = ChartIndicatorConfig.default
        let sub = defaults.subChartParams
        let allDefaultStyles: [IndicatorLineStyle] = defaults.main.maLines.map(\.lineStyle)
            + defaults.main.emaLines.map(\.lineStyle)
            + defaults.main.wmaLines.map(\.lineStyle)
            + defaults.main.temaLines.map(\.lineStyle)
            + defaults.main.hmaLines.map(\.lineStyle)
            + [
                defaults.main.boll.upperStyle, defaults.main.boll.midStyle, defaults.main.boll.lowerStyle,
                defaults.main.bbi.lineStyle,
                defaults.main.superTrend.upStyle, defaults.main.superTrend.downStyle,
                defaults.main.kc.upperStyle, defaults.main.kc.midStyle, defaults.main.kc.lowerStyle,
                defaults.main.dc.upperStyle, defaults.main.dc.midStyle, defaults.main.dc.lowerStyle,
                defaults.main.env.upperStyle, defaults.main.env.midStyle, defaults.main.env.lowerStyle,
                defaults.main.vwap.lineStyle,
                sub.macd.difStyle, sub.macd.deaStyle,
                sub.kdj.kStyle, sub.kdj.dStyle, sub.kdj.jStyle,
                sub.atr.lineStyle,
                sub.obv.obvStyle, sub.obv.maStyle,
                sub.cci.lineStyle,
                sub.dmi.pdiStyle, sub.dmi.mdiStyle, sub.dmi.adxStyle, sub.dmi.adxrStyle,
                sub.dma.difStyle, sub.dma.amaStyle,
                sub.trix.trixStyle, sub.trix.trmaStyle,
                sub.mtm.mtmStyle, sub.mtm.maStyle,
                sub.roc.rocStyle, sub.roc.maStyle,
                sub.stochRSI.kStyle, sub.stochRSI.dStyle,
                sub.vr.vrStyle, sub.vr.maStyle,
                sub.mfi.lineStyle, sub.cmf.lineStyle,
                sub.psy.psyStyle, sub.psy.maStyle,
                sub.arbr.arStyle, sub.arbr.brStyle,
                sub.cr.crStyle, sub.cr.ma1Style, sub.cr.ma2Style, sub.cr.ma3Style,
                sub.emv.emvStyle, sub.emv.maStyle
            ]
            + sub.vol.maLines.map(\.lineStyle)
            + sub.rsi.lines.map(\.lineStyle)
            + sub.wr.lines.map(\.lineStyle)
            + sub.bias.lines.map(\.lineStyle)
        for style in allDefaultStyles {
            #expect(style.customColorHex == nil)
            #expect(slotSet.contains(style.colorIndex))
        }
        let sarStyle = defaults.main.sar.pointStyle
        #expect(sarStyle.bullishCustomColorHex == nil)
        #expect(sarStyle.bearishCustomColorHex == nil)
        #expect(slotSet.contains(sarStyle.bullishColorIndex))
        #expect(slotSet.contains(sarStyle.bearishColorIndex))

        // 旧兼容槽位（13/14）自定义色覆盖 → 还原预设 → 主题切换往返保持原槽位及原色值
        for archivedSlot in [13, 14] {
            var style = IndicatorLineStyle.default(colorIndex: archivedSlot)
            style.customColorHex = " #33aaff "
            style = style.normalized()
            #expect(style.colorIndex == archivedSlot)
            #expect(style.customColorHex == "#33AAFF")
            #expect(style.resolvedColorRole == .custom(IndicatorColorPalette.parseHex("#33AAFF")!))

            // 还原预设
            style.customColorHex = nil
            style = style.normalized()
            #expect(style.colorIndex == archivedSlot)
            #expect(style.resolvedColorRole == .slot(archivedSlot))
            #expect(style.resolvedColorRole.rgba(for: .light) == IndicatorColorPalette.slotColor(index: archivedSlot, scheme: .light))
            #expect(style.resolvedColorRole.rgba(for: .dark) == IndicatorColorPalette.slotColor(index: archivedSlot, scheme: .dark))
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

    private static func deltaE(_ lhs: AppColorRGBA, _ rhs: AppColorRGBA) -> Double {
        func toLab(_ rgba: AppColorRGBA) -> (Double, Double, Double) {
            func linearize(_ c: Double) -> Double {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let r = linearize(rgba.red)
            let g = linearize(rgba.green)
            let b = linearize(rgba.blue)
            let x = (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047
            let y = (r * 0.2126729 + g * 0.7151522 + b * 0.0721750) / 1.00000
            let z = (r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / 1.08883
            func pivot(_ t: Double) -> Double {
                t > 0.008856 ? pow(t, 1.0 / 3.0) : (7.787 * t + 16.0 / 116.0)
            }
            let fx = pivot(x), fy = pivot(y), fz = pivot(z)
            return (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))
        }
        let a = toLab(lhs)
        let b = toLab(rhs)
        return sqrt(pow(a.0 - b.0, 2) + pow(a.1 - b.1, 2) + pow(a.2 - b.2, 2))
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
