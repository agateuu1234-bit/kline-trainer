import Foundation

struct Schema3NormalResolution {
    let pending: PendingTraining
    let mode: LedgerSemanticMode
    let startTick: Int
}

struct Schema3ReplayResolution {
    let pending: PendingReplay
    let mode: LedgerSemanticMode
    let effectiveFee: FeeSnapshot
    let replaySessionKey: String?
    let startTick: Int?
}

struct ReplaySourcePolicy {
    let mode: LedgerSemanticMode
    let effectiveFee: FeeSnapshot
}

@MainActor
extension TrainingSessionCoordinator {

    var pendingTrainingDiagnosticsPort: (any PendingSlotDiagnosticsPort)? {
        (pendingRepo as? any PendingSlotDiagnosticsPort)
            ?? (finalization as? any PendingSlotDiagnosticsPort)
    }

    var pendingReplayDiagnosticsPort: (any PendingSlotDiagnosticsPort)? {
        (pendingReplayRepo as? any PendingSlotDiagnosticsPort)
            ?? (finalization as? any PendingSlotDiagnosticsPort)
    }

    // MARK: - Shared Domain Verification Helpers

    func verifyPlayableTickBoundsAndCandles(
        startDatetime: Int64,
        globalTickIndex: Int,
        allCandles: [Period: [KLineCandle]],
        maxTick: Int
    ) throws -> Int {
        let startTick = TrainingEngine.startTick(forStartDatetime: startDatetime, in: allCandles)
        guard startTick >= 0,
              startTick <= globalTickIndex,
              globalTickIndex <= maxTick else {
            throw AppError.persistence(.dbCorrupted)
        }
        return startTick
    }

    func isValidRawFee(_ fee: FeeSnapshot) -> Bool {
        fee.commissionRate.isFinite && fee.commissionRate >= 0.0
    }

    func isValidOldDrawdownDomain(_ dd: DrawdownAccumulator, openingCapital: Double) -> Bool {
        dd.peakCapital.isFinite
            && dd.peakCapital >= openingCapital
            && dd.peakCapital > 0.0
            && dd.maxDrawdown.isFinite
            && dd.maxDrawdown >= 0.0
            && dd.maxDrawdown <= dd.peakCapital
    }

