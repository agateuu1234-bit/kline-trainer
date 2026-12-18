// ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift
// Wave 2 顺位 11 — 生产组合根导航状态机（spec 2026-06-08 §4.3 + spec 2026-12-05 §5.1）。
// 平台无关纯逻辑（host 全测）：只依赖抽象端口，被 AppContainer(Persistence) 预建、AppRootView(Contracts) 驱动。
import Foundation
import Observation

public enum HomeLoadOutcome: Equatable, Sendable {
    case committed
    case superseded
}

public enum ActiveEpochProbeResult: Sendable {
    case valid(TrainingEpoch)
    case dbCorrupted(AppError)
    case otherError(AppError)
}

@MainActor
@Observable
public final class AppRouter {
    public enum OperationPhase: Equatable, Sendable {
        case idle
        case launchingSession
        case activeSession
        case finishingSession
        case mutatingEpoch
    }

    public enum Modal: Identifiable {
        case settings
        case history(TrainingRecord)
        case settlement(TrainingRecord)
        public var id: String {
            switch self {
            case .settings:          return "settings"
            case .history(let r):    return "history-\(r.id ?? -1)"       // TrainingRecord.id 是 Int64?；持久 record 恒有 id，?? -1 仅消插值警告
            case .settlement(let r): return "settlement-\(r.id ?? -1)"
            }
        }
    }

    public struct ActiveTraining {
        public let lifecycle: TrainingSessionLifecycle
        public init(lifecycle: TrainingSessionLifecycle) { self.lifecycle = lifecycle }
    }

    internal let coordinator: TrainingSessionCoordinator
    internal let settings: SettingsStore
    private let acceptance: DownloadAcceptanceRunner
    internal let recordRepo: any RecordRepository
    internal let pendingRepo: any PendingTrainingRepository
    internal let cache: any CacheManager

    public internal(set) var homeContent: HomeContent
    public private(set) var activeTraining: ActiveTraining?
    public var activeModal: Modal?
    public private(set) var settingsInitialRoute: SettingsRoute = .root
    public internal(set) var errorMessage: String?

    public internal(set) var operationPhase: OperationPhase = .idle
    public internal(set) var hasEpochCorruption: Bool = false
    public internal(set) var epochs: [TrainingEpoch] = []
    public internal(set) var activeEpoch: TrainingEpoch?
    public internal(set) var allRecords: [TrainingRecord] = []
    public internal(set) var analyticsScope: AnalyticsScope = .activeEpoch
    public internal(set) var isPerformingEpochMutation: Bool = false
    public internal(set) var epochActionErrorMessage: String?

    public internal(set) var isAnalyticsPresented: Bool = false
    public internal(set) var analyticsRange: AnalyticsRange = .all
    public internal(set) var analyticsContent: AnalyticsContent = .empty
    public internal(set) var isLoadingAnalytics: Bool = false
    public internal(set) var analyticsErrorMessage: String?

    internal var records: [TrainingRecord] = []
    internal var analyticsOpsByRecordId: [Int64: [TradeOperation]] = [:]
    internal var loadedAnalyticsOpRecordIds: Set<Int64> = []
    internal var analyticsLoadGeneration: UInt64 = 0
    internal var homeLoadGeneration: UInt64 = 0
    internal var hasCommittedHomeSnapshot = false
    internal var analyticsReviewMarkers: [Int64: ReviewMarker] = [:]
    internal var analyticsLoadTask: Task<Void, Never>?
    private var activeTeardownToken: UUID?
    private var didRunLaunchRecovery = false

    public init(coordinator: TrainingSessionCoordinator, settings: SettingsStore,
                acceptance: DownloadAcceptanceRunner, recordRepo: any RecordRepository,
                pendingRepo: any PendingTrainingRepository, cache: any CacheManager) {
        self.coordinator = coordinator
        self.settings = settings
        self.acceptance = acceptance
        self.recordRepo = recordRepo
        self.pendingRepo = pendingRepo
        self.cache = cache
        self.homeContent = AppRouter.emptyHome()
    }

    static func emptyHome(hasConfigError: Bool = false) -> HomeContent {
        HomeContent(
            statistics: (totalCount: 0, winCount: 0, currentCapital: 0),
            configuredCapital: 0,
            records: [],
            sessionContext: HomeSessionContext(
                hasPending: false,
                hasCachedSets: false,
                replaySlotRecordId: nil,
                reviewMarkers: [:]
            ),
            options: HomeContentOptions(hasConfigError: hasConfigError, isBalanceAvailable: false)
        )
    }

