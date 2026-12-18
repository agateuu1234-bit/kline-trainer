// Wave 2 顺位 11 — 生产根视图薄壳（spec 2026-06-08 §4.4 + §4.4.1）。
// 不含路由逻辑：全部 delegate AppRouter；只吃 Contracts 抽象（不吃 AppContainer）。
#if canImport(UIKit)
import SwiftUI

public struct AppRootView: View {
    @State private var router: AppRouter
    @State private var lastPresentedSheetId: String?
    @State private var navPath: [AppNavigationDestination] = []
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

    private var desiredOrientationScope: AppOrientationScope {
        AppOrientationPolicy.scope(
            isTrainingActive: router.activeTraining != nil,
            isAnalyticsPresented: router.isAnalyticsPresented,
            hasActiveModal: router.activeModal != nil,
            deviceFamily: AppOrientationController.currentDeviceFamily
        )
    }

    public var body: some View {
        NavigationStack(path: $navPath) {
            homeScreen
                .navigationDestination(for: AppNavigationDestination.self) { destination in
                    destinationView(for: destination)
                }
        }
        .onAppear {
            reconcileNavPath()
            AppOrientationController.shared.apply(scope: desiredOrientationScope)
        }
        .onChange(of: desiredOrientationScope) { _, newScope in
            AppOrientationController.shared.apply(scope: newScope)
        }
        .onChange(of: router.isAnalyticsPresented) { _, _ in reconcileNavPath() }
        .onChange(of: router.activeTraining != nil) { _, isTraining in
            if !isTraining {
                AppOrientationController.shared.clearManualOverride()
            }
            reconcileNavPath()
        }
        .onChange(of: navPath) { _, newPath in handleNavPathChange(newPath) }
        .sheet(item: sheetModalBinding, onDismiss: handleSheetDismiss) { modal in
            sheetContent(for: modal)
                .background(WindowAppearanceBridge(displayMode: settings.settings.displayMode))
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
                    onReplay: {
                        let recId = record.id ?? -1
                        if router.hasResumableReplay(id: recId) {
                            Task { await router.resumeReplay(id: recId) }
                        } else {
                            Task { await router.replay(id: recId) }
                        }
                    },
                    onRestartReplay: { Task { await router.restartReplay(id: record.id ?? -1) } },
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
        .background(WindowAppearanceBridge(displayMode: settings.settings.displayMode))
    }

    private var homeScreen: some View {
        HomeView(
            content: router.homeContent,
            actions: HomeViewActions(
                primary: HomePrimaryActions(
                    onStartTraining: { Task { await router.startTraining() } },
                    onContinueTraining: { Task { await router.continueTraining() } },
                    onSelectRecord: { id in router.selectRecord(id: id) },
                    onOpenAnalytics: { router.openAnalytics() },
                    onOpenArchiveHistory: { router.openArchiveHistory() },
                    onDiscardCorruptPending: { token in Task { await router.discardCorruptPendingTraining(casToken: token) } },
                    onDiscardCorruptReplay: { token in Task { await router.discardCorruptPendingReplay(casToken: token) } }
                ),
                settings: HomeSettingsNavigationActions(
                    onOpenSettings: { router.openSettings(route: .root) },
                    onOpenCacheManagement: { router.openSettings(route: .cache) },
                    onOpenInitialCapital: { router.openSettings(route: .capital) },
                    onRecoverSettings: { router.openSettings(route: .root) }
                )
            )
        )
    }

    @ViewBuilder
    private func destinationView(for destination: AppNavigationDestination) -> some View {
        switch destination {
        case .analytics:
            AnalyticsView(
                content: router.analyticsContent,
                isLoading: router.isLoadingAnalytics,
                errorMessage: router.analyticsErrorMessage,
                actions: AnalyticsViewActions(
                    onSelectRange: { range in router.selectAnalyticsRange(range) },
                    onSelectRecord: { id in router.selectRecord(id: id) },
                    onDismiss: { router.dismissAnalytics() }
                ),
                epochPresentation: AnalyticsEpochPresentation(
                    epochs: router.epochs,
                    allRecords: router.allRecords,
                    selectedScope: router.analyticsScope,
                    reviewMarkers: router.analyticsReviewMarkers,
                    isMutating: router.isPerformingEpochMutation,
                    actionErrorMessage: router.epochActionErrorMessage
                ),
                epochActions: AnalyticsEpochActions(
                    onSelectScope: { scope in await router.selectAnalyticsScope(scope) },
                    onUpdateMetadata: { id, name, note in
                        try await router.updateEpochMetadata(id: id, customName: name, note: note)
                    },
                    onDeleteArchivedEpoch: { id in await router.deleteArchivedEpoch(id: id) },
                    onClearEpochError: { router.clearEpochActionError() }
                )
            )
        case .training:
            if let training = router.activeTraining {
                TrainingView(
                    lifecycle: training.lifecycle,
                    onExit: {},
                    onSessionEnded: { _ in },
                    onReplaySettlement: { _ in },
                    teardownHooks: TrainingTeardownHooks(
                        beginTeardown: { router.beginSessionTeardown() },
                        cancelTeardown: { token in router.cancelSessionTeardown(token: token) },
                        completeExit: { token in await router.completeExitTraining(token: token) },
                        handleSessionEnded: { id, token in
                            await router.sessionEnded(recordId: id, teardownToken: token)
                        },
                        presentReplaySettlement: { record, token in
                            router.presentReplaySettlement(record: record, teardownToken: token)
                        }
                    ),
                    isRootModalActive: router.activeModal != nil
                )
                .navigationBarBackButtonHidden(true)
            }
        }
    }

    private func reconcileNavPath() {
        let desired = AppNavigationPathReducer.desiredPath(
            isAnalyticsPresented: router.isAnalyticsPresented,
            isTrainingActive: router.activeTraining != nil
        )
        if navPath != desired {
            navPath = desired
        }
    }

    private func handleNavPathChange(_ newPath: [AppNavigationDestination]) {
        Task {
            await AppNavigationPathReducer.handlePathChange(newPath, router: router) { navPath = $0 }
        }
    }

    @ViewBuilder
    private func sheetContent(for modal: AppRouter.Modal) -> some View {
        switch modal {
        case .settlement(let record):
            SettlementView(
                record: record,
                chartSkin: settings.settings.chartSkin,
                copySanitizationMode: settings.settings.copySanitizationMode,
                onConfirm: { Task { await router.confirmSettlement() } }
            )
                .interactiveDismissDisabled(true)
                .background(SheetPreferredSizeBridge(kind: .settlement))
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
                    onDataChanged: { Task { await router.loadHome() } },
                    onRetryLedgerReload: { await router.loadHome() },
                    onForceResetSettings: { try await router.forceResetSettingsAndReload() }
                ),
                initialRoute: router.settingsInitialRoute,
                epochCorruptionMessage: router.hasEpochCorruption
                    ? "账本轮次状态损坏，仅修复活跃轮次，保留个人偏好与服务器配置"
                    : nil
            )
            .background(
                SheetPreferredSizeBridge(
                    kind: router.settingsInitialRoute == .cache ? .cacheManagement : .settings
                )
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
        if let dismissedId, dismissedId.hasPrefix("settlement-"), router.activeTraining != nil {
            Task { await router.confirmSettlement() }
            return
        }
        if HistoryDialogPresentation.shouldReloadHomeOnSheetDismiss(dismissedModalId: dismissedId) {
            Task { await router.loadHome() }
        }
    }
}
#endif
