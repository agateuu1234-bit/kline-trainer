import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

/// 指标颜色语义角色：RenderState 存角色而非已解析 RGB，以便深浅主题切换仅触发 `setNeedsDisplay()` 时实时取色；`custom` 承载用户自定义 Hex 色值。
public enum IndicatorColorRole: Equatable, Hashable, Sendable {
    case slot(Int)
    case custom(AppColorRGBA)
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
        case .custom(let rgba):
            return rgba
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

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .slot(let idx):
            hasher.combine(0)
            hasher.combine(idx)
        case .custom(let rgba):
            hasher.combine(1)
            hasher.combine(rgba.red)
            hasher.combine(rgba.green)
            hasher.combine(rgba.blue)
            hasher.combine(rgba.alpha)
        case .bollUpper: hasher.combine(2)
        case .bollMid: hasher.combine(3)
        case .bollLower: hasher.combine(4)
        case .macdDIF: hasher.combine(5)
        case .macdDEA: hasher.combine(6)
        case .macdBarPositive: hasher.combine(7)
        case .macdBarNegative: hasher.combine(8)
        case .candleUp: hasher.combine(9)
        case .candleDown: hasher.combine(10)
        case .kdjK: hasher.combine(11)
        case .kdjD: hasher.combine(12)
        case .kdjJ: hasher.combine(13)
        case .atr: hasher.combine(14)
        case .obv: hasher.combine(15)
        case .obvMA: hasher.combine(16)
        case .text: hasher.combine(17)
        }
    }
}

/// 指标线深浅两套主题配色（16 色槽位全部通过 WCAG >= 3.0 对比度校验）。
public enum IndicatorColorPalette {

    public struct StandardColorPreset: Equatable, Hashable, Sendable, Identifiable {
        public let slotIndex: Int
        public let darkName: String
        public let lightName: String

        public var id: Int { slotIndex }

        public func displayName(for scheme: AppColorScheme) -> String {
            scheme == .dark ? darkName : lightName
        }
    }

    public static let paletteCount = 16

    /// 12 种高区分度标准色（第 1 排：赤橙黄绿青蓝紫+自适应黑白；第 2 排：珊瑚粉/玫红/青柠/中性灰）。
    /// 槽位 0（亮琥珀金/深琥珀）覆盖 MA5/MACD DEA/KDJ K 等主流默认指标，另提供 `supplementarySlotIndices` 访问其余 4 枚兼容槽位。
    public static let standardPresets: [StandardColorPreset] = [
        StandardColorPreset(slotIndex: 7, darkName: "赤红", lightName: "赤红"),
        StandardColorPreset(slotIndex: 4, darkName: "暖橙", lightName: "暖橙"),
        StandardColorPreset(slotIndex: 0, darkName: "琥珀黄", lightName: "琥珀黄"),
        StandardColorPreset(slotIndex: 5, darkName: "翡翠绿", lightName: "翡翠绿"),
        StandardColorPreset(slotIndex: 1, darkName: "天青", lightName: "天青"),
        StandardColorPreset(slotIndex: 10, darkName: "钴蓝", lightName: "钴蓝"),
        StandardColorPreset(slotIndex: 2, darkName: "紫罗兰", lightName: "紫罗兰"),
        StandardColorPreset(slotIndex: 6, darkName: "纯白", lightName: "墨黑"),
        StandardColorPreset(slotIndex: 3, darkName: "珊瑚粉", lightName: "珊瑚粉"),
        StandardColorPreset(slotIndex: 11, darkName: "玫红", lightName: "玫红"),
        StandardColorPreset(slotIndex: 9, darkName: "青柠", lightName: "青柠"),
        StandardColorPreset(slotIndex: 15, darkName: "银灰", lightName: "深灰")
    ]

    /// 其余 4 枚主题自适应扩展预设槽位（青碧/明黄/冰蓝/淡紫），兼容 DC/KC/CMF 等默认配色与旧存档槽位。
    public static let supplementaryPresets: [StandardColorPreset] = [
        StandardColorPreset(slotIndex: 8, darkName: "青碧", lightName: "青碧"),
        StandardColorPreset(slotIndex: 12, darkName: "明黄", lightName: "明黄"),
        StandardColorPreset(slotIndex: 13, darkName: "冰蓝", lightName: "冰蓝"),
        StandardColorPreset(slotIndex: 14, darkName: "淡紫", lightName: "淡紫")
    ]