    internal func transitionToIdleAndRefreshAnalyticsIfNeeded() {
        activeTeardownToken = nil
        isPerformingEpochMutation = false
        operationPhase = .idle
        if isAnalyticsPresented {
            startAnalyticsLoad()
        }
    }

    // MARK: - Training Launch Lifecycle

    public func startTraining() async {
        guard operationPhase == .idle else { return }
        operationPhase = .launchingSession
        do {
            let engine = try await coordinator.startNewNormalSession()
            activeTraining = ActiveTraining(lifecycle: TrainingSessionLifecycle(engine: engine, coordinator: coordinator))
            operationPhase = .activeSession
        } catch {
            setLaunchError(error, route: .startNew)
            transitionToIdleAndRefreshAnalyticsIfNeeded()
        }
    }

    public func continueTraining() async {
        guard operationPhase == .idle else { return }
        operationPhase = .launchingSession
        do {
            if let engine = try await coordinator.resumePending() {
                activeTraining = ActiveTraining(lifecycle: TrainingSessionLifecycle(engine: engine, coordinator: coordinator))
                operationPhase = .activeSession
            } else {
                await loadHome()
                transitionToIdleAndRefreshAnalyticsIfNeeded()
            }
        } catch {
            setLaunchError(error, route: .resumePending)
            transitionToIdleAndRefreshAnalyticsIfNeeded()
        }
    }

    public func selectRecord(id: Int64) {
        guard operationPhase == .idle else { return }
        if let r = allRecords.first(where: { $0.id == id }) ?? records.first(where: { $0.id == id }) {
            activeModal = .history(r)
        }
    }

    public func review(id: Int64) async {
        guard operationPhase == .idle else { return }
        activeModal = nil
        operationPhase = .launchingSession
        do {
            // resume-first：总先试续复盘；返 nil（无进行中存档/竞态已清）才从头（review-redesign Task 6）。
            let engine: TrainingEngine
            if let resumed = try await coordinator.resumePendingReview(recordId: id) {
                engine = resumed
            } else {
                engine = try await coordinator.review(recordId: id)   // 从头
            }
            activeTraining = ActiveTraining(lifecycle: TrainingSessionLifecycle(engine: engine, coordinator: coordinator))
            operationPhase = .activeSession
        } catch {
            refreshHomePreservingSnapshotOnError()
            setLaunchError(error, route: .recordAction)
            transitionToIdleAndRefreshAnalyticsIfNeeded()
        }
    }

    public func replay(id: Int64) async {
        guard operationPhase == .idle else { return }
        activeModal = nil
        operationPhase = .launchingSession
        do {
            // resume-first：总先试续局；返 nil（无槽/不匹配/已验证损坏已清）才从头。
            // throw（瞬态）→ setError → 不 fresh、不覆盖槽（防丢有效暂停档）。
            let engine: TrainingEngine
            if let resumed = try await coordinator.resumePendingReplay(recordId: id) {
                engine = resumed
            } else {
                engine = try await coordinator.replay(recordId: id)   // 从头
            }
            activeTraining = ActiveTraining(lifecycle: TrainingSessionLifecycle(engine: engine, coordinator: coordinator))
            operationPhase = .activeSession
        } catch {
            refreshHomePreservingSnapshotOnError()
            setLaunchError(error, route: .recordAction)
            transitionToIdleAndRefreshAnalyticsIfNeeded()
        }
    }

    /// A7: 透传谓词，避免在 AppRootView 中暴露 private coordinator。
    public func hasResumableReplay(id: Int64) -> Bool {
        coordinator.hasResumableReplay(recordId: id)
    }

    /// Task 12: 镜像 hasResumableReplay，供 HistoryActionSheet 复盘钮文案切换。
    public func hasReviewInProgress(id: Int64) -> Bool {
        coordinator.hasReviewInProgress(recordId: id)
    }

    public func openSettings(route: SettingsRoute = .root) {
        settingsInitialRoute = route
        activeModal = .settings
    }

    public func dismissSettings() {
        if case .settings = activeModal {
            activeModal = nil
        }
    }

    public func runLaunchRecovery() async {
        guard !didRunLaunchRecovery else { return }   // 恰一次门：runner 每次全量重扫不去重，property 来自此门
        didRunLaunchRecovery = true                   // 同步置位（首次 await 前）防并发双跑
        await acceptance.retryPendingConfirmations()
        await loadHome()
    }

