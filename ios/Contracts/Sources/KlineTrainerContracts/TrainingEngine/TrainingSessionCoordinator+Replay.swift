import Foundation

struct ReplayBaseline: Equatable {
    let tick: Int
    let ops: Int
    let drawingsSig: String
    let upper: Period
    let lower: Period
    let defaultStyle: DrawingDefaultStyle
    let periodPaneState: SessionPeriodPaneState

    @MainActor
    static func capture(from engine: TrainingEngine) -> ReplayBaseline {
        ReplayBaseline(
            tick: engine.tick.globalTickIndex,
            ops: engine.tradeOperations.count,
            drawingsSig: canonicalDrawingsSignature(engine.drawings),
            upper: engine.upperPanel.period,
            lower: engine.lowerPanel.period,
            defaultStyle: engine.drawingSession.defaultStyle,
            periodPaneState: engine.sessionPeriodPaneState
        )
    }

    @MainActor
    func matches(_ engine: TrainingEngine) -> Bool {
        tick == engine.tick.globalTickIndex
            && ops == engine.tradeOperations.count
            && drawingsSig == canonicalDrawingsSignature(engine.drawings)
            && upper == engine.upperPanel.period
            && lower == engine.lowerPanel.period
            && defaultStyle == engine.drawingSession.defaultStyle
            && periodPaneState == engine.sessionPeriodPaneState
    }
}

private struct ReplayTrainingPayload {
    let allCandles: [Period: [KLineCandle]]
    let meta: TrainingSetMeta
    let maxTick: Int
}

extension TrainingSessionCoordinator {
    /// Replay 模式（spec L1673）：loadRecordBundleRawFees → 解析源有效费率 → 打开 reader → ReplayFlow。
    public func replay(recordId: Int64) async throws -> TrainingEngine {
        lastPendingReplayDiagnostic = nil
        let (record, _, _) = try recordRepo.loadRecordBundleRawFees(id: recordId)
        let policy = try resolveReplaySourceEffectiveFee(source: record)
        let (reader, file, payload) = try openAndReadForRecord(
            filename: record.trainingSetFilename,
            expectedSchemaVersion: record.trainingSetSchemaVersion,
            purpose: .freshReplay,
            read: readReplayPayload
        )
        return try makeAndActivateFreshReplay(
            reader: reader,
            file: file,
            record: record,
            payload: payload,
            ledgerMode: policy.mode,
            effectiveFee: policy.effectiveFee
        )
    }

    /// 新需求10：续局 replay。schema 3 严格 Path A/B/C（Path C 绝不清槽/不静默回退）；schema 2 维持旧清槽回 nil 行为。
    public func resumePendingReplay(recordId: Int64) async throws -> TrainingEngine? {
        lastPendingReplayDiagnostic = nil
        let diagPort = pendingReplayDiagnosticsPort
        let info: ReplaySlotInfo?
        do {
            info = try pendingReplayRepo.loadReplaySlotInfo()
        } catch {
            if let preDiag = try? diagPort?.inspectPendingReplayDiagnostic(),
               preDiag.trainingSetSchemaVersion == 3 {
                lastPendingReplayDiagnostic = preDiag
            }
            throw error
        }
        guard let info, info.recordId == recordId else { return nil }
        if info.trainingSetSchemaVersion == 3 {
            return try resumeSchema3ReplaySession(
                recordId: recordId,
                preDiagnostic: try? diagPort?.inspectPendingReplayDiagnostic()
            )
        }
        guard let (pending, position) = try loadReplaySlotForResume() else { return nil }
        guard let record = try loadVerifiedReplayTarget(for: pending) else { return nil }
        guard let loaded = try loadTrainingSetForResume(
            filename: pending.trainingSetFilename,
            expectedSchemaVersion: pending.trainingSetSchemaVersion,
            purpose: .pendingResume(.replay(
                recordId: pending.recordId,
                startedAt: pending.startedAt,
                replaySessionKey: pending.replaySessionKey
            )),
            errorModule: "E6b"
        ) else { return nil }
        guard isReplaySnapshotValid(pending, allCandles: loaded.allCandles, maxTick: loaded.maxTick) else {
            loaded.reader.close()
            try pendingReplayRepo.clearReplay()
            try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
            return nil
        }
        return try makeAndActivateResumedReplay(
            resolution: Schema3ReplayResolution(
                pending: pending,
                mode: .v2Legacy,
                effectiveFee: pending.feeSnapshot,
                replaySessionKey: nil,
                startTick: nil
            ),
            position: position,
            record: record,
            loaded: loaded
        )
    }

