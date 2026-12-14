// Kline Trainer Swift Contracts — 图表主题皮肤（4 套预设）
// WP-A2：正常红绿盘 / 商务报表风 / 极客监控风 / 墨水屏笔记风

import Foundation

/// 全局图表主题皮肤。
/// - `normal`: 传统红涨绿跌、完整跟随系统/手动浅深色设置
/// - `biReport`: 浅白商务画布，深海蓝与冷灰低对比报表配色
/// - `grafana`: 深石墨暗色画布，青蓝与靛紫时序监控配色
/// - `inkPaper`: 暖纸灰阶画布，空心与实心虚线高对比区分涨跌
public enum AppChartSkin: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case normal
    case biReport
    case grafana
    case inkPaper

    public static let `default`: AppChartSkin = .normal

    /// 宽容解码：兼容 JSON 字符串（含双引号与前后空白），任何未知/缺失/损坏输入回退 `.normal`。
    public static func decodeTolerant(from raw: String?) -> AppChartSkin {
        guard let raw else { return .default }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .default }
        if let direct = AppChartSkin(rawValue: trimmed) {
            return direct
        }
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""),
           let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(AppChartSkin.self, from: data) {
            return decoded
        }
        return .default
    }

    public var displayName: String {
        switch self {
        case .normal:   return "正常红绿盘"
        case .biReport: return "商务报表风"
        case .grafana:  return "极客监控风"
        case .inkPaper: return "墨水屏笔记风"
        }
    }

    public var shortName: String {
        switch self {
        case .normal:   return "正常"
        case .biReport: return "商务报表"
        case .grafana:  return "极客监控"
        case .inkPaper: return "墨水屏"
        }
    }

    public var shortDescription: String {
        switch self {
        case .normal:
            return "传统明暗外观，红涨绿跌经典配色"
        case .biReport:
            return "浅白商务画布，深海蓝与冷灰低对比报表配色"
        case .grafana:
            return "深石墨暗色画布，青蓝与靛紫时序监控配色"
        case .inkPaper:
            return "暖纸灰阶画布，空心与实心虚线高对比区分涨跌"
        }
    }

    /// 皮肤固定明暗基底：`nil` 表示完全跟随全局 `DisplayMode`（仅 `.normal`）。
    public var fixedColorScheme: AppColorScheme? {
        switch self {
        case .normal:   return nil
        case .biReport: return .light
        case .grafana:  return .dark
        case .inkPaper: return .light
        }
    }

    /// 结合全局 `DisplayMode` 计算当前皮肤最终生效的明暗方案。
    public func effectiveColorScheme(for displayModeScheme: AppColorScheme) -> AppColorScheme {
        fixedColorScheme ?? displayModeScheme
    }

    /// 是否使用纯灰阶与空心/实心/虚线结构区分涨跌（仅 `.inkPaper`）。
    public var usesMonochromeDistinction: Bool {
        self == .inkPaper
    }

    /// 是否需要在图表画布底层显式绘制不透明皮肤背景色（`.normal` 保持透明以保留系统 OLED 纯黑）。
    public var usesOpaqueCanvasBackground: Bool {
        self != .normal
    }
}
