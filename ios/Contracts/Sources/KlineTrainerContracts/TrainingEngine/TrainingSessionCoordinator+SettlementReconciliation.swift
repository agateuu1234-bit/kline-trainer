import Foundation

public enum FinalizeReconciliationOutcome: Equatable, Sendable {
    case idle
    case matched(recordId: Int64, closingCash: Double, authoritativeTotalCapital: Double)
    case mismatched
    case readFailure(detail: String)
}

struct FrozenSettlementRequest: Sendable {
    let record: TrainingRecord
    let ops: [TradeOperation]
    let originalDrawings: [DrawingObject]
    let sessionKey: String
    let logicalDigestExcludingCreatedAt: String
    let fullDigest: String
}

enum AutosaveOwnerToken: Equatable, Sendable {
    case normal(sessionKey: String)
    case replay(recordId: Int64, startedAt: Int64, replaySessionKey: String?)
}

@MainActor
extension TrainingSessionCoordinator {

    public var isFinalizeBlockedPendingReconciliation: Bool {
        switch finalizeReconciliationOutcome {
        case .mismatched, .readFailure:
            return true
        case .idle, .matched:
            return false
        }
    }

    public var hasFrozenSettlementRequest: Bool {
        frozenSettlementRequest != nil
    }

    public var frozenSettlementCreatedAt: Int64? {
        frozenSettlementRequest?.record.createdAt
    }

    public var canMutateActiveSession: Bool {
        !terminating && !isFinalizeBlockedPendingReconciliation && !isFinalizedOrDiscarded && !isReadOnlyUnableToForceCloseView
    }

    public func enterReadOnlyUnableToForceCloseView(engine: TrainingEngine) {
        guard activeEngine === engine, engine.isTerminalNegativeCashOnForceClose else { return }
        isReadOnlyUnableToForceCloseView = true
    }

    func markAppearAutoEndEvaluatedIfNeeded(for engine: TrainingEngine) -> Bool {
        let engineId = ObjectIdentifier(engine)
        guard appearAutoEndEvaluatedEngineId != engineId else { return false }
        appearAutoEndEvaluatedEngineId = engineId
        return true
    }

    public func clearDiagnosticPendingTrainingIfMatches(casToken: PendingSlotCASToken) async throws -> Bool {
        await fenceAndDrainAutosaves()
        let cleared = try pendingRepo.clearPending(ifCASToken: casToken)
        if cleared {
            lastPendingTrainingDiagnostic = nil
            try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
        }
        return cleared
    }

    public func clearDiagnosticPendingReplayIfMatches(casToken: PendingSlotCASToken) async throws -> Bool {
        await fenceAndDrainAutosaves()
        let cleared = try pendingReplayRepo.clearReplay(ifCASToken: casToken)
        if cleared {
            lastPendingReplayDiagnostic = nil
            try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
        }
        return cleared
    }

    /// Re-queries read-only settlement receipt for an unresolved frozen settlement request.
    /// Returns matched `recordId` if committed, `nil` if confirmed `.absent` (session unlocked live),
    /// or throws if `.mismatched` or receipt query fails again.
    public func recheckPendingFinalizeReceipt() async throws -> Int64? {
        guard let frozen = frozenSettlementRequest else {
            throw AppError.internalError(
                module: "E6b",
                detail: "recheckPendingFinalizeReceipt without frozen settlement request"
            )
        }
        await fenceAndDrainAutosaves()
        let status: FinalizationReceiptStatus
        do {
            status = try finalization.reconcileFinalizationReceipt(
                record: frozen.record,
                ops: frozen.ops,
                drawings: frozen.originalDrawings,
                sessionKey: frozen.sessionKey
            )
        } catch {
            let appError = (error as? AppError)
                ?? .internalError(module: "E6b", detail: "reconcile receipt read failure: \(error)")
            finalizeReconciliationOutcome = .readFailure(detail: appError.localizedDescription)
            terminating = true
            throw appError
        }
        return try applyReceiptOutcome(status)
    }

    func bumpAutosaveGenerationAndClearTransientState() {
        autosaveGeneration &+= 1
        terminating = false
        isFinalizedOrDiscarded = false
        isReadOnlyUnableToForceCloseView = false
        frozenSettlementRequest = nil
        finalizeReconciliationOutcome = .idle
        resetAutosaveErrors()
    }

    func restoreAutosavesAfterAbortedBoundary(expectedGeneration: UInt64) {
        guard autosaveGeneration == expectedGeneration,
              !isFinalizedOrDiscarded,
              !isFinalizeBlockedPendingReconciliation else {
            return
        }
        terminating = false
    }

    func currentAutosaveOwnerToken(for engine: TrainingEngine) -> AutosaveOwnerToken? {
        guard activeEngine === engine else { return nil }
        if engine.flow.mode == .replay {
            guard let recordId = activeRecord?.id, let started = activeStartedAt else { return nil }
            return .replay(recordId: recordId, startedAt: started, replaySessionKey: activeReplaySessionKey)
        }
        guard engine.flow.mode == .normal, let sessionKey = activeSessionKey else { return nil }
        return .normal(sessionKey: sessionKey)
    }