    func saveReplayProgress(engine: TrainingEngine) throws {
        try saveReplayProgressCore(engine: engine, allowBoundarySave: false)
    }

    /// 非持久化 replay 结算 payload（RFC §4.4e）：两 guard → fenceAndDrainAutosaves → 构建 payload → key-isolated 清槽 → 返回。
    public func replaySettlementPayload(engine: TrainingEngine) async throws -> TrainingRecord {
        guard engine.flow.mode == .replay else {
            throw AppError.internalError(module: "E6b", detail: "replaySettlementPayload requires replay flow")
        }
        guard !isFinalizeBlockedPendingReconciliation else {
            throw AppError.persistence(.dbCorrupted)
        }
        guard activeEngine === engine, let reader = activeReader, let file = activeFile,
              let recordId = activeRecord?.id else {
            throw AppError.internalError(
                module: "E6b", detail: "replaySettlementPayload without active session context"
            )
        }
        let boundaryGeneration = autosaveGeneration
        await fenceAndDrainAutosaves()
        do {
            try Task.checkCancellation()
            let meta = try reader.loadMeta()
            let record = buildSettlementRecord(engine: engine, file: file, meta: meta)
            if let replayKey = activeReplaySessionKey {
                _ = try pendingReplayRepo.clearReplay(ifReplaySessionKey: replayKey)
            } else {
                try pendingReplayRepo.clearReplay(ifRecordId: recordId)
            }
            isFinalizedOrDiscarded = true
            try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
            return record
        } catch {
            restoreAutosavesAfterAbortedBoundary(expectedGeneration: boundaryGeneration)
            throw (error as? AppError) ?? .internalError(module: "E6b", detail: "replaySettlementPayload: \(error)")
        }
    }

    /// 新需求10：该记录是否有可续局 replay 暂存（严格排除已损坏的 schema3 重投槽）。
    public func hasResumableReplay(recordId: Int64) -> Bool {
        if case .resumable(let slotRecordId) = probePendingReplayForHome() {
            return slotRecordId == recordId
        }
        return false
    }

    /// review-redesign Task 11：当前 replay 续局单槽归属的 recordId。
    public func replaySlotRecordId() -> Int64? {
        try? replaySlotRecordIdThrowing()
    }

    func replaySlotRecordIdThrowing() throws -> Int64? {
        try pendingReplayRepo.loadReplaySlotInfo()?.recordId
    }

    private func loadReplaySlotForResume() throws -> (pending: PendingReplay, position: PositionManager)? {
        do {
            guard let pending = try pendingReplayRepo.loadReplay() else { return nil }
            let position = try decodePosition(pending.positionData)
            return (pending, position)
        } catch let error as AppError {
            if case .persistence(.dbCorrupted) = error {
                try pendingReplayRepo.clearReplay()
                try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
                return nil
            }
            throw error
        }
    }

    private func loadVerifiedReplayTarget(
        for pending: PendingReplay
    ) throws -> TrainingRecord? {
        let (record, _, _) = try recordRepo.loadRecordBundle(id: pending.recordId)
        guard pending.trainingSetFilename == record.trainingSetFilename,
              pending.trainingSetSchemaVersion == record.trainingSetSchemaVersion else {
            try pendingReplayRepo.clearReplay()
            try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
            return nil
        }
        return record
    }

    private func readReplayPayload(from reader: any TrainingSetReader) throws -> ReplayTrainingPayload {
        let allCandles = try reader.loadAllCandles()
        let meta = try reader.loadMeta()
        let mt = try maxTick(from: allCandles)
        return ReplayTrainingPayload(allCandles: allCandles, meta: meta, maxTick: mt)
    }

    private struct Schema3ReplayPrerequisites {
        let pending: PendingReplay
        let position: PositionManager
        let source: TrainingRecord
        let sourceMode: LedgerSemanticMode
        let effectiveFee: FeeSnapshot
    }

