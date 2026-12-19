import Foundation

struct Schema3ReplayResumeRequest {
    let pending: PendingReplay
    let position: PositionManager
    let source: TrainingRecord
    let sourceMode: LedgerSemanticMode
    let effectiveFee: FeeSnapshot
    let loaded: LoadedResumeTrainingSet
    let diagnostic: PendingReplayDiagnostic?
}

@MainActor
extension TrainingSessionCoordinator {

    // MARK: - Replay Source Effective Fee & Schema 3 Resume Convergence

    func resolveReplaySourceEffectiveFee(source: TrainingRecord) throws -> ReplaySourcePolicy {
        switch source.trainingSetSchemaVersion {
        case 3:
            guard source.totalCapital.isFinite,
                  source.totalCapital > 0.0,
                  source.finalTick >= 0,
                  source.finalTick <= Int(Int32.max) else {
                throw AppError.persistence(.dbCorrupted)
            }
            let rawFeeValid = isValidRawFee(source.feeSnapshot)
            switch source.writerVersion {
            case LedgerWriterVersion.v1ExactCash:
                guard rawFeeValid, (try? source.resolvedClosingCash()) != nil else {
                    throw AppError.persistence(.dbCorrupted)
                }
                return ReplaySourcePolicy(mode: .v3Versioned, effectiveFee: source.feeSnapshot)
            case nil:
                if rawFeeValid {
                    return ReplaySourcePolicy(mode: .v3Versioned, effectiveFee: source.feeSnapshot)
                }
                return ReplaySourcePolicy(
                    mode: .m1HistoricalRead,
                    effectiveFee: source.feeSnapshot.sanitizedForLegacyCorruption()
                )
            default:
                throw AppError.persistence(.dbCorrupted)
            }
        case 2:
            return ReplaySourcePolicy(
                mode: .v2Legacy,
                effectiveFee: source.feeSnapshot.sanitizedForLegacyCorruption()
            )
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    func resolveSchema3ReplayResume(
        _ request: Schema3ReplayResumeRequest,
        persistPathAUpgrade: Bool = true
    ) throws -> Schema3ReplayResolution {
        var effectiveDiag = request.diagnostic
        do {
            if effectiveDiag == nil {
                effectiveDiag = try pendingReplayDiagnosticsPort?.inspectPendingReplayDiagnostic()
            }
            return try evaluateSchema3ReplayResolution(
                request,
                diagnostic: effectiveDiag,
                persistPathAUpgrade: persistPathAUpgrade
            )
        } catch {
            lastPendingReplayDiagnostic = effectiveDiag
            throw (error as? AppError) ?? .persistence(.dbCorrupted)
        }
    }

    private struct ReplayConvergenceContext {
        let pending: PendingReplay
        let position: PositionManager
        let source: TrainingRecord
        let sourceMode: LedgerSemanticMode
        let effectiveFee: FeeSnapshot
        let rawPendingFee: FeeSnapshot
        let allCandles: [Period: [KLineCandle]]
        let tickRange: LedgerTickRange
        let diagnostic: PendingReplayDiagnostic?
        let startTick: Int
    }

    private func evaluateSchema3ReplayResolution(
        _ request: Schema3ReplayResumeRequest,
        diagnostic: PendingReplayDiagnostic?,
        persistPathAUpgrade: Bool = true
    ) throws -> Schema3ReplayResolution {
        if let diagnostic {
            guard isReplayDiagnosticConsistent(diagnostic, with: request.pending) else {
                throw AppError.persistence(.dbCorrupted)
            }
        }
        let pending = request.pending
        let rawPendingFee = diagnostic?.rawFeeSnapshot ?? pending.feeSnapshot
        guard rawPendingFee == request.effectiveFee else {
            throw AppError.persistence(.dbCorrupted)
        }
        let startTick = try verifyPlayableTickBoundsAndCandles(
            startDatetime: request.loaded.meta.startDatetime,
            globalTickIndex: pending.globalTickIndex,
            allCandles: request.loaded.allCandles,
            maxTick: request.loaded.maxTick
        )
        try verifySchema3CheckpointBasics(
            periods: (pending.upperPeriod, pending.lowerPeriod),
            allCandles: request.loaded.allCandles,
            cashBalance: pending.cashBalance,
            accumulatedCapital: pending.accumulatedCapital,
            rawFee: rawPendingFee,
            position: request.position
        )
        let tickRange = LedgerTickRange(startTick: startTick, cutoffTick: pending.globalTickIndex, maxTick: request.loaded.maxTick)
        let ctx = ReplayConvergenceContext(
            pending: pending,
            position: request.position,
            source: request.source,
            sourceMode: request.sourceMode,
            effectiveFee: request.effectiveFee,
            rawPendingFee: rawPendingFee,
            allCandles: request.loaded.allCandles,
            tickRange: tickRange,
            diagnostic: diagnostic,
            startTick: startTick
        )
        if pending.writerVersion == LedgerWriterVersion.v1ExactCash {
            return try verifyV1ReplayResume(ctx)
        }
        guard pending.writerVersion == nil,
              pending.replaySessionKey == nil,
              isValidOldDrawdownDomain(pending.drawdown, openingCapital: pending.accumulatedCapital) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return try convergePre0014ReplayResume(ctx, persistUpgrade: persistPathAUpgrade)
    }

    private func verifyV1ReplayResume(_ ctx: ReplayConvergenceContext) throws -> Schema3ReplayResolution {
        let pending = ctx.pending
        guard ctx.sourceMode == .v3Versioned,
              LedgerKernel.isNonEmptyTrimmedKey(pending.replaySessionKey),
              LedgerNumericBounds.exactOpeningCapitalMatches(pending.accumulatedCapital, expected: ctx.source.totalCapital) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let replayed = try evaluateScheduleOrThrow(
            openingCapital: pending.accumulatedCapital,
            feeSnapshot: ctx.effectiveFee,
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
        return Schema3ReplayResolution(
            pending: pending, mode: .v3Versioned, effectiveFee: ctx.effectiveFee,
            replaySessionKey: pending.replaySessionKey, startTick: ctx.startTick
        )
    }

    private func convergePre0014ReplayResume(
        _ ctx: ReplayConvergenceContext,
        persistUpgrade: Bool = true
    ) throws -> Schema3ReplayResolution {
        let pending = ctx.pending
        if ctx.sourceMode == .v3Versioned,
           LedgerNumericBounds.exactOpeningCapitalMatches(pending.accumulatedCapital, expected: ctx.source.totalCapital),
           let replayed = try? evaluateScheduleOrThrow(
               openingCapital: pending.accumulatedCapital,
               feeSnapshot: ctx.effectiveFee,
               ops: pending.tradeOperations,
               allCandles: ctx.allCandles,
               tickRange: ctx.tickRange,
               mode: .v3Versioned
           ) {
            return try upgradePre0014ReplayPathA(ctx, replayed: replayed, persistUpgrade: persistUpgrade)
        }

        if ctx.source.writerVersion == nil,
           LedgerNumericBounds.openingCapitalMatches(pending.accumulatedCapital, expected: ctx.source.totalCapital) {
            let historical = try evaluateScheduleOrThrow(
                openingCapital: pending.accumulatedCapital,
                feeSnapshot: ctx.effectiveFee,
                ops: pending.tradeOperations,
                allCandles: ctx.allCandles,
                tickRange: ctx.tickRange,
                mode: .m1HistoricalRead
            )
            try verifyCashAndPositionParity(
                cashBalance: pending.cashBalance, position: ctx.position,
                replayedCash: historical.cash, replayedPosition: historical.position
            )
            return Schema3ReplayResolution(
                pending: pending, mode: .m1HistoricalRead, effectiveFee: ctx.effectiveFee,
                replaySessionKey: nil, startTick: ctx.startTick
            )
        }
        throw AppError.persistence(.dbCorrupted)
    }

    private func upgradePre0014ReplayPathA(
        _ ctx: ReplayConvergenceContext,
        replayed: LedgerReplayResult,
        persistUpgrade: Bool = true
    ) throws -> Schema3ReplayResolution {
        let pending = ctx.pending
        try verifyCashAndPositionParity(
            cashBalance: pending.cashBalance, position: ctx.position,
            replayedCash: replayed.cash, replayedPosition: replayed.position
        )
        let previewOrRealKey = persistUpgrade ? makeSessionKey() : "read-only-preview"
        let upgradeInput = RawPre0014ReplayUpgradeInput(
            schemaVersion: pending.trainingSetSchemaVersion,
            writerVersion: pending.writerVersion,
            existingReplaySessionKey: pending.replaySessionKey,
            newReplaySessionKey: previewOrRealKey,
            filename: pending.trainingSetFilename,
            globalTickIndex: pending.globalTickIndex,
            accumulatedCapital: pending.accumulatedCapital,
            cashBalance: pending.cashBalance,
            rawFeeSnapshot: ctx.rawPendingFee,
            position: ctx.position,
            ops: pending.tradeOperations,
            oldDrawdown: pending.drawdown,
            upgradedDrawdown: replayed.drawdown,
            sourceRecord: ctx.source
        )
        try LedgerKernel.verifyPre0014ReplayPendingUpgrade(upgradeInput)
        guard let diagPort = pendingReplayDiagnosticsPort,
              let diag = ctx.diagnostic,
              isReplayDiagnosticConsistent(diag, with: pending) else {
            throw AppError.internalError(
                module: "P4-PendingCAS",
                detail: "missing CAS diagnostic port for pre-0014 replay upgrade"
            )
        }
        guard persistUpgrade else {
            return Schema3ReplayResolution(
                pending: pending, mode: .v3Versioned, effectiveFee: ctx.effectiveFee,
                replaySessionKey: pending.replaySessionKey, startTick: ctx.startTick
            )
        }
        let upgraded = try diagPort.upgradePre0014V3ReplayAtomically(
            expectedCasToken: diag.casToken,
            upgradedDrawdown: replayed.drawdown,
            newReplaySessionKey: previewOrRealKey
        )
        return Schema3ReplayResolution(
            pending: upgraded, mode: .v3Versioned, effectiveFee: ctx.effectiveFee,
            replaySessionKey: upgraded.replaySessionKey, startTick: ctx.startTick
        )
    }

    private func isReplayDiagnosticConsistent(
        _ diag: PendingReplayDiagnostic,
        with pending: PendingReplay
    ) -> Bool {
        diag.casToken.kind == .replay
            && LedgerKernel.isNonEmptyTrimmedKey(diag.casToken.sha256)
            && diag.decodedReplay == pending
            && diag.recordId == pending.recordId
            && diag.startedAt == pending.startedAt
            && diag.replaySessionKey == pending.replaySessionKey
            && diag.writerVersion == pending.writerVersion
            && diag.trainingSetFilename == pending.trainingSetFilename
            && diag.trainingSetSchemaVersion == pending.trainingSetSchemaVersion
            && diag.rawFeeSnapshot == pending.feeSnapshot
    }
}
