// Kline Trainer Swift Contracts — 副图柱状/连续形态枚举与元数据
// Neutral copy only; theme palette & skin colors remain decoupled in Theme.swift / IndicatorColorPalette.swift.

import Foundation

public enum SubChartBarStyle: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case classicBars
    case tightGaplessBars
    case gaplessStepArea
    case continuousMountain
    case symmetricZeroWave
    case compactHeatmapStrip
    case lollipopPins

    /// 默认沿用经典离散柱，确保老版本升级零视觉突变。
    public static let `default`: SubChartBarStyle = .classicBars

    public static func decodeTolerant(from raw: String?) -> SubChartBarStyle {
        guard let raw, let decoded = SubChartBarStyle(rawValue: raw) else {
            return .default
        }
        return decoded
    }

    public var displayName: String {
        Self.metadataTable[self]?.name ?? "经典离散柱"
    }

    public var shortDescription: String {
        Self.metadataTable[self]?.description ?? ""
    }

    private struct Metadata: Sendable {
        let name: String
        let description: String
    }

    private static let metadataTable: [SubChartBarStyle: Metadata] = [
        .classicBars: Metadata(
            name: "经典离散柱",
            description: "保持标准柱宽与间距的离散柱状图，与系统默认样式一致。"
        ),
        .tightGaplessBars: Metadata(
            name: "无空隙紧贴柱",
            description: "像素对齐消除相邻柱间缝隙，呈现连续色块分布。"
        ),
        .gaplessStepArea: Metadata(
            name: "无空隙阶梯面积",
            description: "以水平阶梯轮廓与柔和渐变面积替代离散柱体。"
        ),
        .continuousMountain: Metadata(
            name: "连续面积山峰",
            description: "连续折线顶部轮廓搭配纵向柔光填充，双向指标围绕零轴正负展开。"
        ),
        .symmetricZeroWave: Metadata(
            name: "零轴对称波带",
            description: "围绕中轴线或零轴对称展开的连续波形带与外轮廓。"
        ),
        .compactHeatmapStrip: Metadata(
            name: "热力状态带",
            description: "等高紧贴的水平热力色带，以明度与透明度映射量能或柱值强弱。"
        ),
        .lollipopPins: Metadata(
            name: "细针点图",
            description: "以细针连接基线与顶端实心圆点，弱化柱体面积压迫。"
        )
    ]
}
