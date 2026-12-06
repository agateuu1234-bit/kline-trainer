import CoreGraphics
import Foundation

/// 指标线宽档位（点坐标，7 档：0.75pt ~ 4.0pt，避免除以 displayScale 造成高分屏失真）。
public enum IndicatorLineWidth: Int, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case extraThin = 0
    case thin = 1
    case standard = 2
    case medium = 3
    case bold = 4
    case thick = 5
    case heavy = 6

    public static let minRaw = 0
    public static let maxRaw = 6

    public var lineWidthPt: CGFloat {
        switch self {
        case .extraThin: return 0.75
        case .thin: return 1.0
        case .standard: return 1.5
        case .medium: return 2.0
        case .bold: return 2.5
        case .thick: return 3.0
        case .heavy: return 4.0
        }
    }

    public var displayTitle: String {
        switch self {
        case .extraThin: return "0号极细"
        case .thin: return "1号细"
        case .standard: return "2号标准"
        case .medium: return "3号较粗"
        case .bold: return "4号粗"
        case .thick: return "5号特粗"
        case .heavy: return "6号极粗"
        }
    }
}

/// 离散点指标（如 SAR）点径档位。
public enum IndicatorPointSizeTier: Int, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case small = 1
    case standard = 2
    case medium = 3
    case large = 4

    public static let minRaw = 1
    public static let maxRaw = 4

    public var radiusPt: CGFloat {
        switch self {
        case .small: return 1.5
        case .standard: return 2.0
        case .medium: return 2.5
        case .large: return 3.0
        }
    }

    public var displayTitle: String {
        switch self {
        case .small: return "1号细点"
        case .standard: return "2号标准点"
        case .medium: return "3号较粗点"
        case .large: return "4号大点"
        }
    }
}

/// 指标线型样式：6 种高区分度线型（保留既有 dashed=[4,4] 与 dotted=[1.5,3] 视觉兼容）。
public enum IndicatorLineDashStyle: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case solid
    case dashed
    case longDashed
    case dotted
    case dashDot
    case dashDotDot

    /// 返回按 `displayScale` 像素对齐且结合线宽补偿 `.round` 线帽扩展的虚线模板；实线返回 `nil`。
    public func dashPattern(displayScale: CGFloat, lineWidthPt: CGFloat = 1.5) -> [CGFloat]? {
        let scale = displayScale > 0 ? displayScale : 1.0
        let width = (lineWidthPt.isFinite && lineWidthPt > 0) ? lineWidthPt : 1.5
        func align(_ pt: CGFloat) -> CGFloat {
            max(1.0 / scale, (pt * scale).rounded() / scale)
        }
        func alignCeil(_ pt: CGFloat) -> CGFloat {
            max(1.0 / scale, (pt * scale).rounded(.up) / scale)
        }
        let base: [CGFloat]
        switch self {
        case .solid:
            return nil
        case .dashed:
            base = [4.0, 4.0]
        case .longDashed:
            base = [8.0, 4.0]
        case .dotted:
            base = [1.5, 3.0]
        case .dashDot:
            base = [7.0, 3.0, 1.5, 3.0]
        case .dashDotDot:
            base = [7.0, 2.5, 1.5, 2.5, 1.5, 3.0]
        }
        // 渲染器与示例线统一使用 .round 线帽，每段两端各外延 lineWidth/2；线宽 > 1.5pt 时向上对齐像素补偿间隙避免粗线粘连。
        let minVisibleGap: CGFloat = width > 1.5 ? width + 2.0 : 0
        return base.enumerated().map { idx, length in
            if idx.isMultiple(of: 2) {
                return align(length)
            }
            if minVisibleGap > 0 {
                return alignCeil(max(length, minVisibleGap))
            }
            return align(length)
        }
    }

    public var displayTitle: String {
        switch self {
        case .solid: return "实线"
        case .dashed: return "虚线"
        case .longDashed: return "长虚线"
        case .dotted: return "点线"
        case .dashDot: return "点划线"
        case .dashDotDot: return "双点划线"
        }
    }

    public var shortTitle: String {
        switch self {
        case .solid: return "实"
        case .dashed: return "虚"
        case .longDashed: return "长虚"
        case .dotted: return "点"
        case .dashDot: return "点划"
        case .dashDotDot: return "双点"
        }
    }
}

