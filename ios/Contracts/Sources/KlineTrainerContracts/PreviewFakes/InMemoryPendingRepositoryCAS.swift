#if DEBUG

import Foundation

extension InMemoryAppLedger: PendingSlotDiagnosticsPort {
    func activeEpochAndOpeningCapitalForPendingCAS() throws -> (epoch: TrainingEpoch, openingCapital: Double) {
        lock.lock(); defer { lock.unlock() }
        if _corruptActiveEpochForTesting {
            throw AppError.persistence(.dbCorrupted)
        }
        guard let active = epochs.values.first(where: { $0.status == .active }) else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "no active epoch on pending upgrade")
        }
        return (active, authoritativeBalance)
    }

    func rawSourceRecordForPendingCAS(id: Int64) throws -> TrainingRecord {
        lock.lock(); defer { lock.unlock() }
        guard let record = records[id] else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "missing replay source record \(id)")
        }
        return record
    }

    public func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic? {
        let repo: InMemoryPendingTrainingRepository? = { lock.lock(); defer { lock.unlock() }; return pendingRepo }()
        return try repo?.inspectPendingTrainingDiagnostic()
    }

    public func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic? {
        let repo: InMemoryPendingReplayRepository? = { lock.lock(); defer { lock.unlock() }; return replayRepo }()
        return try repo?.inspectPendingReplayDiagnostic()
    }

    public func upgradePre0014V3PendingAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator
    ) throws -> PendingTraining {
        let repo: InMemoryPendingTrainingRepository? = { lock.lock(); defer { lock.unlock() }; return pendingRepo }()
        guard let repo else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "pending repo not attached")
        }
        return try repo.upgradePre0014V3PendingAtomically(
            expectedCasToken: expectedCasToken,
            upgradedDrawdown: upgradedDrawdown
        )
    }

    public func upgradePre0014V3ReplayAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator,
        newReplaySessionKey: String
    ) throws -> PendingReplay {
        let repo: InMemoryPendingReplayRepository? = { lock.lock(); defer { lock.unlock() }; return replayRepo }()
        guard let repo else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "replay repo not attached")
        }
        return try repo.upgradePre0014V3ReplayAtomically(
            expectedCasToken: expectedCasToken,
            upgradedDrawdown: upgradedDrawdown,
            newReplaySessionKey: newReplaySessionKey
        )
    }
}

public extension InMemoryPendingTrainingRepository {
    func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic? {
        lock.lock(); defer { lock.unlock() }
        guard let p = pending else { return nil }
        let casToken = try InMemoryPendingValidation.normalCASToken(for: p)
        return PendingTrainingDiagnostic(
            trainingSetFilename: p.trainingSetFilename,
            trainingSetSchemaVersion: p.trainingSetSchemaVersion,
            globalTickIndex: p.globalTickIndex,
            startedAt: p.startedAt,
            accumulatedCapital: p.accumulatedCapital,
            cashBalance: p.cashBalance,
            sessionKey: p.sessionKey,
            epochId: p.epochId,
            epochRevision: p.epochRevision,
            writerVersion: p.writerVersion,
            casToken: casToken,
            decodedPending: try? InMemoryPendingValidation.decodeNormalPending(p),
            rawFeeSnapshot: p.feeSnapshot,
            rawCheckpoint: InMemoryPendingValidation.buildRawCheckpoint(from: p)
        )
    }

    func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic? {
        let peer: InMemoryPendingReplayRepository? = { lock.lock(); defer { lock.unlock() }; return ledger?.replayRepo }()
        return try peer?.inspectPendingReplayDiagnostic()
    }

    func upgradePre0014V3PendingAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator
    ) throws -> PendingTraining {
        guard expectedCasToken.kind == .normal else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas kind mismatch on normal pending upgrade")
        }
        let (initialPending, ledgerRef): (PendingTraining?, InMemoryAppLedger?) = {
            lock.lock(); defer { lock.unlock() }
            return (pending, ledger)
        }()
        guard let initialPending,
              try InMemoryPendingValidation.normalCASToken(for: initialPending) == expectedCasToken else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas mismatch on normal pending upgrade")
        }
        let epochInfo = try ledgerRef?.activeEpochAndOpeningCapitalForPendingCAS()

        lock.lock(); defer { lock.unlock() }
        guard let current = pending,
              try InMemoryPendingValidation.normalCASToken(for: current) == expectedCasToken else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas mismatch on normal pending upgrade")
        }
        guard let position = try? JSONDecoder().decode(PositionManager.self, from: current.positionData) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let input = InMemoryPendingValidation.buildNormalUpgradeInput(
            current: current,
            position: position,
            epochInfo: epochInfo,
            upgradedDrawdown: upgradedDrawdown
        )
        try LedgerKernel.verifyPre0014NormalPendingUpgrade(input)
        let upgraded = InMemoryPendingValidation.copyPending(
            current,
            drawdown: upgradedDrawdown,
            writerVersion: .some(LedgerWriterVersion.v1ExactCash)
        )
        pending = upgraded
        return upgraded
    }

    func upgradePre0014V3ReplayAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator,
        newReplaySessionKey: String
    ) throws -> PendingReplay {
        let peer: InMemoryPendingReplayRepository? = { lock.lock(); defer { lock.unlock() }; return ledger?.replayRepo }()
        guard let peer else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "replay repo not attached")
        }
        return try peer.upgradePre0014V3ReplayAtomically(
            expectedCasToken: expectedCasToken,
            upgradedDrawdown: upgradedDrawdown,
            newReplaySessionKey: newReplaySessionKey
        )
    }
}

