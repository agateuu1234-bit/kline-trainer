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

enum MainIndicatorTab: String, CaseIterable, Identifiable {
    case ma = "MA 均线"
    case ema = "EMA 指数均线"
    case boll = "BOLL 布林"

    var id: String { rawValue }
}

struct MainChartIndicatorEditorSection: View {
    let main: MainChartIndicatorConfig
    let enabled: Bool
    let scheme: AppColorScheme
    let onMutate: @MainActor @Sendable (@Sendable (inout MainChartIndicatorConfig) -> Void) -> Void

    @State private var selectedTab: MainIndicatorTab = .ma
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { main.nakedMode },
                set: { isOn in onMutate { $0.nakedMode = isOn } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("纯裸 K 模式")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    Text("关闭所有主图叠加指标，保留已配置的周期参数")
                        .font(.system(size: 11.5))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
            }
            .disabled(!enabled)

            Picker("主图指标", selection: $selectedTab) {
                ForEach(MainIndicatorTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            Group {
                switch selectedTab {
                case .ma:
                    maLinesEditor
                case .ema:
                    emaLinesEditor
                case .boll:
                    bollEditor
                }
            }
            .opacity(main.nakedMode ? 0.45 : 1.0)
        }
    }
}

private extension MainChartIndicatorEditorSection {
    var overlayEditable: Bool {
        enabled && !main.nakedMode
    }

    var maLinesEditor: some View {
        VStack(spacing: 4) {
            ForEach(main.maLines.indices, id: \.self) { idx in
                let line = main.maLines[idx]
                IndicatorLineSlotRow(
                    prefix: "MA",
                    line: line,
                    enabled: overlayEditable,
                    scheme: scheme,
                    onToggle: { isOn in onMutate { $0.maLines[idx].isEnabled = isOn } },
                    onChangePeriod: { period in onMutate { $0.maLines[idx].period = period } }
                )
            }
        }
    }

    var emaLinesEditor: some View {
        VStack(spacing: 4) {
            ForEach(main.emaLines.indices, id: \.self) { idx in
                let line = main.emaLines[idx]
                IndicatorLineSlotRow(
                    prefix: "EMA",
                    line: line,
                    enabled: overlayEditable,
                    scheme: scheme,
                    onToggle: { isOn in onMutate { $0.emaLines[idx].isEnabled = isOn } },
                    onChangePeriod: { period in onMutate { $0.emaLines[idx].period = period } }
                )
            }
        }
    }

    var bollEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { main.boll.isEnabled },
                set: { isOn in onMutate { $0.boll.isEnabled = isOn } }
            )) {
                Text("显示 BOLL(N, K) 布林带")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            }
            .disabled(!overlayEditable)

            IndicatorIntStepperRow(
                title: "周期 N",
                value: main.boll.period,
                range: BOLLConfig.periodRange,
                enabled: overlayEditable && main.boll.isEnabled
            ) { val in onMutate { $0.boll.period = val } }

            HStack {
                Text("标准差倍数 K")
                    .font(.system(size: 13))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                Text(String(format: "%.1f", main.boll.multiplier))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
                Stepper(
                    "标准差倍数 K",
                    value: Binding(
                        get: { main.boll.multiplier },
                        set: { val in onMutate { $0.boll.multiplier = val } }
                    ),
                    in: BOLLConfig.multiplierRange,
                    step: 0.1
                )
                .labelsHidden()
                .disabled(!overlayEditable || !main.boll.isEnabled)
            }
        }
    }
}

public struct SettingsChartIndicatorsView: View {
    private let settings: SettingsStore

    @State private var draftConfig: ChartIndicatorConfig = .default
    @State private var persistGeneration: UInt64 = 0
    @State private var debounceTask: Task<Void, Never>?
    @State private var lastDispatchedSnapshot: ChartIndicatorConfig?
    @State private var showResetConfirmation = false
    @State private var toast = ToastState()
    @Environment(\.colorScheme) private var colorScheme

    public init(settings: SettingsStore) {
        self.settings = settings
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                mainChartCard
                subChartsCard
            }
            .padding(16)
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("看盘指标设置")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("恢复默认") { showResetConfirmation = true }
                    .disabled(settings.loadError != nil)
            }
        }
        .confirmationDialog("恢复默认看盘指标", isPresented: $showResetConfirmation, titleVisibility: .visible) {
            Button("恢复全部默认指标与参数", role: .destructive) { resetToDefault() }
            Button("取消", role: .cancel) {}
        }
        .toastOverlay(toast.message)
        .onAppear {
            draftConfig = settings.settings.chartIndicatorConfig.normalized()
        }
        .onChange(of: settings.settings.chartIndicatorConfig) { _, newValue in
            let normalizedNew = newValue.normalized()
            if normalizedNew == lastDispatchedSnapshot { return }
            debounceTask?.cancel()
            debounceTask = nil
            persistGeneration &+= 1
            lastDispatchedSnapshot = nil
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
        settings.loadError == nil
    }

    var mainChartCard: some View {
        indicatorCard(
            icon: "chart.line.uptrend.xyaxis",
            title: "主图叠加指标",
            trailing: isEditingEnabled ? nil : "只读预览"
        ) {
            MainChartIndicatorEditorSection(
                main: draftConfig.main,
                enabled: isEditingEnabled,
                scheme: effectiveScheme
            ) { mutate in
                applyDraftChange { $0.main = $0.main.mutated(by: mutate) }
            }
        }
    }

    var subChartsCard: some View {
        indicatorCard(
            icon: "rectangle.split.1x2",
            title: "副图槽位（0 / 1 / 2 动态高度）",
            trailing: "\(draftConfig.subChartCount) 副图"
        ) {
            SettingsChartIndicatorsSubChartEditor(
                config: draftConfig,
                enabled: isEditingEnabled,
                scheme: effectiveScheme,
                compact: false
            ) { mutate in
                applyDraftChange(mutate)
            }
        }
    }

    func indicatorCard<Content: View>(
        icon: String,
        title: String,
        trailing: String?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SettingsRowBadge(systemName: icon, color: HomeSurfaceTheme.accentColor(for: colorScheme))
                Text(title)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
        )
    }

    func applyDraftChange(_ mutate: @Sendable (inout ChartIndicatorConfig) -> Void) {
        guard isEditingEnabled else { return }
        var updated = draftConfig
        mutate(&updated)
        updated = updated.normalized()
        draftConfig = updated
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
        draftConfig = .default
        persistGeneration &+= 1
        let gen = persistGeneration
        Task {
            await commitSnapshot(.default, generation: gen)
            presentToast("已恢复默认看盘指标")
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
        if let err = await ChartIndicatorSync.apply(snapshot, settingsStore: settings, engine: nil) {
            if generation == persistGeneration {
                draftConfig = settings.settings.chartIndicatorConfig.normalized()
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

extension MainChartIndicatorConfig {
    func mutated(by mutate: @Sendable (inout MainChartIndicatorConfig) -> Void) -> MainChartIndicatorConfig {
        var copy = self
        mutate(&copy)
        return copy
    }
}
