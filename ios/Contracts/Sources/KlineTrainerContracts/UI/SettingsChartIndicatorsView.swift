import SwiftUI

struct SettingsChartIndicatorsEntryRow: View {
    let settings: SettingsStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            SettingsRowBadge(
                systemName: "chart.xyaxis.line",
                color: HomeSurfaceTheme.accentColor(for: colorScheme)
            )
            Text("看盘指标")
            Spacer()
            Text(ChartIndicatorSync.effectiveConfig(settingsStore: settings).settingsRowSummary())
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// 文华/同花顺式看盘指标参数管理专页（宽屏 `176pt` / 窄屏 `108pt` 左右分栏 + 单指标恢复 + 说明卡）。
public struct SettingsChartIndicatorsView: View {
    private let settings: SettingsStore
    private let engine: TrainingEngine?

    @State private var draftConfig: ChartIndicatorConfig = .default
    @State private var syncedNakedMode = false
    @State private var selectedID: IndicatorID = .main(.ma)
    @State private var stagedGeneration: UInt64?
    @State private var debounceTask: Task<Void, Never>?
    @State private var showResetConfirmation = false
    @State private var toast = ToastState()
    @Environment(\.colorScheme) private var colorScheme

    public init(settings: SettingsStore, engine: TrainingEngine? = nil) {
        self.settings = settings
        self.engine = engine
    }

    public var body: some View {
        VStack(spacing: 0) {
            nakedModeHeaderBar
            Divider()
            GeometryReader { proxy in
                let isWide = proxy.size.width >= 520
                let leftWidth: CGFloat = isWide ? 176 : 82
                HStack(spacing: 0) {
                    leftIndicatorList(width: leftWidth, isWide: isWide)
                    Divider()
                    SettingsChartIndicatorsDetailView(
                        descriptor: selectedDescriptor,
                        config: draftConfig,
                        enabled: isEditingEnabled,
                        scheme: effectiveScheme,
                        onMutate: { mutate in applyDraftChange(mutate) },
                        onNotify: { message in presentToast(message) }
                    )
                }
            }
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("看盘指标管理")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("恢复全部默认") { showResetConfirmation = true }
                    .disabled(!isEditingEnabled)
            }
        }
        .confirmationDialog("恢复全部默认看盘指标", isPresented: $showResetConfirmation, titleVisibility: .visible) {
            Button("恢复全部默认指标与参数", role: .destructive) { resetToDefault() }
            Button("取消", role: .cancel) {}
        }
        .toastOverlay(toast.message)
        .onAppear {
            guard debounceTask == nil else { return }
            let initial = sourceConfig
            syncedNakedMode = initial.main.nakedMode
            draftConfig = initial
        }
        .onChange(of: sourceConfig) { _, newValue in
            guard debounceTask == nil, !saveState.hasPendingSave else { return }
            let normalizedNew = newValue.normalized()
            if draftConfig != normalizedNew {
                syncedNakedMode = normalizedNew.main.nakedMode
                draftConfig = normalizedNew
            }
        }
        .onDisappear {
            flushPendingDraftOnDisappear()
        }
    }
}

private extension SettingsChartIndicatorsView {
    var saveState: ChartIndicatorSaveState {
        ChartIndicatorSync.state(for: settings)
    }

    var sourceConfig: ChartIndicatorConfig {
        saveState.effectiveConfig(settingsStore: settings, engine: engine)
    }

    var effectiveScheme: AppColorScheme {
        resolveColorScheme(displayMode: settings.settings.displayMode, traitIsDark: colorScheme == .dark)
    }

    var isEditingEnabled: Bool {
        engine != nil || settings.loadError == nil
    }

    var selectedDescriptor: IndicatorDescriptor {
        IndicatorRegistry.descriptor(for: selectedID) ?? IndicatorRegistry.mainDescriptors[0]
    }

