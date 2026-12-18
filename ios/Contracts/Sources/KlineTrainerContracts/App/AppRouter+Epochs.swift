// ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Epochs.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §5.1
//
// 资金轮次、代际隔离首页加载、单事务无阻断逃生、定向修复与存档维护。

import Foundation

public extension AppRouter {
    internal var epochRepo: (any EpochRepository)? {
        recordRepo as? any EpochRepository
    }

    nonisolated static func probeActiveEpoch(using repo: any EpochRepository) -> ActiveEpochProbeResult {
        do {
            let active = try repo.activeEpoch()
            _ = try repo.listEpochs()
            return .valid(active)
        } catch let err as AppError {
            if case .persistence(.dbCorrupted) = err {
                return .dbCorrupted(err)
            }
            return .otherError(err)
        } catch {
            return .otherError(.persistence(.ioError(error.localizedDescription)))
        }
    }

    func loadHome() async {
        do {
            _ = try await performLoadHome()
        } catch {
            setError(error)
        }
    }

    internal func performLoadHome(preserveSnapshotOnFailure: Bool = false) async throws -> HomeLoadOutcome {
        homeLoadGeneration &+= 1
        let gen = homeLoadGeneration
        let cacheManager = self.cache

        guard let repo = epochRepo else {
            return try await performLegacyLoadHome(
                generation: gen,
                cacheManager: cacheManager,
                preserveSnapshotOnFailure: preserveSnapshotOnFailure
            )
        }

        let (readResult, availableCount) = await Task.detached(priority: .userInitiated) {
            Self.loadEpochSnapshotDetached(repo: repo, cacheManager: cacheManager)
        }.value

        guard gen == homeLoadGeneration else { return .superseded }

        switch readResult {
        case .loaded(let snapshot):
            applyLoadedHomeSnapshot(snapshot, availableCount: availableCount)
            return .committed
        case .failed(let error, let probe):
            let epochCorrupt: Bool
            if case .dbCorrupted = probe {
                epochCorrupt = true
            } else {
                epochCorrupt = false
            }
            hasEpochCorruption = epochCorrupt
            let shouldPreserve = preserveSnapshotOnFailure || (!epochCorrupt && hasCommittedHomeSnapshot)
            if !shouldPreserve {
                records = []
                analyticsReviewMarkers = [:]
                homeContent = AppRouter.emptyHome(hasConfigError: settings.loadError != nil || epochCorrupt)
            }
            throw error
        }
    }

    func updateEpochMetadata(id: Int64, customName: String?, note: String?) async throws {
        guard operationPhase == .idle else {
            throw AppError.internalError(module: "P4-Epoch", detail: "busy operation phase")
        }
        guard let repo = epochRepo else { return }
        operationPhase = .mutatingEpoch
        isPerformingEpochMutation = true
        epochActionErrorMessage = nil
        defer { transitionToIdleAndRefreshAnalyticsIfNeeded() }

        let updated = try await Task.detached(priority: .userInitiated) {
            try repo.updateEpochMetadata(id: id, customName: customName, note: note)
        }.value
        if let idx = epochs.firstIndex(where: { $0.id == updated.id }) {
            epochs[idx] = updated
        }
        if activeEpoch?.id == updated.id {
            activeEpoch = updated
        }
        applyOptimisticArchivedCountToHome()
        do {
            _ = try await performLoadHome(preserveSnapshotOnFailure: true)
        } catch {
            epochActionErrorMessage = "已保存期次信息，但刷新账本失败：\((error as? AppError)?.userMessage ?? "请重试")"
        }
    }

    func deleteArchivedEpoch(id: Int64) async {
        guard operationPhase == .idle, activeTraining == nil else { return }
        guard let repo = epochRepo else { return }
        guard activeEpoch?.id != id else {
            epochActionErrorMessage = "无法删除当前进行中轮次"
            return
        }

        operationPhase = .mutatingEpoch
        isPerformingEpochMutation = true
        epochActionErrorMessage = nil
        homeLoadGeneration &+= 1
        cancelAnalyticsLoadAndResetSpinner()
        if case .history(let modalRec) = activeModal, modalRec.epochId == id {
            activeModal = nil
        }
        defer { transitionToIdleAndRefreshAnalyticsIfNeeded() }

        do {
            try await Task.detached(priority: .userInitiated) {
                try repo.deleteArchivedEpoch(id: id)
            }.value
        } catch {
            epochActionErrorMessage = (error as? AppError)?.userMessage ?? "删除历史存档失败"
            return
        }
        cancelAnalyticsLoadAndResetSpinner()
        pruneDeletedEpochState(id: id)
        if case .epoch(let sel) = analyticsScope, sel == id {
            analyticsScope = .activeEpoch
            analyticsRange = .all
        }
        rebuildAnalyticsSnapshot()
        applyOptimisticArchivedCountToHome()
        await convergeCacheCapacityIfNeeded()
        do {
            _ = try await performLoadHome(preserveSnapshotOnFailure: true)
        } catch {
            epochActionErrorMessage = "已删除历史存档，但刷新账本失败：\((error as? AppError)?.userMessage ?? "请重试")"
        }
    }

