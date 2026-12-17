import Foundation

/// 仓位快捷档类型。
public enum TradePositionPresetKind: String, Codable, Equatable, Hashable, Sendable {
    case ratio
    case amount
    case shares
}

/// 单个仓位快捷档（比例 / 固定金额 / 固定股数）。
public enum TradePositionPreset: Equatable, Hashable, Sendable, Codable {
    case ratio(Double)
    case amount(Double)
    case shares(Int)

    public static let minRatio: Double = 0.01
    public static let maxRatio: Double = 1.0
    public static let minAmount: Double = 100
    public static let maxAmount: Double = 100_000_000
    public static let minShares: Int = 100
    public static let maxShares: Int = 10_000_000
    public static let shareLotSize: Int = 100

    private enum CodingKeys: String, CodingKey {
        case kind
        case value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(TradePositionPresetKind.self, forKey: .kind)
        switch kind {
        case .ratio:
            self = .ratio(try container.decode(Double.self, forKey: .value))
        case .amount:
            self = .amount(try container.decode(Double.self, forKey: .value))
        case .shares:
            self = .shares(try container.decode(Int.self, forKey: .value))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ratio(let value):
            try container.encode(TradePositionPresetKind.ratio, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .amount(let value):
            try container.encode(TradePositionPresetKind.amount, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .shares(let value):
            try container.encode(TradePositionPresetKind.shares, forKey: .kind)
            try container.encode(value, forKey: .value)
        }
    }

    /// 校验快捷档是否满足业务粒度与边界约束。
    public var isValid: Bool {
        switch self {
        case .ratio(let value):
            return value.isFinite && value >= Self.minRatio && value <= Self.maxRatio
        case .amount(let value):
            return value.isFinite
                && value >= Self.minAmount
                && value <= Self.maxAmount
                && value.rounded() == value
        case .shares(let value):
            return value >= Self.minShares
                && value <= Self.maxShares
                && value % Self.shareLotSize == 0
        }
    }

    private static func decimalHalfUpInt(_ value: Double, scaleBy factor: Decimal = 1) -> Int? {
        guard value.isFinite,
              let decimal = Decimal(string: String(value)),
              !decimal.isNaN else {
            return nil
        }
        var scaled = decimal * factor
        guard !scaled.isNaN else { return nil }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard !rounded.isNaN else { return nil }
        return Int(rounded.description)
    }

    internal var canonicalRatioPercent: Int? {
        guard case .ratio(let value) = self,
              value.isFinite,
              value >= Self.minRatio,
              value <= Self.maxRatio,
              let percent = Self.decimalHalfUpInt(value, scaleBy: 100),
              (1...100).contains(percent) else {
            return nil
        }
        return percent
    }

    internal var canonicalAmountYuan: Int? {
        guard case .amount(let value) = self,
              value.isFinite,
              value >= Self.minAmount,
              value <= Self.maxAmount,
              let yuan = Self.decimalHalfUpInt(value),
              (Int(Self.minAmount)...Int(Self.maxAmount)).contains(yuan) else {
            return nil
        }
        return yuan
    }

    /// 规范化单个快捷档：比例按十进制半入取整到 1%...100%，金额取整到整数元，股数校验 100 整手；越界或非有限返回 nil。
    internal func normalizedForConfig() -> TradePositionPreset? {
        switch self {
        case .ratio:
            guard let percent = canonicalRatioPercent else { return nil }
            return .ratio(Double(percent) / 100.0)
        case .amount:
            guard let yuan = canonicalAmountYuan else { return nil }
            return .amount(Double(yuan))
        case .shares(let value):
            guard value >= Self.minShares,
                  value <= Self.maxShares,
                  value % Self.shareLotSize == 0 else {
                return nil
            }
            return .shares(value)
        }
    }
}

/// 仓位快捷档配置（1...5 档，保序去重与容错编解码）。
public struct TradePositionPresetsConfig: Equatable, Hashable, Sendable, Codable {
    public static let minCount = 1
    public static let maxCount = 5
    public static let `default` = TradePositionPresetsConfig(presets: [
        .ratio(0.2), .ratio(0.4), .ratio(0.6), .ratio(0.8), .ratio(1.0)
    ])

    public var presets: [TradePositionPreset]

    public init(presets: [TradePositionPreset]) {
        self.presets = presets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let items = try container.decode([LossyDecodablePreset].self)
        self = TradePositionPresetsConfig(presets: items.compactMap(\.preset)).normalized()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(normalized().presets)
    }

    /// 是否严格等于默认 5 档配置。
    public var isDefault: Bool {
        self == Self.default
    }

    /// 归一化：逐项规范化、丢弃非法项、保序去重、截断至 maxCount；全非法或空数组回退 `.default`。
    public func normalized() -> Self {
        var seen = Set<TradePositionPreset>()
        var result: [TradePositionPreset] = []
        result.reserveCapacity(Self.maxCount)

        for preset in presets {
            guard let canonical = preset.normalizedForConfig() else { continue }
            guard seen.insert(canonical).inserted else { continue }
            result.append(canonical)
            if result.count == Self.maxCount { break }
        }

        return result.isEmpty ? .default : TradePositionPresetsConfig(presets: result)
    }

    /// 编码为紧凑稳定 JSON 字符串（数组形态）。
    public func encodeJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(normalized().presets) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// 容错解码：坏 JSON/nil/全非法项回退 `.default`；混合数组丢弃坏项后执行 `normalized()`。
    public static func decodeTolerant(from raw: String?) -> Self {
        guard let raw, let data = raw.data(using: .utf8) else {
            return .default
        }
        guard let items = try? JSONDecoder().decode([LossyDecodablePreset].self, from: data) else {
            return .default
        }
        return TradePositionPresetsConfig(presets: items.compactMap(\.preset)).normalized()
    }
}

private struct LossyDecodablePreset: Decodable {
    let preset: TradePositionPreset?

    init(from decoder: Decoder) {
        self.preset = try? TradePositionPreset(from: decoder)
    }
}
