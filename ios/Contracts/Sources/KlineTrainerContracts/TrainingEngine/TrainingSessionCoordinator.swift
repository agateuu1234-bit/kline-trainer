import Foundation

#if canImport(Observation)
import Observation
#endif

/// RFC §4.6：周期 autosave cadence floor（命名契约常量，modules:1747）。
/// N=1 = 每 state-dirtying 动作即存（coalesced）；不变量：未落盘进度丢失 ≤ N tick 等价脏窗。
public let AUTOSAVE_TICK_INTERVAL = 1
/// cadence 上限（实测写延迟超帧预算时可上调 N ≤ 此值；本 PR 不上调）。
public let AUTOSAVE_MAX_INTERVAL = 5

@MainActor
@Observable
public final class TrainingSessionCoordinator {
    private let dbFactory: TrainingSetDBFactory
    let recordRepo: RecordRepository
    private let pendingRepo: PendingTrainingRepository
    let pendingReplayRepo: PendingReplayRepository
    let reviewArchiveRepo: ReviewArchiveRepository
    let finalization: SessionFinalizationPort
    let settingsDAO: SettingsDAO
    let cache: CacheManager
    let settings: SettingsStore
    @ObservationIgnored let slotCleaner: PendingSlotCleaner

    public private(set) var activeEngine: TrainingEngine?
    public private(set) var activeReader: (any TrainingSetReader)?
    /// RFC-B D5：review/replay 留存「已 loadRecordBundle 到内存」的 record（零新 I/O），供顶栏标的名。
    public private(set) var activeRecord: TrainingRecord?

    @ObservationIgnored var activeFile: TrainingSetFile?
    @ObservationIgnored var activeStartedAt: Int64?
    @ObservationIgnored var activeEpochId: Int64?
    @ObservationIgnored var activeEpochRevision: Int64?
    @ObservationIgnored var now: () -> Int64 = { Int64(Date().timeIntervalSince1970) }
    @ObservationIgnored private(set) var activeSessionKey: String?
    @ObservationIgnored var makeSessionKey: () -> String = { UUID().uuidString }
    @ObservationIgnored private var replayBaseline: ReplayBaseline?
    @ObservationIgnored var replayHasPersisted = false
    @ObservationIgnored var reviewState = ReviewSessionState()

    public private(set) var pendingReviewCorruptToast = false
    public func clearPendingReviewCorruptToast() { pendingReviewCorruptToast = false }

    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var autosaveDirty = false
    @ObservationIgnored private var terminating = false
    @ObservationIgnored private var ticksSinceAutosave = 0
    @ObservationIgnored var autosaveTickInterval = AUTOSAVE_TICK_INTERVAL {
        didSet { autosaveTickInterval = min(max(autosaveTickInterval, 1), AUTOSAVE_MAX_INTERVAL) }
    }
    @ObservationIgnored public private(set) var lastAutosaveError: AppError?
    public private(set) var autosaveBannerError: AppError?
    public private(set) var autosaveErrorGeneration: Int = 0

    public init(
        dbFactory: TrainingSetDBFactory,
        recordRepo: RecordRepository,
        pendingRepo: PendingTrainingRepository,
        pendingReplayRepo: PendingReplayRepository,
        reviewArchiveRepo: ReviewArchiveRepository,
        finalization: SessionFinalizationPort,
        settingsDAO: SettingsDAO,
        cache: CacheManager,
        settings: SettingsStore
    ) {
        self.dbFactory = dbFactory
        self.recordRepo = recordRepo
        self.pendingRepo = pendingRepo
        self.pendingReplayRepo = pendingReplayRepo
        self.reviewArchiveRepo = reviewArchiveRepo
        self.finalization = finalization
        self.settingsDAO = settingsDAO
        self.cache = cache
        self.settings = settings
        self.slotCleaner = PendingSlotCleaner(
            pendingRepo: pendingRepo, pendingReplayRepo: pendingReplayRepo, cache: cache
        )
        self.activeEngine = nil
        self.activeReader = nil
    }

