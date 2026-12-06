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
            Text(settings.settings.chartIndicatorConfig.settingsRowSummary())
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// 文华/同花顺式看盘指标参数管理专页（宽屏 `176pt` / 窄屏 `84pt` 左右分栏 + 单指标恢复 + 说明卡）。
public struct SettingsChartIndicatorsView: View {
    private let settings: SettingsStore
    private let engine: TrainingEngine?

    @State private var draftConfig: ChartIndicatorConfig = .default
    @State private var syncedNakedMode = false
    @State private var selectedID: IndicatorID = .main(.ma)
    @State private var persistGeneration: UInt64 = 0
    @State private var debounceTask: Task<Void, Never>?
    @State private var lastDispatchedSnapshot: ChartIndicatorConfig?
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
                let leftWidth: CGFloat = isWide ? 176 : 84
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
            let initial = (engine?.chartIndicatorConfig ?? settings.settings.chartIndicatorConfig).normalized()
            syncedNakedMode = initial.main.nakedMode
            draftConfig = initial
        }
        .onChange(of: settings.settings.chartIndicatorConfig) { _, newValue in
            let normalizedNew = newValue.normalized()
            if normalizedNew == lastDispatchedSnapshot { return }
            if engine != nil && debounceTask != nil { return }
            debounceTask?.cancel()
            debounceTask = nil
            persistGeneration &+= 1
            lastDispatchedSnapshot = nil
            syncedNakedMode = normalizedNew.main.nakedMode
            draftConfig = normalizedNew
        }
        .onDisappear {
            flushPendingDraftOnDisappear()
        }
    }
}

private extension SettingsChartIndicatorsView {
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                sectionHeader(isWide ? "主图指标 (13)" : "主图 13")
                ForEach(IndicatorRegistry.mainDescriptors) { descriptor in
                    leftRowButton(for: descriptor, isWide: isWide)
                }

                sectionHeader(isWide ? "副图指标 (22)" : "副图 22")
                    .padding(.top, 8)
                ForEach(IndicatorRegistry.subChartDescriptors) { descriptor in
                    leftRowButton(for: descriptor, isWide: isWide)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, isWide ? 8 : 4)
        }
        .frame(width: width)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme).opacity(0.65))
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
            let in1 = draftConfig.subChart1 == subType
            let in2 = draftConfig.subChart2 == subType
            let badge: String? = switch (in1, in2) {
            case (true, true): "1·2"
            case (true, false): "1"
            case (false, true): "2"
            case (false, false): nil
            }
            return (in1 || in2, badge)
        }
    }

    func applyDraftChange(_ mutate: (inout ChartIndicatorConfig) -> Void) {
        guard isEditingEnabled else { return }
        var updated = draftConfig
        mutate(&updated)
        updated = updated.normalized()
        syncedNakedMode = updated.main.nakedMode
        draftConfig = updated
        engine?.chartIndicatorConfig = updated
        persistGeneration &+= 1
        let gen = persistGeneration
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await commitSnapshot(updated, generation: gen)
        }
    }

    func resetToDefault() {
        guard isEditingEnabled else { return }
        debounceTask?.cancel()
        debounceTask = nil
        syncedNakedMode = ChartIndicatorConfig.default.main.nakedMode
        draftConfig = .default
        engine?.chartIndicatorConfig = .default
        persistGeneration &+= 1
        let gen = persistGeneration
        Task {
            lastDispatchedSnapshot = .default
            if let err = await ChartIndicatorSync.resetToDefault(settingsStore: settings, engine: engine) {
                if gen == persistGeneration && engine == nil {
                    let rollback = settings.settings.chartIndicatorConfig.normalized()
                    syncedNakedMode = rollback.main.nakedMode
                    draftConfig = rollback
                }
                presentToast(err)
            } else {
                presentToast("已恢复全部默认看盘指标")
            }
            if gen == persistGeneration {
                lastDispatchedSnapshot = nil
            }
        }
    }

    func flushPendingDraftOnDisappear() {
        guard isEditingEnabled, debounceTask != nil else { return }
        debounceTask?.cancel()
        debounceTask = nil
        let snapshot = draftConfig.normalized()
        let gen = persistGeneration
        Task {
            await commitSnapshot(snapshot, generation: gen)
        }
    }

    func commitSnapshot(_ snapshot: ChartIndicatorConfig, generation: UInt64) async {
        lastDispatchedSnapshot = snapshot
        if let err = await ChartIndicatorSync.apply(snapshot, settingsStore: settings, engine: engine) {
            if generation == persistGeneration && engine == nil {
                let rollback = settings.settings.chartIndicatorConfig.normalized()
                syncedNakedMode = rollback.main.nakedMode
                draftConfig = rollback
            }
            if generation == persistGeneration {
                lastDispatchedSnapshot = nil
            }
            presentToast(err)
        } else if generation == persistGeneration {
            lastDispatchedSnapshot = nil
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
        HStack(spacing: isWide ? 6 : 4) {
            Circle()
                .fill(isActive ? HomeSurfaceTheme.healthyGreen : HomeSurfaceTheme.tertiaryText(for: colorScheme).opacity(0.35))
                .frame(width: isWide ? 7 : 6, height: isWide ? 7 : 6)

            Text(isWide ? descriptor.displayName : descriptor.shortTitle)
                .font(.system(size: isWide ? 12.5 : 11.5, weight: isSelected ? .bold : .medium))
                .foregroundStyle(
                    isSelected
                        ? HomeSurfaceTheme.accentColor(for: colorScheme)
                        : HomeSurfaceTheme.primaryText(for: colorScheme)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Spacer(minLength: 2)

            if let slotBadge {
                Text(slotBadge)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
            }
        }
        .padding(.horizontal, isWide ? 8 : 5)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? HomeSurfaceTheme.accentSoftBackground(for: colorScheme) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }
}

extension MainChartIndicatorConfig {
    func mutated(by mutate: (inout MainChartIndicatorConfig) -> Void) -> MainChartIndicatorConfig {
        var copy = self
        mutate(&copy)
        return copy
    }
}
