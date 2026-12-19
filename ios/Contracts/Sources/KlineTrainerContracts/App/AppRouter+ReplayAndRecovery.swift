// ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+ReplayAndRecovery.swift
// Task 5b: Corrupt pending CAS discard, separated replay clean-restart vs resume, and Home probe mapping.

import Foundation

public extension AppRouter {
    func discardCorruptPendingTraining(casToken: PendingSlotCASToken) async {
        guard operationPhase == .idle else { return }
        operationPhase = .launchingSession
        do {
            let cleared = try await coordinator.clearDiagnosticPendingTrainingIfMatches(casToken: casToken)
            if !cleared {
                errorMessage = "待恢复存档已被更新，已保留最新存档并重新读取诊断"
            }
        } catch {
            setError(error)
        }
        await loadHome()
        transitionToIdleAndRefreshAnalyticsIfNeeded()
    }

    func discardCorruptPendingReplay(casToken: PendingSlotCASToken) async {
        guard operationPhase == .idle else { return }
        operationPhase = .launchingSession
        do {
            let cleared = try await coordinator.clearDiagnosticPendingReplayIfMatches(casToken: casToken)
            if !cleared {
                errorMessage = "待恢复重投存档已被更新，已保留最新存档并重新读取诊断"
            }
        } catch {
            setError(error)
        }
        await loadHome()
        transitionToIdleAndRefreshAnalyticsIfNeeded()
    }

    func replay(id: Int64) async {
        guard operationPhase == .idle else { return }
        switch coordinator.probePendingReplayForHome() {
        case .corrupt:
            activeModal = nil
            await loadHome()
            transitionToIdleAndRefreshAnalyticsIfNeeded()
            return
        case .resumable(let slotId) where slotId == id:
            await resumeReplay(id: id)
        case .empty, .resumable:
            await restartReplay(id: id)
        }
    }

    /// 定向恢复指定记录的重投进度（失败时绝不静默重开新局，校验来源与 owner key）。
    func resumeReplay(id: Int64) async {
        guard operationPhase == .idle else { return }
        activeModal = nil
        if case .corrupt = coordinator.probePendingReplayForHome() {
            await loadHome()
            transitionToIdleAndRefreshAnalyticsIfNeeded()
            return
        }
        operationPhase = .launchingSession
        do {
            if let resumed = try await coordinator.resumePendingReplay(recordId: id) {
                setActiveTraining(ActiveTraining(lifecycle: TrainingSessionLifecycle(engine: resumed, coordinator: coordinator)))
                operationPhase = .activeSession
            } else {
                refreshHomePreservingSnapshotOnError()
                errorMessage = "未找到匹配的重投存档，无法继续"
                transitionToIdleAndRefreshAnalyticsIfNeeded()
            }
        } catch {
            if coordinator.lastPendingReplayDiagnostic?.trainingSetSchemaVersion == 3 {
                await loadHome()
            } else {
                refreshHomePreservingSnapshotOnError()
            }
            setLaunchError(error, route: .recordAction)
            transitionToIdleAndRefreshAnalyticsIfNeeded()
        }
    }

    /// 干净重开指定记录的重投（校验来源记录与费率有效性；若存在未显式丢弃的损坏 schema3 重投槽则拒绝静默擦除）。
    func restartReplay(id: Int64) async {
        guard operationPhase == .idle else { return }
        activeModal = nil
        if case .corrupt = coordinator.probePendingReplayForHome() {
            await loadHome()
            transitionToIdleAndRefreshAnalyticsIfNeeded()
            return
        }
        operationPhase = .launchingSession
        do {
            let engine = try await coordinator.replay(recordId: id)
            setActiveTraining(ActiveTraining(lifecycle: TrainingSessionLifecycle(engine: engine, coordinator: coordinator)))
            operationPhase = .activeSession
        } catch {
            refreshHomePreservingSnapshotOnError()
            setLaunchError(error, route: .recordAction)
            transitionToIdleAndRefreshAnalyticsIfNeeded()
        }
    }

    /// 类型化重投弹窗状态：严格区分损坏诊断 / 可恢复同记录 / 干净从头重投。
    func replayActionState(id: Int64) -> HistoryReplayActionState {
        switch coordinator.probePendingReplayForHome() {
        case .corrupt(let reason, let casToken):
            return .corrupt(reason: DisplayTextSanitizer.sanitize(reason), casToken: casToken)
        case .resumable(let slotId):
            return slotId == id ? .resumable : .cleanRestart
        case .empty:
            return .cleanRestart
        }
    }

    /// A7: 透传谓词，避免在 AppRootView 中暴露 private coordinator（损坏重投槽恒返回 false）。
    func hasResumableReplay(id: Int64) -> Bool {
        replayActionState(id: id) == .resumable
    }

    /// Task 12: 镜像 hasResumableReplay，供 HistoryActionSheet 复盘钮文案切换。
    func hasReviewInProgress(id: Int64) -> Bool {
        coordinator.hasReviewInProgress(recordId: id)
    }
}

extension AppRouter {
    internal enum DetachedReadResult: Sendable {
        case loaded(EpochLedgerSnapshot)
        case failed(error: Error, probe: ActiveEpochProbeResult?)
    }

    nonisolated internal static func loadEpochSnapshotDetached(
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

    internal func homePendingStates(knownNonSchema3HasPending: Bool?, fallbackReplayId: Int64?) -> (
        trainingState: PendingSlotDisplayState,
        replayState: PendingSlotDisplayState,
        replayRecordId: Int64?
    ) {
        let trainingState: PendingSlotDisplayState
        switch coordinator.probePendingTrainingForHome(knownNonSchema3HasPending: knownNonSchema3HasPending) {
        case .empty, .legacyUnreadableFallback:
            trainingState = .empty
        case .resumable:
            trainingState = .resumable
        case .corrupt(let reason, let casToken):
            trainingState = .corrupt(reason: reason, casToken: casToken)
        }

        let replayState: PendingSlotDisplayState
        let replayRecordId: Int64?
        let replayProbe = coordinator.probePendingReplayForHome()
        activeReplayProbe = replayProbe
        switch replayProbe {
        case .empty:
            replayState = .empty
            replayRecordId = fallbackReplayId
        case .resumable(let recordId):
            replayState = .empty
            replayRecordId = fallbackReplayId ?? recordId
        case .corrupt(let reason, let casToken):
            replayState = .corrupt(reason: reason, casToken: casToken)
            replayRecordId = nil
        }

        return (trainingState, replayState, replayRecordId)
    }
}
