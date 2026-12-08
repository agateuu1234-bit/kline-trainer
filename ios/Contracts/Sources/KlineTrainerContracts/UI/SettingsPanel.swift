// ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.4.2

import SwiftUI

public struct SettingsPanelDependencies {
    public let settings: SettingsStore
    public let api: any APIClient
    public let cache: any CacheManager
    public let acceptance: DownloadAcceptanceRunner
    public let cacheService: (any CacheManagementService)?
    public let initialCacheCount: Int?

    public init(
        settings: SettingsStore,
        api: any APIClient,
        cache: any CacheManager,
        acceptance: DownloadAcceptanceRunner,
        cacheService: (any CacheManagementService)? = nil,
        initialCacheCount: Int? = nil
    ) {
        self.settings = settings
        self.api = api
        self.cache = cache
        self.acceptance = acceptance
        self.cacheService = cacheService
        self.initialCacheCount = initialCacheCount
    }
}

public struct SettingsPanelActions {
    public let onConfirmReset: () async throws -> Void
    public let onSaveAndResetInitialCapital: (Double) async throws -> Void
    public let onClose: (() -> Void)?
    public let onDataChanged: (() -> Void)?
    public let onRetryLedgerReload: (() async -> Void)?
    public let onForceResetSettings: (() async throws -> Void)?

    public init(
        onConfirmReset: @escaping () async throws -> Void,
        onSaveAndResetInitialCapital: @escaping (Double) async throws -> Void,
        onClose: (() -> Void)? = nil,
        onDataChanged: (() -> Void)? = nil,
        onRetryLedgerReload: (() async -> Void)? = nil,
        onForceResetSettings: (() async throws -> Void)? = nil
    ) {
        self.onConfirmReset = onConfirmReset
        self.onSaveAndResetInitialCapital = onSaveAndResetInitialCapital
        self.onClose = onClose
        self.onDataChanged = onDataChanged
        self.onRetryLedgerReload = onRetryLedgerReload
        self.onForceResetSettings = onForceResetSettings
    }
}

public struct SettingsPanel: View {
    private let dependencies: SettingsPanelDependencies
    private let actions: SettingsPanelActions
    private let initialRoute: SettingsRoute
    private let epochCorruptionMessage: String?

    @State private var path: [SettingsRoute]
    @State private var cacheSummaryText: String
    @State private var showResetConfirm = false
    @State private var resetErrorMessage = ""
    @State private var recoveryMessage = ""
    @State private var isRecovering = false
    @State private var toast = ToastState()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    public init(
        dependencies: SettingsPanelDependencies,
        actions: SettingsPanelActions,
        initialRoute: SettingsRoute = .root,
        epochCorruptionMessage: String? = nil
    ) {
        self.dependencies = dependencies
        self.actions = actions
        self.initialRoute = initialRoute
        self.epochCorruptionMessage = epochCorruptionMessage
        self._path = State(initialValue: initialRoute == .root ? [] : [initialRoute])
        self._cacheSummaryText = State(
            initialValue: dependencies.initialCacheCount.map { "\($0) 组" } ?? ""
        )
    }

    public init(
        settings: SettingsStore,
        api: any APIClient,
        cache: any CacheManager,
        acceptance: DownloadAcceptanceRunner,
        onConfirmReset: @escaping () async throws -> Void,
        onSaveAndResetInitialCapital: @escaping (Double) async throws -> Void
    ) {
        self.init(
            dependencies: SettingsPanelDependencies(
                settings: settings,
                api: api,
                cache: cache,
                acceptance: acceptance
            ),
            actions: SettingsPanelActions(
                onConfirmReset: onConfirmReset,
                onSaveAndResetInitialCapital: onSaveAndResetInitialCapital
            )
        )
    }