    func resetAllProgressAndReload() async throws {
        guard operationPhase == .idle else {
            throw AppError.internalError(module: "P4-Epoch", detail: "busy operation phase")
        }
        operationPhase = .mutatingEpoch
        isPerformingEpochMutation = true
        epochActionErrorMessage = nil
        defer { transitionToIdleAndRefreshAnalyticsIfNeeded() }

        try await settings.resetAllProgress()
        hasCommittedHomeSnapshot = false
        activeModal = nil
        analyticsScope = .activeEpoch
        analyticsRange = .all
        await convergeCacheCapacityIfNeeded()
        _ = try await performLoadHome()
    }

    func updateInitialCapitalAndResetAndReload(_ capital: Double) async throws {
        guard operationPhase == .idle else {
            throw AppError.internalError(module: "P4-Epoch", detail: "busy operation phase")
        }
        operationPhase = .mutatingEpoch
        isPerformingEpochMutation = true
        epochActionErrorMessage = nil
        defer { transitionToIdleAndRefreshAnalyticsIfNeeded() }

        try await settings.updateInitialCapitalAndReset(to: capital)
        hasCommittedHomeSnapshot = false
        activeModal = nil
        analyticsScope = .activeEpoch
        analyticsRange = .all
        await convergeCacheCapacityIfNeeded()
        _ = try await performLoadHome()
    }

    func forceResetSettingsAndReload() async throws {
        guard operationPhase == .idle else {
            throw AppError.internalError(module: "P4-Epoch", detail: "busy operation phase")
        }
        operationPhase = .mutatingEpoch
        isPerformingEpochMutation = true
        epochActionErrorMessage = nil
        defer { transitionToIdleAndRefreshAnalyticsIfNeeded() }

        if settings.loadError != nil {
            try await settings.forceResetAndReload(confirmation: SettingsResetConfirmation())
            hasCommittedHomeSnapshot = false
            await convergeCacheCapacityIfNeeded()
            guard try await performLoadHome() == .committed else {
                throw AppError.internalError(module: "P4-Epoch", detail: "post-reset reload superseded")
            }
            return
        }

        guard hasEpochCorruption, let repo = epochRepo else { return }

        let preOutcome: HomeLoadOutcome?
        do {
            preOutcome = try await performLoadHome()
        } catch let err {
            if case .persistence(.dbCorrupted) = err as? AppError, hasEpochCorruption {
                preOutcome = nil
            } else {
                throw err
            }
        }

        if let preOutcome {
            if preOutcome == .superseded {
                throw AppError.internalError(module: "P4-Epoch", detail: "pre-repair reload superseded")
            }
            return
        }

        try await settings.serializeLedgerMutation {
            try repo.repairActiveEpochPreservingSettings()
            return try repo.activeBalance()
        }
        hasCommittedHomeSnapshot = false
        analyticsScope = .activeEpoch
        analyticsRange = .all
        await convergeCacheCapacityIfNeeded()
        let postOutcome = try await performLoadHome()
        guard postOutcome == .committed else {
            throw AppError.internalError(module: "P4-Epoch", detail: "post-repair reload superseded")
        }
    }

    private func convergeCacheCapacityIfNeeded() async {
        let cacheManager = self.cache
        await Task.detached(priority: .userInitiated) {
            try? (cacheManager as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
        }.value
    }

    func clearEpochActionError() {
        epochActionErrorMessage = nil
    }
}

// MARK: - Internal Helpers

extension AppRouter {
    private enum DetachedReadResult: Sendable {
        case loaded(EpochLedgerSnapshot)
        case failed(error: Error, probe: ActiveEpochProbeResult?)
    }