    func invalidateFrozenSettlementIfMutated(for engine: TrainingEngine) {
        guard let existing = frozenSettlementRequest,
              finalizeReconciliationOutcome == .idle else {
            return
        }
        guard activeEngine === engine,
              let file = activeFile,
              let reader = activeReader,
              let key = activeSessionKey,
              let meta = try? reader.loadMeta(),
              let candidate = try? buildFrozenSettlementCandidate(
                  engine: engine,
                  file: file,
                  meta: meta,
                  sessionKey: key,
                  fixedCreatedAt: existing.record.createdAt
              ),
              candidate.logicalDigestExcludingCreatedAt == existing.logicalDigestExcludingCreatedAt else {
            frozenSettlementRequest = nil
            return
        }
    }

    // MARK: - Finalize & 4-Outcome Receipt Reconciliation

    func finalizeCore(engine: TrainingEngine) async throws -> Int64? {
        guard engine.flow.shouldSaveRecord() else { return nil }
        switch finalizeReconciliationOutcome {
        case .mismatched:
            throw AppError.persistence(.dbCorrupted)
        case .readFailure:
            if let resolvedId = try await recheckPendingFinalizeReceipt() {
                return resolvedId
            }
        case .matched(let recordId, _, _):
            return recordId
        case .idle:
            break
        }

        let boundaryGeneration = autosaveGeneration
        await fenceAndDrainAutosaves()
        do {
            try Task.checkCancellation()
            let preflight = try runFinalizePreflight(engine: engine)
            let candidate = try buildFrozenSettlementCandidate(
                engine: engine,
                file: preflight.file,
                meta: preflight.meta,
                sessionKey: preflight.sessionKey,
                fixedCreatedAt: nil
            )
            let frozen = resolveFrozenCandidate(candidate)
            return try commitOrReconcileFrozen(frozen)
        } catch {
            if finalizeReconciliationOutcome == .idle && !isFinalizedOrDiscarded {
                restoreAutosavesAfterAbortedBoundary(expectedGeneration: boundaryGeneration)
            }
            throw error
        }
    }

    private func resolveFrozenCandidate(_ candidate: FrozenSettlementRequest) -> FrozenSettlementRequest {
        if let existing = frozenSettlementRequest,
           existing.logicalDigestExcludingCreatedAt == candidate.logicalDigestExcludingCreatedAt {
            return existing
        }
        frozenSettlementRequest = candidate
        return candidate
    }

    private func commitOrReconcileFrozen(_ frozen: FrozenSettlementRequest) throws -> Int64 {
        do {
            let result = try finalization.finalizeSession(
                record: frozen.record,
                ops: frozen.ops,
                drawings: frozen.originalDrawings,
                sessionKey: frozen.sessionKey
            )
            frozenSettlementRequest = nil
            finalizeReconciliationOutcome = .idle
            isFinalizedOrDiscarded = true
            terminating = true
            try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
            settings.refreshTotalCapital(result.totalCapital)
            return result.id
        } catch {
            let status: FinalizationReceiptStatus
            do {
                status = try finalization.reconcileFinalizationReceipt(
                    record: frozen.record,
                    ops: frozen.ops,
                    drawings: frozen.originalDrawings,
                    sessionKey: frozen.sessionKey
                )
            } catch let reconcileError {
                let appErr = (reconcileError as? AppError)
                    ?? .internalError(module: "E6b", detail: "reconcile receipt read failure: \(reconcileError)")
                finalizeReconciliationOutcome = .readFailure(detail: appErr.localizedDescription)
                terminating = true
                throw appErr
            }
            if let matchedId = try applyReceiptOutcome(status) {
                return matchedId
            }
            throw error
        }
    }

    private func runFinalizePreflight(
        engine: TrainingEngine
    ) throws -> (file: TrainingSetFile, meta: TrainingSetMeta, sessionKey: String) {
        try validateFinalizeDrawingsLossy(for: engine)
        guard activeEngine === engine,
              let file = activeFile,
              let reader = activeReader,
              let key = activeSessionKey else {
            throw AppError.internalError(module: "E6b", detail: "finalize without active session context")
        }
        let meta = try reader.loadMeta()
        if engine.ledgerMode == .v3Versioned || engine.ledgerMode == .m1HistoricalRead {
            let allCandles = try reader.loadAllCandles()
            let mt = try maxTick(from: allCandles)
            let startTick = try verifyPlayableTickBoundsAndCandles(
                startDatetime: meta.startDatetime,
                globalTickIndex: engine.tick.globalTickIndex,
                allCandles: allCandles,
                maxTick: mt
            )
            guard engine.lastForceCloseFailure == nil, engine.position.shares == 0 else {
                throw AppError.trade(.insufficientCash)
            }
            let account = LedgerSettlementAccount(
                openingCapital: engine.initialCapital,
                closingCash: LedgerNumericBounds.normalizedZero(engine.cashBalance),
                feeSnapshot: engine.fees,
                drawdown: engine.drawdown
            )
            if case .failure(let reason) = LedgerKernel.evaluateSettlement(
                account: account,
                ops: engine.tradeOperations,
                allCandles: allCandles,
                tickRange: LedgerTickRange(startTick: startTick, cutoffTick: engine.tick.globalTickIndex, maxTick: mt),
                mode: engine.ledgerMode
            ) {
                throw AppError.internalError(module: "E6b", detail: "finalize preflight failed: \(reason)")
            }
            if engine.ledgerMode == .m1HistoricalRead, let repo = epochRepo {
                let probe = try stampSettlementEpoch(buildSettlementRecord(engine: engine, file: file, meta: meta))
                let pendingDiag = try pendingTrainingDiagnosticsPort?.inspectPendingTrainingDiagnostic()
                try LedgerKernel.verifyPre0014LegacyM1Settlement(
                    record: probe,
                    ops: engine.tradeOperations,
                    sessionKey: key,
                    canonicalOpening: try repo.activeBalance(),
                    activeEpoch: try repo.activeEpoch(),
                    pending: pendingDiag?.rawCheckpoint
                )
            }
        }
        return (file, meta, key)
    }

