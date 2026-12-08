import CoreGraphics
import Foundation

/// B2.6 §1.4: 主图点击轮播所处模式。
public enum MainCycleMode: Equatable, Hashable, Sendable {
    case allOverlay
    case single(MainIndicatorType)
    case naked
}

/// B2.6 §1.4: 图表局内点击轮播临时会话态（跨周期面板同步，不污染持久化设置）。
public struct ChartIndicatorCycleState: Equatable, Hashable, Sendable {
    public var mainMode: MainCycleMode
    public var subSlotActiveTypes: [SubChartIndicatorType]

    public init(
        mainMode: MainCycleMode = .allOverlay,
        subSlotActiveTypes: [SubChartIndicatorType] = Array(
            repeating: .none,
            count: ChartIndicatorConfig.maxSubChartSlots
        )
    ) {
        self.mainMode = mainMode
        self.subSlotActiveTypes = (0..<ChartIndicatorConfig.maxSubChartSlots).map { idx in
            idx < subSlotActiveTypes.count ? subSlotActiveTypes[idx] : .none
        }
    }

    public static func initial(for config: ChartIndicatorConfig) -> ChartIndicatorCycleState {
        let enabled = config.main.enabledMainTypesInOrder
        let initialMain: MainCycleMode
        if config.main.nakedMode {
            initialMain = .naked
        } else if enabled.count == 1 {
            initialMain = .single(enabled[0])
        } else {
            initialMain = .allOverlay
        }
        let slots = ChartIndicatorConfig.normalizeSubChartSlots(config.subChartSlots).map(\.activeType)
        return ChartIndicatorCycleState(mainMode: initialMain, subSlotActiveTypes: slots)
    }

    /// 当用户修改配置（增删勾选或拖拽重排）时，安全收敛当前轮播状态，避免落入已取消或非法项。
    public func reconciled(to config: ChartIndicatorConfig) -> ChartIndicatorCycleState {
        let enabled = config.main.enabledMainTypesInOrder
        let nextMain: MainCycleMode
        if config.main.nakedMode {
            nextMain = .naked
        } else if enabled.isEmpty {
            nextMain = .allOverlay
        } else if enabled.count == 1 {
            switch mainMode {
            case .naked:
                nextMain = .naked
            case .allOverlay, .single:
                nextMain = .single(enabled[0])
            }
        } else {
            switch mainMode {
            case .allOverlay, .naked:
                nextMain = mainMode
            case .single(let target):
                nextMain = enabled.contains(target) ? .single(target) : .allOverlay
            }
        }

        let normSlots = ChartIndicatorConfig.normalizeSubChartSlots(config.subChartSlots)
        let nextSubs: [SubChartIndicatorType] = normSlots.enumerated().map { idx, slot in
            guard !slot.items.isEmpty else { return .none }
            let current = idx < subSlotActiveTypes.count ? subSlotActiveTypes[idx] : .none
            return slot.items.contains(current) ? current : slot.items[0]
        }
        return ChartIndicatorCycleState(mainMode: nextMain, subSlotActiveTypes: nextSubs)
    }

    /// 点击主图区域推进一档轮播。
    public mutating func advanceMain(config: ChartIndicatorConfig) {
        self = reconciled(to: config)
        guard !config.main.nakedMode else { return }
        let enabled = config.main.enabledMainTypesInOrder
        guard !enabled.isEmpty else { return }

        if enabled.count == 1 {
            mainMode = (mainMode == .naked) ? .single(enabled[0]) : .naked
            return
        }

        switch mainMode {
        case .allOverlay:
            mainMode = .single(enabled[0])
        case .single(let current):
            if let idx = enabled.firstIndex(of: current), idx + 1 < enabled.count {
                mainMode = .single(enabled[idx + 1])
            } else {
                mainMode = .naked
            }
        case .naked:
            mainMode = .allOverlay
        }
    }

    /// 点击第 `slotIndex` 个配置的副图槽位推进该槽位自己的轮播列表。
    public mutating func advanceSubSlot(_ slotIndex: Int, config: ChartIndicatorConfig) {
        self = reconciled(to: config)
        let normSlots = ChartIndicatorConfig.normalizeSubChartSlots(config.subChartSlots)
        guard normSlots.indices.contains(slotIndex) else { return }
        let items = normSlots[slotIndex].items
        guard items.count > 1 else { return }

        let current = subSlotActiveTypes[slotIndex]
        if let idx = items.firstIndex(of: current) {
            subSlotActiveTypes[slotIndex] = items[(idx + 1) % items.count]
        } else {
            subSlotActiveTypes[slotIndex] = items[0]
        }
    }
}

public extension ChartIndicatorConfig {
    /// 将持久化配置与局内轮播临时态合成为当前用于计算、图例与渲染的有效配置。
    func applying(cycleState: ChartIndicatorCycleState) -> ChartIndicatorConfig {
        var effective = normalized()
        let reconciled = cycleState.reconciled(to: effective)

        if !effective.main.nakedMode {
            switch reconciled.mainMode {
            case .allOverlay:
                break
            case .naked:
                effective.main.nakedMode = true
            case .single(let target):
                for type in MainIndicatorType.allCases where type != target {
                    effective.main.setMainEnabled(type, false)
                }
            }
        }

        var updatedSlots = Self.normalizeSubChartSlots(effective.subChartSlots)
        for idx in 0..<Self.maxSubChartSlots {
            let items = updatedSlots[idx].items
            guard !items.isEmpty else { continue }
            let active = reconciled.subSlotActiveTypes[idx]
            if active != .none && items.contains(active) && items.first != active {
                updatedSlots[idx] = SubChartSlotConfig(items: [active] + items.filter { $0 != active })
            }
        }
        effective.subChartSlots = updatedSlots
        return effective
    }
}

/// B2.6 §1.4: 图表面板点击命中区（副图保留配置槽位下标以应对前序槽位关闭的场景）。
public enum ChartTapZone: Equatable, Sendable {
    case mainChart
    case subChart(configuredSlotIndex: Int)
}

public enum ChartTapZoneResolver {
    public static func resolve(
        at point: CGPoint,
        frames: ChartPanelFrames,
        subCharts: [SubChartRenderData]
    ) -> ChartTapZone? {
        for sub in subCharts where sub.frame.width > 0 && sub.frame.height > 0 {
            if sub.frame.contains(point) {
                return .subChart(configuredSlotIndex: sub.slotIndex)
            }
        }
        if frames.mainChart.contains(point) {
            return .mainChart
        }
        return nil
    }
}