    public var body: some View {
        NavigationStack(path: $path) {
            List {
                tradingAndCapitalSection
                trainingDataSection
                appearanceSection
                systemStatusSection
            }
            #if canImport(UIKit)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle("设置")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { closeSheet() }
                }
            }
            .navigationDestination(for: SettingsRoute.self) { route in
                destinationView(for: route)
            }
        }
        .toastOverlay(toast.message)
        .onAppear {
            if let message = chartIndicatorSaveState.consumePendingFailureIfCurrent() {
                presentToast(message)
            }
        }
        .onChange(of: chartIndicatorSaveState.lastFailureToken) { _, _ in
            if let message = chartIndicatorSaveState.consumePendingFailureIfCurrent() {
                presentToast(message)
            }
        }
        .alert(SettingsPanelContent.resetConfirmTitle, isPresented: $showResetConfirm) {
            Button("取消", role: .cancel) { resetErrorMessage = "" }
            Button("重置", role: .destructive) {
                Task { await performResetCapital() }
            }
        } message: {
            Text(SettingsPanelContent.resetConfirmMessage(
                forInitialCapital: dependencies.settings.settings.initialCapital
            ))
        }
        .task(id: path.isEmpty) {
            guard path.isEmpty else { return }
            await refreshCacheSummary()
        }
    }

    private var tradingAndCapitalSection: some View {
        Section("交易与资金") {
            NavigationLink(value: SettingsRoute.capital) {
                HStack(spacing: 10) {
                    SettingsRowBadge(
                        systemName: "wallet.pass",
                        color: HomeSurfaceTheme.warningColor(for: colorScheme)
                    )
                    Text("初始资金")
                    Spacer()
                    Text("\(SettingsPanelContent.formatInitialCapitalWan(dependencies.settings.settings.initialCapital)) 万元")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink(value: SettingsRoute.commission) {
                HStack(spacing: 10) {
                    SettingsRowBadge(
                        systemName: "percent",
                        color: HomeSurfaceTheme.accentColor(for: colorScheme)
                    )
                    Text("佣金与免 5")
                    Spacer()
                    Text(commissionSummaryText)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                showResetConfirm = true
            } label: {
                HStack(spacing: 10) {
                    SettingsRowBadge(
                        systemName: "arrow.counterclockwise",
                        color: HomeSurfaceTheme.profitColor(for: colorScheme)
                    )
                    Text("重置资金")
                        .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                    Spacer()
                    Text("→ \(SettingsPanelContent.formatCapitalYuan(dependencies.settings.settings.initialCapital))")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if !resetErrorMessage.isEmpty {
                Text(resetErrorMessage)
                    .font(.caption)
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
            }
        }
    }

    private var trainingDataSection: some View {
        Section("训练数据与缓存") {
            NavigationLink(value: SettingsRoute.cache) {
                HStack(spacing: 10) {
                    SettingsRowBadge(
                        systemName: "icloud.and.arrow.down",
                        color: HomeSurfaceTheme.reviewSavedColor(for: colorScheme)
                    )
                    Text("离线缓存管理")
                    Spacer()
                    Text(cacheSummaryLabel)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink(value: SettingsRoute.server) {
                SettingsServerEntryRow(settings: dependencies.settings, api: dependencies.api)
            }
        }
    }

    private var appearanceSection: some View {
        Section("外观与偏好") {
            HStack(spacing: 10) {
                SettingsRowBadge(systemName: "paintpalette", color: .purple)
                Text("显示模式")
                Spacer(minLength: 8)
                Picker("显示模式", selection: displayModeBinding) {
                    Text("系统").tag(DisplayMode.system)
                    Text("白天").tag(DisplayMode.light)
                    Text("夜间").tag(DisplayMode.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 180)
            }
            NavigationLink(value: SettingsRoute.drawingDefaults) {
                SettingsDrawingDefaultsEntryRow(settings: dependencies.settings)
            }
            NavigationLink(value: SettingsRoute.chartIndicators) {
                SettingsChartIndicatorsEntryRow(settings: dependencies.settings)
            }
            NavigationLink(value: SettingsRoute.periodPane) {
                HStack(spacing: 10) {
                    SettingsRowBadge(
                        systemName: "timer",
                        color: HomeSurfaceTheme.accentColor(for: colorScheme)
                    )
                    Text("周期与视图")
                    Spacer()
                    Text(SettingsPeriodPaneContent.summarySubtitle(for: dependencies.settings.settings.periodPaneConfig))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    private var systemStatusSection: some View {
        SettingsPanelRecoverySection(
            hasSettingsError: dependencies.settings.loadError != nil,
            epochCorruptionMessage: epochCorruptionMessage,
            recoveryMessage: recoveryMessage,
            isRecovering: isRecovering,
            onRetry: { Task { await retrySettingsReload() } },
            onRepair: { Task { await forceResetSettings() } }
        )
    }

    @ViewBuilder
    private func destinationView(for route: SettingsRoute) -> some View {
        switch route {
        case .root:
            EmptyView()
        case .cache:
            SettingsCacheManagementView(
                api: dependencies.api,
                cache: dependencies.cache,
                acceptance: dependencies.acceptance,
                cacheService: dependencies.cacheService,
                onClose: { closeSheet() },
                onDataChanged: { handleChildDataChanged() }
            )
        case .capital:
            SettingsInitialCapitalView(
                settings: dependencies.settings,
                onSaveAndResetInitialCapital: actions.onSaveAndResetInitialCapital,
                onClose: { closeSheet() },
                onDataChanged: { handleChildDataChanged() }
            )
        case .server:
            SettingsServerView(
                settings: dependencies.settings,
                healthChecker: dependencies.api as? any BackendHealthChecking,
                onClose: { closeSheet() }
            )
        case .commission:
            SettingsCommissionView(
                settings: dependencies.settings,
                onClose: { closeSheet() },
                onDataChanged: { handleChildDataChanged() }
            )
        case .drawingDefaults:
            SettingsDrawingDefaultsView(settings: dependencies.settings)
        case .chartIndicators:
            SettingsChartIndicatorsOverviewView(settings: dependencies.settings)
        case .periodPane:
            SettingsPeriodPaneView(settings: dependencies.settings)
        }
    }
}

private extension SettingsPanel {
    var chartIndicatorSaveState: ChartIndicatorSaveState {
        ChartIndicatorSync.state(for: dependencies.settings)
    }

    var commissionSummaryText: String {
        let rate = SettingsPanelContent.formatCommissionUIInput(dependencies.settings.settings.commissionRate)
        let rule = dependencies.settings.settings.minCommissionEnabled ? "收最低5元" : "免5"
        return "万\(rate) · \(rule)"
    }

    var cacheSummaryLabel: String {
        cacheSummaryText.isEmpty ? "加载中…" : cacheSummaryText
    }

    var displayModeBinding: Binding<DisplayMode> {
        Binding(
            get: { dependencies.settings.settings.displayMode },
            set: { newMode in
                Task {
                    do {
                        try await dependencies.settings.update { $0.displayMode = newMode }
                    } catch {
                        presentToast((error as? AppError)?.userMessage ?? "请先在下方恢复本地设置")
                    }
                }
            }
        )
    }

    func refreshCacheSummary() async {
        let cacheManager = dependencies.cache
        let (count, totalBytes) = await Task.detached(priority: .utility) { [cacheManager] in
            let files = cacheManager.listAvailable()
            let bytes = files.reduce(Int64(0)) { $0 + max(0, CacheFileSizeReader.byteSize(at: $1.localURL)) }
            return (files.count, bytes)
        }.value
        cacheSummaryText = "\(count) 组 · \(CacheManagementContent.formatByteSize(totalBytes))"
    }

    func handleChildDataChanged() {
        Task { await refreshCacheSummary() }
        actions.onDataChanged?()
    }

    func performResetCapital() async {
        do {
            try await actions.onConfirmReset()
            resetErrorMessage = ""
            actions.onDataChanged?()
            presentToast("已重置当前资金")
        } catch {
            resetErrorMessage = "重置失败：\((error as? AppError)?.userMessage ?? "未知错误")"
        }
    }

    func retrySettingsReload() async {
        isRecovering = true
        defer { isRecovering = false }
        if dependencies.settings.loadError == nil, let onRetry = actions.onRetryLedgerReload {
            await onRetry()
            recoveryMessage = epochCorruptionMessage == nil ? "" : "账本轮次仍异常，可执行下方修复"
            await refreshCacheSummary()
            if epochCorruptionMessage == nil {
                presentToast("账本已恢复")
            }
            return
        }
        do {
            try await dependencies.settings.retryReload()
            if let onRetry = actions.onRetryLedgerReload {
                await onRetry()
            }
            recoveryMessage = ""
            await refreshCacheSummary()
            actions.onDataChanged?()
            presentToast("设置已恢复")
        } catch {
            recoveryMessage = "重试失败，可尝试恢复为默认设置"
        }
    }

    func forceResetSettings() async {
        isRecovering = true
        defer { isRecovering = false }
        do {
            if let onForceReset = actions.onForceResetSettings {
                try await onForceReset()
            } else {
                try await dependencies.settings.forceResetAndReload(confirmation: SettingsResetConfirmation())
            }
            recoveryMessage = ""
            await refreshCacheSummary()
            actions.onDataChanged?()
            presentToast(dependencies.settings.loadError == nil ? "已修复活跃轮次" : "已恢复为默认设置")
        } catch {
            recoveryMessage = "恢复失败：\((error as? AppError)?.userMessage ?? "未知错误")"
        }
    }

    func closeSheet() {
        if let onClose = actions.onClose {
            onClose()
        } else {
            dismiss()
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

#if DEBUG
private struct _PreviewSettingsAPIClient: APIClient, BackendHealthChecking {
    let defaultBackendEndpoint = BackendURLConfig.fallbackEndpoint
    func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
        LeaseResponse(leaseId: "preview", expiresAt: "2099-01-01T00:00:00Z", sets: [])
    }
    func downloadTrainingSet(id: Int) async throws -> URL { URL(fileURLWithPath: "/dev/null") }
    func confirmTrainingSet(id: Int, leaseId: String) async throws {}
    func checkHealth(at baseURL: URL) async throws -> BackendHealthReport {
        BackendHealthReport(status: "ok", repository: "asyncpg", latencyMs: 24, checkedURL: baseURL.appending(path: "health"))
    }
}

@MainActor
private func _previewRunner() -> DownloadAcceptanceRunner {
    DownloadAcceptanceRunner(
        api: _PreviewSettingsAPIClient(), cache: InMemoryCacheManager(),
        dbFactory: PreviewTrainingSetDBFactory(), journal: InMemoryAcceptanceJournalDAO(),
        integrity: FakeZipIntegrityVerifier(), extractor: FakeZipExtractor(),
        dataVerifier: FakeTrainingSetDataVerifier(), cleaner: FakeDownloadAcceptanceCleaner())
}

#Preview {
    SettingsPanel(
        settings: .preview(),
        api: _PreviewSettingsAPIClient(),
        cache: InMemoryCacheManager(),
        acceptance: _previewRunner(),
        onConfirmReset: {},
        onSaveAndResetInitialCapital: { _ in }
    )
}
#endif
