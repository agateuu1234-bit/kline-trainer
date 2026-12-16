import Foundation

struct ReviewCommittedBaseline {
    let drawings: [DrawingObject]
    let hiddenIds: [DrawingID]
    let lossy: LossyDrawingArray
    let unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]

    static let empty = ReviewCommittedBaseline(
        drawings: [],
        hiddenIds: [],
        lossy: LossyDrawingArray(elements: []),
        unknownTopLevel: []
    )

    /// 复盘净改动统一判定（6 层）：known+hiddenIds、lossy unknownRaw、unknownTopLevel、
    /// known 未来字段、known 未来枚举值。
    func isDirty(
        workingDrawings: [DrawingObject],
        workingHiddenIds: [DrawingID],
        workingLossy: LossyDrawingArray,
        workingUnknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]
    ) -> Bool {
        let knownOrHiddenChanged = ReviewNetChange.changed(
            working: workingDrawings,
            committed: drawings,
            workingHiddenIds: workingHiddenIds,
            committedHiddenIds: hiddenIds
        )
        let futureFieldsChanged = !Self.knownFutureFieldPayloadsEqual(
            workingLossy.knownFutureFieldPayloads(), lossy.knownFutureFieldPayloads()
        )
        let futureEnumValuesChanged = !Self.knownFutureEnumPayloadsEqual(
            workingLossy.knownFutureEnumPayloads(), lossy.knownFutureEnumPayloads()
        )
        return knownOrHiddenChanged || workingLossy.unknownRaw != lossy.unknownRaw
            || workingUnknownTopLevel != unknownTopLevel
            || futureFieldsChanged
            || futureEnumValuesChanged
    }

    private static func knownFutureFieldPayloadsEqual(
        _ lhs: [(id: String, future: [String: String])],
        _ rhs: [(id: String, future: [String: String])]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for idx in lhs.indices where lhs[idx].id != rhs[idx].id || lhs[idx].future != rhs[idx].future {
            return false
        }
        return true
    }

    private static func knownFutureEnumPayloadsEqual(
        _ lhs: [(id: String, entries: [(key: String, rawValue: String)])],
        _ rhs: [(id: String, entries: [(key: String, rawValue: String)])]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for idx in lhs.indices {
            guard lhs[idx].id == rhs[idx].id, lhs[idx].entries.count == rhs[idx].entries.count else {
                return false
            }
            for entryIdx in lhs[idx].entries.indices
            where lhs[idx].entries[entryIdx].key != rhs[idx].entries[entryIdx].key
                || lhs[idx].entries[entryIdx].rawValue != rhs[idx].entries[entryIdx].rawValue {
                return false
            }
        }
        return true
    }
}

struct ReviewSeedContext {
    let startTickOverride: Int?
    let reviewLossy: LossyDrawingArray
    let reviewHiddenIds: [DrawingID]
    let reviewUnknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]
    let committed: ReviewCommittedBaseline
    let preloadedRecordBundle: (TrainingRecord, [TradeOperation], [DrawingObject])?
}

private struct ReviewBundleTarget {
    let record: TrainingRecord
    let ops: [TradeOperation]
    let drawings: [DrawingObject]
    let file: TrainingSetFile
}

struct ReviewSessionState {
    var recordId: Int64?
    var committed: ReviewCommittedBaseline = .empty
    var sessionToken: UUID?
    var revision = 0
    var autosaveTask: Task<Void, Never>?

    mutating func beginSession(recordId: Int64, committed: ReviewCommittedBaseline) {
        self.recordId = recordId
        self.committed = committed
        self.sessionToken = UUID()
        self.autosaveTask = nil
        self.revision = 0
    }

    mutating func teardown() {
        sessionToken = nil
        autosaveTask?.cancel()
        autosaveTask = nil
        recordId = nil
        committed = .empty
    }
}

extension TrainingSessionCoordinator {
    private static let invalidResumeTickError = AppError.internalError(module: "review", detail: "invalidResumeTick")

    /// Review 模式（spec L1670）：committed 基线 = saved（独立解码，坏 → 恢复为空 + toast），
    /// fresh review：working == committed。
    public func review(recordId: Int64) async throws -> TrainingEngine {
        let committed = try loadCommittedBaselineRecovering(recordId: recordId)
        let context = ReviewSeedContext(
            startTickOverride: nil,
            reviewLossy: committed.lossy,
            reviewHiddenIds: committed.hiddenIds,
            reviewUnknownTopLevel: committed.unknownTopLevel,
            committed: committed,
            preloadedRecordBundle: nil
        )
        return try await buildReviewEngine(recordId: recordId, context: context)
    }

