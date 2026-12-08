import SwiftUI

private enum OverviewSubFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case energy = "能量"
    case trend = "均线"
    case oscillator = "震荡"
    case sentiment = "情绪"

    var id: String { rawValue }

    var category: IndicatorCategory? {
        switch self {
        case .all: return nil
        case .energy: return .volumeEnergy
        case .trend: return .trendMomentum
        case .oscillator: return .oscillator
        case .sentiment: return .sentiment
        }
    }
}

/// B2.6 §1.4 / §1.5: 全局设置与局内快捷浮层共用的 0~4 副图多选、排序与配置卡片。
struct ChartIndicatorsSubSlotSection: View {
    let config: ChartIndicatorConfig
    let subDescriptors: [IndicatorDescriptor]
    let isEditingEnabled: Bool
    let onMutate: (@escaping (inout ChartIndicatorConfig) -> Void) -> Void

    @State private var selectedSlotIndex: Int = 0
    @State private var selectedFilter: OverviewSubFilter = .all
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            slotPicker
            slotNoticeBanner
            selectedSlotOrderBox
            filterTabsRow
            subChartChipsRow
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: shape)
        .overlay(shape.stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1))
    }
}

private extension ChartIndicatorsSubSlotSection {
    var normalizedSlots: [SubChartSlotConfig] {
        ChartIndicatorConfig.normalizeSubChartSlots(config.subChartSlots)
    }

    var currentSlotItems: [SubChartIndicatorType] {
        let idx = min(max(selectedSlotIndex, 0), ChartIndicatorConfig.maxSubChartSlots - 1)
        return normalizedSlots[idx].items
    }

    var filteredSubDescriptors: [IndicatorDescriptor] {
        guard let category = selectedFilter.category else {
            return subDescriptors
        }
        return subDescriptors.filter { $0.category == category }
    }

    var headerRow: some View {
        HStack {
            Text("副图槽位（\(config.subChartCount)/\(ChartIndicatorConfig.maxSubChartSlots) 个）")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            Spacer()
            Text(config.layoutRatioSummary())
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
        }
    }

    var slotPicker: some View {
        let slots = normalizedSlots
        return HStack(spacing: 6) {
            ForEach(0..<ChartIndicatorConfig.maxSubChartSlots, id: \.self) { idx in
                let slot = slots[idx]
                let selected = selectedSlotIndex == idx
                let countSuffix = slot.items.count > 1 ? "(\(slot.items.count))" : ""
                let titleText = slot.isEnabled ? "副图\(idx + 1): \(slot.activeType.shortTitle)\(countSuffix)" : "副图\(idx + 1): 关"
                Button {
                    selectedSlotIndex = idx
                } label: {
                    Text(titleText)
                        .font(.system(size: 11, weight: selected ? .bold : .medium))
                        .foregroundStyle(
                            selected
                                ? HomeSurfaceTheme.accentColor(for: colorScheme)
                                : HomeSurfaceTheme.primaryText(for: colorScheme)
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(
                            selected
                                ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
                                : HomeSurfaceTheme.mutedBackground(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(
                                selected ? HomeSurfaceTheme.accentColor(for: colorScheme) : HomeSurfaceTheme.hairline(for: colorScheme),
                                lineWidth: 1
                            )
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    var slotNoticeBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "rectangle.stack")
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            Text("第 3、4 副图仅在竖屏单屏及大屏下显示；各槽位支持多选并点击图面顺序轮播。")
                .font(.system(size: 11))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        }
    }

    @ViewBuilder
    var selectedSlotOrderBox: some View {
        let items = currentSlotItems
        let slotIndex = selectedSlotIndex
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("副图 \(slotIndex + 1) 已选顺序（拖动调整点击轮播顺序）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Spacer()
                if !items.isEmpty {
                    Button("清空关闭") {
                        onMutate { $0.setSubChartSlot(slotIndex, items: []) }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                    .buttonStyle(.plain)
                    .disabled(!isEditingEnabled)
                }
            }

            if items.isEmpty {
                Text("当前槽位已关闭，不占画布；点击下方指标可多选开启。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(HomeSurfaceTheme.tertiaryText(for: colorScheme))
                    .padding(.vertical, 4)
            } else {
                List {
                    ForEach(items, id: \.self) { subType in
                        let idx = (items.firstIndex(of: subType) ?? 0) + 1
                        HStack(spacing: 8) {
                            Text("\(idx)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 16, alignment: .leading)
                            Text(subType.shortTitle)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                            Spacer()
                            Button {
                                onMutate { $0.toggleSubChartItem(subType, inSlot: slotIndex) }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.red.opacity(0.8))
                            }
                            .buttonStyle(.plain)
                            .disabled(!isEditingEnabled)
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
                        .listRowBackground(HomeSurfaceTheme.mutedBackground(for: colorScheme))
                        .deleteDisabled(true)
                    }
                    .onMove { source, destination in
                        guard isEditingEnabled else { return }
                        onMutate { $0.moveSubChartItems(inSlot: slotIndex, from: source, to: destination) }
                    }
                }
                .listStyle(.plain)
                .scrollDisabled(true)
                .scrollContentBackground(.hidden)
                #if canImport(UIKit)
                .environment(\.editMode, .constant(.active))
                #endif
                .frame(height: CGFloat(items.count) * 40)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                ForEach(OverviewSubFilter.allCases) { filter in
                    filterTabButton(filter)
                }
            }
        }
    }

    var subChartChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                subChartChipButton(title: "清空关闭", targetType: .none)
                ForEach(filteredSubDescriptors) { descriptor in
                    if case .subChart(let subType) = descriptor.id {
                        subChartChipButton(title: descriptor.shortTitle, targetType: subType)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    func filterTabButton(_ filter: OverviewSubFilter) -> some View {
        let selected = selectedFilter == filter
        return Button {
            selectedFilter = filter
        } label: {
            Text(filter.rawValue)
                .font(.system(size: 11.5, weight: selected ? .bold : .medium))
                .foregroundStyle(
                    selected
                        ? HomeSurfaceTheme.accentColor(for: colorScheme)
                        : HomeSurfaceTheme.secondaryText(for: colorScheme)
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    selected ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme) : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    func subChartChipButton(title: String, targetType: SubChartIndicatorType) -> some View {
        let slotIndex = selectedSlotIndex
        let items = currentSlotItems
        let active = targetType == .none ? items.isEmpty : items.contains(targetType)
        let orderLabel = targetType == .none ? nil : items.firstIndex(of: targetType).map { $0 + 1 }
        return Button {
            onMutate {
                if targetType == .none {
                    $0.setSubChartSlot(slotIndex, items: [])
                } else {
                    $0.toggleSubChartItem(targetType, inSlot: slotIndex)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: active ? .bold : .medium))
                if let orderLabel {
                    Text("\(orderLabel)")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(HomeSurfaceTheme.accentColor(for: colorScheme).opacity(0.18), in: Capsule())
                }
            }
            .foregroundStyle(active ? HomeSurfaceTheme.accentColor(for: colorScheme) : HomeSurfaceTheme.primaryText(for: colorScheme))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                active
                    ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme)
                    : HomeSurfaceTheme.mutedBackground(for: colorScheme),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(
                    active ? HomeSurfaceTheme.accentColor(for: colorScheme) : HomeSurfaceTheme.hairline(for: colorScheme),
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEditingEnabled)
    }
}