    // MARK: - Tokenized Training Teardown & Settlement Lifecycle

    public func beginSessionTeardown() -> UUID? {
        guard operationPhase == .activeSession || operationPhase == .launchingSession,
              activeTeardownToken == nil else {
            return nil
        }
        let token = UUID()
        activeTeardownToken = token
        operationPhase = .finishingSession
        return token
    }

    public func cancelSessionTeardown(token: UUID) {
        guard operationPhase == .finishingSession, activeTeardownToken == token else { return }
        if activeTraining != nil {
            activeTeardownToken = nil
            operationPhase = .activeSession
        } else {
            transitionToIdleAndRefreshAnalyticsIfNeeded()
        }
    }

    public func completeExitTraining(token: UUID) async {
        guard operationPhase == .finishingSession, activeTeardownToken == token else { return }
        activeTraining = nil
        await loadHome()
        transitionToIdleAndRefreshAnalyticsIfNeeded()
    }

    public func sessionEnded(recordId: Int64?, teardownToken: UUID) async {
        guard operationPhase == .finishingSession, activeTeardownToken == teardownToken else { return }
        let mode = activeTraining?.lifecycle.engine.flow.mode
        if let id = recordId {
            do {
                let record = try recordRepo.loadRecordBundle(id: id).0
                activeTeardownToken = nil
                operationPhase = .activeSession
                activeModal = .settlement(record)
            } catch {
                await activeTraining?.lifecycle.endAfterSettlement()
                setError(error)
                activeTraining = nil
                await loadHome()
                transitionToIdleAndRefreshAnalyticsIfNeeded()
            }
        } else {
            await activeTraining?.lifecycle.endAfterSettlement()
            if mode == .normal { errorMessage = "结算入账失败，请重试" }
            activeTraining = nil
            await loadHome()
            transitionToIdleAndRefreshAnalyticsIfNeeded()
        }
    }

    public func presentReplaySettlement(record: TrainingRecord, teardownToken: UUID) {
        guard operationPhase == .finishingSession, activeTeardownToken == teardownToken else { return }
        activeTeardownToken = nil
        operationPhase = .activeSession
        activeModal = .settlement(record)
    }

    public func confirmSettlement() async {
        guard let token = beginSessionTeardown() else { return }
        _ = token
        await activeTraining?.lifecycle.endAfterSettlement()
        activeModal = nil
        activeTraining = nil
        await loadHome()
        transitionToIdleAndRefreshAnalyticsIfNeeded()
    }

    @discardableResult
    public func abortTrainingFromExternalPop() async -> Bool {
        guard let training = activeTraining else { return true }
        guard let token = beginSessionTeardown() else { return false }
        do {
            if training.lifecycle.engine.flow.mode == .review {
                try await training.lifecycle.backReview(engine: training.lifecycle.engine)
            } else {
                try await training.lifecycle.back()
            }
            await completeExitTraining(token: token)
            return activeTraining == nil
        } catch {
            cancelSessionTeardown(token: token)
            setError(error)
            return false
        }
    }

    private enum MissingTrainingSetRoute {
        case startNew
        case resumePending
        case recordAction
    }

    public func clearError() { errorMessage = nil }

    func setError(_ error: Error) {
        errorMessage = (error as? AppError)?.userMessage ?? "操作失败"
    }

    private func setLaunchError(_ error: Error, route: MissingTrainingSetRoute) {
        if let appError = error as? AppError, appError == .trainingSet(.fileNotFound) {
            switch route {
            case .startNew:
                errorMessage = "本地暂无可用训练组文件，请前往离线缓存管理下载后再试"
            case .resumePending:
                errorMessage = "训练组文件缺失且原对局已保留，请前往离线缓存管理，取得匹配训练组后再试（批量下载为随机分配，不保证取回指定原文件）"
            case .recordAction:
                errorMessage = "训练组文件缺失且原记录已保留，请前往离线缓存管理，取得匹配训练组后再试（批量下载为随机分配，不保证取回指定原文件）"
            }
            return
        }
        setError(error)
    }
}

extension AppRouter: CacheManagementService {
    private struct BatchDeleteSummary: Sendable {
        let deletedCount: Int
        let failedCount: Int
        let freedBytes: Int64
    }

