import Foundation

@MainActor
extension TrainingSessionCoordinator {

    // MARK: - 3-Phase Progress Persistence (Preflight -> Persist -> Readback)

    func saveProgressCore(engine: TrainingEngine, allowBoundarySave: Bool) async throws {
        guard engine.flow.shouldPersistProgress() else { return }
        if engine.flow.mode == .replay {
            try saveReplayProgressCore(engine: engine, allowBoundarySave: allowBoundarySave)
            return
        }
        guard activeEngine === engine, let file = activeFile, let reader = activeReader,
              let started = activeStartedAt, let key = activeSessionKey else {
            throw AppError.internalError(module: "E6b", detail: "saveProgress without active session context")
        }
        guard !isFinalizeBlockedPendingReconciliation, !isFinalizedOrDiscarded else {
            throw AppError.internalError(
                module: "E6b",
                detail: "saveProgress blocked while session finalization is reconciled or pending verification"
            )
        }
        if !allowBoundarySave {
            guard !terminating else {
                throw AppError.internalError(module: "E6b", detail: "saveProgress while terminating")
            }
        }

        invalidateFrozenSettlementIfMutated(for: engine)

        let posData = try encodePosition(engine.position)
        let lossy = try engine.loadedDrawingsLossy.reconciled(currentKnown: engine.drawings)
        try validateSavePreflight(engine: engine, file: file, reader: reader)
        let targetWriterVersion: Int? = engine.ledgerMode == .v3Versioned ? LedgerWriterVersion.v1ExactCash : nil
        let pending = PendingTraining(
            trainingSetFilename: file.filename,
            trainingSetSchemaVersion: file.schemaVersion,
            globalTickIndex: engine.tick.globalTickIndex,
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            positionData: posData,
            cashBalance: max(0, engine.cashBalance),
            feeSnapshot: engine.fees,
            tradeOperations: engine.tradeOperations,
            lossy: lossy,
            startedAt: started,
            accumulatedCapital: engine.initialCapital,
            drawdown: engine.drawdown,
            sessionKey: key,
            drawingDefaultStyle: engine.drawingSession.defaultStyle,
            periodPaneState: engine.sessionPeriodPaneState,
            writerVersion: targetWriterVersion
        ).withEpoch(id: activeEpochId, revision: activeEpochRevision)

        try pendingRepo.savePending(pending)

        guard let readBack = try pendingRepo.loadPending(),
              readBack.sessionKey == pending.sessionKey,
              readBack.trainingSetFilename == pending.trainingSetFilename,
              readBack.trainingSetSchemaVersion == pending.trainingSetSchemaVersion,
              readBack.globalTickIndex == pending.globalTickIndex,
              readBack.writerVersion == pending.writerVersion,
              readBack.epochId == pending.epochId,
              readBack.epochRevision == pending.epochRevision,
              readBack.periodPaneState == pending.periodPaneState else {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    func saveReplayProgressCore(engine: TrainingEngine, allowBoundarySave: Bool) throws {
        guard activeEngine === engine, let file = activeFile, let reader = activeReader,
              let recordId = activeRecord?.id, let started = activeStartedAt else {
            throw AppError.internalError(module: "E6b", detail: "replay saveProgress without active session context")
        }
        guard !isFinalizeBlockedPendingReconciliation, !isFinalizedOrDiscarded else {
            throw AppError.internalError(module: "E6b", detail: "replay saveProgress blocked while terminating")
        }
        if !allowBoundarySave {
            guard !terminating else {
                throw AppError.internalError(module: "E6b", detail: "replay saveProgress while terminating")
            }
        }
        if !replayHasPersisted && replayBaselineMatches(engine) {
            return
        }

        let posData = try encodePosition(engine.position)
        let lossy = try engine.loadedDrawingsLossy.reconciled(currentKnown: engine.drawings)
        try validateSavePreflight(engine: engine, file: file, reader: reader)
        let (targetWriterVersion, targetReplayKey) = try resolveReplaySaveKeys(ledgerMode: engine.ledgerMode)

        let replay = PendingReplay(
            recordId: recordId,
            trainingSetFilename: file.filename,
            trainingSetSchemaVersion: file.schemaVersion,
            globalTickIndex: engine.tick.globalTickIndex,
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            positionData: posData,
            cashBalance: max(0, engine.cashBalance),
            feeSnapshot: engine.fees,
            tradeOperations: engine.tradeOperations,
            lossy: lossy,
            startedAt: started,
            accumulatedCapital: engine.initialCapital,
            drawdown: engine.drawdown,
            drawingDefaultStyle: engine.drawingSession.defaultStyle,
            periodPaneState: engine.sessionPeriodPaneState,
            writerVersion: targetWriterVersion,
            replaySessionKey: targetReplayKey
        )

        try pendingReplayRepo.saveReplay(replay)

        guard let readInfo = try pendingReplayRepo.loadReplaySlotInfo(),
              let readSlot = try pendingReplayRepo.loadReplay(),
              readInfo.recordId == recordId,
              readInfo.replaySessionKey == targetReplayKey,
              readSlot.recordId == recordId,
              readSlot.trainingSetFilename == replay.trainingSetFilename,
              readSlot.trainingSetSchemaVersion == replay.trainingSetSchemaVersion,
              readSlot.globalTickIndex == replay.globalTickIndex,
              readSlot.writerVersion == replay.writerVersion,
              readSlot.replaySessionKey == targetReplayKey,
              readSlot.feeSnapshot == replay.feeSnapshot,
              readSlot.periodPaneState == replay.periodPaneState else {
            throw AppError.persistence(.dbCorrupted)
        }
        replayHasPersisted = true
    }

    private func resolveReplaySaveKeys(ledgerMode: LedgerSemanticMode) throws -> (writerVersion: Int?, key: String?) {
        guard ledgerMode == .v3Versioned else { return (nil, nil) }
        guard let key = activeReplaySessionKey, LedgerKernel.isNonEmptyTrimmedKey(key) else {
            throw AppError.internalError(module: "E6b", detail: "missing replaySessionKey for v3 replay save")
        }
        return (LedgerWriterVersion.v1ExactCash, key)
    }

    private func validateSavePreflight(
        engine: TrainingEngine,
        file: TrainingSetFile,
        reader: any TrainingSetReader
    ) throws {
        let validOpening = engine.ledgerMode == .v2Legacy
            ? engine.initialCapital >= 0.0
            : engine.initialCapital > 0.0
        guard PositionManager.invariantsHold(
            shares: engine.position.shares,
            averageCost: engine.position.averageCost,
            totalInvested: engine.position.totalInvested
        ),
        engine.cashBalance.isFinite,
        engine.ledgerMode == .v2Legacy || engine.cashBalance >= 0.0,
        engine.initialCapital.isFinite,
        validOpening else {
            throw AppError.persistence(.dbCorrupted)
        }
        guard file.schemaVersion != 2 else { return }
        let meta = try reader.loadMeta()
        let allCandles = try reader.loadAllCandles()
        let mt = try maxTick(from: allCandles)
        let startTick = try verifyPlayableTickBoundsAndCandles(
            startDatetime: meta.startDatetime,
            globalTickIndex: engine.tick.globalTickIndex,
            allCandles: allCandles,
            maxTick: mt
        )
        _ = try evaluateScheduleOrThrow(
            openingCapital: engine.initialCapital,
            feeSnapshot: engine.fees,
            ops: engine.tradeOperations,
            allCandles: allCandles,
            tickRange: LedgerTickRange(startTick: startTick, cutoffTick: engine.tick.globalTickIndex, maxTick: mt),
            mode: engine.ledgerMode
        )
    }
}
