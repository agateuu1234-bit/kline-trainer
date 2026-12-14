import Foundation

public extension IndicatorColorRole {
    func rgba(for scheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        guard skin != .normal else { return rgba(for: scheme) }
        let effectiveScheme = skin.effectiveColorScheme(for: scheme)
        let palette = AppPalette.palette(for: effectiveScheme, skin: skin)
        if let fixed = paletteSemanticColor(in: palette) {
            return fixed
        }
        return slotOrBollColor(for: effectiveScheme, skin: skin)
    }

    private func paletteSemanticColor(in palette: AppPalette) -> AppColorRGBA? {
        switch self {
        case .macdBarPositive: return palette.macdBarPositive
        case .macdBarNegative: return palette.macdBarNegative
        case .candleUp:        return palette.candleUp
        case .candleDown:      return palette.candleDown
        case .text:            return palette.text
        case .macdDIF:         return palette.macdDIF
        case .macdDEA:         return palette.macdDEA
        default:               return nil
        }
    }

    private func slotOrBollColor(for effectiveScheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        switch self {
        case .slot(let idx):
            return IndicatorColorPalette.slotColor(index: idx, scheme: effectiveScheme, skin: skin)
        case .custom(let rgba):
            return IndicatorColorPalette.sanitizeCustomColor(rgba, scheme: effectiveScheme, skin: skin)
        case .bollUpper:       return IndicatorColorPalette.bollUpper(scheme: effectiveScheme, skin: skin)
        case .bollMid:         return IndicatorColorPalette.bollMid(scheme: effectiveScheme, skin: skin)
        case .bollLower:       return IndicatorColorPalette.bollLower(scheme: effectiveScheme, skin: skin)
        case .kdjK, .obv:      return IndicatorColorPalette.slotColor(index: 0, scheme: effectiveScheme, skin: skin)
        case .kdjD, .atr:      return IndicatorColorPalette.slotColor(index: 1, scheme: effectiveScheme, skin: skin)
        default:               return IndicatorColorPalette.slotColor(index: 2, scheme: effectiveScheme, skin: skin)
        }
    }
}

public extension IndicatorColorPalette {
    private static let biReportSlotRGBA: [AppColorRGBA] = [
        AppColorRGBA(hex32: 0x9A7214), // 0: 赭金 (H=42°)
        AppColorRGBA(hex32: 0x0284C7), // 1: 天蓝
        AppColorRGBA(hex32: 0x6D28D9), // 2: 靛紫
        AppColorRGBA(hex32: 0x4F46E5), // 3: 皇室蓝紫
        AppColorRGBA(hex32: 0x92600A), // 4: 古铜金 (H=38°)
        AppColorRGBA(hex32: 0x334155), // 5: 深石板 (替代翠绿)
        AppColorRGBA(hex32: 0x0F172A), // 6: 墨蓝黑
        AppColorRGBA(hex32: 0x1D4ED8), // 7: 深海蓝 (替代赤红)
        AppColorRGBA(hex32: 0x0369A1), // 8: 蔚蓝
        AppColorRGBA(hex32: 0x6366F1), // 9: 柔靛蓝 (替代青柠)
        AppColorRGBA(hex32: 0x2563EB), // 10: 钴蓝
        AppColorRGBA(hex32: 0x7C3AED), // 11: 紫罗兰 (替代玫红)
        AppColorRGBA(hex32: 0x78552B), // 12: 暖褐
        AppColorRGBA(hex32: 0x0E4D75), // 13: 深海青蓝
        AppColorRGBA(hex32: 0x5B21B6), // 14: 深紫
        AppColorRGBA(hex32: 0x475569)  // 15: 冷灰
    ]