    nonisolated private static func loadEpochSnapshotDetached(
        repo: any EpochRepository,
        cacheManager: any CacheManager
    ) -> (DetachedReadResult, Int) {
        let count = cacheManager.listAvailable().count
        do {
            let snapshot = try repo.loadLedgerSnapshot()
            return (.loaded(snapshot), count)
        } catch let error as AppError {
            if case .persistence(.dbCorrupted) = error {
                let probe = probeActiveEpoch(using: repo)
                if case .valid = probe {
                    do {
                        return (.loaded(try repo.loadLedgerSnapshotIgnoringPending()), count)
                    } catch let innerError {
                        return (.failed(error: innerError, probe: probe), count)
                    }
                }
                return (.failed(error: error, probe: probe), count)
            }
            return (.failed(error: error, probe: nil), count)
        } catch {
            return (.failed(error: error, probe: nil), count)
        }
    }

    private func performLegacyLoadHome(
        generation: UInt64,
        cacheManager: any CacheManager,
        preserveSnapshotOnFailure: Bool = false
    ) async throws -> HomeLoadOutcome {
        let availableCount = await Task.detached(priority: .userInitiated) { [cacheManager] in
            cacheManager.listAvailable().count
        }.value
        guard generation == homeLoadGeneration else { return .superseded }

        do {
            let recs = try recordRepo.listRecords(limit: nil)
            let stats = try recordRepo.statistics()
            let hasPending = (try pendingRepo.loadPending()) != nil
            let reviewMarkers = coordinator.loadReviewMarkers()
            let replaySlotId = coordinator.replaySlotRecordId()
            let virtualEpoch = TrainingEpoch(
                id: 0, epochNumber: 1,
                initialCapital: settings.settings.initialCapital,
                startedAt: 0, status: .active
            )
            let snapshot = EpochLedgerSnapshot(
                epochs: [virtualEpoch],
                activeEpoch: virtualEpoch,
                activeRecords: recs,
                activeStatistics: EpochStatistics(
                    totalCount: stats.totalCount,
                    winCount: stats.winCount,
                    currentCapital: settings.settings.totalCapital
                ),
                allRecords: recs,
                auxiliary: EpochAuxiliaryContext(
                    hasPending: hasPending,
                    reviewMarkers: reviewMarkers,
                    replaySlotRecordId: replaySlotId
                )
            )
            applyLoadedHomeSnapshot(snapshot, availableCount: availableCount)
            return .committed
        } catch {
            hasEpochCorruption = false
            if !preserveSnapshotOnFailure {
                records = []
                analyticsReviewMarkers = [:]
                homeContent = AppRouter.emptyHome(hasConfigError: settings.loadError != nil)
            }
            throw error
        }
    }

    private func applyLoadedHomeSnapshot(_ snapshot: EpochLedgerSnapshot, availableCount: Int) {
        hasCommittedHomeSnapshot = true
        hasEpochCorruption = false
        epochs = snapshot.epochs
        activeEpoch = snapshot.activeEpoch
        records = snapshot.activeRecords
        allRecords = snapshot.allRecords
        analyticsReviewMarkers = snapshot.auxiliary.reviewMarkers
        settings.refreshTotalCapital(snapshot.activeStatistics.currentCapital)

        let archivedCount = snapshot.epochs.filter { !$0.isActive }.count
        let sessionContext = HomeSessionContext(
            hasPending: snapshot.auxiliary.hasPending,
            hasCachedSets: availableCount > 0,
            replaySlotRecordId: snapshot.auxiliary.replaySlotRecordId,
            reviewMarkers: snapshot.auxiliary.reviewMarkers
        )
        let options = HomeContentOptions(
            initialCapital: snapshot.activeEpoch.initialCapital,
            availableCacheCount: availableCount,
            hasConfigError: settings.loadError != nil,
            activeEpochTitle: snapshot.activeEpoch.displayName,
            archivedEpochCount: archivedCount
        )
        homeContent = HomeContent(
            statistics: (
                totalCount: snapshot.activeStatistics.totalCount,
                winCount: snapshot.activeStatistics.winCount,
                currentCapital: snapshot.activeStatistics.currentCapital
            ),
            configuredCapital: snapshot.activeStatistics.currentCapital,
            records: snapshot.activeRecords,
            sessionContext: sessionContext,
            options: options
        )
        refreshAnalyticsIfNeeded()
    }

