import Foundation

struct ReviewBundleTarget {
    let record: TrainingRecord
    let ops: [TradeOperation]
    let drawings: [DrawingObject]
    let file: TrainingSetFile
}

struct VerifiedReviewSession {
    let target: ReviewBundleTarget
    let reader: any TrainingSetReader
    let engine: TrainingEngine
}

@MainActor
extension TrainingSessionCoordinator {

    func openAndVerifyReviewSession(
        recordId: Int64,
        context: ReviewSeedContext
    ) throws -> VerifiedReviewSession {
        let (record, ops, drawings) = try loadReviewBundle(recordId: recordId, context: context)
        let (reader, file, payload) = try openAndReadForRecord(
            filename: record.trainingSetFilename,
            expectedSchemaVersion: record.trainingSetSchemaVersion,
            purpose: .review,
            read: readReviewPayload
        )
        let target = ReviewBundleTarget(record: record, ops: ops, drawings: drawings, file: file)
        let engine = try makeAndVerifyReviewEngine(
            reader: reader,
            target: target,
            payload: payload,
            recordId: recordId,
            startTickOverride: context.startTickOverride
        )
        return VerifiedReviewSession(target: target, reader: reader, engine: engine)
    }

    private func loadReviewBundle(
        recordId: Int64,
        context: ReviewSeedContext
    ) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        if let preloaded = context.preloadedRecordBundle {
            return preloaded
        }
        let raw = try recordRepo.loadRecordBundleRawFees(id: recordId)
        if raw.0.trainingSetSchemaVersion == 3,
           raw.0.writerVersion == LedgerWriterVersion.v1ExactCash {
            return raw
        }
        if raw.0.writerVersion == nil {
            return try recordRepo.loadRecordBundle(id: recordId)
        }
        throw AppError.persistence(.dbCorrupted)
    }

    private func readReviewPayload(from reader: any TrainingSetReader) throws -> LoadedReviewTrainingSet {
        LoadedReviewTrainingSet(allCandles: try reader.loadAllCandles(), meta: try reader.loadMeta())
    }

    private func makeAndVerifyReviewEngine(
        reader: any TrainingSetReader,
        target: ReviewBundleTarget,
        payload: LoadedReviewTrainingSet,
        recordId: Int64,
        startTickOverride: Int?
    ) throws -> TrainingEngine {
        let engine: TrainingEngine
        let metaStartTick: Int
        do {
            metaStartTick = TrainingEngine.startTick(
                forStartDatetime: payload.meta.startDatetime, in: payload.allCandles
            )
            let mt = try maxTick(from: payload.allCandles)
            let ledgerMode = LedgerKernel.mode(
                forSchemaVersion: target.record.trainingSetSchemaVersion,
                writerVersion: target.record.writerVersion
            )
            if ledgerMode != .v2Legacy {
                guard metaStartTick >= 0,
                      metaStartTick <= target.record.finalTick,
                      target.record.finalTick <= mt else {
                    throw AppError.persistence(.dbCorrupted)
                }
            }
            if let override = startTickOverride,
               override < metaStartTick || override > target.record.finalTick || override < 0 {
                try reviewArchiveRepo.clearWorking(recordId: recordId)
                throw Self.invalidResumeTickError
            }
            let resolvedClosing = try resolveReviewClosingCash(record: target.record, ledgerMode: ledgerMode)
            let playableStart: Int? = target.file.schemaVersion == 3 ? metaStartTick : nil
            let periodInit = resolvePeriodPaneInit(allCandles: payload.allCandles)
            engine = try TrainingEngine.make(
                .review(record: target.record, startTick: metaStartTick),
                allCandles: payload.allCandles,
                initialTick: startTickOverride ?? metaStartTick,
                initialCapital: target.record.totalCapital,
                initialCashBalance: resolvedClosing,
                initialMarkers: markers(from: target.ops),
                initialDrawings: target.drawings,
                initialTradeOperations: target.ops,
                initialUpperPeriod: periodInit.upper,
                initialLowerPeriod: periodInit.lower,
                initialSessionPeriodOrder: periodInit.state.periodOrder,
                initialPaneMode: periodInit.state.paneMode,
                initialActivePanel: periodInit.state.activePanel,
                initialSinglePaneReturnSide: periodInit.state.singlePaneReturnSide,
                initialMultiGridConfig: periodInit.state.multiGridConfig,
                initialMultiGridWindowStartIndex: periodInit.state.multiGridWindowStartIndex,
                initialGlobalPeriodOrderBaseline: periodInit.state.globalPeriodOrderBaseline,
                initialGlobalMultiGridConfigBaseline: periodInit.state.globalMultiGridConfigBaseline,
                ledgerMode: ledgerMode,
                playableStartTick: playableStart
            )
        } catch {
            reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
        try verifyReviewLedgerEndpoint(
            reader: reader,
            engine: engine,
            record: target.record,
            allCandles: payload.allCandles,
            startTick: metaStartTick
        )
        return engine
    }

    private func resolveReviewClosingCash(
        record: TrainingRecord,
        ledgerMode: LedgerSemanticMode
    ) throws -> Double {
        guard ledgerMode == .v3Versioned else {
            return record.totalCapital + record.profit
        }
        guard isValidRawFee(record.feeSnapshot),
              record.totalCapital.isFinite,
              record.totalCapital > 0.0 else {
            throw AppError.persistence(.dbCorrupted)
        }
        return try record.resolvedClosingCash()
    }

    private func verifyReviewLedgerEndpoint(
        reader: any TrainingSetReader,
        engine: TrainingEngine,
        record: TrainingRecord,
        allCandles: [Period: [KLineCandle]],
        startTick: Int
    ) throws {
        do {
            if engine.ledgerMode == .v2Legacy {
                let finalState = try ReviewLedger.state(
                    atTick: engine.tick.maxTick,
                    ops: engine.tradeOperations,
                    initialCapital: engine.initialCapital,
                    markPriceAtTick: { engine.markPrice(atTick: $0) }
                )
                guard abs((finalState.totalCapital - engine.initialCapital) - record.profit) <= 1e-4,
                      abs(finalState.returnRate - record.returnRate) <= 1e-7 else {
                    throw AppError.persistence(.dbCorrupted)
                }
                return
            }

            let reviewContext = ReviewLedgerContext(
                feeSnapshot: record.feeSnapshot,
                allCandles: allCandles,
                startTick: startTick,
                finalTick: record.finalTick,
                maxTick: engine.tick.maxTick,
                mode: engine.ledgerMode
            )
            let finalState = try ReviewLedger.state(
                atTick: record.finalTick,
                ops: engine.tradeOperations,
                initialCapital: engine.initialCapital,
                context: reviewContext
            )
            if engine.ledgerMode == .v3Versioned {
                let expectedClosing = try record.resolvedClosingCash()
                guard case .finite(let exactTotalCapital) = finalState.equityValuation else {
                    throw AppError.persistence(.dbCorrupted)
                }
                let expectedReturn = engine.initialCapital > 0
                    ? LedgerNumericBounds.normalizedZero(record.profit / engine.initialCapital)
                    : 0.0
                let exactProfit = LedgerNumericBounds.normalizedZero(exactTotalCapital - engine.initialCapital)
                guard LedgerNumericBounds.normalizedZero(finalState.cash) == LedgerNumericBounds.normalizedZero(expectedClosing),
                      exactProfit == LedgerNumericBounds.normalizedZero(record.profit),
                      expectedReturn == LedgerNumericBounds.normalizedZero(record.returnRate) else {
                    throw AppError.persistence(.dbCorrupted)
                }
            } else {
                guard abs((finalState.totalCapital - engine.initialCapital) - record.profit) <= 1e-4,
                      abs(finalState.returnRate - record.returnRate) <= 1e-7 else {
                    throw AppError.persistence(.dbCorrupted)
                }
            }
        } catch {
            reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }
}
