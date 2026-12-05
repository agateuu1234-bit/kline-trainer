// ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Analytics.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.3.2
//     + docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §5.1.6
//
// 战绩分析页面状态机与后台只读批量加载协调，严格遵守 m05-concurrency-contract.md。

import Foundation

public extension AppRouter {
    internal var scopedAnalyticsRecords: [TrainingRecord] {
        switch analyticsScope {
        case .activeEpoch:
            return records
        case .epoch(let id):
            return allRecords.filter { $0.epochId == id }
        case .career:
            return allRecords
        }
    }

    internal func cancelAnalyticsLoadAndResetSpinner() {
        analyticsLoadGeneration &+= 1
        analyticsLoadTask?.cancel()
        analyticsLoadTask = nil
        isLoadingAnalytics = false
    }

    func openAnalytics(initialScope: AnalyticsScope = .activeEpoch) {
        cancelAnalyticsLoadAndResetSpinner()
        analyticsScope = initialScope
        analyticsRange = .all
        isAnalyticsPresented = true
        analyticsErrorMessage = nil
        rebuildAnalyticsSnapshot()
        if operationPhase == .idle {
            startAnalyticsLoad()
        }
    }

    func openArchiveHistory() {
        let latestArchived = epochs
            .filter { !$0.isActive }
            .sorted { $0.epochNumber > $1.epochNumber }
            .first
        if let latestArchived {
            openAnalytics(initialScope: .epoch(latestArchived.id))
        } else {
            openAnalytics(initialScope: .activeEpoch)
        }
    }

    func dismissAnalytics() {
        isAnalyticsPresented = false
        cancelAnalyticsLoadAndResetSpinner()
    }

    func selectAnalyticsScope(_ scope: AnalyticsScope) async {
        guard operationPhase == .idle else { return }
        analyticsScope = scope
        analyticsRange = .all
        analyticsErrorMessage = nil
        rebuildAnalyticsSnapshot()
        startAnalyticsLoad()
    }

    func selectAnalyticsRange(_ range: AnalyticsRange) {
        guard operationPhase == .idle else { return }
        analyticsRange = range
        rebuildAnalyticsSnapshot()
    }

    func clearAnalyticsError() {
        analyticsErrorMessage = nil
    }

    func refreshAnalyticsIfNeeded() {
        guard isAnalyticsPresented else { return }
        cancelAnalyticsLoadAndResetSpinner()
        rebuildAnalyticsSnapshot()
        if operationPhase == .idle {
            startAnalyticsLoad()
        }
    }

    internal func startAnalyticsLoad() {
        guard operationPhase == .idle else { return }
        let targetIds = scopedAnalyticsRecords.compactMap(\.id)
        let missingIds = targetIds.filter { !loadedAnalyticsOpRecordIds.contains($0) }
        cancelAnalyticsLoadAndResetSpinner()
        guard !missingIds.isEmpty else { return }

        analyticsLoadGeneration &+= 1
        let generation = analyticsLoadGeneration
        let repo = recordRepo
        isLoadingAnalytics = true
        analyticsLoadTask = Task {
            let result: Result<[Int64: [TradeOperation]], Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try repo.loadTradeOperations(recordIds: missingIds))
                } catch {
                    return .failure(error)
                }
            }.value
            applyLoadedAnalyticsOps(result, queriedIds: missingIds, generation: generation)
        }
    }

    internal func applyLoadedAnalyticsOps(
        _ result: Result<[Int64: [TradeOperation]], Error>,
        queriedIds: [Int64],
        generation: UInt64
    ) {
        guard generation == analyticsLoadGeneration, isAnalyticsPresented else { return }
        isLoadingAnalytics = false
        switch result {
        case .success(let loadedOps):
            for (recordId, ops) in loadedOps {
                analyticsOpsByRecordId[recordId] = ops
            }
            loadedAnalyticsOpRecordIds.formUnion(queriedIds)
            analyticsErrorMessage = nil
            rebuildAnalyticsSnapshot()
        case .failure(let error):
            analyticsErrorMessage = (error as? AppError)?.userMessage ?? "战绩明细加载失败"
        }
    }

    internal func rebuildAnalyticsSnapshot() {
        let options: AnalyticsBuildOptions
        switch analyticsScope {
        case .activeEpoch:
            let initial = activeEpoch?.initialCapital ?? settings.settings.initialCapital
            let authBal: Double? = activeEpoch != nil ? homeContent.configuredCapital : nil
            options = AnalyticsBuildOptions(
                equityMode: .capital,
                epochInitialCapital: initial,
                authoritativeBalance: authBal
            )
        case .epoch(let id):
            let initial = epochs.first(where: { $0.id == id })?.initialCapital
            options = AnalyticsBuildOptions(
                equityMode: .capital,
                epochInitialCapital: initial,
                authoritativeBalance: nil
            )
        case .career:
            options = AnalyticsBuildOptions(equityMode: .normalizedNAV)
        }

        analyticsContent = AnalyticsContent.build(
            records: scopedAnalyticsRecords,
            opsByRecordId: analyticsOpsByRecordId,
            range: analyticsRange,
            reviewMarkers: analyticsReviewMarkers,
            options: options
        )
    }
}
