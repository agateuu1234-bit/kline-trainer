import SwiftUI

public struct TrainingIndicatorQuickSheet: View {
    private let settings: SettingsStore
    private let engine: TrainingEngine

    @State private var draftConfig: ChartIndicatorConfig = .default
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
                VStack(alignment: .leading, spacing: 14) {
                    cardContainer(title: "主图叠加指标") {
                        MainChartIndicatorEditorSection(
                            main: draftConfig.main,
                            enabled: true,
                            scheme: effectiveScheme
                        ) { mutate in
                            updateConfig { $0.main = $0.main.mutated(by: mutate) }
                        }
                    }

                    cardContainer(title: "副图槽位（\(draftConfig.subChartCount) 个）") {
                        SettingsChartIndicatorsSubChartEditor(
                            config: draftConfig,
                            enabled: true,
                            scheme: effectiveScheme,
                            compact: true
                        ) { mutate in
                            updateConfig(mutate)
                        }
                    }
                }
                .padding(16)
            }
            .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
            .navigationTitle("看盘指标")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("恢复默认") {
                        resetToDefault()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .toastOverlay(toast.message)
            .onAppear {
                draftConfig = engine.chartIndicatorConfig.normalized()
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private extension TrainingIndicatorQuickSheet {
    var effectiveScheme: AppColorScheme {
        resolveColorScheme(displayMode: settings.settings.displayMode, traitIsDark: colorScheme == .dark)
    }

    func cardContainer<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HomeSurfaceTheme.cardBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
        )
    }

    func updateConfig(_ mutate: @Sendable (inout ChartIndicatorConfig) -> Void) {
        var next = draftConfig
        mutate(&next)
        let normalized = next.normalized()
        draftConfig = normalized
        Task {
            if let err = await ChartIndicatorSync.apply(normalized, settingsStore: settings, engine: engine) {
                presentToast(err)
            }
        }
    }

    func resetToDefault() {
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