    func verifyCashAndPositionParity(
        cashBalance: Double,
        position: PositionManager,
        replayedCash: Double,
        replayedPosition: PositionManager
    ) throws {
        let totalTol = PositionManager.invariantTolerance * max(1.0, abs(position.totalInvested))
        guard LedgerNumericBounds.normalizedZero(replayedCash) == LedgerNumericBounds.normalizedZero(cashBalance),
              replayedPosition.shares == position.shares,
              abs(replayedPosition.averageCost - position.averageCost) <= PositionManager.invariantTolerance,
              abs(replayedPosition.totalInvested - position.totalInvested) <= totalTol else {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    func verifySchema3CheckpointBasics(
        periods: (upper: Period, lower: Period),
        allCandles: [Period: [KLineCandle]],
        cashBalance: Double,
        accumulatedCapital: Double,
        rawFee: FeeSnapshot,
        position: PositionManager
    ) throws {
        guard !(allCandles[periods.upper] ?? []).isEmpty,
              !(allCandles[periods.lower] ?? []).isEmpty,
              cashBalance.isFinite, cashBalance >= 0.0,
              accumulatedCapital.isFinite, accumulatedCapital > 0.0,
              isValidRawFee(rawFee),
              PositionManager.invariantsHold(
                  shares: position.shares,
                  averageCost: position.averageCost,
                  totalInvested: position.totalInvested
              ) else {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    func evaluateScheduleOrThrow(
        openingCapital: Double,
        feeSnapshot: FeeSnapshot,
        ops: [TradeOperation],
        allCandles: [Period: [KLineCandle]],
        tickRange: LedgerTickRange,
        mode: LedgerSemanticMode
    ) throws -> LedgerReplayResult {
        switch LedgerKernel.evaluateAtomicTickSchedule(
            openingCapital: openingCapital,
            feeSnapshot: feeSnapshot,
            ops: ops,
            allCandles: allCandles,
            tickRange: tickRange,
            mode: mode
        ) {
        case .success(let res):
            return res
        case .failure:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    // MARK: - Checkpoint Status Check (#303 + Kernel Bounds)

    func evaluatePendingCheckpointStatus(for engine: TrainingEngine) -> CheckpointStatus {
        guard engine.flow.mode == .normal, let key = activeSessionKey else { return .none }
        let loaded: PendingTraining?
        do { loaded = try pendingRepo.loadPending() } catch { return .unreadable }
        guard let pending = loaded, pending.sessionKey == key else { return .none }
        if let leaseCache = cache as? any CacheLeaseProviding {
            let leased: (file: TrainingSetFile, reader: any TrainingSetReader)
            do {
                leased = try leaseCache.acquirePublishedReader(
                    filename: pending.trainingSetFilename,
                    expectedSchemaVersion: pending.trainingSetSchemaVersion,
                    purpose: .checkpointValidation(sessionKey: key),
                    dbFactory: dbFactory
                )
            } catch let appError as AppError where appError == .trainingSet(.fileNotFound) {
                return .trainingSetMissing
            } catch {
                return .unreadable
            }
            defer { leased.reader.close() }
            do {
                let allCandles = try leased.reader.loadAllCandles()
                let mt = try maxTick(from: allCandles)
                let meta = try leased.reader.loadMeta()
                return isCheckpointValidForStatus(pending: pending, allCandles: allCandles, meta: meta, maxTick: mt)
                    ? .usable : .unreadable
            } catch {
                return .unreadable
            }
        }
        let file: TrainingSetFile
        do {
            file = try cachedFile(
                filename: pending.trainingSetFilename,
                expectedSchemaVersion: pending.trainingSetSchemaVersion
            )
        } catch { return .trainingSetMissing }
        do {
            try validateResumableTrainingSet(file: file, pending: pending)
            if pending.trainingSetSchemaVersion == 3 {
                let reader = try openReader(for: file, expectedSchemaVersion: 3)
                defer { reader.close() }
                let allCandles = try reader.loadAllCandles()
                let meta = try reader.loadMeta()
                let mt = try maxTick(from: allCandles)
                return isCheckpointValidForStatus(pending: pending, allCandles: allCandles, meta: meta, maxTick: mt)
                    ? .usable : .unreadable
            }
        } catch { return .unreadable }
        return .usable
    }

    private func isCheckpointValidForStatus(
        pending: PendingTraining,
        allCandles: [Period: [KLineCandle]],
        meta: TrainingSetMeta,
        maxTick: Int
    ) -> Bool {
        if pending.trainingSetSchemaVersion < 3 {
            guard pending.writerVersion == nil else { return false }
            return pending.globalTickIndex >= 0 && pending.globalTickIndex <= maxTick
        }
        guard pending.trainingSetSchemaVersion == 3 else { return false }
        do {
            let expectedEpoch = try validatePendingForResume(pending)
            let expectedOpening = try epochRepo?.activeBalance()
            let position = try decodePosition(pending.positionData)
            let effectiveDiag = try pendingTrainingDiagnosticsPort?.inspectPendingTrainingDiagnostic()
            _ = try evaluateSchema3NormalResolution(
                pending: pending,
                position: position,
                meta: meta,
                allCandles: allCandles,
                maxTick: maxTick,
                expectedEpoch: expectedEpoch,
                expectedOpening: expectedOpening,
                diagnostic: effectiveDiag,
                persistPathAUpgrade: false
            )
            return true
        } catch {
            return false
        }
    }

    // MARK: - Schema 3 Normal Convergence (v1 / Pre-0014 Path A / B / C)

    func resolveSchema3NormalResume(
        pending: PendingTraining,
        position: PositionManager,
        loaded: LoadedResumeTrainingSet,
        expectedEpoch: TrainingEpoch?,
        expectedOpening: Double?,
        diagnostic: PendingTrainingDiagnostic?,
        persistPathAUpgrade: Bool = true
    ) throws -> Schema3NormalResolution {
        var effectiveDiag = diagnostic
        do {
            if effectiveDiag == nil {
                effectiveDiag = try pendingTrainingDiagnosticsPort?.inspectPendingTrainingDiagnostic()
            }
            return try evaluateSchema3NormalResolution(
                pending: pending, position: position, meta: loaded.meta,
                allCandles: loaded.allCandles, maxTick: loaded.maxTick,
                expectedEpoch: expectedEpoch, expectedOpening: expectedOpening,
                diagnostic: effectiveDiag, persistPathAUpgrade: persistPathAUpgrade
            )
        } catch {
            lastPendingTrainingDiagnostic = effectiveDiag
            throw (error as? AppError) ?? .persistence(.dbCorrupted)
        }
    }

    func evaluateSchema3NormalResolution(
        pending: PendingTraining,
        position: PositionManager,
        meta: TrainingSetMeta,
        allCandles: [Period: [KLineCandle]],
        maxTick: Int,
        expectedEpoch: TrainingEpoch?,
        expectedOpening: Double?,
        diagnostic: PendingTrainingDiagnostic?,
        persistPathAUpgrade: Bool = true
    ) throws -> Schema3NormalResolution {
        if let diagnostic {
            guard isNormalDiagnosticConsistent(diagnostic, with: pending) else {
                throw AppError.persistence(.dbCorrupted)
            }
        }
        let startTick = try verifyPlayableTickBoundsAndCandles(
            startDatetime: meta.startDatetime,
            globalTickIndex: pending.globalTickIndex,
            allCandles: allCandles,
            maxTick: maxTick
        )
        let rawFee = diagnostic?.rawFeeSnapshot ?? pending.feeSnapshot
        try verifySchema3CheckpointBasics(
            periods: (pending.upperPeriod, pending.lowerPeriod),
            allCandles: allCandles,
            cashBalance: pending.cashBalance,
            accumulatedCapital: pending.accumulatedCapital,
            rawFee: rawFee,
            position: position
        )
        guard LedgerKernel.isNonEmptyTrimmedKey(pending.sessionKey) else {
            throw AppError.persistence(.dbCorrupted)
        }
        if let expectedEpoch {
            guard pending.epochId == expectedEpoch.id,
                  pending.epochRevision == expectedEpoch.revision else {
                throw AppError.internalError(
                    module: "P4-Epoch",
                    detail: "pending checkpoint belongs to inactive or superseded epoch"
                )
            }
        }
        let tickRange = LedgerTickRange(startTick: startTick, cutoffTick: pending.globalTickIndex, maxTick: maxTick)

        let ctx = NormalConvergenceContext(
            pending: pending, position: position, rawFee: rawFee,
            allCandles: allCandles, tickRange: tickRange,
            expectedEpoch: expectedEpoch, expectedOpening: expectedOpening,
            diagnostic: diagnostic, startTick: startTick
        )
        if pending.writerVersion == LedgerWriterVersion.v1ExactCash {
            return try verifyV1NormalResume(ctx)
        }
        guard pending.writerVersion == nil,
              isValidOldDrawdownDomain(pending.drawdown, openingCapital: pending.accumulatedCapital) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return try convergePre0014NormalResume(ctx, persistUpgrade: persistPathAUpgrade)
    }

    private struct NormalConvergenceContext {
        let pending: PendingTraining
        let position: PositionManager
        let rawFee: FeeSnapshot
        let allCandles: [Period: [KLineCandle]]
        let tickRange: LedgerTickRange
        let expectedEpoch: TrainingEpoch?
        let expectedOpening: Double?
        let diagnostic: PendingTrainingDiagnostic?
        let startTick: Int
    }

    private func verifyV1NormalResume(_ ctx: NormalConvergenceContext) throws -> Schema3NormalResolution {
        let pending = ctx.pending
        if let expectedOpening = ctx.expectedOpening {
            guard LedgerNumericBounds.exactOpeningCapitalMatches(pending.accumulatedCapital, expected: expectedOpening) else {
                throw AppError.internalError(module: "P4-Epoch", detail: "pending checkpoint opening capital mismatch")
            }
        }
        let replayed = try evaluateScheduleOrThrow(
            openingCapital: pending.accumulatedCapital,
            feeSnapshot: ctx.rawFee,
            ops: pending.tradeOperations,
            allCandles: ctx.allCandles,
            tickRange: ctx.tickRange,
            mode: .v3Versioned
        )
        try verifyCashAndPositionParity(
            cashBalance: pending.cashBalance, position: ctx.position,
            replayedCash: replayed.cash, replayedPosition: replayed.position
        )
        guard isValidOldDrawdownDomain(pending.drawdown, openingCapital: pending.accumulatedCapital),
              replayed.drawdown.peakCapital == pending.drawdown.peakCapital,
              replayed.drawdown.maxDrawdown == pending.drawdown.maxDrawdown else {
            throw AppError.persistence(.dbCorrupted)
        }
        return Schema3NormalResolution(pending: pending, mode: .v3Versioned, startTick: ctx.startTick)
    }

    private func convergePre0014NormalResume(
        _ ctx: NormalConvergenceContext,
        persistUpgrade: Bool = true
    ) throws -> Schema3NormalResolution {
        let pending = ctx.pending
        let exactOpeningEligible = ctx.expectedOpening.map {
            LedgerNumericBounds.exactOpeningCapitalMatches(pending.accumulatedCapital, expected: $0)
        } ?? true
        if exactOpeningEligible,
           let replayed = try? evaluateScheduleOrThrow(
               openingCapital: pending.accumulatedCapital,
               feeSnapshot: ctx.rawFee,
               ops: pending.tradeOperations,
               allCandles: ctx.allCandles,
               tickRange: ctx.tickRange,
               mode: .v3Versioned
           ) {
            return try upgradePre0014NormalPathA(ctx, replayed: replayed, persistUpgrade: persistUpgrade)
        }

        if let expectedOpening = ctx.expectedOpening,
           LedgerNumericBounds.openingCapitalMatches(pending.accumulatedCapital, expected: expectedOpening) {
            let historical = try evaluateScheduleOrThrow(
                openingCapital: pending.accumulatedCapital,
                feeSnapshot: ctx.rawFee,
                ops: pending.tradeOperations,
                allCandles: ctx.allCandles,
                tickRange: ctx.tickRange,
                mode: .m1HistoricalRead
            )
            try verifyCashAndPositionParity(
                cashBalance: pending.cashBalance, position: ctx.position,
                replayedCash: historical.cash, replayedPosition: historical.position
            )
            return Schema3NormalResolution(pending: pending, mode: .m1HistoricalRead, startTick: ctx.startTick)
        }
        throw AppError.persistence(.dbCorrupted)
    }

    private func upgradePre0014NormalPathA(
        _ ctx: NormalConvergenceContext,
        replayed: LedgerReplayResult,
        persistUpgrade: Bool = true
    ) throws -> Schema3NormalResolution {
        let pending = ctx.pending
        try verifyCashAndPositionParity(
            cashBalance: pending.cashBalance, position: ctx.position,
            replayedCash: replayed.cash, replayedPosition: replayed.position
        )
        let upgradeInput = RawPre0014NormalUpgradeInput(
            schemaVersion: pending.trainingSetSchemaVersion,
            writerVersion: pending.writerVersion,
            sessionKey: pending.sessionKey,
            epochId: pending.epochId,
            epochRevision: pending.epochRevision,
            expectedEpoch: ctx.expectedEpoch,
            expectedOpeningCapital: ctx.expectedOpening,
            globalTickIndex: pending.globalTickIndex,
            accumulatedCapital: pending.accumulatedCapital,
            cashBalance: pending.cashBalance,
            rawFeeSnapshot: ctx.rawFee,
            position: ctx.position,
            ops: pending.tradeOperations,
            oldDrawdown: pending.drawdown,
            upgradedDrawdown: replayed.drawdown
        )
        try LedgerKernel.verifyPre0014NormalPendingUpgrade(upgradeInput)
        guard let diagPort = pendingTrainingDiagnosticsPort,
              let diag = ctx.diagnostic,
              isNormalDiagnosticConsistent(diag, with: pending) else {
            throw AppError.internalError(
                module: "P4-PendingCAS",
                detail: "missing CAS diagnostic port for pre-0014 normal upgrade"
            )
        }
        guard persistUpgrade else {
            return Schema3NormalResolution(pending: pending, mode: .v3Versioned, startTick: ctx.startTick)
        }
        let upgraded = try diagPort.upgradePre0014V3PendingAtomically(
            expectedCasToken: diag.casToken,
            upgradedDrawdown: replayed.drawdown
        )
        return Schema3NormalResolution(pending: upgraded, mode: .v3Versioned, startTick: ctx.startTick)
    }

    private func isNormalDiagnosticConsistent(
        _ diag: PendingTrainingDiagnostic,
        with pending: PendingTraining
    ) -> Bool {
        guard diag.casToken.kind == .normal,
              LedgerKernel.isNonEmptyTrimmedKey(diag.casToken.sha256),
              diag.decodedPending == pending,
              diag.trainingSetFilename == pending.trainingSetFilename,
              diag.trainingSetSchemaVersion == pending.trainingSetSchemaVersion,
              diag.globalTickIndex == pending.globalTickIndex,
              diag.startedAt == pending.startedAt,
              let cap = diag.accumulatedCapital, cap.isFinite, cap == pending.accumulatedCapital,
              let cash = diag.cashBalance, cash.isFinite, cash == pending.cashBalance,
              diag.sessionKey == pending.sessionKey,
              diag.epochId == pending.epochId,
              diag.epochRevision == pending.epochRevision,
              diag.writerVersion == pending.writerVersion,
              diag.rawFeeSnapshot == pending.feeSnapshot else {
            return false
        }
        if let raw = diag.rawCheckpoint {
            guard raw.trainingSetFilename == pending.trainingSetFilename,
                  raw.trainingSetSchemaVersion == pending.trainingSetSchemaVersion,
                  raw.globalTickIndex == pending.globalTickIndex,
                  raw.sessionKey == pending.sessionKey,
                  raw.epochId == pending.epochId,
                  raw.epochRevision == pending.epochRevision,
                  raw.writerVersion == pending.writerVersion,
                  raw.rawFeeSnapshot == pending.feeSnapshot,
                  raw.cashBalance.isFinite, raw.cashBalance == pending.cashBalance,
                  raw.accumulatedCapital.isFinite, raw.accumulatedCapital == pending.accumulatedCapital else {
                return false
            }
        }
        return true
    }
}