/// 单条连续指标曲线的视觉样式（颜色槽位 / 可选自定义 Hex + 线宽 + 线型）。
public struct IndicatorLineStyle: Equatable, Hashable, Codable, Sendable {
    public var colorIndex: Int
    public var customColorHex: String?
    public var lineWidth: IndicatorLineWidth
    public var dashStyle: IndicatorLineDashStyle

    public init(
        colorIndex: Int,
        customColorHex: String? = nil,
        lineWidth: IndicatorLineWidth = .standard,
        dashStyle: IndicatorLineDashStyle = .solid
    ) {
        self.colorIndex = colorIndex
        self.customColorHex = IndicatorColorPalette.normalizeHex(customColorHex)
        self.lineWidth = lineWidth
        self.dashStyle = dashStyle
    }

    public static func `default`(
        colorIndex: Int,
        customColorHex: String? = nil,
        lineWidth: IndicatorLineWidth = .standard,
        dashStyle: IndicatorLineDashStyle = .solid
    ) -> IndicatorLineStyle {
        IndicatorLineStyle(
            colorIndex: IndicatorColorPalette.normalizedIndex(colorIndex),
            customColorHex: customColorHex,
            lineWidth: lineWidth,
            dashStyle: dashStyle
        )
    }

    public func normalized() -> IndicatorLineStyle {
        IndicatorLineStyle(
            colorIndex: IndicatorColorPalette.normalizedIndex(colorIndex),
            customColorHex: IndicatorColorPalette.normalizeHex(customColorHex),
            lineWidth: lineWidth,
            dashStyle: dashStyle
        )
    }

    public var resolvedColorRole: IndicatorColorRole {
        if let rgba = IndicatorColorPalette.parseHex(customColorHex) {
            return .custom(rgba)
        }
        return .slot(colorIndex)
    }
}

/// 离散转向点指标（SAR）的多/空色彩与点径样式。
public struct IndicatorPointStyle: Equatable, Hashable, Codable, Sendable {
    public var bullishColorIndex: Int
    public var bearishColorIndex: Int
    public var bullishCustomColorHex: String?
    public var bearishCustomColorHex: String?
    public var sizeTier: IndicatorPointSizeTier

    public static let `default` = IndicatorPointStyle(
        bullishColorIndex: 7,
        bearishColorIndex: 5,
        sizeTier: .standard
    )

    public init(
        bullishColorIndex: Int = 7,
        bearishColorIndex: Int = 5,
        bullishCustomColorHex: String? = nil,
        bearishCustomColorHex: String? = nil,
        sizeTier: IndicatorPointSizeTier = .standard
    ) {
        self.bullishColorIndex = bullishColorIndex
        self.bearishColorIndex = bearishColorIndex
        self.bullishCustomColorHex = IndicatorColorPalette.normalizeHex(bullishCustomColorHex)
        self.bearishCustomColorHex = IndicatorColorPalette.normalizeHex(bearishCustomColorHex)
        self.sizeTier = sizeTier
    }

    public func normalized() -> IndicatorPointStyle {
        IndicatorPointStyle(
            bullishColorIndex: IndicatorColorPalette.normalizedIndex(bullishColorIndex),
            bearishColorIndex: IndicatorColorPalette.normalizedIndex(bearishColorIndex),
            bullishCustomColorHex: IndicatorColorPalette.normalizeHex(bullishCustomColorHex),
            bearishCustomColorHex: IndicatorColorPalette.normalizeHex(bearishCustomColorHex),
            sizeTier: sizeTier
        )
    }

    public func resolvedColorRole(isBullish: Bool) -> IndicatorColorRole {
        let hex = isBullish ? bullishCustomColorHex : bearishCustomColorHex
        if let rgba = IndicatorColorPalette.parseHex(hex) {
            return .custom(rgba)
        }
        return .slot(isBullish ? bullishColorIndex : bearishColorIndex)
    }
}
