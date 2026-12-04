// Wave 2 顺位 11 — 生产根视图薄壳（spec 2026-06-08 §4.4 + §4.4.1）。
// 不含路由逻辑：全部 delegate AppRouter；只吃 Contracts 抽象（不吃 AppContainer）。
#if canImport(UIKit)
import SwiftUI

public struct AppRootView: View {
    @State private var router: AppRouter
    @State private var lastPresentedSheetId: String?
    private let settings: SettingsStore
    private let api: any APIClient
    private let cache: any CacheManager
    private let acceptance: DownloadAcceptanceRunner

    public init(
        router: AppRouter,
        settings: SettingsStore,
        api: any APIClient,
        cache: any CacheManager,
        acceptance: DownloadAcceptanceRunner
    ) {
        self._router = State(initialValue: router)
        self.settings = settings
        self.api = api
        self.cache = cache
        self.acceptance = acceptance
    }

    private var trainingBinding: Binding<Bool> {
        Binding(
            get: { router.activeTraining != nil },
            set: { if !$0 { Task { await router.exitTraining() } } }
        )
    }

    private var sheetModalBinding: Binding<AppRouter.Modal?> {
        Binding(
            get: { HistoryDialogPresentation.sheetItem(for: router.activeModal) },
            set: { newValue in
                guard HistoryDialogPresentation.sheetDismissMayApply(current: router.activeModal) else { return }
                router.activeModal = newValue
            }
        )
    }

    private var isHistoryPresented: Bool {
        HistoryDialogPresentation.isHistoryPresented(router.activeModal)
    }

    private var preferredColorScheme: ColorScheme? {
        displayModePrefersDark(settings.settings.displayMode).map { $0 ? .dark : .light }
    }

    public var body: some View {
        NavigationStack {
            HomeView(
                content: router.homeContent,
                actions: HomeViewActions(
                    primary: HomePrimaryActions(
                        onStartTraining: { Task { await router.startTraining() } },
                        onContinueTraining: { Task { await router.continueTraining() } },
                        onSelectRecord: { id in router.selectRecord(id: id) }
                    ),
                    settings: HomeSettingsNavigationActions(
                        onOpenSettings: { router.openSettings(route: .root) },
                        onOpenCacheManagement: { router.openSettings(route: .cache) },
                        onOpenInitialCapital: { router.openSettings(route: .capital) },
                        onRecoverSettings: { router.openSettings(route: .root) }
                    )
                )
            )
            .navigationDestination(isPresented: trainingBinding) {
                if let training = router.activeTraining {
                    TrainingView(
                        lifecycle: training.lifecycle,
                        onExit: { Task { await router.exitTraining() } },
                        onSessionEnded: { id in Task { await router.sessionEnded(recordId: id) } },
                        onReplaySettlement: { record in router.presentReplaySettlement(record: record) }
                    )
                    .navigationBarBackButtonHidden(true)
                }
            }
        }
        .sheet(item: sheetModalBinding, onDismiss: handleSheetDismiss) { modal in
            sheetContent(for: modal)
                .preferredColorScheme(preferredColorScheme)
                .onAppear { lastPresentedSheetId = modal.id }
        }
        .onChange(of: HistoryDialogPresentation.sheetItem(for: router.activeModal)?.id) { _, newId in
            if let newId {
                lastPresentedSheetId = newId
            }
        }
        .overlay {
            if case .history(let record) = router.activeModal {
                HistoryActionSheet(
                    record: record,
                    hasResumableReplay: router.hasResumableReplay(id: record.id ?? -1),
                    hasReviewInProgress: router.hasReviewInProgress(id: record.id ?? -1),
                    onReview: { Task { await router.review(id: record.id ?? -1) } },
                    onReplay: { Task { await router.replay(id: record.id ?? -1) } },
                    onCancel: { router.activeModal = nil }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isHistoryPresented)
        .alert(
            "出错了",
            isPresented: Binding(
                get: { router.errorMessage != nil },
                set: { if !$0 { router.clearError() } }
            )
        ) {
            Button("好", role: .cancel) { router.clearError() }
        } message: {
            Text(router.errorMessage ?? "")
        }
        .task { await router.runLaunchRecovery() }
        .preferredColorScheme(preferredColorScheme)
    }

    @ViewBuilder
    private func sheetContent(for modal: AppRouter.Modal) -> some View {
        switch modal {
        case .settlement(let record):
            SettlementView(record: record, onConfirm: { Task { await router.confirmSettlement() } })
        case .settings:
            SettingsPanel(
                dependencies: SettingsPanelDependencies(
                    settings: settings,
                    api: api,
                    cache: cache,
                    acceptance: acceptance,
                    cacheService: router,
                    initialCacheCount: router.homeContent.availableCacheCount
                ),
                actions: SettingsPanelActions(
                    onConfirmReset: {
                        try await router.resetAllProgressAndReload()
                        router.dismissSettings()
                    },
                    onSaveAndResetInitialCapital: { capital in
                        try await router.updateInitialCapitalAndResetAndReload(capital)
                        router.dismissSettings()
                    },
                    onClose: { router.dismissSettings() },
                    onDataChanged: { Task { await router.loadHome() } }
                ),
                initialRoute: router.settingsInitialRoute
            )
        case .history:
            EmptyView()
                .onAppear {
                    assertionFailure("sheetModalBinding 必须把 .history 滤出共享 sheet")
                }
        }
    }

    private func handleSheetDismiss() {
        let dismissedId = lastPresentedSheetId
        lastPresentedSheetId = nil
        if HistoryDialogPresentation.shouldReloadHomeOnSheetDismiss(dismissedModalId: dismissedId) {
            Task { await router.loadHome() }
        }
    }
}
#endif
