import SwiftUI

private enum OverviewMainFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case movingAverage = "均线"
    case channelAndTrend = "通道趋势"
    case volumePrice = "量价"

    var id: String { rawValue }

    var category: IndicatorCategory? {
        switch self {
        case .all: return nil
        case .movingAverage: return .movingAverage
        case .channelAndTrend: return .channelAndTrend
        case .volumePrice: return .volumePrice
        }
    }
}

/// B2.6.1: 全局设置与局内快捷浮层共用的主图叠加指标多选与拖动排序卡片（与副图槽位卡片交互/视觉完全统一）。
struct ChartIndicatorsMainSection: View {
    let config: ChartIndicatorConfig
    let mainDescriptors: [IndicatorDescriptor]
    let isEditingEnabled: Bool
    var chartSkin: AppChartSkin = .default
    let onMutate: (@escaping (inout ChartIndicatorConfig) -> Void) -> Void

    @State private var selectedFilter: OverviewMainFilter = .all
    @State private var measuredOrderRowHeight: CGFloat = ChartIndicatorOrderListMetrics.minRowHeight
    @Environment(\.colorScheme) private var colorScheme

    private var destructiveActionColor: Color {
        guard chartSkin != .normal else {
            return HomeSurfaceTheme.profitColor(for: colorScheme)
        }
        let baseScheme: AppColorScheme = colorScheme == .dark ? .dark : .light
        let effective = chartSkin.effectiveColorScheme(for: baseScheme)
        return AppPalette.palette(for: effective, skin: chartSkin).skinTokens.chrome.destructiveActionTint.swiftUIColor
    }

    private var removeIconColor: Color {
        chartSkin == .normal ? .red.opacity(0.8) : destructiveActionColor
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            filterTabsRow
            mainChipsRow
            selectedMainOrderBox
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: shape)
        .overlay(shape.stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1))
    }
}

private extension ChartIndicatorsMainSection {
    var enabledMainTypes: [MainIndicatorType] {
        config.main.nakedMode ? [] : config.main.enabledMainTypesInOrder
    }

    var filteredMainDescriptors: [IndicatorDescriptor] {
        guard let category = selectedFilter.category else {
            return mainDescriptors
        }
        return mainDescriptors.filter { $0.category == category }
    }

    var descriptorsByType: [MainIndicatorType: IndicatorDescriptor] {
        Dictionary(
            uniqueKeysWithValues: mainDescriptors.compactMap { descriptor in
                guard case .main(let mainType) = descriptor.id else { return nil }
                return (mainType, descriptor)
            }
        )
    }

    var mainStatusBadgeText: String {
        if config.main.nakedMode {
            return "纯裸K"
        }
        if !enabledMainTypes.isEmpty {
            return "叠加显示"
        }
        return config.vpvr.isEnabled ? "区间分布" : "裸K"
    }

    var emptyMainOverlayMessage: String {
        if config.main.nakedMode {
            return "当前为纯裸K模式；点击上方指标可多选开启。"
        }
        if config.vpvr.isEnabled {
            return "当前未开启主图叠加（已开启区间分布）；点击上方指标可多选开启。"
        }
        return "当前已清空关闭（裸K显示）；点击上方指标可多选开启。"
    }

    var headerRow: some View {
        HStack {
            Text("主图叠加指标（已选 \(enabledMainTypes.count)/\(MainIndicatorType.allCases.count) 个）")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            Spacer()
            Text(mainStatusBadgeText)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
        }
    }

    @ViewBuilder
    var selectedMainOrderBox: some View {
        let items = enabledMainTypes
        let descriptorMap = descriptorsByType
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("已选主图顺序（拖动调整图例与点击轮播顺序）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Spacer()
                if !items.isEmpty {
                    Button("清空关闭") {
                        onMutate {
                            $0.main.nakedMode = false
                            $0.main.disableAllMainIndicators()
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(destructiveActionColor)
                    .buttonStyle(.plain)
                    .disabled(!isEditingEnabled)
                }
            }

            if items.isEmpty {
                Text(emptyMainOverlayMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HomeSurfaceTheme.tertiaryText(for: colorScheme))
                    .padding(.vertical, 4)
            } else {
                List {
                    ForEach(items, id: \.self) { mainType in
                        let idx = (items.firstIndex(of: mainType) ?? 0) + 1
                        let title = descriptorMap[mainType]?.shortTitle ?? mainType.rawValue.uppercased()
                        HStack(spacing: 8) {
                            Text("\(idx)")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 16, alignment: .leading)
                            Text(title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                            Spacer()
                            Button {
                                onMutate {
                                    $0.main.nakedMode = false
                                    $0.main.toggleMainIndicator(mainType)
                                }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(removeIconColor)
                            }
                            .buttonStyle(.plain)
                            .disabled(!isEditingEnabled)
                        }
                        .frame(minHeight: ChartIndicatorOrderListMetrics.minRowHeight)
                        .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
                        .listRowBackground(HomeSurfaceTheme.mutedBackground(for: colorScheme))
                        .deleteDisabled(true)
                    }
                    .onMove { source, destination in
                        guard isEditingEnabled else { return }
                        onMutate {
                            $0.main.nakedMode = false
                            $0.main.moveEnabledMainIndicators(from: source, to: destination)
                        }
                    }
                }
                .indicatorOrderListContainer(itemCount: items.count, measuredRowHeight: $measuredOrderRowHeight)
            }
        }
        .padding(8)
        .background(
            HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(0.65),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    var filterTabsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(OverviewMainFilter.allCases) { filter in
                    filterTabButton(filter)
                }
            }
        }
    }

    var mainChipsRow: some View {
        let items = enabledMainTypes
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                IndicatorCandidateChipButton(
                    title: "清空关闭",
                    isActive: items.isEmpty,
                    isEnabled: isEditingEnabled
                ) {
                    onMutate {
                        $0.main.nakedMode = false
                        $0.main.disableAllMainIndicators()
                    }
                }
                ForEach(filteredMainDescriptors) { descriptor in
                    if case .main(let mainType) = descriptor.id {
                        mainChipButton(descriptor: descriptor, mainType: mainType)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    func filterTabButton(_ filter: OverviewMainFilter) -> some View {
        IndicatorFilterTabButton(title: filter.rawValue, isSelected: selectedFilter == filter) {
            selectedFilter = filter
        }
    }

    func mainChipButton(descriptor: IndicatorDescriptor, mainType: MainIndicatorType) -> some View {
        let active = !config.main.nakedMode && config.main.isMainEnabled(mainType)
        return IndicatorCandidateChipButton(
            title: descriptor.shortTitle,
            accessibilityTitle: descriptor.displayName,
            isActive: active,
            isEnabled: isEditingEnabled
        ) {
            onMutate {
                if $0.main.nakedMode {
                    $0.main.nakedMode = false
                    $0.main.disableAllMainIndicators()
                }
                $0.main.toggleMainIndicator(mainType)
            }
        }
    }
}