    var nakedModeHeaderBar: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $draftConfig.main.nakedMode) {
                HStack(spacing: 6) {
                    Text("纯裸 K 模式")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    if !isEditingEnabled {
                        Text("只读预览")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                    }
                }
            }
            .toggleStyle(.switch)
            .disabled(!isEditingEnabled)
            .onChange(of: draftConfig.main.nakedMode) { _, newValue in
                guard isEditingEnabled, newValue != syncedNakedMode else { return }
                syncedNakedMode = newValue
                applyDraftChange { $0.main.nakedMode = newValue }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme))
    }

    func leftIndicatorList(width: CGFloat, isWide: Bool) -> some View {
        List {
            Section {
                ForEach(orderedMainDescriptors) { descriptor in
                    leftRowButton(for: descriptor, isWide: isWide)
                        .listRowInsets(EdgeInsets(top: isWide ? 1 : 3, leading: isWide ? 6 : 3, bottom: isWide ? 1 : 3, trailing: isWide ? 4 : 2))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } header: {
                sectionHeader(isWide ? "主图指标 (13)" : "主图 13")
            }

            Section {
                ForEach(IndicatorRegistry.subChartDescriptors) { descriptor in
                    leftRowButton(for: descriptor, isWide: isWide)
                        .listRowInsets(EdgeInsets(top: isWide ? 1 : 3, leading: isWide ? 6 : 3, bottom: isWide ? 1 : 3, trailing: isWide ? 4 : 2))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } header: {
                sectionHeader(isWide ? "副图指标 (22)" : "副图 22")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, isWide ? 36 : 34)
        .frame(width: width)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme).opacity(0.65))
    }

    var orderedMainDescriptors: [IndicatorDescriptor] {
        let byType: [MainIndicatorType: IndicatorDescriptor] = Dictionary(
            uniqueKeysWithValues: IndicatorRegistry.mainDescriptors.compactMap { descriptor in
                guard case .main(let mainType) = descriptor.id else { return nil }
                return (mainType, descriptor)
            }
        )
        return draftConfig.main.mainOrder.compactMap { byType[$0] }
    }

    func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
    }

    func leftRowButton(for descriptor: IndicatorDescriptor, isWide: Bool) -> some View {
        let isSelected = descriptor.id == selectedID
        let status = rowStatus(for: descriptor.id)
        return Button {
            selectedID = descriptor.id
        } label: {
            IndicatorSidebarRow(
                descriptor: descriptor,
                isWide: isWide,
                isSelected: isSelected,
                isActive: status.isActive,
                slotBadge: status.badge
            )
        }
        .buttonStyle(.plain)
    }

    func rowStatus(for id: IndicatorID) -> (isActive: Bool, badge: String?) {
        switch id {
        case .main(let mainType):
            let active = !draftConfig.main.nakedMode && draftConfig.main.isMainEnabled(mainType)
            return (active, nil)
        case .subChart(let subType):
            let slots = ChartIndicatorConfig.normalizeSubChartSlots(draftConfig.subChartSlots)
            let matching = slots.enumerated().compactMap { idx, slot in
                slot.items.contains(subType) ? "\(idx + 1)" : nil
            }
            return (!matching.isEmpty, matching.isEmpty ? nil : matching.joined(separator: "·"))
        }
    }

    func applyDraftChange(_ mutate: (inout ChartIndicatorConfig) -> Void) {
        guard isEditingEnabled else { return }
        var updated = draftConfig
        mutate(&updated)
        updated = updated.normalized()
        syncedNakedMode = updated.main.nakedMode
        draftConfig = updated
        stagedGeneration = saveState.stageDraft(updated, engine: engine)
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            debounceTask = nil
            guard let stagedGen = stagedGeneration else { return }
            stagedGeneration = nil
            commitStagedSnapshot(updated, stagedGeneration: stagedGen)
        }
    }

    func resetToDefault() {
        guard isEditingEnabled else { return }
        debounceTask?.cancel()
        debounceTask = nil
        stagedGeneration = nil
        syncedNakedMode = ChartIndicatorConfig.default.main.nakedMode
        draftConfig = .default
        let task = saveState.enqueue(.default, settingsStore: settings, engine: engine)
        Task { @MainActor in
            let result = await task.value
            guard result.isLatest, saveState.isCurrentGeneration(result.generation), debounceTask == nil else { return }
            if result.errorMessage != nil {
                if engine == nil {
                    let rollback = settings.settings.chartIndicatorConfig.normalized()
                    syncedNakedMode = rollback.main.nakedMode
                    draftConfig = rollback
                }
            } else {
                presentToast("已恢复全部默认看盘指标")
            }
        }
    }

    func flushPendingDraftOnDisappear() {
        guard isEditingEnabled, debounceTask != nil else { return }
        debounceTask?.cancel()
        debounceTask = nil
        guard let stagedGen = stagedGeneration else { return }
        stagedGeneration = nil
        saveState.flushStagedDraftIfCurrent(
            draftConfig.normalized(),
            stagedGeneration: stagedGen,
            settingsStore: settings,
            engine: engine
        )
    }

    func commitStagedSnapshot(_ snapshot: ChartIndicatorConfig, stagedGeneration: UInt64) {
        guard let task = saveState.flushStagedDraftIfCurrent(
            snapshot,
            stagedGeneration: stagedGeneration,
            settingsStore: settings,
            engine: engine
        ) else {
            return
        }
        Task { @MainActor in
            let result = await task.value
            guard result.isLatest, saveState.isCurrentGeneration(result.generation), debounceTask == nil else { return }
            if result.errorMessage != nil, engine == nil {
                let rollback = settings.settings.chartIndicatorConfig.normalized()
                syncedNakedMode = rollback.main.nakedMode
                draftConfig = rollback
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

private struct IndicatorSidebarRow: View {
    let descriptor: IndicatorDescriptor
    let isWide: Bool
    let isSelected: Bool
    let isActive: Bool
    let slotBadge: String?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        rowContent
            .padding(.horizontal, isWide ? 8 : 5)
            .padding(.vertical, isWide ? 7 : 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
    }

    @ViewBuilder
    private var rowContent: some View {
        if isWide {
            HStack(spacing: 6) {
                Circle()
                    .fill(isActive ? HomeSurfaceTheme.healthyGreen : HomeSurfaceTheme.tertiaryText(for: colorScheme).opacity(0.35))
                    .frame(width: 7, height: 7)

                Text(descriptor.displayName)
                    .font(.system(size: 12.5, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(
                        isSelected
                            ? HomeSurfaceTheme.accentColor(for: colorScheme)
                            : HomeSurfaceTheme.primaryText(for: colorScheme)
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Spacer(minLength: 4)

                if let slotBadge {
                    Text(slotBadge)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(isActive ? HomeSurfaceTheme.healthyGreen : HomeSurfaceTheme.tertiaryText(for: colorScheme).opacity(0.35))
                        .frame(width: 5.5, height: 5.5)

                    Text(descriptor.shortTitle)
                        .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                        .foregroundStyle(
                            isSelected
                                ? HomeSurfaceTheme.accentColor(for: colorScheme)
                                : HomeSurfaceTheme.primaryText(for: colorScheme)
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                if let slotBadge {
                    Text(slotBadge)
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, 9.5)
                }
            }
        }
    }
}

extension MainChartIndicatorConfig {
    func mutated(by mutate: (inout MainChartIndicatorConfig) -> Void) -> MainChartIndicatorConfig {
        var copy = self
        mutate(&copy)
        return copy
    }
}
