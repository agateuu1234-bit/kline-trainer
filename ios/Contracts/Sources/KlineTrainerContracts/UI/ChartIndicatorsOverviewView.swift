import SwiftUI

/// 主页设置与训练内页共用的看盘指标概览页（不含外层 NavigationStack，避免在 SettingsPanel 内嵌套栈）。
public struct SettingsChartIndicatorsOverviewView: View {
    private let settings: SettingsStore

    public init(settings: SettingsStore) {
        self.settings = settings
    }

    public var body: some View {
        ChartIndicatorsOverviewContent(settings: settings, engine: nil)
    }
}

/// 看盘指标概览交互主体：纯裸 K 模式 + 13 主图叠加 Chips + 副图 1/2 槽位开关 + 跳转全量参数管理专页。
struct ChartIndicatorsOverviewContent: View {
    let settings: SettingsStore
    let engine: TrainingEngine?
    var onDismiss: (() -> Void)? = nil

    @State private var draftConfig: ChartIndicatorConfig = .default
    @State private var syncedNakedMode = false
    @State private var showResetConfirmation = false
    @State private var toast = ToastState()
    @Environment(\.colorScheme) private var colorScheme

    private var saveState: ChartIndicatorSaveState {
        ChartIndicatorSync.state(for: settings)
    }

    private var isEditingEnabled: Bool {
        engine != nil || settings.loadError == nil
    }

    private var sourceConfig: ChartIndicatorConfig {
        saveState.effectiveConfig(settingsStore: settings, engine: engine)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !isEditingEnabled {
                    readOnlyBanner
                }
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
            if let onDismiss {
                ToolbarItem(placement: .cancellationAction) {
                    Button("恢复默认") { showResetConfirmation = true }
                        .disabled(!isEditingEnabled)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { onDismiss() }
                }
            } else {
                ToolbarItem(placement: .confirmationAction) {
                    Button("恢复默认") { showResetConfirmation = true }
                        .disabled(!isEditingEnabled)
                }
            }
        }
        .confirmationDialog("恢复全部默认看盘指标", isPresented: $showResetConfirmation, titleVisibility: .visible) {
            Button("恢复全部默认指标与参数", role: .destructive) { resetToDefault() }
            Button("取消", role: .cancel) {}
        }
        .toastOverlay(toast.message)
        .onAppear {
            let initial = sourceConfig
            syncedNakedMode = initial.main.nakedMode
            draftConfig = initial
        }
        .onChange(of: sourceConfig) { _, newValue in
            let normalized = newValue.normalized()
            if draftConfig != normalized {
                syncedNakedMode = normalized.main.nakedMode
                draftConfig = normalized
            }
        }
    }
}

private extension ChartIndicatorsOverviewContent {
    var readOnlyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13))
                .foregroundStyle(HomeSurfaceTheme.warningColor(for: colorScheme))
            Text("设置文件加载异常，当前为只读预览，请先在设置首页恢复默认配置")
                .font(.system(size: 12))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(HomeSurfaceTheme.warningColor(for: colorScheme).opacity(0.45), lineWidth: 1))
    }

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
            .disabled(!isEditingEnabled)
            .onChange(of: draftConfig.main.nakedMode) { _, newValue in
                guard isEditingEnabled, newValue != syncedNakedMode else { return }
                syncedNakedMode = newValue
                updateConfig { $0.main.nakedMode = newValue }
            }
        }
    }

    var mainChipsCard: some View {
        ChartIndicatorsMainSection(
            config: draftConfig,
            mainDescriptors: IndicatorRegistry.mainDescriptors,
            isEditingEnabled: isEditingEnabled,
            onMutate: { updateConfig($0) }
        )
    }

    var subChartChipsCard: some View {
        ChartIndicatorsSubSlotSection(
            config: draftConfig,
            subDescriptors: IndicatorRegistry.subChartDescriptors,
            isEditingEnabled: isEditingEnabled,
            onMutate: { updateConfig($0) }
        )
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

    func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: shape)
            .overlay(shape.stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1))
    }

    func updateConfig(_ mutate: (inout ChartIndicatorConfig) -> Void) {
        guard isEditingEnabled else { return }
        var next = draftConfig
        mutate(&next)
        let normalized = next.normalized()
        syncedNakedMode = normalized.main.nakedMode
        draftConfig = normalized
        persistSnapshot(normalized, isReset: false)
    }

    func resetToDefault() {
        guard isEditingEnabled else { return }
        syncedNakedMode = ChartIndicatorConfig.default.main.nakedMode
        draftConfig = .default
        persistSnapshot(.default, isReset: true)
    }

    func persistSnapshot(_ snapshot: ChartIndicatorConfig, isReset: Bool) {
        let task = saveState.enqueue(snapshot, settingsStore: settings, engine: engine)
        Task { @MainActor in
            let result = await task.value
            guard result.isLatest, saveState.isCurrentGeneration(result.generation) else { return }
            if result.errorMessage != nil {
                rollbackDraftOnHomeSettingsFailure()
            } else if isReset {
                presentToast("已恢复默认看盘指标")
            }
        }
    }

    func rollbackDraftOnHomeSettingsFailure() {
        guard engine == nil else { return }
        let rollback = settings.settings.chartIndicatorConfig.normalized()
        syncedNakedMode = rollback.main.nakedMode
        draftConfig = rollback
    }

    func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}
