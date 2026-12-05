// Wave 2 顺位 11 — 生产组合根导航状态机（spec 2026-06-08 §4.3）。
// 平台无关纯逻辑（host 全测）：只依赖抽象端口，被 AppContainer(Persistence) 预建、AppRootView(Contracts) 驱动。
import Foundation
import Observation

@MainActor
@Observable
public final class AppRouter {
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

    private let coordinator: TrainingSessionCoordinator
    private let settings: SettingsStore
    private let acceptance: DownloadAcceptanceRunner
    internal let recordRepo: any RecordRepository
    private let pendingRepo: any PendingTrainingRepository
    private let cache: any CacheManager

    public private(set) var homeContent: HomeContent
    public private(set) var activeTraining: ActiveTraining?
    public var activeModal: Modal?
    public private(set) var settingsInitialRoute: SettingsRoute = .root
    public private(set) var errorMessage: String?

    public internal(set) var isAnalyticsPresented: Bool = false
    public internal(set) var analyticsRange: AnalyticsRange = .all
    public internal(set) var analyticsContent: AnalyticsContent = .empty
    public internal(set) var isLoadingAnalytics: Bool = false
    public internal(set) var analyticsErrorMessage: String?

    internal var records: [TrainingRecord] = []
    internal var analyticsOpsByRecordId: [Int64: [TradeOperation]] = [:]
    internal var analyticsLoadGeneration: UInt64 = 0
    internal var analyticsReviewMarkers: [Int64: ReviewMarker] = [:]
    internal var analyticsLoadTask: Task<Void, Never>?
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

    static func emptyHome() -> HomeContent {
        HomeContent(statistics: (totalCount: 0, winCount: 0, currentCapital: 0),
                    configuredCapital: 0, records: [], hasPending: false, hasCachedSets: false,
                    replaySlotRecordId: nil, reviewMarkers: [:])
    }

    private func buildHomeSnapshot(
        throwingOnAuxiliaryReadError: Bool = false,
        availableCacheCount: Int? = nil
    ) throws -> ([TrainingRecord], HomeContent, [Int64: ReviewMarker]) {
        let recs = try recordRepo.listRecords(limit: nil)
        let stats = try recordRepo.statistics()
        let hasPending = (try pendingRepo.loadPending()) != nil
        let cacheCount = availableCacheCount ?? cache.listAvailable().count
        let reviewMarkers: [Int64: ReviewMarker]
        let replaySlotId: Int64?
        if throwingOnAuxiliaryReadError {
            reviewMarkers = try coordinator.loadReviewMarkersThrowing()
            replaySlotId = try coordinator.replaySlotRecordIdThrowing()
        } else {
            reviewMarkers = coordinator.loadReviewMarkers()
            replaySlotId = coordinator.replaySlotRecordId()
        }
        let sessionContext = HomeSessionContext(
            hasPending: hasPending,
            hasCachedSets: cacheCount > 0,
            replaySlotRecordId: replaySlotId,
            reviewMarkers: reviewMarkers
        )
        let options = HomeContentOptions(
            initialCapital: settings.settings.initialCapital,
            availableCacheCount: cacheCount,
            hasConfigError: settings.loadError != nil
        )
        let content = HomeContent(
            statistics: stats,
            configuredCapital: settings.settings.totalCapital,
            records: recs,
            sessionContext: sessionContext,
            options: options
        )
        return (recs, content, reviewMarkers)
    }

    private func refreshHomePreservingSnapshotOnError() {
        guard let (recs, content, markers) = try? buildHomeSnapshot(throwingOnAuxiliaryReadError: true) else { return }
        self.records = recs
        self.analyticsReviewMarkers = markers
        self.homeContent = content
    }

    public func loadHome() async {
        do {
            let cacheManager = self.cache
            let availableCount = await Task.detached(priority: .userInitiated) { [cacheManager] in
                cacheManager.listAvailable().count
            }.value
            let (recs, content, markers) = try buildHomeSnapshot(availableCacheCount: availableCount)
            self.records = recs
            self.analyticsReviewMarkers = markers
            self.homeContent = content
            refreshAnalyticsIfNeeded()
        } catch {
            self.records = []
            self.analyticsReviewMarkers = [:]
            self.homeContent = AppRouter.emptyHome()
            setError(error)
        }
    }

    public func startTraining() async {
        do {
            let engine = try await coordinator.startNewNormalSession()
            activeTraining = ActiveTraining(lifecycle: TrainingSessionLifecycle(engine: engine, coordinator: coordinator))
        } catch { setError(error) }
    }

    public func continueTraining() async {
        do {
            if let engine = try await coordinator.resumePending() {
                activeTraining = ActiveTraining(lifecycle: TrainingSessionLifecycle(engine: engine, coordinator: coordinator))
            } else {
                await loadHome()
            }
        } catch { setError(error) }
    }

    public func selectRecord(id: Int64) {
        if let r = records.first(where: { $0.id == id }) { activeModal = .history(r) }
    }

    public func review(id: Int64) async {
        activeModal = nil
        do {
            // resume-first：总先试续复盘；返 nil（无进行中存档/竞态已清）才从头（review-redesign Task 6）。
            let engine: TrainingEngine
            if let resumed = try await coordinator.resumePendingReview(recordId: id) {
                engine = resumed
            } else {
                engine = try await coordinator.review(recordId: id)   // 从头
            }
            activeTraining = ActiveTraining(lifecycle: TrainingSessionLifecycle(engine: engine, coordinator: coordinator))
        } catch {
            refreshHomePreservingSnapshotOnError()
            setError(error)
        }
    }