    private func resumeSchema3ReplaySession(
        recordId: Int64,
        preDiagnostic: PendingReplayDiagnostic?
    ) throws -> TrainingEngine {
        let capturedDiag = preDiagnostic ?? (try? pendingReplayDiagnosticsPort?.inspectPendingReplayDiagnostic())
        let prereq = try loadSchema3ReplayPrerequisites(recordId: recordId, capturedDiag: capturedDiag)
        let loaded = try loadSchema3ReplayTrainingSet(pending: prereq.pending, capturedDiag: capturedDiag)
        do {
            let resolved = try resolveSchema3ReplayResume(
                Schema3ReplayResumeRequest(
                    pending: prereq.pending,
                    position: prereq.position,
                    source: prereq.source,
                    sourceMode: prereq.sourceMode,
                    effectiveFee: prereq.effectiveFee,
                    loaded: loaded,
                    diagnostic: capturedDiag
                )
            )
            return try makeAndActivateResumedReplay(
                resolution: resolved,
                position: prereq.position,
                record: prereq.source,
                loaded: loaded
            )
        } catch {
            loaded.reader.close()
            lastPendingReplayDiagnostic = capturedDiag
            throw (error as? AppError) ?? .internalError(module: "E6b", detail: String(describing: error))
        }
    }

    private func loadSchema3ReplayPrerequisites(
        recordId: Int64,
        capturedDiag: PendingReplayDiagnostic?
    ) throws -> Schema3ReplayPrerequisites {
        do {
            guard let pending = try pendingReplayRepo.loadReplay() else {
                throw AppError.persistence(.dbCorrupted)
            }
            let position = try decodePosition(pending.positionData)
            let (source, _, _) = try recordRepo.loadRecordBundleRawFees(id: pending.recordId)
            guard pending.recordId == recordId,
                  pending.trainingSetFilename == source.trainingSetFilename,
                  pending.trainingSetSchemaVersion == 3,
                  source.trainingSetSchemaVersion == 3 else {
                throw AppError.persistence(.dbCorrupted)
            }
            let policy = try resolveReplaySourceEffectiveFee(source: source)
            let rawPendingFee = capturedDiag?.rawFeeSnapshot ?? pending.feeSnapshot
            guard rawPendingFee == policy.effectiveFee else {
                throw AppError.persistence(.dbCorrupted)
            }
            return Schema3ReplayPrerequisites(
                pending: pending,
                position: position,
                source: source,
                sourceMode: policy.mode,
                effectiveFee: policy.effectiveFee
            )
        } catch {
            lastPendingReplayDiagnostic = capturedDiag
            throw (error as? AppError) ?? .persistence(.dbCorrupted)
        }
    }

