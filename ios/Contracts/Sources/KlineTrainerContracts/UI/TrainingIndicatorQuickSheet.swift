import SwiftUI

private enum QuickSheetSubSlot: Int, CaseIterable, Identifiable {
    case slot1 = 1
    case slot2 = 2

    var id: Int { rawValue }
    var title: String { self == .slot1 ? "副图 1" : "副图 2" }
}

private enum QuickSheetSubFilter: String, CaseIterable, Identifiable {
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

/// 训练内页看盘指标快捷浮层：裸K一键切换 + 13主图Chips + 副图1/2分类Chips + 跳转完整管理专页。
public struct TrainingIndicatorQuickSheet: View {
    private let settings: SettingsStore
    private let engine: TrainingEngine

    @State private var draftConfig: ChartIndicatorConfig = .default
    @State private var syncedNakedMode = false
    @State private var selectedSlot: QuickSheetSubSlot = .slot1
    @State private var selectedFilter: QuickSheetSubFilter = .all
    @State private var toast = ToastState()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    public init(settings: SettingsStore, engine: TrainingEngine) {
        self.settings = settings
        self.engine = engine
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    nakedModeCard
                    mainChipsCard
                    subChartChipsCard
                    manageAllLinkCard
                }
                .padding(14)
            }
            .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
            .navigationTitle("看盘指标")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("恢复默认") { resetToDefault() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .toastOverlay(toast.message)
            .onAppear {
                let initial = engine.chartIndicatorConfig.normalized()
                syncedNakedMode = initial.main.nakedMode
                draftConfig = initial
            }
            .onChange(of: engine.chartIndicatorConfig) { _, newValue in
                let normalized = newValue.normalized()
                if draftConfig != normalized {
                    syncedNakedMode = normalized.main.nakedMode
                    draftConfig = normalized
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private extension TrainingIndicatorQuickSheet {
    var nakedModeCard: some View {
        cardContainer {
            Toggle(isOn: $draftConfig.main.nakedMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("纯裸 K 模式")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text("关闭所有主图叠加指标，保留已配置的周期与样式")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
            }
            .onChange(of: draftConfig.main.nakedMode) { _, newValue in
                guard newValue != syncedNakedMode else { return }
                syncedNakedMode = newValue
                updateConfig { $0.main.nakedMode = newValue }
            }
        }
    }

    var mainChipsCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("主图叠加指标")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Spacer()
                    if draftConfig.main.nakedMode {
                        Text("裸K隐藏中")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HomeSurfaceTheme.warningColor(for: colorScheme))
                    }
                }

                IndicatorChipFlowLayout(horizontalSpacing: 7, verticalSpacing: 7) {
                    ForEach(IndicatorRegistry.mainDescriptors) { descriptor in
                        mainChipButton(for: descriptor)
                    }
                }
                .opacity(draftConfig.main.nakedMode ? 0.5 : 1.0)
            }
        }
    }

    var subChartChipsCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("副图槽位（\(draftConfig.subChartCount) 个）")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Spacer()
                    Text(draftConfig.layoutRatioSummary())
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
                }

                Picker("副图槽位", selection: $selectedSlot) {
                    ForEach(QuickSheetSubSlot.allCases) { slot in
                        let current = slot == .slot1 ? draftConfig.subChart1 : draftConfig.subChart2
                        Text("\(slot.title): \(current.shortTitle)").tag(slot)
                    }
                }
                .pickerStyle(.segmented)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(QuickSheetSubFilter.allCases) { filter in
                            filterTabButton(filter)
                        }
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        subChartChipButton(title: "关闭(无)", targetType: .none)
                        ForEach(filteredSubDescriptors) { descriptor in
                            if case .subChart(let subType) = descriptor.id {
                                subChartChipButton(title: descriptor.shortTitle, targetType: subType)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    var manageAllLinkCard: some View {
        NavigationLink {
            SettingsChartIndicatorsView(settings: settings, engine: engine)
        } label: {
            cardContainer {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                    Text("管理全部指标与参数 →")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Spacer()
                }
            }
        }
        .buttonStyle(.plain)
    }

    var filteredSubDescriptors: [IndicatorDescriptor] {
        guard let category = selectedFilter.category else {
            return IndicatorRegistry.subChartDescriptors
        }
        return IndicatorRegistry.subChartDescriptors.filter { $0.category == category }
    }

    var activeSlotType: SubChartIndicatorType {
        selectedSlot == .slot1 ? draftConfig.subChart1 : draftConfig.subChart2
    }

    @ViewBuilder
    func mainChipButton(for descriptor: IndicatorDescriptor) -> some View {
        if case .main(let mainType) = descriptor.id {
            let active = draftConfig.main.isMainEnabled(mainType)
            Button {
                updateConfig {
                    let next = !$0.main.isMainEnabled(mainType)
                    $0.main.setMainEnabled(mainType, next)
                }
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(active ? HomeSurfaceTheme.healthyGreen : HomeSurfaceTheme.tertiaryText(for: colorScheme).opacity(0.4))
                        .frame(width: 6, height: 6)
                    Text(descriptor.shortTitle)
                        .font(.system(size: 12, weight: active ? .bold : .medium))
                }
                .foregroundStyle(chipForeground(active: active))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(chipBackground(active: active), in: Capsule())
                .overlay(Capsule().stroke(chipBorder(active: active), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(descriptor.displayName)
        }
    }

    func filterTabButton(_ filter: QuickSheetSubFilter) -> some View {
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
        let active = activeSlotType == targetType
        return Button {
            updateConfig {
                if selectedSlot == .slot1 {
                    $0.subChart1 = targetType
                } else {
                    $0.subChart2 = targetType
                }
            }
        } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .bold : .medium))
                .foregroundStyle(chipForeground(active: active))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(chipBackground(active: active), in: Capsule())
                .overlay(Capsule().stroke(chipBorder(active: active), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    func chipForeground(active: Bool) -> Color {
        active ? HomeSurfaceTheme.accentColor(for: colorScheme) : HomeSurfaceTheme.primaryText(for: colorScheme)
    }

    func chipBackground(active: Bool) -> Color {
        active ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme) : HomeSurfaceTheme.mutedBackground(for: colorScheme)
    }

    func chipBorder(active: Bool) -> Color {
        active ? HomeSurfaceTheme.accentColor(for: colorScheme) : HomeSurfaceTheme.hairline(for: colorScheme)
    }

    func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: shape)
            .overlay(shape.stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1))
    }

    func updateConfig(_ mutate: (inout ChartIndicatorConfig) -> Void) {
        var next = draftConfig
        mutate(&next)
        let normalized = next.normalized()
        syncedNakedMode = normalized.main.nakedMode
        draftConfig = normalized
        Task {
            if let err = await ChartIndicatorSync.apply(normalized, settingsStore: settings, engine: engine) {
                presentToast(err)
            }
        }
    }

    func resetToDefault() {
        syncedNakedMode = ChartIndicatorConfig.default.main.nakedMode
        draftConfig = .default
        Task {
            if let err = await ChartIndicatorSync.resetToDefault(settingsStore: settings, engine: engine) {
                presentToast(err)
            } else {
                presentToast("已恢复默认看盘指标")
            }
        }
    }

    func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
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