    public func replay(id: Int64) async {
        activeModal = nil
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
        } catch {
            refreshHomePreservingSnapshotOnError()
            setError(error)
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

    public func exitTraining() async {
        activeTraining = nil            // 经 TrainingView「返回」按钮触发，其 lifecycle.back() 已 saveProgress+endSession；此处不再 endSession 防双调
        await loadHome()
    }

    public func runLaunchRecovery() async {
        guard !didRunLaunchRecovery else { return }   // 恰一次门：runner 每次全量重扫不去重，property 来自此门
        didRunLaunchRecovery = true                   // 同步置位（首次 await 前）防并发双跑
        await acceptance.retryPendingConfirmations()
        await loadHome()
    }

    public func sessionEnded(recordId: Int64?) async {
        let mode = activeTraining?.lifecycle.engine.flow.mode
        if let id = recordId {
            // Normal 正常结束：结算窗（reader 在结算期间保持开，confirm 时才关）
            do {
                let record = try recordRepo.loadRecordBundle(id: id).0
                activeModal = .settlement(record)
            } catch {
                await activeTraining?.lifecycle.endAfterSettlement()   // 取 record 失败也须关 reader
                setError(error); activeTraining = nil; await loadHome()
            }
        } else {
            // recordId==nil：防御性兜底分支。自 Wave 3 顺位 8 起，**replay 结束改经 onReplaySettlement →
            // presentReplaySettlement 走结算窗**（RFC §4.5），不再经此 nil 路径；replay-nil 仅在
            // TrainingView.routeEndOfSession 的不可达 catch 兜底时到达。normal finalize 失败自 Wave 3 10a 起
            // 亦不再走此路径（TrainingView 失败保留 + 重试/放弃，§4.7a）；两者均保留作防御性守卫，
            // 并由 AppRouterTests.sessionEnded_normalNilError 单测覆盖（直接注入 nil 验 errorMessage）；
            // 若生产回归命中本路径则说明 §4.7a 调用链有漏洞。
            await activeTraining?.lifecycle.endAfterSettlement()
            if mode == .normal { errorMessage = "结算入账失败，请重试" }   // replay 不报错（正常 retreat）
            activeTraining = nil
            await loadHome()
        }
    }

    public func confirmSettlement() async {
        await activeTraining?.lifecycle.endAfterSettlement()
        activeModal = nil
        activeTraining = nil
        await loadHome()
    }

    /// 顺位 8（RFC §4.5）：replay 结束的**非持久化**结算窗。caller（TrainingView）已强平 + 经
    /// `lifecycle.replaySettlementRecord()` 取 in-memory payload（`coordinator.replaySettlementPayload`，
    /// 不写 record / 不触 pending）→ 此处仅设 `.settlement` modal。确认复用 `confirmSettlement()`
    /// （`endAfterSettlement`→`endSession` 关 reader，无持久化）。replay 不计入统计、pending 不动。
    public func presentReplaySettlement(record: TrainingRecord) {
        activeModal = .settlement(record)
    }

    /// RFC-A R-plan-7-1：重置资金后立即重建 homeContent，使主页当权威资金即时可见。
    /// settings.resetAllProgress（保留记录 + 清 pending + 置为用户配置的 initialCapital） +
    /// loadHome（用新 settings.totalCapital 重建 homeContent）。
    public func resetAllProgressAndReload() async throws {
        try await settings.resetAllProgress()
        await loadHome()
    }

    /// 保存自定义初始资金、同步重置当前资金后立即重建 homeContent（保留历史记录）。
    public func updateInitialCapitalAndResetAndReload(_ capital: Double) async throws {
        try await settings.updateInitialCapitalAndReset(to: capital)
        await loadHome()
    }

    public func clearError() { errorMessage = nil }

    func setError(_ error: Error) {
        errorMessage = (error as? AppError)?.userMessage ?? "操作失败"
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
        switch coordinator.inspectCacheProtection() {
        case .unknown:
            return .blockedByProtectionUnknown
        case .known(let protectedFilenames):
            guard !protectedFilenames.contains(file.filename) else {
                return .blockedByPending
            }
        }
        let cacheManager = self.cache
        let outcome = await Task.detached(priority: .userInitiated) {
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
        let cacheManager = self.cache
        let files = await Task.detached(priority: .userInitiated) { [cacheManager] in
            cacheManager.listAvailable()
        }.value
        guard activeTraining == nil else {
            return CacheClearOutcome(
                deletedCount: 0,
                skippedProtectedCount: 0,
                failedCount: 0,
                freedBytes: 0,
                blockedByActiveTraining: true
            )
        }
        guard case .known(let protectedFilenames) = coordinator.inspectCacheProtection() else {
            return CacheClearOutcome(
                deletedCount: 0,
                skippedProtectedCount: files.count,
                failedCount: 0,
                freedBytes: 0
            )
        }
        let deletable = files.filter { !protectedFilenames.contains($0.filename) }
        let skippedCount = files.count - deletable.count
        guard !deletable.isEmpty else {
            return CacheClearOutcome(
                deletedCount: 0,
                skippedProtectedCount: skippedCount,
                failedCount: 0,
                freedBytes: 0
            )
        }
        let summary = await Task.detached(priority: .userInitiated) {
            Self.deleteBatch(deletable, using: cacheManager)
        }.value
        if summary.deletedCount > 0 {
            await loadHome()
        }
        return CacheClearOutcome(
            deletedCount: summary.deletedCount,
            skippedProtectedCount: skippedCount,
            failedCount: summary.failedCount,
            freedBytes: summary.freedBytes
        )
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