    private func loadSchema3ReplayTrainingSet(
        pending: PendingReplay,
        capturedDiag: PendingReplayDiagnostic?
    ) throws -> LoadedResumeTrainingSet {
        let loadedOpt: LoadedResumeTrainingSet?
        do {
            loadedOpt = try loadTrainingSetForResume(
                filename: pending.trainingSetFilename,
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.replay(
                    recordId: pending.recordId,
                    startedAt: pending.startedAt,
                    replaySessionKey: pending.replaySessionKey
                )),
                errorModule: "E6b"
            )
        } catch {
            lastPendingReplayDiagnostic = capturedDiag
            throw error
        }
        guard let loaded = loadedOpt else {
            lastPendingReplayDiagnostic = capturedDiag
            throw AppError.persistence(.dbCorrupted)
        }
        return loaded
    }

    private func makeAndActivateFreshReplay(
        reader: any TrainingSetReader,
        file: TrainingSetFile,
        record: TrainingRecord,
        payload: ReplayTrainingPayload,
        ledgerMode: LedgerSemanticMode,
        effectiveFee: FeeSnapshot
    ) throws -> TrainingEngine {
        do {
            let startTick = TrainingEngine.startTick(
                forStartDatetime: payload.meta.startDatetime, in: payload.allCandles
            )
            let playableStart: Int? = file.schemaVersion == 3 ? startTick : nil
            if ledgerMode != .v2Legacy {
                guard startTick >= 0, startTick <= payload.maxTick else {
                    throw AppError.persistence(.dbCorrupted)
                }
            }
            let periodInit = resolvePeriodPaneInit(allCandles: payload.allCandles)
            let engine = try TrainingEngine.make(
                .replay(fees: effectiveFee, maxTick: payload.maxTick),
                allCandles: payload.allCandles,
                initialTick: startTick,
                initialCapital: record.totalCapital,
                initialCashBalance: record.totalCapital,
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
            seedDrawingGlobalDefaults(on: engine)
            seedChartIndicatorConfig(on: engine)
            setActiveSessionCore(reader: reader, engine: engine, file: file)
            activeStartedAt = now()
            setActiveSessionKey(nil)
            setActiveRecord(record)
            activeReplaySessionKey = (ledgerMode == .v3Versioned) ? makeSessionKey() : nil
            activeReplayEffectiveFee = effectiveFee
            activeReplayLedgerMode = ledgerMode
            activeReplaySourceRecord = record
            lastPendingReplayDiagnostic = nil
            captureReplayBaseline(from: engine)
            replayHasPersisted = false
            resetAutosaveState()
            return engine
        } catch {
            reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    private func makeAndActivateResumedReplay(
        resolution: Schema3ReplayResolution,
        position: PositionManager,
        record: TrainingRecord,
        loaded: LoadedResumeTrainingSet
    ) throws -> TrainingEngine {
        let pending = resolution.pending
        let engine: TrainingEngine
        do {
            engine = try makeResumedReplayEngine(
                pending: pending,
                position: position,
                loaded: loaded,
                ledgerMode: resolution.mode,
                effectiveFee: resolution.effectiveFee,
                playableStartTick: resolution.startTick
            )
        } catch {
            loaded.reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6b", detail: String(describing: error))
        }
        seedDrawingGlobalDefaults(on: engine)
        seedChartIndicatorConfig(on: engine)
        setActiveSessionCore(reader: loaded.reader, engine: engine, file: loaded.file)
        setActiveRecord(record)
        activeStartedAt = pending.startedAt
        setActiveSessionKey(nil)
        activeReplaySessionKey = resolution.replaySessionKey
        activeReplayEffectiveFee = resolution.effectiveFee
        activeReplayLedgerMode = resolution.mode
        activeReplaySourceRecord = record
        lastPendingReplayDiagnostic = nil
        captureReplayBaseline(from: engine)
        replayHasPersisted = true
        resetAutosaveState()
        return engine
    }

    private func makeResumedReplayEngine(
        pending: PendingReplay,
        position: PositionManager,
        loaded: LoadedResumeTrainingSet,
        ledgerMode: LedgerSemanticMode,
        effectiveFee: FeeSnapshot,
        playableStartTick: Int?
    ) throws -> TrainingEngine {
        let normalizedLossy = try pending.lossy.normalizedUniqueIds()
        let periodInit = resolvePeriodPaneInit(
            allCandles: loaded.allCandles,
            savedPending: pending.periodPaneState,
            isResume: true,
            fallbackUpper: pending.upperPeriod,
            fallbackLower: pending.lowerPeriod
        )
        return try TrainingEngine.make(
            .replay(fees: effectiveFee, maxTick: loaded.maxTick),
            allCandles: loaded.allCandles,
            initialTick: pending.globalTickIndex,
            initialCapital: pending.accumulatedCapital,
            initialCashBalance: pending.cashBalance,
            initialPosition: position,
            initialMarkers: markers(from: pending.tradeOperations),
            initialDrawings: normalizedLossy.drawings,
            initialDrawingsLossy: normalizedLossy,
            initialTradeOperations: pending.tradeOperations,
            initialDrawdown: pending.drawdown,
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
            playableStartTick: playableStartTick
        )
    }

    private func isReplaySnapshotValid(
        _ pending: PendingReplay,
        allCandles: [Period: [KLineCandle]],
        maxTick: Int
    ) -> Bool {
        hasValidReplayPeriods(pending, allCandles: allCandles, maxTick: maxTick)
            && hasValidReplayBalances(pending)
    }

    private func hasValidReplayPeriods(
        _ pending: PendingReplay,
        allCandles: [Period: [KLineCandle]],
        maxTick: Int
    ) -> Bool {
        !(allCandles[pending.upperPeriod] ?? []).isEmpty
            && !(allCandles[pending.lowerPeriod] ?? []).isEmpty
            && (0...maxTick).contains(pending.globalTickIndex)
    }

    private func hasValidReplayBalances(_ pending: PendingReplay) -> Bool {
        [pending.cashBalance, pending.accumulatedCapital,
         pending.drawdown.peakCapital, pending.drawdown.maxDrawdown]
            .allSatisfy { $0.isFinite && $0 >= 0 }
    }
}
