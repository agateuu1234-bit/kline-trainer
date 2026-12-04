// ios/Contracts/Sources/KlineTrainerContracts/UI/CacheDownloadProgressState.swift
// Spec: docs/superpowers/specs/2026-12-04-home-settings-cache-ui-upgrade-design.md §4.5.3
import Foundation

public struct CacheDownloadProgressState: Equatable, Sendable {
    private static let maxDisplayedReasons = 3

    public private(set) var isRunning = false
    public private(set) var isCancelling = false
    public private(set) var completedCount = 0
    public private(set) var totalCount = 0
    public private(set) var currentItemLabel = ""
    public private(set) var confirmedCount = 0
    public private(set) var pendingCount = 0
    public private(set) var failedCount = 0
    public private(set) var cancelledCount = 0
    public private(set) var failureReasons: [String] = []
    public private(set) var summaryText: String?
    public private(set) var toastMessage: String?

    public init() {}

    public var progressFraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedCount) / Double(totalCount)))
    }

    public var percentText: String {
        "\(Int((progressFraction * 100).rounded()))%"
    }

    public mutating func begin(totalCount: Int, firstLabel: String = "") {
        isRunning = true
        isCancelling = false
        completedCount = 0
        self.totalCount = max(0, totalCount)
        currentItemLabel = firstLabel
        confirmedCount = 0
        pendingCount = 0
        failedCount = 0
        cancelledCount = 0
        failureReasons = []
        summaryText = nil
        toastMessage = nil
    }

    public mutating func applyProgress(_ update: DownloadBatchProgressUpdate) {
        let clampedTotal = max(0, update.totalCount)
        totalCount = clampedTotal
        completedCount = min(max(0, update.completedCount), clampedTotal)
        currentItemLabel = update.currentItemLabel
        guard let outcome = update.latestOutcome else { return }
        switch outcome {
        case .confirmed:
            confirmedCount += 1
        case .pendingConfirmation:
            pendingCount += 1
        case .failed(let error):
            failedCount += 1
            let message = error.userMessage
            if !failureReasons.contains(message) && failureReasons.count < Self.maxDisplayedReasons {
                failureReasons.append(message)
            }
        case .cancelled:
            cancelledCount += 1
        }
    }

    public mutating func markCancelling() {
        guard isRunning else { return }
        isCancelling = true
    }

    public mutating func finish(outcomes: [DetailedAcceptanceOutcome], wasCancelled: Bool) {
        isRunning = false
        isCancelling = false
        currentItemLabel = ""

        let tally = OutcomeTally.from(outcomes)
        confirmedCount = tally.confirmed
        pendingCount = tally.pending
        failedCount = tally.failed
        cancelledCount = tally.cancelled
        failureReasons = Array(tally.distinctFailures.prefix(Self.maxDisplayedReasons))

        if totalCount < outcomes.count {
            totalCount = outcomes.count
        }
        let processed = tally.confirmed + tally.pending + tally.failed
        completedCount = wasCancelled ? processed : outcomes.count

        if wasCancelled {
            let saved = tally.confirmed + tally.pending
            summaryText = tally.pending == 0
                ? "已取消下载（已保存 \(tally.confirmed) 组）"
                : "已取消下载（已保存 \(saved) 组，待确认 \(tally.pending) 组）"
            toastMessage = "已取消剩余下载任务"
        } else {
            summaryText = "完成：成功 \(tally.confirmed) · 待确认 \(tally.pending) · 失败 \(tally.failed)"
            toastMessage = Self.makeCompletionToast(tally: tally)
        }
    }

    public mutating func setValidationError(_ message: String) {
        isRunning = false
        isCancelling = false
        summaryText = message
        toastMessage = message
    }

    public mutating func setRequestError(_ message: String) {
        isRunning = false
        isCancelling = false
        summaryText = message
        toastMessage = message
    }

    private static func makeCompletionToast(tally: OutcomeTally) -> String {
        guard tally.failed > 0 || tally.pending > 0 else {
            return "离线缓存下载完成（+\(tally.confirmed) 组）"
        }
        let shown = tally.distinctAll.prefix(maxDisplayedReasons).joined(separator: " / ")
        let suffix = tally.distinctAll.count > maxDisplayedReasons ? " 等" : ""
        switch (tally.failed > 0, tally.pending > 0) {
        case (true, false):
            return "\(tally.failed) 组失败：\(shown)\(suffix)"
        case (false, true):
            return "\(tally.pending) 组待确认：\(shown)\(suffix)"
        case (true, true):
            return "\(tally.failed) 组失败、\(tally.pending) 组待确认：\(shown)\(suffix)"
        case (false, false):
            return "离线缓存下载完成（+\(tally.confirmed) 组）"
        }
    }

    private struct OutcomeTally {
        var confirmed = 0
        var pending = 0
        var failed = 0
        var cancelled = 0
        var distinctFailures: [String] = []
        var distinctAll: [String] = []

        static func from(_ outcomes: [DetailedAcceptanceOutcome]) -> OutcomeTally {
            var tally = OutcomeTally()
            var seenFailure = Set<String>()
            var seenAll = Set<String>()
            for outcome in outcomes {
                switch outcome {
                case .confirmed:
                    tally.confirmed += 1
                case .pendingConfirmation(_, let error):
                    tally.pending += 1
                    let msg = error.userMessage
                    if seenAll.insert(msg).inserted { tally.distinctAll.append(msg) }
                case .failed(let error):
                    tally.failed += 1
                    let msg = error.userMessage
                    if seenFailure.insert(msg).inserted { tally.distinctFailures.append(msg) }
                    if seenAll.insert(msg).inserted { tally.distinctAll.append(msg) }
                case .cancelled:
                    tally.cancelled += 1
                }
            }
            return tally
        }
    }
}
