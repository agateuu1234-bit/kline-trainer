import SwiftUI

/// B2.6.1: 全局设置与局内快捷浮层共用的主图叠加指标多选与拖动排序卡片（与副图槽位卡片交互/视觉对齐）。
struct ChartIndicatorsMainSection: View {
    let config: ChartIndicatorConfig
    let mainDescriptors: [IndicatorDescriptor]
    let isEditingEnabled: Bool
    let onMutate: (@escaping (inout ChartIndicatorConfig) -> Void) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            Group {
                selectedMainOrderBox
                chipsFlow
            }
            .opacity(config.main.nakedMode ? 0.5 : 1.0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: shape)
        .overlay(shape.stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1))
    }
}

private extension ChartIndicatorsMainSection {
    var enabledMainTypes: [MainIndicatorType] {
        config.main.enabledMainTypesInOrder
    }

    var descriptorsByType: [MainIndicatorType: IndicatorDescriptor] {
        Dictionary(
            uniqueKeysWithValues: mainDescriptors.compactMap { descriptor in
                guard case .main(let mainType) = descriptor.id else { return nil }
                return (mainType, descriptor)
            }
        )
    }

    var headerRow: some View {
        HStack {
            Text("主图叠加指标（已选 \(enabledMainTypes.count) 个）")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            Spacer()
            if config.main.nakedMode {
                Text("裸K隐藏中")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HomeSurfaceTheme.warningColor(for: colorScheme))
            }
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
                    Button("全部关闭") {
                        onMutate { $0.main.disableAllMainIndicators() }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                    .buttonStyle(.plain)
                    .disabled(!isEditingEnabled)
                }
            }

            if items.isEmpty {
                Text("当前未开启主图叠加指标，点击下方指标可多选开启。")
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
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 16, alignment: .leading)
                            Text(title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                            Spacer()
                            Button {
                                onMutate { $0.main.toggleMainIndicator(mainType) }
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
                        onMutate { $0.main.moveEnabledMainIndicators(from: source, to: destination) }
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

    var chipsFlow: some View {
        let items = enabledMainTypes
        return IndicatorChipFlowLayout(horizontalSpacing: 7, verticalSpacing: 7) {
            ForEach(mainDescriptors) { descriptor in
                if case .main(let mainType) = descriptor.id {
                    mainChipButton(descriptor: descriptor, mainType: mainType, enabledItems: items)
                }
            }
        }
    }

    func mainChipButton(
        descriptor: IndicatorDescriptor,
        mainType: MainIndicatorType,
        enabledItems: [MainIndicatorType]
    ) -> some View {
        let active = config.main.isMainEnabled(mainType)
        let orderLabel = enabledItems.firstIndex(of: mainType).map { $0 + 1 }
        return Button {
            onMutate { $0.main.toggleMainIndicator(mainType) }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(active ? HomeSurfaceTheme.healthyGreen : HomeSurfaceTheme.tertiaryText(for: colorScheme).opacity(0.4))
                    .frame(width: 6, height: 6)
                Text(descriptor.shortTitle)
                    .font(.system(size: 12, weight: active ? .bold : .medium))
                if let orderLabel {
                    Text("\(orderLabel)")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(HomeSurfaceTheme.accentColor(for: colorScheme).opacity(0.18), in: Capsule())
                }
            }
            .foregroundStyle(
                active ? HomeSurfaceTheme.accentColor(for: colorScheme) : HomeSurfaceTheme.primaryText(for: colorScheme)
            )
            .padding(.horizontal, 10)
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
        .accessibilityLabel(descriptor.displayName)
    }
}

private struct IndicatorChipFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let layout = arrange(maxWidth: maxWidth, subviews: subviews)
        return layout.totalSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(maxWidth: bounds.width, subviews: subviews)
        for index in subviews.indices {
            let origin = layout.origins[index]
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: .unspecified
            )
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> (origins: [CGPoint], totalSize: CGSize) {
        var origins: [CGPoint] = []
        var cursorX: CGFloat = 0
        var cursorY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursorX > 0, cursorX + size.width > maxWidth {
                cursorX = 0
                cursorY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: cursorX, y: cursorY))
            cursorX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
            usedWidth = max(usedWidth, cursorX - horizontalSpacing)
        }
        return (origins, CGSize(width: usedWidth, height: cursorY + rowHeight))
    }
}