    private func buildFrozenSettlementCandidate(
        engine: TrainingEngine,
        file: TrainingSetFile,
        meta: TrainingSetMeta,
        sessionKey: String,
        fixedCreatedAt: Int64?
    ) throws -> FrozenSettlementRequest {
        var record = try stampSettlementEpoch(buildSettlementRecord(engine: engine, file: file, meta: meta))
        if let fixedCreatedAt {
            record = recordWithCreatedAt(record, createdAt: fixedCreatedAt)
        }
        let zeroTimestampRecord = recordWithCreatedAt(record, createdAt: 0)
        let originalDrawings = engine.drawings
        let ops = engine.tradeOperations
        return FrozenSettlementRequest(
            record: record,
            ops: ops,
            originalDrawings: originalDrawings,
            sessionKey: sessionKey,
            logicalDigestExcludingCreatedAt: try SettlementRequestFingerprint.digest(
                record: zeroTimestampRecord, ops: ops, drawings: originalDrawings, sessionKey: sessionKey
            ),
            fullDigest: try SettlementRequestFingerprint.digest(
                record: record, ops: ops, drawings: originalDrawings, sessionKey: sessionKey
            )
        )
    }

    private func recordWithCreatedAt(_ record: TrainingRecord, createdAt: Int64) -> TrainingRecord {
        TrainingRecord(
            id: record.id,
            trainingSetFilename: record.trainingSetFilename,
            trainingSetSchemaVersion: record.trainingSetSchemaVersion,
            createdAt: createdAt,
            stockCode: record.stockCode,
            stockName: record.stockName,
            startYear: record.startYear,
            startMonth: record.startMonth,
            totalCapital: record.totalCapital,
            profit: record.profit,
            returnRate: record.returnRate,
            maxDrawdown: record.maxDrawdown,
            buyCount: record.buyCount,
            sellCount: record.sellCount,
            feeSnapshot: record.feeSnapshot,
            finalTick: record.finalTick,
            closingCash: record.closingCash,
            writerVersion: record.writerVersion
        ).withEpoch(id: record.epochId, revision: record.epochRevision)
    }

    private func applyReceiptOutcome(_ status: FinalizationReceiptStatus) throws -> Int64? {
        switch status {
        case .matched(let recordId, let closingCash, let authoritativeTotalCapital):
            frozenSettlementRequest = nil
            finalizeReconciliationOutcome = .matched(
                recordId: recordId,
                closingCash: closingCash,
                authoritativeTotalCapital: authoritativeTotalCapital
            )
            isFinalizedOrDiscarded = true
            terminating = true
            try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
            settings.refreshTotalCapital(authoritativeTotalCapital)
            return recordId
        case .absent:
            finalizeReconciliationOutcome = .idle
            terminating = false
            return nil
        case .mismatched:
            finalizeReconciliationOutcome = .mismatched
            terminating = true
            throw AppError.persistence(.dbCorrupted)
        }
    }

    func discardSessionCore() async throws {
        let boundaryGeneration = autosaveGeneration
        await fenceAndDrainAutosaves()
        do {
            try Task.checkCancellation()
            if activeEngine?.flow.mode == .replay {
                if let replayKey = activeReplaySessionKey {
                    _ = try pendingReplayRepo.clearReplay(ifReplaySessionKey: replayKey)
                } else {
                    guard let activeId = activeRecord?.id else {
                        throw AppError.internalError(module: "E6b", detail: "replay discard without active record")
                    }
                    try pendingReplayRepo.clearReplay(ifRecordId: activeId)
                }
            } else if activeEngine?.flow.mode == .normal {
                if let sessionKey = activeSessionKey, !sessionKey.isEmpty {
                    _ = try pendingRepo.clearPending(ifSessionKey: sessionKey)
                }
            }
        } catch {
            restoreAutosavesAfterAbortedBoundary(expectedGeneration: boundaryGeneration)
            throw (error as? AppError) ?? .internalError(module: "E6b", detail: "discard clear: \(error)")
        }
        isFinalizedOrDiscarded = true
        frozenSettlementRequest = nil
        finalizeReconciliationOutcome = .idle
        try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
        await endSession()
    }
}
