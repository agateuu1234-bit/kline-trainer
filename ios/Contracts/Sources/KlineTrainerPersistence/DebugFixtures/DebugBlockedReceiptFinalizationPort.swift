// ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugBlockedReceiptFinalizationPort.swift
// #if DEBUG only: Deterministic finalization fault-injection wrapper around DefaultAppDB for v1BlockedReceiptRecheck.

#if DEBUG
import Foundation
import KlineTrainerContracts

final class DebugBlockedReceiptFinalizationPort: SessionFinalizationPort, @unchecked Sendable {
    private let base: any SessionFinalizationPort
    private let lock = NSLock()
    private var didInjectCommitAndInitialReadFailure = false

    init(wrapping base: any SessionFinalizationPort) {
        self.base = base
    }

    func finalizeSession(
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String
    ) throws -> (id: Int64, totalCapital: Double) {
        let shouldInject: Bool = lock.withLock {
            !didInjectCommitAndInitialReadFailure
        }
        let committed = try base.finalizeSession(
            record: record,
            ops: ops,
            drawings: drawings,
            sessionKey: sessionKey
        )
        if shouldInject {
            throw AppError.persistence(.ioError("debug-injected post-commit acknowledgement timeout"))
        }
        return committed
    }

    func reconcileFinalizationReceipt(
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String
    ) throws -> FinalizationReceiptStatus {
        let shouldFailRead: Bool = lock.withLock {
            if !didInjectCommitAndInitialReadFailure {
                didInjectCommitAndInitialReadFailure = true
                return true
            }
            return false
        }
        if shouldFailRead {
            throw AppError.persistence(.ioError("debug-injected uncertain receipt read failure"))
        }
        return try base.reconcileFinalizationReceipt(
            record: record,
            ops: ops,
            drawings: drawings,
            sessionKey: sessionKey
        )
    }
}
#endif