    private static let grafanaSlotRGBA: [AppColorRGBA] = [
        AppColorRGBA(hex32: 0xE3B341), // 0: 监控金
        AppColorRGBA(hex32: 0x38BDF8), // 1: 青天蓝
        AppColorRGBA(hex32: 0xA78BFA), // 2: 靛紫
        AppColorRGBA(hex32: 0x60A5FA), // 3: 柔晴蓝
        AppColorRGBA(hex32: 0xCCA133), // 4: 琥珀金
        AppColorRGBA(hex32: 0x818CF8), // 5: 矢车菊紫 (替代翠绿)
        AppColorRGBA(hex32: 0xE6EDF3), // 6: 银白
        AppColorRGBA(hex32: 0x58A6FF), // 7: 观测蓝 (替代赤红)
        AppColorRGBA(hex32: 0x56D4DD), // 8: 冰青 (H=184°)
        AppColorRGBA(hex32: 0x7DD3FC), // 9: 浅天蓝 (替代青柠)
        AppColorRGBA(hex32: 0x3B82F6), // 10: 正蓝
        AppColorRGBA(hex32: 0xC084FC), // 11: 薰衣草紫 (替代玫红)
        AppColorRGBA(hex32: 0xC69749), // 12: 黄铜金
        AppColorRGBA(hex32: 0x93C5FD), // 13: 雾蓝
        AppColorRGBA(hex32: 0xDDD6FE), // 14: 浅靛紫
        AppColorRGBA(hex32: 0x8B949E)  // 15: 石墨灰
    ]

    private static let inkPaperSlotRGBA: [AppColorRGBA] = [
        AppColorRGBA(hex32: 0x1C1917), // 0
        AppColorRGBA(hex32: 0x33302C), // 1
        AppColorRGBA(hex32: 0x4A4641), // 2
        AppColorRGBA(hex32: 0x262320), // 3
        AppColorRGBA(hex32: 0x57534E), // 4
        AppColorRGBA(hex32: 0x66615B), // 5
        AppColorRGBA(hex32: 0x141210), // 6
        AppColorRGBA(hex32: 0x2E2B28), // 7
        AppColorRGBA(hex32: 0x5C5751), // 8
        AppColorRGBA(hex32: 0x403C38), // 9
        AppColorRGBA(hex32: 0x383430), // 10
        AppColorRGBA(hex32: 0x4E4A45), // 11
        AppColorRGBA(hex32: 0x6D6862), // 12
        AppColorRGBA(hex32: 0x221F1C), // 13
        AppColorRGBA(hex32: 0x524E49), // 14
        AppColorRGBA(hex32: 0x615C56)  // 15
    ]

    static func slotColor(index: Int, scheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        let idx = normalizedIndex(index)
        switch skin {
        case .normal:   return slotColor(index: idx, scheme: scheme)
        case .biReport: return biReportSlotRGBA[idx]
        case .grafana:  return grafanaSlotRGBA[idx]
        case .inkPaper: return inkPaperSlotRGBA[idx]
        }
    }

    static func bollUpper(scheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        switch skin {
        case .normal:   return bollUpper(scheme: scheme)
        case .biReport: return biReportSlotRGBA[0]
        case .grafana:  return grafanaSlotRGBA[0]
        case .inkPaper: return inkPaperSlotRGBA[2]
        }
    }

    static func bollMid(scheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        switch skin {
        case .normal:   return bollMid(scheme: scheme)
        case .biReport: return biReportSlotRGBA[1]
        case .grafana:  return grafanaSlotRGBA[1]
        case .inkPaper: return inkPaperSlotRGBA[0]
        }
    }

    static func bollLower(scheme: AppColorScheme, skin: AppChartSkin) -> AppColorRGBA {
        switch skin {
        case .normal:   return bollLower(scheme: scheme)
        case .biReport: return biReportSlotRGBA[2]
        case .grafana:  return grafanaSlotRGBA[2]
        case .inkPaper: return inkPaperSlotRGBA[5]
        }
    }

