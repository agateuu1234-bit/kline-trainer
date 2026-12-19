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
              verifyPendingTrainingReadback(expected: pending, actual: readBack) else {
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
              verifyPendingReplayReadback(
                expected: replay,
                recordId: recordId,
                replaySessionKey: targetReplayKey,
                readInfo: readInfo,
                readSlot: readSlot
              ) else {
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

    // MARK: - Complete Semantic Readback Verification

    private struct ReadbackPayload {
        let filename: String
        let schemaVersion: Int
        let writerVersion: Int?
        let startedAt: Int64
        let globalTickIndex: Int
        let upperPeriod: Period
        let lowerPeriod: Period
        let cashBalance: Double
        let accumulatedCapital: Double
        let positionData: Data
        let tradeOperations: [TradeOperation]
        let drawdown: DrawdownAccumulator
        let feeSnapshot: FeeSnapshot
        let lossy: LossyDrawingArray
        let drawingDefaultStyle: DrawingDefaultStyle?
        let periodPaneState: SessionPeriodPaneState?

        init(_ p: PendingTraining) {
            filename = p.trainingSetFilename
            schemaVersion = p.trainingSetSchemaVersion
            writerVersion = p.writerVersion
            startedAt = p.startedAt
            globalTickIndex = p.globalTickIndex
            upperPeriod = p.upperPeriod
            lowerPeriod = p.lowerPeriod
            cashBalance = p.cashBalance
            accumulatedCapital = p.accumulatedCapital
            positionData = p.positionData
            tradeOperations = p.tradeOperations
            drawdown = p.drawdown
            feeSnapshot = p.feeSnapshot
            lossy = p.lossy
            drawingDefaultStyle = p.drawingDefaultStyle
            periodPaneState = p.periodPaneState
        }

        init(_ r: PendingReplay) {
            filename = r.trainingSetFilename
            schemaVersion = r.trainingSetSchemaVersion
            writerVersion = r.writerVersion
            startedAt = r.startedAt
            globalTickIndex = r.globalTickIndex
            upperPeriod = r.upperPeriod
            lowerPeriod = r.lowerPeriod
            cashBalance = r.cashBalance
            accumulatedCapital = r.accumulatedCapital
            positionData = r.positionData
            tradeOperations = r.tradeOperations
            drawdown = r.drawdown
            feeSnapshot = r.feeSnapshot
            lossy = r.lossy
            drawingDefaultStyle = r.drawingDefaultStyle
            periodPaneState = r.periodPaneState
        }
    }

    private func verifyPendingTrainingReadback(expected: PendingTraining, actual: PendingTraining) -> Bool {
        actual.sessionKey == expected.sessionKey
            && actual.epochId == expected.epochId
            && actual.epochRevision == expected.epochRevision
            && verifyCommonReadbackPayload(expected: ReadbackPayload(expected), actual: ReadbackPayload(actual))
    }

    private func verifyPendingReplayReadback(
        expected: PendingReplay,
        recordId: Int64,
        replaySessionKey: String?,
        readInfo: ReplaySlotInfo,
        readSlot: PendingReplay
    ) -> Bool {
        readInfo.recordId == recordId
            && readInfo.replaySessionKey == replaySessionKey
            && readInfo.trainingSetFilename == expected.trainingSetFilename
            && readInfo.trainingSetSchemaVersion == expected.trainingSetSchemaVersion
            && readInfo.writerVersion == expected.writerVersion
            && readInfo.startedAt == expected.startedAt
            && readSlot.recordId == recordId
            && readSlot.replaySessionKey == replaySessionKey
            && verifyCommonReadbackPayload(expected: ReadbackPayload(expected), actual: ReadbackPayload(readSlot))
    }

    private func verifyCommonReadbackPayload(expected: ReadbackPayload, actual: ReadbackPayload) -> Bool {
        guard actual.filename == expected.filename,
              actual.schemaVersion == expected.schemaVersion,
              actual.writerVersion == expected.writerVersion,
              actual.startedAt == expected.startedAt,
              actual.globalTickIndex == expected.globalTickIndex,
              actual.upperPeriod == expected.upperPeriod,
              actual.lowerPeriod == expected.lowerPeriod,
              // Normal Swift Double `==` normalizes signed zero (-0.0 == 0.0); explicit `.isFinite` blocks infinities.
              actual.cashBalance.isFinite, expected.cashBalance.isFinite,
              actual.cashBalance == expected.cashBalance,
              actual.accumulatedCapital.isFinite, expected.accumulatedCapital.isFinite,
              actual.accumulatedCapital == expected.accumulatedCapital,
              readbackPositionsMatch(expectedData: expected.positionData, actualData: actual.positionData),
              readbackTradeOpsMatch(expected.tradeOperations, actual.tradeOperations),
              readbackDrawdownsMatch(expected.drawdown, actual.drawdown),
              readbackFeeSnapshotsMatch(
                  expected: expected.feeSnapshot,
                  actual: actual.feeSnapshot,
                  schemaVersion: expected.schemaVersion
              ),
              actual.lossy.isSemanticallyEquivalent(to: expected.lossy),
              // DrawingDefaultStyleColumn.decode clamps thickness via `.sanitized()` on read.
              actual.drawingDefaultStyle == expected.drawingDefaultStyle.map({ $0.sanitized() }),
              actual.periodPaneState == expected.periodPaneState else {
            return false
        }
        return true
    }

    private func readbackPositionsMatch(expectedData: Data, actualData: Data) -> Bool {
        let decoder = JSONDecoder()
        // Decode rather than comparing raw bytes so key-order roundtrips pass, then require exact decoded equality
        // (same saved payload is stored Base64 and returned; normal Swift Double == normalizes signed zero).
        guard let exp = try? decoder.decode(PositionManager.self, from: expectedData),
              let act = try? decoder.decode(PositionManager.self, from: actualData),
              exp.averageCost.isFinite, act.averageCost.isFinite,
              exp.totalInvested.isFinite, act.totalInvested.isFinite else {
            return false
        }
        return act == exp
    }

    private func readbackTradeOpsMatch(_ expected: [TradeOperation], _ actual: [TradeOperation]) -> Bool {
        guard expected.count == actual.count else { return false }
        return zip(expected, actual).allSatisfy { exp, act in
            exp.price.isFinite && exp.commission.isFinite && exp.stampDuty.isFinite && exp.totalCost.isFinite
                && act.price.isFinite && act.commission.isFinite && act.stampDuty.isFinite && act.totalCost.isFinite
                && act == exp
        }
    }

    private func readbackDrawdownsMatch(_ expected: DrawdownAccumulator, _ actual: DrawdownAccumulator) -> Bool {
        expected.peakCapital.isFinite && expected.maxDrawdown.isFinite
            && actual.peakCapital.isFinite && actual.maxDrawdown.isFinite
            && actual == expected
    }

    private func readbackFeeSnapshotsMatch(expected: FeeSnapshot, actual: FeeSnapshot, schemaVersion: Int) -> Bool {
        // Legacy schemaVersion < 3 repositories apply `sanitizedForLegacyCorruption()` when decoding rows;
        // schemaVersion == 3 forbids silent fee sanitization.
        let normalizedExpected = schemaVersion < 3 ? expected.sanitizedForLegacyCorruption() : expected
        return normalizedExpected.commissionRate.isFinite
            && actual.commissionRate.isFinite
            && actual == normalizedExpected
    }
}
