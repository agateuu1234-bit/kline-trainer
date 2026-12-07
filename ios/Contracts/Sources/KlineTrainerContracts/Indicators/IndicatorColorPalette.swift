import CoreGraphics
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

/// 指标线深浅两套主题配色（14 种高区分度常规预设色 2×7 直显 + 16 槽位主题自适应兼容存储）。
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

    /// 14 种高区分度常规标准色（2×7：第 1 排赤橙黄绿青蓝紫，第 2 排粉色/天蓝/青柠/玫红/暖棕/中灰/自适应黑白）。
    public static let standardPresets: [StandardColorPreset] = [
        // 第 1 排：赤、橙、黄、绿、青、蓝、紫（经典七色标准序）
        StandardColorPreset(slotIndex: 7,  darkName: "赤红", lightName: "赤红"),
        StandardColorPreset(slotIndex: 4,  darkName: "亮橙", lightName: "亮橙"),
        StandardColorPreset(slotIndex: 0,  darkName: "明黄", lightName: "明黄"),
        StandardColorPreset(slotIndex: 5,  darkName: "翠绿", lightName: "翠绿"),
        StandardColorPreset(slotIndex: 8,  darkName: "青色", lightName: "青色"),
        StandardColorPreset(slotIndex: 10, darkName: "正蓝", lightName: "正蓝"),
        StandardColorPreset(slotIndex: 2,  darkName: "亮紫", lightName: "亮紫"),
        // 第 2 排：粉、天蓝、青柠、玫红、暖棕、中灰、自适应黑白
        StandardColorPreset(slotIndex: 3,  darkName: "粉色", lightName: "粉色"),
        StandardColorPreset(slotIndex: 1,  darkName: "天蓝", lightName: "天蓝"),
        StandardColorPreset(slotIndex: 9,  darkName: "青柠", lightName: "青柠"),
        StandardColorPreset(slotIndex: 11, darkName: "玫红", lightName: "玫红"),
        StandardColorPreset(slotIndex: 12, darkName: "暖棕", lightName: "暖棕"),
        StandardColorPreset(slotIndex: 15, darkName: "中灰", lightName: "中灰"),
        StandardColorPreset(slotIndex: 6,  darkName: "纯白", lightName: "墨黑")
    ]

    private static let darkSlotRGBA: [AppColorRGBA] = [
        AppColorRGBA(red: 1.000, green: 0.878, blue: 0.102), // 槽位0: 明黄 (#FFE01A)
        AppColorRGBA(red: 0.220, green: 0.741, blue: 0.973), // 槽位1: 天蓝 (#38BDF8)
        AppColorRGBA(red: 0.659, green: 0.333, blue: 0.969), // 槽位2: 亮紫 (#A855F7)
        AppColorRGBA(red: 1.000, green: 0.522, blue: 0.745), // 槽位3: 粉色 (#FF85BE)
        AppColorRGBA(red: 1.000, green: 0.584, blue: 0.000), // 槽位4: 亮橙 (#FF9500)
        AppColorRGBA(red: 0.133, green: 0.773, blue: 0.369), // 槽位5: 翠绿 (#22C55E)
        AppColorRGBA(red: 0.969, green: 0.973, blue: 0.980), // 槽位6: 纯白 (#F7F8FA，自适应黑白)
        AppColorRGBA(red: 1.000, green: 0.231, blue: 0.188), // 槽位7: 赤红 (#FF3B30)
        AppColorRGBA(red: 0.000, green: 0.847, blue: 0.839), // 槽位8: 青色 (#00D8D6)
        AppColorRGBA(red: 0.549, green: 0.878, blue: 0.102), // 槽位9: 青柠 (#8CE01A)
        AppColorRGBA(red: 0.231, green: 0.510, blue: 0.965), // 槽位10: 正蓝 (#3B82F6)
        AppColorRGBA(red: 0.878, green: 0.157, blue: 0.659), // 槽位11: 玫红 (#E028A8)
        AppColorRGBA(red: 0.851, green: 0.584, blue: 0.349), // 槽位12: 暖棕 (#D99559)
        AppColorRGBA(red: 0.58, green: 0.88, blue: 1.00),    // 槽位13: 旧冰蓝（兼容旧存档原值）
        AppColorRGBA(red: 0.86, green: 0.72, blue: 1.00),    // 槽位14: 旧淡紫（兼容旧存档原值）
        AppColorRGBA(red: 0.612, green: 0.639, blue: 0.686)  // 槽位15: 中灰 (#9CA3AF)
    ]

    private static let lightSlotRGBA: [AppColorRGBA] = [
        AppColorRGBA(red: 0.918, green: 0.722, blue: 0.000), // 槽位0: 明黄 (#EAB800，低对比触发描边护套/可读文字)
        AppColorRGBA(red: 0.039, green: 0.576, blue: 0.902), // 槽位1: 天蓝 (#0A93E6, CR 3.18)
        AppColorRGBA(red: 0.545, green: 0.239, blue: 1.000), // 槽位2: 亮紫 (#8B3DFF, CR 4.78)
        AppColorRGBA(red: 0.949, green: 0.275, blue: 0.549), // 槽位3: 粉色 (#F2468C, CR 3.34)
        AppColorRGBA(red: 0.925, green: 0.392, blue: 0.000), // 槽位4: 亮橙 (#EC6400, CR 3.15)
        AppColorRGBA(red: 0.071, green: 0.639, blue: 0.267), // 槽位5: 翠绿 (#12A344, CR 3.17)
        AppColorRGBA(red: 0.094, green: 0.102, blue: 0.125), // 槽位6: 墨黑 (#181A20, CR 16.68，自适应黑白)
        AppColorRGBA(red: 0.898, green: 0.145, blue: 0.129), // 槽位7: 赤红 (#E52521, CR 4.36)
        AppColorRGBA(red: 0.000, green: 0.596, blue: 0.651), // 槽位8: 青色 (#0098A6, CR 3.33)
        AppColorRGBA(red: 0.357, green: 0.631, blue: 0.000), // 槽位9: 青柠 (#5BA100, CR 3.08)
        AppColorRGBA(red: 0.145, green: 0.388, blue: 0.922), // 槽位10: 正蓝 (#2563EB, CR 4.96)
        AppColorRGBA(red: 0.675, green: 0.063, blue: 0.478), // 槽位11: 玫红 (#AC107A, CR 6.48)
        AppColorRGBA(red: 0.604, green: 0.357, blue: 0.145), // 槽位12: 暖棕 (#9A5B25, CR 5.17)
        AppColorRGBA(red: 0.06, green: 0.36, blue: 0.58),    // 槽位13: 旧冰蓝（兼容旧存档原值, CR 6.78）
        AppColorRGBA(red: 0.50, green: 0.26, blue: 0.68),    // 槽位14: 旧淡紫（兼容旧存档原值, CR 6.10）
        AppColorRGBA(red: 0.439, green: 0.471, blue: 0.522)  // 槽位15: 中灰 (#707885, CR 4.27)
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

    /// 常规 Source-Over Alpha 合成结果（用于计算半透明外框护套在图表背景上的实际对比度）。
    public static func compositeOver(_ fg: AppColorRGBA, background bg: AppColorRGBA) -> AppColorRGBA {
        let a = fg.alpha
        return AppColorRGBA(
            red: fg.red * a + bg.red * (1.0 - a),
            green: fg.green * a + bg.green * (1.0 - a),
            blue: fg.blue * a + bg.blue * (1.0 - a),
            alpha: 1.0
        )
    }

    /// 若前景指标色相对当前背景低于 `minContrast`（如日间明黄 `#EAB800` 或极浅/极暗自定义色），返回对比度 >= 3:1 的底层描边护套色；已达标则返回 `nil`。
    public static func contrastCasingRGBA(
        for fg: AppColorRGBA,
        scheme: AppColorScheme,
        minContrast: Double = 3.0
    ) -> AppColorRGBA? {
        let bg = AppPalette.forScheme(scheme).background
        guard contrastRatio(fg, bg) < minContrast else { return nil }
        return scheme == .light
            ? AppColorRGBA(red: 0.18, green: 0.16, blue: 0.12, alpha: 0.65)
            : AppColorRGBA(red: 0.94, green: 0.95, blue: 0.98, alpha: 0.65)
    }

    /// 当虚线需要底层描边护套（`casingWidth` 更大且使用 `.round` 线帽）时，扩宽奇数位的间隔长度，
    /// 避免加粗护套在两端各延伸 `0.5 * casingWidth` 后把短间隙（如点线 `[1.5, 3.0]`）完全封死成实线。
    /// 若传入奇数个元素的 dash 模式，会按 CoreGraphics 规则先展开为双倍长度再调整所有间隔位。
    public static func casedDashPattern(
        _ dash: [CGFloat],
        casingWidth: CGFloat,
        minimumVisualGap: CGFloat = 2.0
    ) -> [CGFloat] {
        guard !dash.isEmpty else { return dash }
        let normalized = dash.count.isMultiple(of: 2) ? dash : (dash + dash)
        let requiredCenterGap = max(0, casingWidth) + max(0, minimumVisualGap)
        return normalized.enumerated().map { index, length in
            index.isMultiple(of: 2) ? length : max(length, requiredCenterGap)
        }
    }

    /// 保证图例 10pt 小字对当前背景满足 `minContrast`（保留原色相，必要时向高对比中性锚色微调混合）。
    /// 当背景带半透明（如展开图例浮层 `backdropOpacity = 0.88`）时，按最坏底部衬色合成后的背板核算对比度。
    public static func legibleTextRGBA(
        for fg: AppColorRGBA,
        scheme: AppColorScheme,
        minContrast: Double = 3.0,
        backdropOpacity: Double = 1.0
    ) -> AppColorRGBA {
        let nominalBg = AppPalette.forScheme(scheme).background
        let clampedOpacity = min(max(backdropOpacity, 0.0), 1.0)
        let bg: AppColorRGBA
        if clampedOpacity < 1.0 {
            let worstUnderlay = scheme == .light
                ? AppColorRGBA(red: 0, green: 0, blue: 0)
                : AppColorRGBA(red: 1, green: 1, blue: 1)
            bg = compositeOver(
                AppColorRGBA(
                    red: nominalBg.red,
                    green: nominalBg.green,
                    blue: nominalBg.blue,
                    alpha: clampedOpacity
                ),
                background: worstUnderlay
            )
        } else {
            bg = nominalBg
        }
        if contrastRatio(fg, bg) >= minContrast { return fg }
        let anchor = scheme == .light
            ? AppColorRGBA(red: 0.12, green: 0.12, blue: 0.14)
            : AppColorRGBA(red: 0.96, green: 0.97, blue: 0.99)
        var low = 0.0
        var high = 1.0
        for _ in 0..<20 {
            let mid = (low + high) * 0.5
            let candidate = AppColorRGBA(
                red: fg.red + (anchor.red - fg.red) * mid,
                green: fg.green + (anchor.green - fg.green) * mid,
                blue: fg.blue + (anchor.blue - fg.blue) * mid,
                alpha: fg.alpha
            )
            if contrastRatio(candidate, bg) >= minContrast {
                high = mid
            } else {
                low = mid
            }
        }
        return AppColorRGBA(
            red: fg.red + (anchor.red - fg.red) * high,
            green: fg.green + (anchor.green - fg.green) * high,
            blue: fg.blue + (anchor.blue - fg.blue) * high,
            alpha: fg.alpha
        )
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
