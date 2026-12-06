import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

/// 指标颜色语义角色：RenderState 存角色而非已解析 RGB，以便深浅主题切换仅触发 `setNeedsDisplay()` 时实时取色。
public enum IndicatorColorRole: Equatable, Hashable, Sendable {
    case slot(Int)
    case bollUpper
    case bollMid
    case bollLower
    case macdDIF
    case macdDEA
    case macdBarPositive
    case macdBarNegative
    case candleUp
    case candleDown
    case kdjK
    case kdjD
    case kdjJ
    case atr
    case obv
    case obvMA
    case text

    public func rgba(for scheme: AppColorScheme) -> AppColorRGBA {
        let palette = scheme == .dark ? AppPalette.dark : AppPalette.light
        switch self {
        case .slot(let idx):
            return IndicatorColorPalette.slotColor(index: idx, scheme: scheme)
        case .macdBarPositive:
            return palette.macdBarPositive
        case .macdBarNegative:
            return palette.macdBarNegative
        case .candleUp:
            return palette.candleUp
        case .candleDown:
            return palette.candleDown
        case .text:
            return palette.text
        default:
            return overlayAndMacdRGBA(for: scheme)
        }
    }

    private func overlayAndMacdRGBA(for scheme: AppColorScheme) -> AppColorRGBA {
        switch self {
        case .bollUpper: return IndicatorColorPalette.bollUpper(scheme: scheme)
        case .bollMid:   return IndicatorColorPalette.bollMid(scheme: scheme)
        case .bollLower: return IndicatorColorPalette.bollLower(scheme: scheme)
        case .macdDIF:   return IndicatorColorPalette.macdDIF(scheme: scheme)
        case .macdDEA:   return IndicatorColorPalette.macdDEA(scheme: scheme)
        default:         return oscillatorRGBA(for: scheme)
        }
    }

    private func oscillatorRGBA(for scheme: AppColorScheme) -> AppColorRGBA {
        switch self {
        case .kdjK:  return IndicatorColorPalette.kdjK(scheme: scheme)
        case .kdjD:  return IndicatorColorPalette.kdjD(scheme: scheme)
        case .kdjJ:  return IndicatorColorPalette.kdjJ(scheme: scheme)
        case .atr:   return IndicatorColorPalette.atr(scheme: scheme)
        case .obv:   return IndicatorColorPalette.obv(scheme: scheme)
        case .obvMA: return IndicatorColorPalette.obvMA(scheme: scheme)
        default:     return (scheme == .dark ? AppPalette.dark : AppPalette.light).text
        }
    }
}

/// 指标线深浅两套主题配色（16 色槽位全部通过 WCAG >= 3.0 对比度校验）。
public enum IndicatorColorPalette {

    public static let paletteCount = 16

    private static let darkSlotRGBA: [AppColorRGBA] = [
        AppColorRGBA(red: 0.98, green: 0.78, blue: 0.24), // 槽位0: 亮琥珀金
        AppColorRGBA(red: 0.34, green: 0.80, blue: 0.98), // 槽位1: 天青蓝
        AppColorRGBA(red: 0.78, green: 0.56, blue: 1.00), // 槽位2: 亮紫罗兰
        AppColorRGBA(red: 0.99, green: 0.50, blue: 0.62), // 槽位3: 珊瑚粉
        AppColorRGBA(red: 0.96, green: 0.68, blue: 0.28), // 槽位4: 暖金橙（兼容既有 MA66）
        AppColorRGBA(red: 0.36, green: 0.88, blue: 0.62), // 槽位5: 翡翠绿
        AppColorRGBA(red: 0.96, green: 0.97, blue: 0.99), // 槽位6: 纯白中性色
        AppColorRGBA(red: 0.99, green: 0.42, blue: 0.38), // 槽位7: 朱红
        AppColorRGBA(red: 0.20, green: 0.86, blue: 0.82), // 槽位8: 青碧
        AppColorRGBA(red: 0.68, green: 0.92, blue: 0.28), // 槽位9: 青柠
        AppColorRGBA(red: 0.46, green: 0.62, blue: 1.00), // 槽位10: 靛蓝
        AppColorRGBA(red: 0.98, green: 0.44, blue: 0.86), // 槽位11: 品红
        AppColorRGBA(red: 0.94, green: 0.86, blue: 0.48), // 槽位12: 柔金
        AppColorRGBA(red: 0.58, green: 0.88, blue: 1.00), // 槽位13: 冰蓝
        AppColorRGBA(red: 0.86, green: 0.72, blue: 1.00), // 槽位14: 淡紫
        AppColorRGBA(red: 0.74, green: 0.77, blue: 0.82)  // 槽位15: 银灰
    ]

