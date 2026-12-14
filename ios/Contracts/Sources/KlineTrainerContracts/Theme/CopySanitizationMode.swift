// Kline Trainer Swift Contracts — 界面术语风格（两档文案脱敏开关）
// WP-A3：仅切换配色（标准术语） vs 统计报表术语（仅在非正常红绿盘皮肤下生效）

import Foundation

/// 全局界面术语风格。
/// - `colorsOnly`: 默认值，保留「买入 / 卖出 / 持有 / 观察 / 总资金 / 持仓 / 收益率」等标准金融文案。
/// - `neutralTerms`: 在非正常红绿盘皮肤（`skin != .normal`）下切换为中性统计报表术语；正常盘下自动保持标准术语零改动。
public enum CopySanitizationMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case colorsOnly
    case neutralTerms

    public static let `default`: CopySanitizationMode = .colorsOnly

    public static let sectionTitle = "界面术语风格"
    public static let normalSkinInactiveHint = "切换至商务/极客/墨水屏主题时生效"

    /// 宽容解码：兼容 JSON 字符串（含双引号与前后空白），任何未知/缺失/损坏输入回退 `.colorsOnly`。
    public static func decodeTolerant(from raw: String?) -> CopySanitizationMode {
        guard let raw else { return .default }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .default }
        if let direct = CopySanitizationMode(rawValue: trimmed) {
            return direct
        }
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""),
           let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(CopySanitizationMode.self, from: data) {
            return decoded
        }
        return .default
    }

    public var displayName: String {
        switch self {
        case .colorsOnly:   return "仅切换配色（标准术语）"
        case .neutralTerms: return "统计报表术语"
        }
    }

    public var shortName: String {
        switch self {
        case .colorsOnly:   return "标准术语"
        case .neutralTerms: return "统计术语"
        }
    }

    public var shortDescription: String {
        switch self {
        case .colorsOnly:
            return "保留买入、卖出、持仓与收益率等标准金融术语"
        case .neutralTerms:
            return "在商务、极客或墨水屏主题下自动切换为简洁统计报表术语"
        }
    }

    /// 仅当当前主题为非 `.normal` 且档位为 `.neutralTerms` 时启用术语转换。
    public func isNeutralTermsActive(for skin: AppChartSkin) -> Bool {
        self == .neutralTerms && skin != .normal
    }
}