    /// review-redesign Task 6：resume-first 续复盘。命中 `.inProgress` → 从 `working.stepTick` 起；
    /// working 坏或 tick 越界 → 仅清 working、返回 nil（不碰 saved）。
    public func resumePendingReview(recordId: Int64) async throws -> TrainingEngine? {
        guard try reviewArchiveRepo.reviewMarker(recordId: recordId) == .inProgress else { return nil }
        guard let working = try loadWorkingForResume(recordId: recordId) else { return nil }
        let bundle = try recordRepo.loadRecordBundle(id: recordId)
        guard (0...max(0, bundle.0.finalTick)).contains(working.stepTick) else {
            try reviewArchiveRepo.clearWorking(recordId: recordId)
            return nil
        }
        let committed = try loadCommittedBaselineRecovering(recordId: recordId)
        let workingSeedContext = ReviewSeedContext(
            startTickOverride: working.stepTick,
            reviewLossy: working.lossy,
            reviewHiddenIds: working.hiddenOriginalIds,
            reviewUnknownTopLevel: working.unknownTopLevel,
            committed: committed,
            preloadedRecordBundle: bundle
        )
        do {
            return try await buildReviewEngine(recordId: recordId, context: workingSeedContext)
        } catch let error as AppError where error == Self.invalidResumeTickError {
            return nil
        }
    }

    /// 该记录是否有「进行中」复盘存档（display-only）。try? 兜底 false。
    public func hasReviewInProgress(recordId: Int64) -> Bool {
        ((try? reviewArchiveRepo.reviewMarker(recordId: recordId)) ?? .none) == .inProgress
    }

    /// 批量加载全部复盘存档标记（供首页角标）。try? 兜底 [:]。
    public func loadReviewMarkers() -> [Int64: ReviewMarker] {
        (try? loadReviewMarkersThrowing()) ?? [:]
    }

    func loadReviewMarkersThrowing() throws -> [Int64: ReviewMarker] {
        try reviewArchiveRepo.loadMarkers()
    }

    /// 当前复盘 session 是否有净改动（fail-closed）。
    public func reviewNetChanged() -> Bool {
        guard let engine = activeEngine else {
            return ReviewNetChange.changed(
                working: [],
                committed: reviewState.committed.drawings,
                workingHiddenIds: [],
                committedHiddenIds: reviewState.committed.hiddenIds
            )
        }
        guard let workingLossy = try? engine.loadedReviewLossy.reconciled(currentKnown: engine.reviewDrawings) else {
            return true
        }
        return reviewState.committed.isDirty(
            workingDrawings: engine.reviewDrawings,
            workingHiddenIds: engine.loadedReviewHiddenIds,
            workingLossy: workingLossy,
            workingUnknownTopLevel: engine.loadedReviewUnknownTopLevel
        )
    }

    /// 复盘中按需持久化：有净改动 → 写 working；无净改动 → 清 working。
    public func persistReviewWorkingIfChanged(engine: TrainingEngine) throws {
        guard activeEngine === engine else { return }
        guard let id = reviewState.recordId else { return }
        let workingLossy = try engine.loadedReviewLossy.reconciled(currentKnown: engine.reviewDrawings)
        let dirty = reviewState.committed.isDirty(
            workingDrawings: engine.reviewDrawings,
            workingHiddenIds: engine.loadedReviewHiddenIds,
            workingLossy: workingLossy,
            workingUnknownTopLevel: engine.loadedReviewUnknownTopLevel
        )
        if dirty {
            try reviewArchiveRepo.saveWorking(
                recordId: id,
                stepTick: engine.tick.globalTickIndex,
                lossy: workingLossy,
                hiddenOriginalIds: engine.loadedReviewHiddenIds,
                unknownTopLevel: engine.loadedReviewUnknownTopLevel
            )
        } else {
            try reviewArchiveRepo.clearWorking(recordId: id)
        }
    }

    /// 提交复盘：若严格为空（无复盘画线、无隐藏原线、无未知条/未知顶层负载），调用 `clearArchive`
    /// 原子清除整行（同时清除「已复盘」与「复盘中」）；否则走 `commitSaved` 落盘保存。
    public func commitReview(engine: TrainingEngine) throws {
        guard let id = reviewState.recordId else { return }
        guard activeEngine === engine, engine.flow.mode == .review else {
            throw AppError.internalError(module: "review", detail: "terminal review write on stale/mismatched session")
        }
        let committedLossy = try engine.loadedReviewLossy.reconciled(currentKnown: engine.reviewDrawings)
        let isStrictlyEmpty = engine.reviewDrawings.isEmpty
            && engine.loadedReviewHiddenIds.isEmpty
            && committedLossy.unknownRaw.isEmpty
            && engine.loadedReviewUnknownTopLevel.isEmpty
        if isStrictlyEmpty {
            try reviewArchiveRepo.clearArchive(recordId: id)
            reviewState.committed = .empty
        } else {
            try reviewArchiveRepo.commitSaved(
                recordId: id,
                lossy: committedLossy,
                hiddenOriginalIds: engine.loadedReviewHiddenIds,
                unknownTopLevel: engine.loadedReviewUnknownTopLevel
            )
            reviewState.committed = ReviewCommittedBaseline(
                drawings: engine.reviewDrawings,
                hiddenIds: engine.loadedReviewHiddenIds,
                lossy: committedLossy,
                unknownTopLevel: engine.loadedReviewUnknownTopLevel
            )
        }
    }

