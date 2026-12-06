import CoreGraphics
import Foundation

/// 指标线宽档位（点坐标，避免除以 displayScale 造成高分屏失真）。
public enum IndicatorLineWidth: Int, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case thin = 1
    case standard = 2
    case medium = 3
    case bold = 4

    public static let minRaw = 1
    public static let maxRaw = 4

    public var lineWidthPt: CGFloat {
        switch self {
        case .thin: return 1.0
        case .standard: return 1.5
        case .medium: return 2.0
        case .bold: return 2.5
        }
    }

    public var displayTitle: String {
        switch self {
        case .thin: return "1号细"
        case .standard: return "2号标准"
        case .medium: return "3号较粗"
        case .bold: return "4号粗"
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

/// 指标线型样式：实线、虚线、点线。
public enum IndicatorLineDashStyle: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case solid
    case dashed
    case dotted

    /// 返回按 `displayScale` 像素对齐的虚线模板；实线返回 `nil`。
    public func dashPattern(displayScale: CGFloat) -> [CGFloat]? {
        let scale = displayScale > 0 ? displayScale : 1.0
        func align(_ pt: CGFloat) -> CGFloat {
            max(1.0 / scale, (pt * scale).rounded() / scale)
        }
        switch self {
        case .solid:
            return nil
        case .dashed:
            return [align(4.0), align(4.0)]
        case .dotted:
            return [align(1.5), align(3.0)]
        }
    }

    public var displayTitle: String {
        switch self {
        case .solid: return "实线"
        case .dashed: return "虚线"
        case .dotted: return "点线"
        }
    }
}

/// 单条连续指标曲线的视觉样式（颜色槽位 + 线宽 + 线型）。
public struct IndicatorLineStyle: Equatable, Hashable, Codable, Sendable {
    public var colorIndex: Int
    public var lineWidth: IndicatorLineWidth
    public var dashStyle: IndicatorLineDashStyle

    public init(
        colorIndex: Int,
        lineWidth: IndicatorLineWidth = .standard,
        dashStyle: IndicatorLineDashStyle = .solid
    ) {
        self.colorIndex = colorIndex
        self.lineWidth = lineWidth
        self.dashStyle = dashStyle
    }

    public static func `default`(
        colorIndex: Int,
        lineWidth: IndicatorLineWidth = .standard,
        dashStyle: IndicatorLineDashStyle = .solid
    ) -> IndicatorLineStyle {
        IndicatorLineStyle(
            colorIndex: IndicatorColorPalette.normalizedIndex(colorIndex),
            lineWidth: lineWidth,
            dashStyle: dashStyle
        )
    }

    public func normalized() -> IndicatorLineStyle {
        IndicatorLineStyle(
            colorIndex: IndicatorColorPalette.normalizedIndex(colorIndex),
            lineWidth: lineWidth,
            dashStyle: dashStyle
        )
    }
}

/// 离散转向点指标（SAR）的多/空色彩与点径样式。
public struct IndicatorPointStyle: Equatable, Hashable, Codable, Sendable {
    public var bullishColorIndex: Int
    public var bearishColorIndex: Int
    public var sizeTier: IndicatorPointSizeTier

    public static let `default` = IndicatorPointStyle(
        bullishColorIndex: 7,
        bearishColorIndex: 5,
        sizeTier: .standard
    )

    public init(
        bullishColorIndex: Int = 7,
        bearishColorIndex: Int = 5,
        sizeTier: IndicatorPointSizeTier = .standard
    ) {
        self.bullishColorIndex = bullishColorIndex
        self.bearishColorIndex = bearishColorIndex
        self.sizeTier = sizeTier
    }

    public func normalized() -> IndicatorPointStyle {
        IndicatorPointStyle(
            bullishColorIndex: IndicatorColorPalette.normalizedIndex(bullishColorIndex),
            bearishColorIndex: IndicatorColorPalette.normalizedIndex(bearishColorIndex),
            sizeTier: sizeTier
        )
    }
}
