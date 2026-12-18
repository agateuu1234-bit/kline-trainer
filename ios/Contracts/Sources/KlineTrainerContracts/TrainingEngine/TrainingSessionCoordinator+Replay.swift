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
    /// Replay 模式（spec L1673）：record → 打开 reader → 从头构造 ReplayFlow 引擎（只继承原局
    /// feeSnapshot，不还原标记/绘线、不入账，D6）。起始本金 = record 原局起始本金。
    public func replay(recordId: Int64) async throws -> TrainingEngine {
        let (record, _, _) = try recordRepo.loadRecordBundle(id: recordId)
        let (reader, file, payload) = try openAndReadForRecord(
            filename: record.trainingSetFilename,
            expectedSchemaVersion: record.trainingSetSchemaVersion,
            purpose: .freshReplay,
            read: readReplayPayload
        )
        return try makeAndActivateFreshReplay(reader: reader, file: file, record: record, payload: payload)
    }

    /// 新需求10：续局 replay。元数据先判归属→本记录全量解码→校验记录/文件名→open reader→按存档 tick/状态重建。
    /// 错误纪律：本记录 loadReplay / decodePosition `.dbCorrupted` → durable clearReplay + nil（回退从头）；
    /// 非 `.dbCorrupted` 的 loadReplay / loadRecordBundle / loadAllCandles / make 错误 → 传播。
    public func resumePendingReplay(recordId: Int64) async throws -> TrainingEngine? {
        guard let info = try pendingReplayRepo.loadReplaySlotInfo(), info.recordId == recordId else { return nil }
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
            pending: pending, position: position, record: record, loaded: loaded
        )
    }

    func saveReplayProgress(engine: TrainingEngine) throws {
        guard activeEngine === engine, let file = activeFile,
              let recordId = activeRecord?.id, let started = activeStartedAt else {
            throw AppError.internalError(module: "E6b", detail: "replay saveProgress without active session context")
        }
        if !replayHasPersisted && replayBaselineMatches(engine) {
            return
        }
        let replay = PendingReplay(
            recordId: recordId,
            trainingSetFilename: file.filename,
            trainingSetSchemaVersion: file.schemaVersion,
            globalTickIndex: engine.tick.globalTickIndex,
            upperPeriod: engine.upperPanel.period,
            lowerPeriod: engine.lowerPanel.period,
            positionData: try encodePosition(engine.position),
            cashBalance: max(0, engine.cashBalance),
            feeSnapshot: engine.fees,
            tradeOperations: engine.tradeOperations,
            lossy: try engine.loadedDrawingsLossy.reconciled(currentKnown: engine.drawings),
            startedAt: started,
            accumulatedCapital: engine.initialCapital,
            drawdown: engine.drawdown,
            drawingDefaultStyle: engine.drawingSession.defaultStyle,
            periodPaneState: engine.sessionPeriodPaneState
        )
        try pendingReplayRepo.saveReplay(replay)
        replayHasPersisted = true
    }

    /// 非持久化 replay 结算 payload（RFC §4.4e）：两 guard → fenceAndDrainAutosaves → 构建 payload → 条件清槽 → 返回。
    public func replaySettlementPayload(engine: TrainingEngine) async throws -> TrainingRecord {
        guard engine.flow.mode == .replay else {
            throw AppError.internalError(module: "E6b", detail: "replaySettlementPayload requires replay flow")
        }
        guard activeEngine === engine, let reader = activeReader, let file = activeFile,
              let recordId = activeRecord?.id else {
            throw AppError.internalError(
                module: "E6b", detail: "replaySettlementPayload without active session context"
            )
        }
        await fenceAndDrainAutosaves()
        let meta = try reader.loadMeta()
        let record = buildSettlementRecord(engine: engine, file: file, meta: meta)
        try pendingReplayRepo.clearReplay(ifRecordId: recordId)
        try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
        return record
    }

    /// 新需求10：该记录是否有可续局 replay 暂存（轻量元数据判归属，display-only）。
    public func hasResumableReplay(recordId: Int64) -> Bool {
        ((try? pendingReplayRepo.loadReplaySlotInfo()) ?? nil)?.recordId == recordId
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

    private func makeAndActivateFreshReplay(
        reader: any TrainingSetReader,
        file: TrainingSetFile,
        record: TrainingRecord,
        payload: ReplayTrainingPayload
    ) throws -> TrainingEngine {
        do {
            let startTick = TrainingEngine.startTick(
                forStartDatetime: payload.meta.startDatetime, in: payload.allCandles
            )
            let periodInit = resolvePeriodPaneInit(allCandles: payload.allCandles)
            let engine = try TrainingEngine.make(
                .replay(fees: record.feeSnapshot, maxTick: payload.maxTick),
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
                initialGlobalMultiGridConfigBaseline: periodInit.state.globalMultiGridConfigBaseline
            )
            seedDrawingGlobalDefaults(on: engine)
            seedChartIndicatorConfig(on: engine)
            setActiveSessionCore(reader: reader, engine: engine, file: file)
            activeStartedAt = now()
            setActiveSessionKey(nil)
            setActiveRecord(record)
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
        pending: PendingReplay,
        position: PositionManager,
        record: TrainingRecord,
        loaded: LoadedResumeTrainingSet
    ) throws -> TrainingEngine {
        let engine: TrainingEngine
        do {
            engine = try makeResumedReplayEngine(pending: pending, position: position, loaded: loaded)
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
        captureReplayBaseline(from: engine)
        replayHasPersisted = true
        resetAutosaveState()
        return engine
    }

    private func makeResumedReplayEngine(
        pending: PendingReplay,
        position: PositionManager,
        loaded: LoadedResumeTrainingSet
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
            .replay(fees: pending.feeSnapshot, maxTick: loaded.maxTick),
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
            initialGlobalMultiGridConfigBaseline: periodInit.state.globalMultiGridConfigBaseline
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