    func setActiveSessionCore(reader: any TrainingSetReader, engine: TrainingEngine, file: TrainingSetFile) {
        activeReader = reader
        activeEngine = engine
        activeFile = file
        cache.touch(file)
    }

    func setActiveRecord(_ record: TrainingRecord?) { activeRecord = record }
    func setActiveSessionKey(_ key: String?) { activeSessionKey = key }
    func setPendingReviewCorruptToast(_ flag: Bool) { pendingReviewCorruptToast = flag }

    func seedDrawingGlobalDefaults(on engine: TrainingEngine) {
        engine.drawingSession.seedGlobalDefaults(settings.settings.drawingGlobalDefaults)
    }

    func seedChartIndicatorConfig(on engine: TrainingEngine) {
        engine.chartIndicatorConfig = settings.settings.chartIndicatorConfig.normalized()
    }

    func captureReplayBaseline(from engine: TrainingEngine) {
        replayBaseline = ReplayBaseline.capture(from: engine)
    }

    func replayBaselineMatches(_ engine: TrainingEngine) -> Bool {
        replayBaseline?.matches(engine) ?? false
    }

    func recordAutosaveError(_ error: Error) {
        let appError = (error as? AppError)
            ?? .internalError(module: "E6b", detail: "autosave: \(error)")
        lastAutosaveError = appError
        autosaveBannerError = appError
        autosaveErrorGeneration += 1
    }

