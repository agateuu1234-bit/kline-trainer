// DrawingColorResolver.swift
// 划线颜色 token → RGBA 的纯解析（host 可测，非 View / 非 @MainActor）。
// 与图表 AppColorTokens（蜡烛/MA/MACD 13-token）无关：那是另一套语义。
// 7 彩色主题无关；black/white 自适应纯 ink（日纯黑/夜纯白，母 spec §4.2 / D36，切片3 §4.3）。
// WP-A2：支持在非 `.normal` 皮肤下渲染期平滑映射红/绿画线色与墨水屏灰阶，绝不修改持久化的原始 colorToken。

public enum DrawingColorResolver {
    public static func resolve(_ token: DrawingColorToken, scheme: AppColorScheme) -> AppColorRGBA {
        resolve(token, scheme: scheme, skin: .normal)
    }

    public static func resolve(
        _ token: DrawingColorToken,
        scheme: AppColorScheme,
        skin: AppChartSkin
    ) -> AppColorRGBA {
        switch skin {
        case .normal:   return resolveNormal(token, scheme: scheme)
        case .biReport: return resolveBIReport(token)
        case .grafana:  return resolveGrafana(token)
        case .inkPaper: return resolveInkPaper(token)
        }
    }

    private static func resolveNormal(_ token: DrawingColorToken, scheme: AppColorScheme) -> AppColorRGBA {
        switch token {
        case .red:    return AppColorRGBA(red: 0.85, green: 0.20, blue: 0.20)
        case .orange: return AppColorRGBA(red: 0.82, green: 0.40, blue: 0.00)
        case .yellow: return AppColorRGBA(red: 0.90, green: 0.70, blue: 0.00)
        case .green:  return AppColorRGBA(red: 0.20, green: 0.65, blue: 0.30)
        case .cyan:   return AppColorRGBA(red: 0.00, green: 0.65, blue: 0.70)
        case .blue:   return AppColorRGBA(red: 0.20, green: 0.45, blue: 0.90)
        case .purple: return AppColorRGBA(red: 0.55, green: 0.30, blue: 0.80)
        case .black, .white:
            return scheme == .dark ? AppColorRGBA(red: 1, green: 1, blue: 1)
                                   : AppColorRGBA(red: 0, green: 0, blue: 0)
        }
    }

    private static func resolveBIReport(_ token: DrawingColorToken) -> AppColorRGBA {
        switch token {
        case .red:           return AppColorRGBA(hex32: 0x1D4ED8)
        case .orange:        return AppColorRGBA(hex32: 0x9A7214)
        case .yellow:        return AppColorRGBA(hex32: 0x92600A)
        case .green:         return AppColorRGBA(hex32: 0x475569)
        case .cyan:          return AppColorRGBA(hex32: 0x0284C7)
        case .blue:          return AppColorRGBA(hex32: 0x2563EB)
        case .purple:        return AppColorRGBA(hex32: 0x6D28D9)
        case .black, .white: return AppColorRGBA(hex32: 0x0F172A)
        }
    }

    private static func resolveGrafana(_ token: DrawingColorToken) -> AppColorRGBA {
        switch token {
        case .red:           return AppColorRGBA(hex32: 0x38BDF8)
        case .orange:        return AppColorRGBA(hex32: 0xCCA133)
        case .yellow:        return AppColorRGBA(hex32: 0xE3B341)
        case .green:         return AppColorRGBA(hex32: 0xA78BFA)
        case .cyan:          return AppColorRGBA(hex32: 0x56D4DD)
        case .blue:          return AppColorRGBA(hex32: 0x58A6FF)
        case .purple:        return AppColorRGBA(hex32: 0xC084FC)
        case .black, .white: return AppColorRGBA(hex32: 0xE6EDF3)
        }
    }

    private static func resolveInkPaper(_ token: DrawingColorToken) -> AppColorRGBA {
        switch token {
        case .red:           return AppColorRGBA(hex32: 0x1C1917)
        case .orange:        return AppColorRGBA(hex32: 0x44403C)
        case .yellow:        return AppColorRGBA(hex32: 0x57534E)
        case .green:         return AppColorRGBA(hex32: 0x66615B)
        case .cyan:          return AppColorRGBA(hex32: 0x4E4A45)
        case .blue:          return AppColorRGBA(hex32: 0x292524)
        case .purple:        return AppColorRGBA(hex32: 0x383430)
        case .black, .white: return AppColorRGBA(hex32: 0x1C1917)
        }
    }
}
