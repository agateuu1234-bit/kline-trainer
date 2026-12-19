// ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView+Teardown.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §5.1 / §5.2.8
//
// 令牌化训练收尾与退出协同：仅由单一 teardownToken 占用 .finishingSession，失败退回 .activeSession。

import Foundation

@MainActor
public struct TrainingTeardownHooks: Sendable {
    public let beginTeardown: @MainActor () -> UUID?
    public let cancelTeardown: @MainActor (UUID) -> Void
    public let completeExit: @MainActor (UUID) async -> Void
    public let handleSessionEnded: @MainActor (Int64?, UUID) async -> Void
    public let presentReplaySettlement: @MainActor (TrainingRecord, UUID) -> Void

    public init(
        beginTeardown: @escaping @MainActor () -> UUID?,
        cancelTeardown: @escaping @MainActor (UUID) -> Void,
        completeExit: @escaping @MainActor (UUID) async -> Void,
        handleSessionEnded: @escaping @MainActor (Int64?, UUID) async -> Void,
        presentReplaySettlement: @escaping @MainActor (TrainingRecord, UUID) -> Void
    ) {
        self.beginTeardown = beginTeardown
        self.cancelTeardown = cancelTeardown
        self.completeExit = completeExit
        self.handleSessionEnded = handleSessionEnded
        self.presentReplaySettlement = presentReplaySettlement
    }

    public static let noop = TrainingTeardownHooks(
        beginTeardown: { nil },
        cancelTeardown: { _ in },
        completeExit: { _ in },
        handleSessionEnded: { _, _ in },
        presentReplaySettlement: { _, _ in }
    )
}

#if canImport(UIKit)
import SwiftUI

extension TrainingView {
    func performExitPreservingProgress() {
        guard !exitInFlight, let token = teardownHooks.beginTeardown() else { return }
        exitInFlight = true
        Task {
            defer { exitInFlight = false }
            switch await lifecycle.exitPreservingProgress() {
            case .savedCurrentState, .keptEarlierCheckpoint:
                await teardownHooks.completeExit(token)
            case .cannotPreserve(let reason):
                teardownHooks.cancelTeardown(token)
                cannotPreserveReason = reason
                cannotPreserveOnExit = true
            case .notApplicable:
                teardownHooks.cancelTeardown(token)
                cannotPreserveReason = .none
                cannotPreserveOnExit = true
            }
        }
    }

    func performDiscard(onFailure: @escaping @MainActor () -> Void) {
        guard !exitInFlight, let token = teardownHooks.beginTeardown() else { return }
        exitInFlight = true
        Task {
            defer { exitInFlight = false }
            do { try await lifecycle.discard(); await teardownHooks.completeExit(token) }
            catch {
                teardownHooks.cancelTeardown(token)
                onFailure()
            }
        }
    }

    func performBackExit(onFailure: @escaping @MainActor () -> Void) {
        guard !exitInFlight, let token = teardownHooks.beginTeardown() else { return }
        exitInFlight = true
        Task {
            defer { exitInFlight = false }
            do {
                try await lifecycle.back()
                await teardownHooks.completeExit(token)
            } catch {
                teardownHooks.cancelTeardown(token)
                onFailure()
            }
        }
    }

    func performAbandonReview() {
        guard !exitInFlight, let token = teardownHooks.beginTeardown() else { return }
        exitInFlight = true
        Task {
            defer { exitInFlight = false }
            await lifecycle.abandonReview(engine: engine)
            await teardownHooks.completeExit(token)
        }
    }

    func performTokenizedReviewEnd(_ action: ReviewEndAction) {
        guard !exitInFlight, let token = teardownHooks.beginTeardown() else { return }
        exitInFlight = true
        Task {
            defer { exitInFlight = false }
            do {
                switch action {
                case .back:    try await lifecycle.backReview(engine: engine)
                case .save:    try await lifecycle.endReviewSave(engine: engine)
                case .discard: try await lifecycle.endReviewDiscard(engine: engine)
                }
                await teardownHooks.completeExit(token)
            } catch {
                teardownHooks.cancelTeardown(token)
                reviewFailedAction = action
            }
        }
    }

    func runTokenizedFinalize() {
        guard !finalizing, let token = teardownHooks.beginTeardown() else { return }
        finalizing = true
        Task {
            defer { finalizing = false }
            do {
                if lifecycle.isFinalizeBlockedPendingReconciliation {
                    if let matchedId = try await lifecycle.recheckPendingFinalizeReceipt() {
                        await teardownHooks.handleSessionEnded(matchedId, token)
                        return
                    }
                }
                let id = try await lifecycle.finalizeForSettlement()
                await teardownHooks.handleSessionEnded(id, token)
            } catch {
                teardownHooks.cancelTeardown(token)
                if !lifecycle.isFinalizeBlockedPendingReconciliation {
                    finalizeFailed = true
                }
            }
        }
    }

    func performRecheckPendingFinalizeReceipt() {
        guard !finalizing, let token = teardownHooks.beginTeardown() else { return }
        finalizing = true
        Task {
            defer { finalizing = false }
            do {
                if let matchedId = try await lifecycle.recheckPendingFinalizeReceipt() {
                    await teardownHooks.handleSessionEnded(matchedId, token)
                } else {
                    teardownHooks.cancelTeardown(token)
                    if !lifecycle.isFinalizeBlockedPendingReconciliation {
                        didFinalize = false
                    }
                }
            } catch {
                teardownHooks.cancelTeardown(token)
            }
        }
    }

    func performDiscardSession(onFailureOrigin: DiscardFailureOrigin? = nil) {
        guard !exitInFlight, let token = teardownHooks.beginTeardown() else { return }
        exitInFlight = true
        Task {
            defer { exitInFlight = false }
            do {
                try await lifecycle.discard()
                await teardownHooks.completeExit(token)
            } catch {
                teardownHooks.cancelTeardown(token)
                if let origin = onFailureOrigin {
                    discardFailedFrom = origin
                }
            }
        }
    }

    func runTokenizedReplaySettlement() {
        guard !finalizing, let token = teardownHooks.beginTeardown() else { return }
        finalizing = true
        Task {
            defer { finalizing = false }
            do {
                let record = try await lifecycle.replaySettlementRecord()
                teardownHooks.presentReplaySettlement(record, token)
            } catch {
                teardownHooks.cancelTeardown(token)
                replaySettlementFailed = true
            }
        }
    }
}
#endif
