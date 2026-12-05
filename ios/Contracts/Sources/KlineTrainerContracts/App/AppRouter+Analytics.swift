// ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter+Analytics.swift
// Spec: docs/superpowers/specs/2026-12-04-performance-analytics-design.md §4.3.2
//
// 战绩分析页面状态机与后台只读批量加载协调，严格遵守 m05-concurrency-contract.md。

import Foundation

public extension AppRouter {
    func openAnalytics() {
        isAnalyticsPresented = true
        analyticsErrorMessage = nil
        rebuildAnalyticsSnapshot()
        startAnalyticsLoad()
    }

    func dismissAnalytics() {
        isAnalyticsPresented = false
        analyticsLoadGeneration &+= 1
        analyticsLoadTask?.cancel()
        isLoadingAnalytics = false
    }

    func selectAnalyticsRange(_ range: AnalyticsRange) {
        analyticsRange = range
        rebuildAnalyticsSnapshot()
    }

    func clearAnalyticsError() {
        analyticsErrorMessage = nil
    }

    func refreshAnalyticsIfNeeded() {
        guard isAnalyticsPresented else { return }
        rebuildAnalyticsSnapshot()
        startAnalyticsLoad()
    }

    internal func startAnalyticsLoad() {
        let recordIds = records.compactMap(\.id)
        guard !recordIds.isEmpty else {
            analyticsLoadTask?.cancel()
            isLoadingAnalytics = false
            return
        }
        analyticsLoadGeneration &+= 1
        let generation = analyticsLoadGeneration
        let repo = recordRepo
        isLoadingAnalytics = true
        analyticsLoadTask?.cancel()
        analyticsLoadTask = Task {
            let result: Result<[Int64: [TradeOperation]], Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try repo.loadTradeOperations(recordIds: recordIds))
                } catch {
                    return .failure(error)
                }
            }.value
            applyLoadedAnalyticsOps(result, generation: generation)
        }
    }

    internal func applyLoadedAnalyticsOps(_ result: Result<[Int64: [TradeOperation]], Error>, generation: UInt64) {
        guard generation == analyticsLoadGeneration, isAnalyticsPresented else { return }
        isLoadingAnalytics = false
        switch result {
        case .success(let loadedOps):
            analyticsOpsByRecordId = loadedOps
            analyticsErrorMessage = nil
            rebuildAnalyticsSnapshot()
        case .failure(let error):
            analyticsErrorMessage = (error as? AppError)?.userMessage ?? "战绩明细加载失败"
        }
    }

    internal func rebuildAnalyticsSnapshot() {
        analyticsContent = AnalyticsContent.build(
            records: records,
            opsByRecordId: analyticsOpsByRecordId,
            range: analyticsRange,
            reviewMarkers: analyticsReviewMarkers
        )
    }
}
