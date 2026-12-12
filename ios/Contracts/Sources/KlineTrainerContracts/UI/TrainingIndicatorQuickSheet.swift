import SwiftUI

/// 训练内页看盘指标快捷浮层：承载共用概览内容并挂载独立 NavigationStack 与面板尺寸。
public struct TrainingIndicatorQuickSheet: View {
    private let settings: SettingsStore
    private let engine: TrainingEngine

    @State private var toast = ToastState()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var sheetDetents: Set<PresentationDetent> {
        if horizontalSizeClass == .regular && AppOrientationController.currentDeviceFamily == .padOrDesktop {
            return [.large]
        }
        return verticalSizeClass == .compact ? [.large] : [.medium, .large]
    }

    private var saveState: ChartIndicatorSaveState {
        ChartIndicatorSync.state(for: settings)
    }

    public init(settings: SettingsStore, engine: TrainingEngine) {
        self.settings = settings
        self.engine = engine
    }

    public var body: some View {
        NavigationStack {
            ChartIndicatorsOverviewContent(
                settings: settings,
                engine: engine,
                onDismiss: { dismiss() }
            )
        }
        .toastOverlay(toast.message)
        .onAppear {
            if let message = saveState.consumePendingFailureIfCurrent() {
                presentToast(message)
            }
        }
        .onChange(of: saveState.lastFailureToken) { _, _ in
            if let message = saveState.consumePendingFailureIfCurrent() {
                presentToast(message)
            }
        }
        .applyAdaptiveSheetDetents(
            sheetDetents,
            deviceFamily: AppOrientationController.currentDeviceFamily
        )
        #if canImport(UIKit)
        .background(SheetPreferredSizeBridge(kind: .indicatorQuick))
        #endif
    }

    private func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}