    private static let lightSlotRGBA: [AppColorRGBA] = [
        AppColorRGBA(red: 0.68, green: 0.38, blue: 0.02), // 槽位0: 深琥珀棕
        AppColorRGBA(red: 0.02, green: 0.44, blue: 0.68), // 槽位1: 深海蓝
        AppColorRGBA(red: 0.44, green: 0.18, blue: 0.76), // 槽位2: 深紫罗兰
        AppColorRGBA(red: 0.75, green: 0.14, blue: 0.32), // 槽位3: 深梅红
        AppColorRGBA(red: 0.72, green: 0.32, blue: 0.04), // 槽位4: 深焦糖橙（兼容既有 MA66）
        AppColorRGBA(red: 0.03, green: 0.48, blue: 0.32), // 槽位5: 深松石绿
        AppColorRGBA(red: 0.14, green: 0.15, blue: 0.18), // 槽位6: 墨黑中性色
        AppColorRGBA(red: 0.80, green: 0.16, blue: 0.12), // 槽位7: 深朱红
        AppColorRGBA(red: 0.02, green: 0.48, blue: 0.50), // 槽位8: 深青碧
        AppColorRGBA(red: 0.28, green: 0.49, blue: 0.02), // 槽位9: 深青柠
        AppColorRGBA(red: 0.16, green: 0.28, blue: 0.78), // 槽位10: 深靛蓝
        AppColorRGBA(red: 0.70, green: 0.12, blue: 0.58), // 槽位11: 深品红
        AppColorRGBA(red: 0.54, green: 0.42, blue: 0.02), // 槽位12: 深柔金
        AppColorRGBA(red: 0.06, green: 0.36, blue: 0.58), // 槽位13: 深冰蓝
        AppColorRGBA(red: 0.50, green: 0.26, blue: 0.68), // 槽位14: 深淡紫
        AppColorRGBA(red: 0.38, green: 0.40, blue: 0.45)  // 槽位15: 深银灰
    ]

    public static func normalizedIndex(_ index: Int) -> Int {
        ((index % paletteCount) + paletteCount) % paletteCount
    }

    public static func slotColor(index: Int, scheme: AppColorScheme) -> AppColorRGBA {
        let pool = scheme == .dark ? darkSlotRGBA : lightSlotRGBA
        return pool[normalizedIndex(index)]
    }

    public static func bollUpper(scheme: AppColorScheme) -> AppColorRGBA {
        scheme == .dark
            ? AppColorRGBA(red: 0.96, green: 0.62, blue: 0.28)
            : AppColorRGBA(red: 0.74, green: 0.32, blue: 0.04)
    }

    public static func bollMid(scheme: AppColorScheme) -> AppColorRGBA {
        scheme == .dark
            ? AppColorRGBA(red: 0.42, green: 0.78, blue: 0.98)
            : AppColorRGBA(red: 0.04, green: 0.44, blue: 0.70)
    }

    public static func bollLower(scheme: AppColorScheme) -> AppColorRGBA {
        scheme == .dark
            ? AppColorRGBA(red: 0.80, green: 0.56, blue: 0.98)
            : AppColorRGBA(red: 0.46, green: 0.18, blue: 0.74)
    }

    public static func macdDIF(scheme: AppColorScheme) -> AppColorRGBA {
        scheme == .dark ? AppPalette.dark.macdDIF : AppPalette.light.macdDIF
    }

    public static func macdDEA(scheme: AppColorScheme) -> AppColorRGBA {
        scheme == .dark ? AppPalette.dark.macdDEA : AppPalette.light.macdDEA
    }

    public static func kdjK(scheme: AppColorScheme) -> AppColorRGBA {
        slotColor(index: 0, scheme: scheme)
    }

    public static func kdjD(scheme: AppColorScheme) -> AppColorRGBA {
        slotColor(index: 1, scheme: scheme)
    }

    public static func kdjJ(scheme: AppColorScheme) -> AppColorRGBA {
        slotColor(index: 2, scheme: scheme)
    }

    public static func atr(scheme: AppColorScheme) -> AppColorRGBA {
        slotColor(index: 1, scheme: scheme)
    }

    public static func obv(scheme: AppColorScheme) -> AppColorRGBA {
        slotColor(index: 0, scheme: scheme)
    }

    public static func obvMA(scheme: AppColorScheme) -> AppColorRGBA {
        slotColor(index: 2, scheme: scheme)
    }

    /// 计算两色 WCAG 2.1 相对亮度对比度（假定不透明底色混合）。
    public static func contrastRatio(_ fg: AppColorRGBA, _ bg: AppColorRGBA) -> Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        func luminance(_ color: AppColorRGBA) -> Double {
            0.2126 * linearize(color.red) + 0.7152 * linearize(color.green) + 0.0722 * linearize(color.blue)
        }
        let l1 = luminance(fg)
        let l2 = luminance(bg)
        let brighter = max(l1, l2)
        let darker = min(l1, l2)
        return (brighter + 0.05) / (darker + 0.05)
    }

    #if canImport(UIKit)
    public static func uiColor(_ rgba: AppColorRGBA) -> UIColor {
        UIColor(rgba: rgba)
    }
    #endif

    #if canImport(SwiftUI)
    public static func color(_ rgba: AppColorRGBA) -> Color {
        Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }
    #endif
}