    /// 丢弃复盘工作态：清 working。
    public func discardReviewWorking(engine: TrainingEngine) throws {
        guard let id = reviewState.recordId else { return }
        guard activeEngine === engine, engine.flow.mode == .review else {
            throw AppError.internalError(module: "review", detail: "terminal review write on stale/mismatched session")
        }
        try reviewArchiveRepo.clearWorking(recordId: id)
    }

    /// 复盘中按需节流 autosave（token/revision/task 单写者 fence）。
    public func autosaveReview(engine: TrainingEngine) {
        guard activeEngine === engine, engine.flow.mode == .review, reviewState.recordId != nil,
              let token = reviewState.sessionToken else { return }
        reviewState.revision += 1
        guard reviewState.autosaveTask == nil else { return }
        reviewState.autosaveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.reviewState.autosaveTask = nil }
            await self.runQueuedReviewAutosave(engine: engine, token: token)
        }
    }

    /// 复盘返回（drain → persistReviewWorkingIfChanged → reset reveal override → endSession）。
    public func backReview(engine: TrainingEngine) async throws {
        await fenceAndDrainReviewAutosave()
        try persistReviewWorkingIfChanged(engine: engine)
        engine.drawingSession.resetReviewRevealOverride()
        await endSession()
    }

    /// 复盘保存结束（drain → commitReview → reset reveal override → endSession）。
    public func endReviewSave(engine: TrainingEngine) async throws {
        await fenceAndDrainReviewAutosave()
        try commitReview(engine: engine)
        engine.drawingSession.resetReviewRevealOverride()
        await endSession()
    }

    /// 复盘丢弃结束（drain → discardReviewWorking → reset reveal override → endSession）。
    public func endReviewDiscard(engine: TrainingEngine) async throws {
        await fenceAndDrainReviewAutosave()
        try discardReviewWorking(engine: engine)
        engine.drawingSession.resetReviewRevealOverride()
        await endSession()
    }

    /// 稳健放弃：drain → best-effort 清 working → reset reveal override → 恒 endSession。
    public func abandonReview(engine: TrainingEngine) async {
        await fenceAndDrainReviewAutosave()
        try? discardReviewWorking(engine: engine)
        engine.drawingSession.resetReviewRevealOverride()
        await endSession()
    }

    /// 后台/失活 flush review working 态（不 invalidate token）。
    public func flushReviewForBackground(engine: TrainingEngine) async {
        guard activeEngine === engine, engine.flow.mode == .review, reviewState.recordId != nil else { return }
        reviewState.autosaveTask?.cancel()
        await reviewState.autosaveTask?.value
        reviewState.autosaveTask = nil
        do {
            try persistReviewWorkingIfChanged(engine: engine)
        } catch {
            recordAutosaveError(error)
        }
    }

    private func loadWorkingForResume(recordId: Int64) throws -> ReviewWorking? {
        do {
            return try reviewArchiveRepo.loadWorking(recordId: recordId)
        } catch let error as AppError where error.isDBCorrupted {
            try reviewArchiveRepo.clearWorking(recordId: recordId)
            return nil
        }
    }

    private func loadCommittedBaselineRecovering(recordId: Int64) throws -> ReviewCommittedBaseline {
        setPendingReviewCorruptToast(false)
        let baseline: [DrawingObject]
        do {
            baseline = try reviewArchiveRepo.loadSaved(recordId: recordId) ?? []
        } catch let error as AppError where error.isDBCorrupted {
            try reviewArchiveRepo.clearSaved(recordId: recordId)
            setPendingReviewCorruptToast(true)
            baseline = []
        }
        let savedLossy = try reviewArchiveRepo.loadSavedLossy(recordId: recordId)
        let committedLossy = try savedLossy?.lossy ?? LossyDrawingArray(drawings: baseline)
        return ReviewCommittedBaseline(
            drawings: baseline,
            hiddenIds: savedLossy?.hiddenIds ?? [],
            lossy: committedLossy,
            unknownTopLevel: savedLossy?.unknownTopLevel ?? []
        )
    }

    private struct VerifiedReviewSession {
        let target: ReviewBundleTarget
        let reader: any TrainingSetReader
        let engine: TrainingEngine
    }

    private func buildReviewEngine(recordId: Int64, context: ReviewSeedContext) async throws -> TrainingEngine {
        let normalizedReviewLossy = try context.reviewLossy.normalizedUniqueIds()
        let verified = try openAndVerifyReviewSession(recordId: recordId, context: context)
        seedDrawingGlobalDefaults(on: verified.engine)
        seedChartIndicatorConfig(on: verified.engine)
        setActiveSessionCore(reader: verified.reader, engine: verified.engine, file: verified.target.file)
        activeStartedAt = nil
        setActiveSessionKey(nil)
        setActiveRecord(verified.target.record)
        verified.engine.setReviewLossy(
            normalizedReviewLossy,
            hiddenIds: context.reviewHiddenIds,
            unknownTopLevel: context.reviewUnknownTopLevel
        )
        verified.engine.drawingSession.resetReviewRevealOverride()
        reviewState.beginSession(recordId: recordId, committed: context.committed)
        return verified.engine
    }

    private func openAndVerifyReviewSession(
        recordId: Int64,
        context: ReviewSeedContext
    ) throws -> VerifiedReviewSession {
        let target = try loadReviewBundleAndFile(recordId: recordId, context: context)
        let (reader, payload) = try openAndReadForRecord(
            file: target.file,
            expectedSchemaVersion: target.record.trainingSetSchemaVersion,
            read: readReviewPayload
        )
        let engine = try makeAndVerifyReviewEngine(
            reader: reader,
            target: target,
            payload: payload,
            recordId: recordId,
            startTickOverride: context.startTickOverride
        )
        return VerifiedReviewSession(target: target, reader: reader, engine: engine)
    }

    private func readReviewPayload(from reader: any TrainingSetReader) throws -> LoadedReviewTrainingSet {
        LoadedReviewTrainingSet(allCandles: try reader.loadAllCandles(), meta: try reader.loadMeta())
    }

    private func loadReviewBundleAndFile(
        recordId: Int64,
        context: ReviewSeedContext
    ) throws -> ReviewBundleTarget {
        let (record, ops, drawings) = try context.preloadedRecordBundle ?? recordRepo.loadRecordBundle(id: recordId)
        let file = try cachedFile(
            filename: record.trainingSetFilename,
            expectedSchemaVersion: record.trainingSetSchemaVersion
        )
        return ReviewBundleTarget(record: record, ops: ops, drawings: drawings, file: file)
    }

    private func makeAndVerifyReviewEngine(
        reader: any TrainingSetReader,
        target: ReviewBundleTarget,
        payload: LoadedReviewTrainingSet,
        recordId: Int64,
        startTickOverride: Int?
    ) throws -> TrainingEngine {
        let engine: TrainingEngine
        do {
            let metaStartTick = TrainingEngine.startTick(
                forStartDatetime: payload.meta.startDatetime, in: payload.allCandles
            )
            if let override = startTickOverride,
               override < metaStartTick || override > target.record.finalTick || override < 0 {
                try reviewArchiveRepo.clearWorking(recordId: recordId)
                throw Self.invalidResumeTickError
            }
            let periodInit = resolvePeriodPaneInit(allCandles: payload.allCandles)
            engine = try TrainingEngine.make(
                .review(record: target.record, startTick: metaStartTick),
                allCandles: payload.allCandles,
                initialTick: startTickOverride ?? metaStartTick,
                initialCapital: target.record.totalCapital,
                initialCashBalance: target.record.totalCapital + target.record.profit,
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
                initialGlobalMultiGridConfigBaseline: periodInit.state.globalMultiGridConfigBaseline
            )
        } catch {
            reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
        try verifyReviewLedgerEndpoint(reader: reader, engine: engine, record: target.record)
        return engine
    }

    private func verifyReviewLedgerEndpoint(
        reader: any TrainingSetReader,
        engine: TrainingEngine,
        record: TrainingRecord
    ) throws {
        do {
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
        } catch {
            reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    private func runQueuedReviewAutosave(engine: TrainingEngine, token: UUID) async {
        var pendingRevision = reviewState.revision
        while true {
            await Task.yield()
            guard reviewState.sessionToken == token else { return }
            guard reviewState.revision == pendingRevision else {
                pendingRevision = reviewState.revision
                continue
            }
            break
        }
        do {
            try persistReviewWorkingIfChanged(engine: engine)
        } catch {
            recordAutosaveError(error)
        }
    }

    private func fenceAndDrainReviewAutosave() async {
        reviewState.sessionToken = nil
        reviewState.autosaveTask?.cancel()
        await reviewState.autosaveTask?.value
    }
}