    /// 请求 autosave（脏动作后调）。immediate=交易/画线/background flush（绕 N 节流）。
    public func requestAutosave(engine: TrainingEngine, immediate: Bool) {
        guard !terminating, engine.flow.shouldPersistProgress() else { return }
        if !immediate {
            ticksSinceAutosave += 1
            guard ticksSinceAutosave >= autosaveTickInterval else { return }
        }
        ticksSinceAutosave = 0
        autosaveDirty = true
        guard autosaveTask == nil else { return }
        autosaveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while self.autosaveDirty && !self.terminating {
                self.autosaveDirty = false
                await self.performAutosaveIteration(engine: engine)
            }
            self.autosaveTask = nil
        }
    }

    private func performAutosaveIteration(engine: TrainingEngine) async {
        do {
            try await saveProgress(engine: engine)
            lastAutosaveError = nil
            autosaveBannerError = nil
        } catch {
            recordAutosaveError(error)
        }
    }

    /// background/inactive 立即 flush（绕 N）+ 等写完成。
    public func flushAutosave(engine: TrainingEngine) async {
        requestAutosave(engine: engine, immediate: true)
        await autosaveTask?.value
    }

    func fenceAndDrainAutosaves() async {
        terminating = true
        await autosaveTask?.value
    }

    /// 开始新 Normal 训练（spec L1664）：fail-closed 取费 → 随机选训练组 → 打开 reader → 构造引擎。
    public func startNewNormalSession() async throws -> TrainingEngine {
        let inputs = try loadNormalSessionInputs()
        return try makeAndActivateNormalEngine(inputs: inputs)
    }

    /// 继续中断训练（spec L1667）：loadPending → 按 filename 打开 reader → 从 pending 重建引擎。
    public func resumePending() async throws -> TrainingEngine? {
        let pending = try pendingRepo.loadPending()
        guard let pending else { return nil }
        let resumedEpoch = try validatePendingForResume(pending)
        let file = try cachedFile(
            filename: pending.trainingSetFilename,
            expectedSchemaVersion: pending.trainingSetSchemaVersion
        )
        guard let loaded = try loadTrainingSetForResume(
            file: file,
            expectedSchemaVersion: pending.trainingSetSchemaVersion,
            errorModule: "E6a"
        ) else { return nil }
        do {
            let engine = try makeResumedNormalEngine(pending: pending, loaded: loaded)
            seedDrawingGlobalDefaults(on: engine)
            seedChartIndicatorConfig(on: engine)
            setActiveSessionCore(reader: loaded.reader, engine: engine, file: loaded.file)
            activeStartedAt = pending.startedAt
            activeSessionKey = pending.sessionKey
            activeEpochId = resumedEpoch?.id ?? pending.epochId
            activeEpochRevision = resumedEpoch?.revision ?? pending.epochRevision
            activeRecord = nil
            resetAutosaveState()
            return engine
        } catch {
            loaded.reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    /// 保存进度（spec L1659/L1677）：Normal/Replay 模式持久化（review 只读 → no-op）。
    public func saveProgress(engine: TrainingEngine) async throws {
        guard engine.flow.shouldPersistProgress() else { return }
        if engine.flow.mode == .replay {
            try saveReplayProgress(engine: engine)
            return
        }
        guard activeEngine === engine, let file = activeFile, let started = activeStartedAt,
              let key = activeSessionKey else {
            throw AppError.internalError(module: "E6b", detail: "saveProgress without active session context")
        }
        let pending = PendingTraining(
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
            sessionKey: key,
            drawingDefaultStyle: engine.drawingSession.defaultStyle
        ).withEpoch(id: activeEpochId, revision: activeEpochRevision)
        try pendingRepo.savePending(pending)
    }

    /// 正式结束（spec L1663/L1679）：构造 TrainingRecord + ops + drawings 入账，清 pending，返回 recordId。
    public func finalize(engine: TrainingEngine) async throws -> Int64? {
        guard engine.flow.shouldSaveRecord() else { return nil }
        try validateFinalizeDrawingsLossy(for: engine)
        await fenceAndDrainAutosaves()
        guard activeEngine === engine, let file = activeFile, let reader = activeReader,
              let key = activeSessionKey else {
            throw AppError.internalError(module: "E6b", detail: "finalize without active session context")
        }
        let meta = try reader.loadMeta()
        let record = try stampSettlementEpoch(buildSettlementRecord(engine: engine, file: file, meta: meta))
        let result = try finalization.finalizeSession(
            record: record, ops: engine.tradeOperations, drawings: engine.drawings, sessionKey: key
        )
        settings.refreshTotalCapital(result.totalCapital)
        return result.id
    }

    /// session 结束清理（spec L1666/L1684，不 throws）：关闭 reader 并清空全部活跃上下文。
    public func endSession() async {
        terminating = true
        autosaveTask = nil
        autosaveDirty = false
        lastAutosaveError = nil
        autosaveBannerError = nil
        autosaveErrorGeneration = 0
        ticksSinceAutosave = 0
        reviewState.teardown()
        activeReader?.close()
        activeReader = nil
        activeEngine = nil
        activeFile = nil
        activeStartedAt = nil
        activeSessionKey = nil
        activeEpochId = nil
        activeEpochRevision = nil
        activeRecord = nil
        replayBaseline = nil
        replayHasPersisted = false
    }

    public func pendingCheckpointStatus(for engine: TrainingEngine) -> CheckpointStatus {
        guard engine.flow.mode == .normal, let key = activeSessionKey else { return .none }
        let loaded: PendingTraining?
        do { loaded = try pendingRepo.loadPending() } catch { return .unreadable }
        guard let pending = loaded, pending.sessionKey == key else { return .none }
        let file: TrainingSetFile
        do { file = try cachedFile(filename: pending.trainingSetFilename, expectedSchemaVersion: pending.trainingSetSchemaVersion) }
        catch { return .trainingSetMissing }
        do { try validateResumableTrainingSet(file: file, pending: pending) } catch { return .unreadable }
        return .usable
    }

    /// §4.7e discard 持久终态：fence autosaves → 清持久化槽 → endSession。
    public func discardSession() async throws {
        await fenceAndDrainAutosaves()
        do {
            if activeEngine?.flow.mode == .replay {
                guard let activeId = activeRecord?.id else {
                    throw AppError.internalError(module: "E6b", detail: "replay discard without active record")
                }
                try pendingReplayRepo.clearReplay(ifRecordId: activeId)
            } else {
                try pendingRepo.clearPending()
            }
        } catch {
            throw (error as? AppError) ?? .internalError(module: "E6b", detail: "discard clear: \(error)")
        }
        await endSession()
    }

    /// D8：按 M0.1 schema 版本集合或指定代际打开训练组（每次新 reader 实例，spec L1830）。
    func openReader(for file: TrainingSetFile, expectedSchemaVersion: Int? = nil) throws -> TrainingSetReader {
        if let expectedSchemaVersion {
            return try dbFactory.openAndVerify(file: file.localURL, expectedSchemaVersion: expectedSchemaVersion)
        }
        return try dbFactory.openAndVerify(file: file.localURL, supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS)
    }

    func resetAutosaveState() {
        terminating = false
        autosaveDirty = false
        ticksSinceAutosave = 0
        lastAutosaveError = nil
        autosaveBannerError = nil
        autosaveErrorGeneration = 0
    }
}

extension TrainingSessionCoordinator {
    /// 供「安全退出」判断磁盘回退存档状态（与 `CheckpointStatus` 四态对应）。
    public enum CheckpointStatus: Equatable, Sendable {
        case usable
        case none
        case trainingSetMissing
        case unreadable
    }

    func loadNextValidNormalTrainingSet() throws -> LoadedTrainingSet {
        var attempts = cache.listAvailable().count + 1
        while attempts > 0 {
            attempts -= 1
            guard let file = cache.pickRandom() else { throw AppError.trainingSet(.fileNotFound) }
            if let loaded = try tryLoadNormalTrainingSet(file: file) { return loaded }
        }
        throw AppError.trainingSet(.fileNotFound)
    }

    private func tryLoadNormalTrainingSet(file: TrainingSetFile) throws -> LoadedTrainingSet? {
        var openedReader: (any TrainingSetReader)?
        do {
            let reader = try openReader(for: file)
            openedReader = reader
            return try readNormalTrainingSet(reader: reader, file: file)
        } catch where slotCleaner.isCorruptTrainingSet(error) {
            openedReader?.close()
            slotCleaner.evictCorruptFileClearingMatchingSlots(file)
            return nil
        } catch {
            openedReader?.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    private func readNormalTrainingSet(
        reader: any TrainingSetReader,
        file: TrainingSetFile
    ) throws -> LoadedTrainingSet {
        let allCandles = try reader.loadAllCandles()
        let meta = try reader.loadMeta()
        let mt = try maxTick(from: allCandles)
        return LoadedTrainingSet(reader: reader, file: file, allCandles: allCandles, meta: meta, maxTick: mt)
    }

    private func makeResumedNormalEngine(
        pending: PendingTraining,
        loaded: LoadedResumeTrainingSet
    ) throws -> TrainingEngine {
        let position = try decodePosition(pending.positionData)
        let normalizedLossy = try pending.lossy.normalizedUniqueIds()
        return try TrainingEngine.make(
            .normal(fees: pending.feeSnapshot, maxTick: loaded.maxTick),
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
            initialUpperPeriod: pending.upperPeriod,
            initialLowerPeriod: pending.lowerPeriod
        )
    }

    private func validateFinalizeDrawingsLossy(for engine: TrainingEngine) throws {
        let liveIds = Set(engine.drawings.map { $0.id })
        let effectiveLossy: LossyDrawingArray
        do {
            effectiveLossy = try engine.loadedDrawingsLossy.reconciled(currentKnown: engine.drawings)
        } catch {
            throw AppError.persistence(.dbCorrupted)
        }
        if !effectiveLossy.unknownRaw.isEmpty
            || effectiveLossy.hasKnownFutureFields(liveIds: liveIds)
            || effectiveLossy.hasKnownFutureEnumValues(liveIds: liveIds) {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    /// 只读查询 `pending_training` 与 `pending_replay` 占用的训练组文件名；任一抛错返回 `.unknown`（fail-closed）。
    public func inspectCacheProtection() -> CacheProtectionState {
        inspectCacheTargetProtection().filenameState
    }

    func inspectCacheTargetProtection() -> CacheTargetProtectionState {
        do {
            var targets = Set<CacheProtectedTarget>()
            if let pending = try pendingRepo.loadPending(), !pending.trainingSetFilename.isEmpty {
                targets.insert(CacheProtectedTarget(
                    filename: pending.trainingSetFilename,
                    schemaVersion: pending.trainingSetSchemaVersion
                ))
            }
            if let replayInfo = try pendingReplayRepo.loadReplaySlotInfo(), !replayInfo.trainingSetFilename.isEmpty {
                targets.insert(CacheProtectedTarget(
                    filename: replayInfo.trainingSetFilename,
                    schemaVersion: replayInfo.trainingSetSchemaVersion
                ))
            }
            return .known(targets)
        } catch {
            return .unknown
        }
    }

    /// 非阻塞后台只读检视本地缓存训练组元数据与大小；单文件损坏仅降级该条展示。
    public func inspectCachedItems(
        timeZone: TimeZone = .current
    ) async -> (items: [CachedSetDisplayItem], protection: CacheProtectionState) {
        let targetProtection = inspectCacheTargetProtection()
        let protection = targetProtection.filenameState
        let cacheManager = cache
        let factory = dbFactory
        let items = await Task.detached(priority: .userInitiated) { [cacheManager, factory, targetProtection, timeZone] in
            cacheManager.listAvailable().map { file in
                let sizeBytes = CacheFileSizeReader.byteSize(at: file.localURL)
                let metadata = CacheSetMetadataReader.read(file: file, dbFactory: factory, timeZone: timeZone)
                return CachedSetDisplayItem(
                    file: file,
                    metadata: metadata,
                    sizeBytes: sizeBytes,
                    isProtectedByPending: targetProtection.isProtected(
                        filename: file.filename,
                        schemaVersion: file.schemaVersion
                    )
                )
            }
        }.value
        return (items, protection)
    }
}

#if DEBUG
@MainActor
extension TrainingSessionCoordinator {
    func drainAutosaveForTesting() async { await autosaveTask?.value }
    func setActiveRecordNilForTesting() { activeRecord = nil }
    func drainReviewAutosaveForTesting() async { await reviewState.autosaveTask?.value }
    var reviewRevisionForTesting: Int { reviewState.revision }
    var hasQueuedReviewAutosaveForTesting: Bool { reviewState.autosaveTask != nil }
    func recaptureReplayBaselineForTesting(_ engine: TrainingEngine) { captureReplayBaseline(from: engine) }

    func setReviewSessionForTesting(
        recordId: Int64?,
        committedBaseline: [DrawingObject],
        committedHiddenIds: [DrawingID] = [],
        committedLossy: LossyDrawingArray? = nil,
        committedUnknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry] = []
    ) {
        let resolvedLossy = committedLossy
            ?? ((try? LossyDrawingArray(drawings: committedBaseline)) ?? LossyDrawingArray(elements: []))
        reviewState.recordId = recordId
        reviewState.committed = ReviewCommittedBaseline(
            drawings: committedBaseline,
            hiddenIds: committedHiddenIds,
            lossy: resolvedLossy,
            unknownTopLevel: committedUnknownTopLevel
        )
    }

    public static func preview() -> TrainingSessionCoordinator {
        let ledger = InMemoryAppLedger()
        let records = InMemoryRecordRepository(ledger: ledger)
        let pending = InMemoryPendingTrainingRepository()
        return TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(),
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: InMemoryPendingReplayRepository(),
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending),
            settingsDAO: InMemorySettingsDAO(),
            cache: InMemoryCacheManager(),
            settings: SettingsStore.preview()
        )
    }
}
#endif
