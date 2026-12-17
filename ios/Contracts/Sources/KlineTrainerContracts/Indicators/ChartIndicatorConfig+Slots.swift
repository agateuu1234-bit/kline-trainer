import Foundation

/// B2.6 §1.4 / §1.5: 单个副图槽位配置（支持多选排序；为空时表示该槽位关闭）。
public struct SubChartSlotConfig: Equatable, Hashable, Codable, Sendable {
    public var items: [SubChartIndicatorType] {
        didSet {
            let normalized = Self.normalizeItems(items)
            if items != normalized {
                items = normalized
            }
        }
    }

    public var activeType: SubChartIndicatorType { items.first ?? .none }
    public var isEnabled: Bool { !items.isEmpty }

    public init(items: [SubChartIndicatorType] = []) {
        self.items = Self.normalizeItems(items)
    }

    public static func normalizeItems(_ raw: [SubChartIndicatorType]) -> [SubChartIndicatorType] {
        var seen: Set<SubChartIndicatorType> = []
        var result: [SubChartIndicatorType] = []
        for item in raw where item != .none && seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    public func normalized() -> SubChartSlotConfig {
        SubChartSlotConfig(items: items)
    }
}

public extension ChartIndicatorConfig {
    static let maxSubChartSlots = 4

    static let defaultSubChartSlots: [SubChartSlotConfig] = [
        SubChartSlotConfig(items: [.vol]),
        SubChartSlotConfig(items: [.macd]),
        SubChartSlotConfig(),
        SubChartSlotConfig()
    ]

    struct SubChartSlotEntry: Equatable, Hashable, Sendable {
        public let slotIndex: Int
        public let type: SubChartIndicatorType

        public init(slotIndex: Int, type: SubChartIndicatorType) {
            self.slotIndex = slotIndex
            self.type = type
        }
    }

    static func legacySubChartSlots(
        subChart1: SubChartIndicatorType,
        subChart2: SubChartIndicatorType
    ) -> [SubChartSlotConfig] {
        [
            SubChartSlotConfig(items: subChart1 == .none ? [] : [subChart1]),
            SubChartSlotConfig(items: subChart2 == .none ? [] : [subChart2]),
            SubChartSlotConfig(),
            SubChartSlotConfig()
        ]
    }

    static func normalizeSubChartSlots(_ raw: [SubChartSlotConfig]) -> [SubChartSlotConfig] {
        (0..<maxSubChartSlots).map { idx in
            idx < raw.count ? raw[idx].normalized() : SubChartSlotConfig()
        }
    }

    var activeSubChartEntries: [SubChartSlotEntry] {
        Self.normalizeSubChartSlots(subChartSlots).enumerated().compactMap { idx, slot in
            guard slot.isEnabled else { return nil }
            return SubChartSlotEntry(slotIndex: idx, type: slot.activeType)
        }
    }

    mutating func setSubChartSlot(_ slotIndex: Int, items: [SubChartIndicatorType]) {
        guard (0..<Self.maxSubChartSlots).contains(slotIndex) else { return }
        var copy = Self.normalizeSubChartSlots(subChartSlots)
        copy[slotIndex] = SubChartSlotConfig(items: items)
        subChartSlots = copy
    }

    mutating func toggleSubChartItem(_ type: SubChartIndicatorType, inSlot slotIndex: Int) {
        guard type != .none, (0..<Self.maxSubChartSlots).contains(slotIndex) else { return }
        var copy = Self.normalizeSubChartSlots(subChartSlots)
        var items = copy[slotIndex].items
        if let existingIdx = items.firstIndex(of: type) {
            items.remove(at: existingIdx)
        } else {
            items.append(type)
        }
        copy[slotIndex] = SubChartSlotConfig(items: items)
        subChartSlots = copy
    }

    mutating func moveSubChartItems(inSlot slotIndex: Int, from source: IndexSet, to destination: Int) {
        guard (0..<Self.maxSubChartSlots).contains(slotIndex) else { return }
        var copy = Self.normalizeSubChartSlots(subChartSlots)
        var items = copy[slotIndex].items
        items.move(fromOffsets: source, toOffset: destination)
        copy[slotIndex] = SubChartSlotConfig(items: items)
        subChartSlots = copy
    }

    mutating func setLegacySubChartSlot(_ slotIndex: Int, _ type: SubChartIndicatorType) {
        setSubChartSlot(slotIndex, items: type == .none ? [] : [type])
    }

    func layoutRatioSummary() -> String {
        switch subChartCount {
        case 0: return "0副图: 100%主图"
        case 1: return "1副图: 75%主图 + 25%副图"
        case 2: return "2副图: 60%主图 + 15%副图1 + 25%副图2"
        case 3: return "3副图: 46%主图 + 3×18%副图"
        default: return "4副图: 40%主图 + 4×15%副图"
        }
    }

    func settingsRowSummary() -> String {
        let active = activeSubCharts
        let subText = active.isEmpty ? "0副图" : active.map(\.shortTitle).joined(separator: "+")
        if main.nakedMode {
            return "纯裸K · \(subText)"
        }
        var parts: [String] = []
        let maPeriods = main.effectiveMALines.map { "MA\($0.period)" }
        let emaPeriods = main.effectiveEMALines.map { "EMA\($0.period)" }
        if !maPeriods.isEmpty { parts.append(maPeriods.prefix(2).joined(separator: "/")) }
        if !emaPeriods.isEmpty { parts.append(emaPeriods.prefix(2).joined(separator: "/")) }
        if !main.effectiveWMALines.isEmpty { parts.append("WMA") }
        if !main.effectiveTEMALines.isEmpty { parts.append("TEMA") }
        if !main.effectiveHMALines.isEmpty { parts.append("HMA") }
        if main.effectiveBoll != nil { parts.append("BOLL") }
        appendExtraOverlaySummaries(to: &parts)
        if vpvr.isEnabled { parts.append("区间分布") }
        let mainText = parts.isEmpty ? "裸K" : parts.prefix(3).joined(separator: "·")
        return "\(mainText) · \(subText)"
    }

    private func appendExtraOverlaySummaries(to parts: inout [String]) {
        if main.effectiveBBI != nil { parts.append("BBI") }
        if main.effectiveSAR != nil { parts.append("SAR") }
        if main.effectiveSuperTrend != nil { parts.append("ST") }
        if main.effectiveKC != nil { parts.append("KC") }
        if main.effectiveDC != nil { parts.append("DC") }
        if main.effectiveENV != nil { parts.append("ENV") }
        if main.effectiveVWAP != nil { parts.append("VWAP") }
    }
}