public extension InMemoryPendingReplayRepository {
    func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic? {
        let peer: InMemoryPendingTrainingRepository? = { lock.lock(); defer { lock.unlock() }; return ledger?.pendingRepo }()
        return try peer?.inspectPendingTrainingDiagnostic()
    }

    func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic? {
        lock.lock(); defer { lock.unlock() }
        guard let p = pending else { return nil }
        let casToken = try InMemoryPendingValidation.replayCASToken(for: p, sidecar: sidecarEnvelope)
        return PendingReplayDiagnostic(
            recordId: p.recordId,
            startedAt: p.startedAt,
            replaySessionKey: p.replaySessionKey,
            writerVersion: p.writerVersion,
            trainingSetFilename: p.trainingSetFilename,
            trainingSetSchemaVersion: p.trainingSetSchemaVersion,
            casToken: casToken,
            decodedReplay: try? InMemoryPendingValidation.decodeReplayPending(p, sidecar: sidecarEnvelope),
            rawFeeSnapshot: p.feeSnapshot
        )
    }

    func upgradePre0014V3PendingAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator
    ) throws -> PendingTraining {
        let peer: InMemoryPendingTrainingRepository? = { lock.lock(); defer { lock.unlock() }; return ledger?.pendingRepo }()
        guard let peer else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "pending repo not attached")
        }
        return try peer.upgradePre0014V3PendingAtomically(
            expectedCasToken: expectedCasToken,
            upgradedDrawdown: upgradedDrawdown
        )
    }

    func upgradePre0014V3ReplayAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator,
        newReplaySessionKey: String
    ) throws -> PendingReplay {
        guard expectedCasToken.kind == .replay else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas kind mismatch on replay pending upgrade")
        }
        let (initialReplay, initialSidecar, ledgerRef): (PendingReplay?, InMemoryReplaySidecarEnvelope?, InMemoryAppLedger?) = {
            lock.lock(); defer { lock.unlock() }
            return (pending, sidecarEnvelope, ledger)
        }()
        guard let initialReplay,
              try InMemoryPendingValidation.replayCASToken(for: initialReplay, sidecar: initialSidecar) == expectedCasToken else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas mismatch on replay pending upgrade")
        }
        guard let ledgerRef else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "ledger not attached for replay source validation")
        }
        let sourceRecord = try ledgerRef.rawSourceRecordForPendingCAS(id: initialReplay.recordId)

        lock.lock(); defer { lock.unlock() }
        guard let current = pending,
              try InMemoryPendingValidation.replayCASToken(for: current, sidecar: sidecarEnvelope) == expectedCasToken else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas mismatch on replay pending upgrade")
        }
        guard let position = try? JSONDecoder().decode(PositionManager.self, from: current.positionData) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let input = InMemoryPendingValidation.buildReplayUpgradeInput(
            current: current,
            position: position,
            newReplaySessionKey: newReplaySessionKey,
            upgradedDrawdown: upgradedDrawdown,
            sourceRecord: sourceRecord
        )
        try LedgerKernel.verifyPre0014ReplayPendingUpgrade(input)
        let legacyState = InMemoryPendingValidation.resolvedReplaySidecar(for: current, sidecar: sidecarEnvelope)
        let upgraded = InMemoryPendingValidation.copyReplay(
            current,
            drawdown: upgradedDrawdown,
            periodPaneState: .some(legacyState),
            writerVersion: .some(LedgerWriterVersion.v1ExactCash),
            replaySessionKey: .some(newReplaySessionKey)
        )
        pending = upgraded
        if let legacyState {
            sidecarEnvelope = InMemoryReplaySidecarEnvelope(
                recordId: current.recordId,
                startedAt: current.startedAt,
                replaySessionKey: newReplaySessionKey,
                state: legacyState
            )
        } else {
            sidecarEnvelope = nil
        }
        return upgraded
    }
}

#endif
