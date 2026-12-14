// Kline Trainer Swift Contracts — K 线多形态枚举与元数据
// Neutral copy only; theme palette & skin colors remain decoupled in Theme.swift.

import Foundation

public enum CandleGlyphGroup: String, CaseIterable, Equatable, Hashable, Sendable {
    case classic
    case minimalGeometric

    public var title: String {
        switch self {
        case .classic: return "经典 K 线"
        case .minimalGeometric: return "极简几何形态"
        }
    }

    public var styles: [CandleGlyphStyle] {
        switch self {
        case .classic:
            return [
                .allSolid,
                .hollowUpSolidDown,
                .allHollow,
                .bodyOnlyNoWick,
                .ohlcBar,
                .heikinAshi
            ]
        case .minimalGeometric:
            return [
                .tightWaterfallBlocks,
                .roundedCapsule,
                .dumbbell,
                .ellipseBubble,
                .soft3DCylinder,
                .stepRibbonBlocks
            ]
        }
    }
}

public enum CandleGlyphStyle: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    // Classic (6)
    case allSolid
    case hollowUpSolidDown
    case allHollow
    case bodyOnlyNoWick
    case ohlcBar
    case heikinAshi

    // Minimal Geometric (6)
    case tightWaterfallBlocks
    case roundedCapsule
    case dumbbell
    case ellipseBubble
    case soft3DCylinder
    case stepRibbonBlocks

    /// 与现网 KLineView+Candles 默认全实心口径保持一致，确保老版本升级零视觉突变。
    public static let `default`: CandleGlyphStyle = .allSolid

    public static func decodeTolerant(from raw: String?) -> CandleGlyphStyle {
        guard let raw, let decoded = CandleGlyphStyle(rawValue: raw) else {
            return .default
        }
        return decoded
    }

    public var group: CandleGlyphGroup {
        switch self {
        case .allSolid, .hollowUpSolidDown, .allHollow, .bodyOnlyNoWick, .ohlcBar, .heikinAshi:
            return .classic
        case .tightWaterfallBlocks, .roundedCapsule, .dumbbell, .ellipseBubble, .soft3DCylinder, .stepRibbonBlocks:
            return .minimalGeometric
        }
    }

    public var displayName: String {
        Self.metadataTable[self]?.name ?? "全实心"
    }

    public var shortDescription: String {
        Self.metadataTable[self]?.description ?? ""
    }

    private struct Metadata: Sendable {
        let name: String
        let description: String
    }

    private static let metadataTable: [CandleGlyphStyle: Metadata] = [
        .allSolid: Metadata(
            name: "全实心",
            description: "涨跌实体均采用实心矩形搭配上下影线，与系统默认样式一致。"
        ),
        .hollowUpSolidDown: Metadata(
            name: "阳空阴实",
            description: "上涨空心描边、下跌实心填充，保留上下影线。"
        ),
        .allHollow: Metadata(
            name: "双空心",
            description: "涨跌实体均采用空心描边并保留完整影线。"
        ),
        .bodyOnlyNoWick: Metadata(
            name: "隐藏影线",
            description: "仅展示开收实体并维持标准柱间缝隙，弱化影线噪声。"
        ),
        .ohlcBar: Metadata(
            name: "OHLC 美国线",
            description: "竖线表达最高最低区间，左横线标记开盘、右横线标记收盘。"
        ),
        .heikinAshi: Metadata(
            name: "平均 K 线",
            description: "使用平均 K 线平滑趋势展示；撮合价、指标、十字光标与画线锚点仍用真实价格。"
        ),
        .tightWaterfallBlocks: Metadata(
            name: "紧贴瀑布块",
            description: "去除影线与柱间左右缝隙，相邻色块紧贴形成阶梯流线感。"
        ),
        .roundedCapsule: Metadata(
            name: "圆角胶囊",
            description: "半透明外胶囊保留高低极值区间，内层圆角胶囊标记开收实体。"
        ),
        .dumbbell: Metadata(
            name: "哑铃棒形",
            description: "细柱连接高低与开收两端圆点，直观呈现区间变化。"
        ),
        .ellipseBubble: Metadata(
            name: "椭圆气泡柱",
            description: "纵向椭圆呈现实体区间，并按可见区成交量强弱微调横向宽度。"
        ),
        .soft3DCylinder: Metadata(
            name: "柔光圆柱",
            description: "带横向柔光渐变的圆角柱体，视觉层次更轻盈。"
        ),
        .stepRibbonBlocks: Metadata(
            name: "阶梯流线块",
            description: "以收盘价阶梯折线为主视觉，搭配柔和半透明开收色块。"
        )
    ]
}