    public func loadCacheInventory() async -> (items: [CachedSetDisplayItem], protection: CacheProtectionState) {
        await coordinator.inspectCachedItems()
    }

    public func deleteCachedSet(_ file: TrainingSetFile) async -> CacheDeleteOutcome {
        guard activeTraining == nil else { return .blockedByActiveTraining }
        let fallbackProtection = coordinator.inspectCacheTargetProtection()
        let cacheManager = self.cache
        let outcome = await Task.detached(priority: .userInitiated) {
            if let deletionPort = cacheManager as? any CacheDeletionPort {
                do {
                    return try deletionPort.deleteCachedBinding(
                        logicalFilename: file.filename,
                        schemaVersion: file.schemaVersion,
                        expectedSha256: file.contentSha256,
                        protectionFallback: fallbackProtection
                    )
                } catch {
                    let appError = (error as? AppError)
                        ?? .internalError(module: "AppRouter", detail: String(describing: error))
                    return CacheDeleteOutcome.failed(appError)
                }
            }
            switch fallbackProtection {
            case .unknown:
                return .blockedByProtectionUnknown
            case .known(let protectedTargets):
                let target = CacheProtectedTarget(filename: file.filename, schemaVersion: file.schemaVersion)
                guard !protectedTargets.contains(target) else {
                    return .blockedByPending
                }
            }
            let freedBytes = CacheFileSizeReader.byteSize(at: file.localURL)
            do {
                try cacheManager.delete(file)
                return CacheDeleteOutcome.deleted(freedBytes: freedBytes)
            } catch {
                let appError = (error as? AppError)
                    ?? .internalError(module: "AppRouter", detail: String(describing: error))
                return CacheDeleteOutcome.failed(appError)
            }
        }.value
        if case .deleted = outcome {
            await loadHome()
        }
        return outcome
    }

    public func clearDeletableCachedSets() async -> CacheClearOutcome {
        guard activeTraining == nil else {
            return CacheClearOutcome(
                deletedCount: 0,
                skippedProtectedCount: 0,
                failedCount: 0,
                freedBytes: 0,
                blockedByActiveTraining: true
            )
        }
        let fallbackProtection = coordinator.inspectCacheTargetProtection()
        let cacheManager = self.cache
        let outcome = await Task.detached(priority: .userInitiated) {
            if let deletionPort = cacheManager as? any CacheDeletionPort {
                do {
                    return try deletionPort.clearDeletableCachedBindings(
                        protectionFallback: fallbackProtection
                    )
                } catch {
                    let count = cacheManager.listAvailable().count
                    return CacheClearOutcome(
                        deletedCount: 0,
                        skippedProtectedCount: 0,
                        failedCount: max(1, count),
                        freedBytes: 0
                    )
                }
            }
            let files = cacheManager.listAvailable()
            guard case .known(let protectedTargets) = fallbackProtection else {
                return CacheClearOutcome(
                    deletedCount: 0,
                    skippedProtectedCount: files.count,
                    failedCount: 0,
                    freedBytes: 0
                )
            }
            let deletable = files.filter {
                !protectedTargets.contains(CacheProtectedTarget(filename: $0.filename, schemaVersion: $0.schemaVersion))
            }
            let skippedCount = files.count - deletable.count
            guard !deletable.isEmpty else {
                return CacheClearOutcome(
                    deletedCount: 0,
                    skippedProtectedCount: skippedCount,
                    failedCount: 0,
                    freedBytes: 0
                )
            }
            let summary = Self.deleteBatch(deletable, using: cacheManager)
            return CacheClearOutcome(
                deletedCount: summary.deletedCount,
                skippedProtectedCount: skippedCount,
                failedCount: summary.failedCount,
                freedBytes: summary.freedBytes
            )
        }.value
        if outcome.deletedCount > 0 {
            await loadHome()
        }
        return outcome
    }

    nonisolated private static func deleteBatch(
        _ files: [TrainingSetFile],
        using cacheManager: any CacheManager
    ) -> BatchDeleteSummary {
        var deletedCount = 0
        var failedCount = 0
        var freedBytes: Int64 = 0
        for file in files {
            let size = CacheFileSizeReader.byteSize(at: file.localURL)
            do {
                try cacheManager.delete(file)
                deletedCount += 1
                freedBytes += size
            } catch {
                failedCount += 1
            }
        }
        return BatchDeleteSummary(deletedCount: deletedCount, failedCount: failedCount, freedBytes: freedBytes)
    }
}