    private static let darkSlotRGBA: [AppColorRGBA] = [
        AppColorRGBA(red: 0.98, green: 0.78, blue: 0.24), // 槽位0: 亮琥珀金
        AppColorRGBA(red: 0.34, green: 0.80, blue: 0.98), // 槽位1: 天青蓝
        AppColorRGBA(red: 0.78, green: 0.56, blue: 1.00), // 槽位2: 亮紫罗兰
        AppColorRGBA(red: 0.99, green: 0.50, blue: 0.62), // 槽位3: 珊瑚粉
        AppColorRGBA(red: 0.96, green: 0.68, blue: 0.28), // 槽位4: 暖金橙（兼容既有 MA66）
        AppColorRGBA(red: 0.36, green: 0.88, blue: 0.62), // 槽位5: 翡翠绿
        AppColorRGBA(red: 0.96, green: 0.97, blue: 0.99), // 槽位6: 纯白中性色（自适应黑白）
        AppColorRGBA(red: 0.99, green: 0.36, blue: 0.34), // 槽位7: 赤红
        AppColorRGBA(red: 0.20, green: 0.86, blue: 0.82), // 槽位8: 青碧
        AppColorRGBA(red: 0.68, green: 0.92, blue: 0.28), // 槽位9: 青柠
        AppColorRGBA(red: 0.40, green: 0.56, blue: 1.00), // 槽位10: 钴蓝
        AppColorRGBA(red: 0.98, green: 0.42, blue: 0.86), // 槽位11: 玫红
        AppColorRGBA(red: 0.99, green: 0.92, blue: 0.22), // 槽位12: 明黄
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
        AppColorRGBA(red: 0.10, green: 0.11, blue: 0.14), // 槽位6: 墨黑中性色（自适应黑白）
        AppColorRGBA(red: 0.82, green: 0.14, blue: 0.12), // 槽位7: 深赤红
        AppColorRGBA(red: 0.02, green: 0.48, blue: 0.50), // 槽位8: 深青碧
        AppColorRGBA(red: 0.28, green: 0.49, blue: 0.02), // 槽位9: 深青柠
        AppColorRGBA(red: 0.12, green: 0.26, blue: 0.84), // 槽位10: 深钴蓝
        AppColorRGBA(red: 0.74, green: 0.10, blue: 0.56), // 槽位11: 深玫红
        AppColorRGBA(red: 0.60, green: 0.48, blue: 0.00), // 槽位12: 深明黄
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

    /// 解析 `#RRGGBB` 或 `RRGGBB` 十六进制颜色字符串，非 6 位 ASCII 十六进制返回 `nil`。
    public static func parseHex(_ raw: String?) -> AppColorRGBA? {
        guard let raw else { return nil }
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("#") {
            body.removeFirst()
        }
        guard body.count == 6,
              body.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57)
                      || ($0.value >= 65 && $0.value <= 70)
                      || ($0.value >= 97 && $0.value <= 102)
              }),
              let rgb = UInt32(body, radix: 16) else {
            return nil
        }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return AppColorRGBA(red: r, green: g, blue: b, alpha: 1.0)
    }

    /// 规范化十六进制颜色为大写 `#RRGGBB`，无效输入返回 `nil`。
    public static func normalizeHex(_ raw: String?) -> String? {
        guard let rgba = parseHex(raw) else { return nil }
        return hexString(from: rgba)
    }

    /// 将 `AppColorRGBA` 转换为大写 `#RRGGBB` 十六进制字符串。
    public static func hexString(from rgba: AppColorRGBA) -> String {
        let r = Int((min(max(rgba.red, 0), 1) * 255.0).rounded())
        let g = Int((min(max(rgba.green, 0), 1) * 255.0).rounded())
        let b = Int((min(max(rgba.blue, 0), 1) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    #if canImport(SwiftUI)
    public static func color(_ rgba: AppColorRGBA) -> Color {
        Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
    }

    /// 将 SwiftUI `Color` 转换为标准 sRGB `#RRGGBB`。
    public static func hexString(from color: Color) -> String? {
        #if canImport(UIKit)
        let uiColor = UIColor(color)
        if let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB),
           let converted = uiColor.cgColor.converted(to: srgbSpace, intent: .defaultIntent, options: nil),
           let components = converted.components,
           components.count >= 3 {
            return hexString(from: AppColorRGBA(
                red: Double(components[0]),
                green: Double(components[1]),
                blue: Double(components[2])
            ))
        }
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return hexString(from: AppColorRGBA(red: Double(r), green: Double(g), blue: Double(b)))
        #elseif canImport(AppKit)
        let nsColor = NSColor(color)
        guard let srgb = nsColor.usingColorSpace(.sRGB) else { return nil }
        return hexString(from: AppColorRGBA(
            red: Double(srgb.redComponent),
            green: Double(srgb.greenComponent),
            blue: Double(srgb.blueComponent)
        ))
        #else
        return nil
        #endif
    }
    #endif
}