    /// 渲染期净化用户自定义颜色：不修改持久化 Hex，仅在非 `.normal` 皮肤下过滤红/绿特征色与维持墨水屏灰阶。
    static func sanitizeCustomColor(
        _ rgba: AppColorRGBA,
        scheme: AppColorScheme,
        skin: AppChartSkin
    ) -> AppColorRGBA {
        switch skin {
        case .normal:
            return rgba
        case .inkPaper:
            let lum = 0.2126 * rgba.red + 0.7152 * rgba.green + 0.0722 * rgba.blue
            let clamped = min(max(0.11, lum * 0.60 + 0.08), 0.42)
            return AppColorRGBA(red: clamped, green: clamped * 0.96, blue: clamped * 0.90, alpha: rgba.alpha)
        case .biReport, .grafana:
            let (hueDeg, sat) = rgbToHueAndSat(rgba)
            let isRedDominant = (sat >= 0.25 && (hueDeg <= 25.0 || hueDeg >= 335.0))
                || (rgba.red - max(rgba.green, rgba.blue) >= 0.22)
            let isGreenDominant = (sat >= 0.22 && hueDeg >= 80.0 && hueDeg <= 172.0)
                || (rgba.green - max(rgba.red, rgba.blue) >= 0.14)
            let palette = AppPalette.palette(for: scheme, skin: skin)
            if isRedDominant {
                return palette.candleUp.withAlpha(rgba.alpha)
            }
            if isGreenDominant {
                return palette.candleDown.withAlpha(rgba.alpha)
            }
            return rgba
        }
    }

    static func legibleTextRGBA(
        for fg: AppColorRGBA,
        scheme: AppColorScheme,
        skin: AppChartSkin,
        minContrast: Double = 3.0,
        backdropOpacity: Double = 1.0
    ) -> AppColorRGBA {
        if skin == .normal {
            return legibleTextRGBA(for: fg, scheme: scheme, minContrast: minContrast, backdropOpacity: backdropOpacity)
        }
        let effectiveScheme = skin.effectiveColorScheme(for: scheme)
        let nominalBg = AppPalette.palette(for: effectiveScheme, skin: skin).background
        let clampedOpacity = min(max(backdropOpacity, 0.0), 1.0)
        let bg: AppColorRGBA
        if clampedOpacity < 1.0 {
            let worstUnderlay = effectiveScheme == .light
                ? AppColorRGBA(red: 0, green: 0, blue: 0)
                : AppColorRGBA(red: 1, green: 1, blue: 1)
            bg = compositeOver(nominalBg.withAlpha(clampedOpacity), background: worstUnderlay)
        } else {
            bg = nominalBg
        }
        if contrastRatio(fg, bg) >= minContrast { return fg }
        let anchor: AppColorRGBA
        switch skin {
        case .inkPaper: anchor = AppColorRGBA(hex32: 0x1C1917)
        case .biReport: anchor = AppColorRGBA(hex32: 0x0F172A)
        case .grafana:  anchor = AppColorRGBA(hex32: 0xE6EDF3)
        case .normal:   anchor = effectiveScheme == .light ? AppColorRGBA(white: 0.12) : AppColorRGBA(white: 0.96)
        }
        return binaryBlendTowardContrastAnchor(fg: fg, anchor: anchor, bg: bg, minContrast: minContrast)
    }

    private static func binaryBlendTowardContrastAnchor(
        fg: AppColorRGBA,
        anchor: AppColorRGBA,
        bg: AppColorRGBA,
        minContrast: Double
    ) -> AppColorRGBA {
        var low = 0.0
        var high = 1.0
        for _ in 0..<20 {
            let mid = (low + high) * 0.5
            let candidate = fg.blended(with: anchor, fraction: mid).withAlpha(fg.alpha)
            if contrastRatio(candidate, bg) >= minContrast {
                high = mid
            } else {
                low = mid
            }
        }
        return fg.blended(with: anchor, fraction: high).withAlpha(fg.alpha)
    }

    private static func rgbToHueAndSat(_ c: AppColorRGBA) -> (Double, Double) {
        let maxC = max(c.red, c.green, c.blue)
        let minC = min(c.red, c.green, c.blue)
        let delta = maxC - minC
        let sat = maxC > 0 ? delta / maxC : 0
        guard delta > 1e-6 else { return (0, 0) }
        var hue: Double
        if maxC == c.red {
            hue = ((c.green - c.blue) / delta).truncatingRemainder(dividingBy: 6.0)
        } else if maxC == c.green {
            hue = (c.blue - c.red) / delta + 2.0
        } else {
            hue = (c.red - c.green) / delta + 4.0
        }
        hue *= 60.0
        if hue < 0 { hue += 360.0 }
        return (hue, sat)
    }
}