    internal func refreshHomePreservingSnapshotOnError() {
        if let active = activeEpoch, let repo = epochRepo {
            let loaded: [TrainingRecord]
            let hasPending: Bool
            let reviewMarkers: [Int64: ReviewMarker]
            let replaySlotId: Int64?
            let bal: Double
            do {
                loaded = try repo.listRecords(epochId: active.id, limit: nil)
                hasPending = try pendingRepo.loadPending() != nil
                reviewMarkers = try coordinator.loadReviewMarkersThrowing()
                replaySlotId = try coordinator.replaySlotRecordIdThrowing()
                bal = try repo.activeBalance()
            } catch {
                return
            }
            let cacheCount = cache.listAvailable().count
            let wins = loaded.filter { $0.profit > 0 }.count
            self.records = loaded
            self.analyticsReviewMarkers = reviewMarkers
            self.homeContent = HomeContent(
                statistics: (totalCount: loaded.count, winCount: wins, currentCapital: bal),
                configuredCapital: bal,
                records: loaded,
                sessionContext: HomeSessionContext(
                    hasPending: hasPending, hasCachedSets: cacheCount > 0,
                    replaySlotRecordId: replaySlotId, reviewMarkers: reviewMarkers
                ),
                options: HomeContentOptions(
                    initialCapital: active.initialCapital, availableCacheCount: cacheCount,
                    hasConfigError: settings.loadError != nil || hasEpochCorruption,
                    activeEpochTitle: active.displayName,
                    archivedEpochCount: epochs.filter { !$0.isActive }.count
                )
            )
            return
        }
        let hasPending: Bool
        let recs: [TrainingRecord]
        let stats: (totalCount: Int, winCount: Int, currentCapital: Double)
        let reviewMarkers: [Int64: ReviewMarker]
        let replaySlotId: Int64?
        do {
            hasPending = try pendingRepo.loadPending() != nil
            recs = try recordRepo.listRecords(limit: nil)
            stats = try recordRepo.statistics()
            reviewMarkers = try coordinator.loadReviewMarkersThrowing()
            replaySlotId = try coordinator.replaySlotRecordIdThrowing()
        } catch {
            return
        }
        let cacheCount = cache.listAvailable().count
        self.records = recs
        self.analyticsReviewMarkers = reviewMarkers
        self.homeContent = HomeContent(
            statistics: stats,
            configuredCapital: settings.settings.totalCapital,
            records: recs,
            sessionContext: HomeSessionContext(
                hasPending: hasPending, hasCachedSets: cacheCount > 0,
                replaySlotRecordId: replaySlotId, reviewMarkers: reviewMarkers
            ),
            options: HomeContentOptions(
                initialCapital: settings.settings.initialCapital,
                availableCacheCount: cacheCount,
                hasConfigError: settings.loadError != nil
            )
        )
    }

    private func pruneDeletedEpochState(id: Int64) {
        let deletedIds = Set(allRecords.filter { $0.epochId == id }.compactMap(\.id))
        epochs.removeAll { $0.id == id }
        allRecords.removeAll { $0.epochId == id }
        for rid in deletedIds {
            analyticsOpsByRecordId.removeValue(forKey: rid)
            analyticsReviewMarkers.removeValue(forKey: rid)
            loadedAnalyticsOpRecordIds.remove(rid)
        }
    }

    private func applyOptimisticArchivedCountToHome() {
        let archivedCount = epochs.filter { !$0.isActive }.count
        let preservedReplayId = homeContent.rows.first(where: \.replayInProgress)?.id
        homeContent = HomeContent(
            statistics: (
                totalCount: records.count,
                winCount: records.filter { $0.profit > 0 }.count,
                currentCapital: homeContent.configuredCapital
            ),
            configuredCapital: homeContent.configuredCapital,
            records: records,
            sessionContext: HomeSessionContext(
                hasPending: homeContent.isResuming,
                hasCachedSets: homeContent.hasCachedSets,
                replaySlotRecordId: preservedReplayId,
                reviewMarkers: analyticsReviewMarkers
            ),
            options: HomeContentOptions(
                initialCapital: activeEpoch?.initialCapital ?? settings.settings.initialCapital,
                availableCacheCount: homeContent.availableCacheCount,
                hasConfigError: homeContent.hasConfigError,
                activeEpochTitle: activeEpoch?.displayName ?? homeContent.activeEpochBadgeText,
                archivedEpochCount: archivedCount,
                isBalanceAvailable: homeContent.isBalanceAvailable
            )
        )
    }
}
