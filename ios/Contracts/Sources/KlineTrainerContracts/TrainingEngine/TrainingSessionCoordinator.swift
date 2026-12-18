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
    let dbFactory: TrainingSetDBFactory
    let recordRepo: RecordRepository
    let pendingRepo: PendingTrainingRepository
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
    @ObservationIgnored var activeReplaySessionKey: String?
    @ObservationIgnored var activeReplayEffectiveFee: FeeSnapshot?
    @ObservationIgnored var activeReplayLedgerMode: LedgerSemanticMode = .v2Legacy
    @ObservationIgnored var activeReplaySourceRecord: TrainingRecord?
    @ObservationIgnored var activeNormalLedgerMode: LedgerSemanticMode = .v2Legacy
    @ObservationIgnored var reviewState = ReviewSessionState()
    @ObservationIgnored var deviceFamily: AppDeviceFamily = AppOrientationController.currentDeviceFamily

    public private(set) var pendingReviewCorruptToast = false
    public func clearPendingReviewCorruptToast() { pendingReviewCorruptToast = false }
    public internal(set) var finalizeReconciliationOutcome: FinalizeReconciliationOutcome = .idle
    public internal(set) var lastPendingTrainingDiagnostic: PendingTrainingDiagnostic?
    public internal(set) var lastPendingReplayDiagnostic: PendingReplayDiagnostic?
    public internal(set) var isReadOnlyUnableToForceCloseView = false

    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var autosaveDirty = false
    @ObservationIgnored var terminating = false
    @ObservationIgnored var autosaveGeneration: UInt64 = 0
    @ObservationIgnored var isFinalizedOrDiscarded = false
    @ObservationIgnored var frozenSettlementRequest: FrozenSettlementRequest?
    @ObservationIgnored var appearAutoEndEvaluatedEngineId: ObjectIdentifier?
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
            pendingRepo: pendingRepo, pendingReplayRepo: pendingReplayRepo, cache: cache, dbFactory: dbFactory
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
        guard canMutateActiveSession, engine.flow.shouldPersistProgress() else { return }
        invalidateFrozenSettlementIfMutated(for: engine)
        if !immediate {
            ticksSinceAutosave += 1
            guard ticksSinceAutosave >= autosaveTickInterval else { return }
        }
        ticksSinceAutosave = 0
        autosaveDirty = true
        guard autosaveTask == nil else { return }
        let expectedGeneration = autosaveGeneration
        let expectedOwner = currentAutosaveOwnerToken(for: engine)
        autosaveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while self.autosaveDirty
                    && !self.terminating
                    && !self.isFinalizeBlockedPendingReconciliation
                    && !self.isFinalizedOrDiscarded
                    && !Task.isCancelled
                    && self.autosaveGeneration == expectedGeneration
                    && self.currentAutosaveOwnerToken(for: engine) == expectedOwner {
                self.autosaveDirty = false
                await self.performAutosaveIteration(
                    engine: engine,
                    expectedGeneration: expectedGeneration,
                    expectedOwner: expectedOwner
                )
            }
            self.autosaveTask = nil
        }
    }

    private func performAutosaveIteration(
        engine: TrainingEngine,
        expectedGeneration: UInt64,
        expectedOwner: AutosaveOwnerToken?
    ) async {
        guard autosaveGeneration == expectedGeneration,
              currentAutosaveOwnerToken(for: engine) == expectedOwner,
              !isFinalizeBlockedPendingReconciliation,
              !isFinalizedOrDiscarded else {
            return
        }
        do {
            // Note: external boundary drains autosaves; internal autosave iteration NEVER awaits autosaveTask.
            try await saveProgressCore(engine: engine, allowBoundarySave: true)
            guard autosaveGeneration == expectedGeneration,
                  currentAutosaveOwnerToken(for: engine) == expectedOwner else {
                return
            }
            lastAutosaveError = nil
            autosaveBannerError = nil
        } catch {
            guard autosaveGeneration == expectedGeneration,
                  currentAutosaveOwnerToken(for: engine) == expectedOwner,
                  !isFinalizedOrDiscarded else {
                return
            }
            recordAutosaveError(error)
        }
    }

    /// background/inactive 立即 flush（绕 N）+ 等写完成，绝不置 terminating。
    public func flushAutosave(engine: TrainingEngine) async {
        requestAutosave(engine: engine, immediate: true)
        await autosaveTask?.value
    }

    func fenceAndDrainAutosaves() async {
        terminating = true
        autosaveDirty = false
        await autosaveTask?.value
    }

    /// 开始新 Normal 训练（spec L1664）：fail-closed 取费 → 随机选训练组 → 打开 reader → 构造引擎。
    public func startNewNormalSession() async throws -> TrainingEngine {
        let inputs = try loadNormalSessionInputs()
        return try makeAndActivateNormalEngine(inputs: inputs)
    }

    /// 继续中断训练（spec L1667）：loadPending → 按 filename 打开 reader → 从 pending 重建引擎。
    public func resumePending() async throws -> TrainingEngine? {
        lastPendingTrainingDiagnostic = nil
        let diagPort = pendingTrainingDiagnosticsPort
        let preDiag = try? diagPort?.inspectPendingTrainingDiagnostic()
        let loadedPending: PendingTraining?
        do {
            loadedPending = try pendingRepo.loadPending()
        } catch {
            if let preDiag, preDiag.trainingSetSchemaVersion == 3 {
                lastPendingTrainingDiagnostic = preDiag
            }
            throw error
        }
        guard let pending = loadedPending else {
            if let preDiag {
                lastPendingTrainingDiagnostic = preDiag
                if preDiag.trainingSetSchemaVersion == 3 {
                    throw AppError.persistence(.dbCorrupted)
                }
            }
            return nil
        }
        if pending.trainingSetSchemaVersion == 3 {
            return try resumeSchema3NormalSession(pending: pending, preDiagnostic: preDiag)
        }
        let resumedEpoch = try validatePendingForResume(pending)
        guard let loaded = try loadTrainingSetForResume(
            filename: pending.trainingSetFilename,
            expectedSchemaVersion: pending.trainingSetSchemaVersion,
            purpose: .pendingResume(.normal(sessionKey: pending.sessionKey)),
            errorModule: "E6a"
        ) else { return nil }
        do {
            let engine = try makeResumedNormalEngine(pending: pending, loaded: loaded)
            activateResumedNormalSession(
                engine: engine,
                pending: pending,
                loaded: loaded,
                resumedEpoch: resumedEpoch,
                ledgerMode: .v2Legacy
            )
            return engine
        } catch {
            loaded.reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    /// 保存进度（spec L1659/L1677）：3-phase preflight → persist → authoritative readback。
    public func saveProgress(engine: TrainingEngine) async throws {
        try await saveProgressCore(engine: engine, allowBoundarySave: false)
    }

    func saveProgressFromBoundary(engine: TrainingEngine) async throws {
        try await saveProgressCore(engine: engine, allowBoundarySave: true)
    }

    /// 正式结束（spec L1663/L1679）：preflight → frozen candidate → reconcileFinalizationReceipt。
    public func finalize(engine: TrainingEngine) async throws -> Int64? {
        try await finalizeCore(engine: engine)
    }

    /// session 结束清理（spec L1666/L1684，不 throws）：递增代数栅栏、排空在飞写并清空全部活跃上下文。
    public func endSession() async {
        autosaveGeneration &+= 1
        terminating = true
        let inFlight = autosaveTask
        autosaveDirty = false
        await inFlight?.value
        autosaveTask = nil
        resetAutosaveErrors()
        ticksSinceAutosave = 0
        isFinalizedOrDiscarded = false
        isReadOnlyUnableToForceCloseView = false
        appearAutoEndEvaluatedEngineId = nil
        frozenSettlementRequest = nil
        finalizeReconciliationOutcome = .idle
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
        activeReplaySessionKey = nil
        activeReplayEffectiveFee = nil
        activeReplayLedgerMode = .v2Legacy
        activeReplaySourceRecord = nil
        activeNormalLedgerMode = .v2Legacy
        replayBaseline = nil
        replayHasPersisted = false
        try? (cache as? any CacheLeaseProviding)?.convergeInstalledCapacityIfNeeded()
    }

    public func pendingCheckpointStatus(for engine: TrainingEngine) -> CheckpointStatus {
        evaluatePendingCheckpointStatus(for: engine)
    }

    /// §4.7e discard 持久终态：fence autosaves → 清持久化槽（Replay 仅按 key）→ endSession。
    public func discardSession() async throws {
        try await discardSessionCore()
    }

    /// D8：按 M0.1 schema 版本集合或指定代际打开训练组（每次新 reader 实例，spec L1830）。
    func openReader(for file: TrainingSetFile, expectedSchemaVersion: Int? = nil) throws -> TrainingSetReader {
        if let expectedSchemaVersion {
            return try dbFactory.openAndVerify(file: file.localURL, expectedSchemaVersion: expectedSchemaVersion)
        }
        return try dbFactory.openAndVerify(file: file.localURL, supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS)
    }

    func resetAutosaveErrors() {
        lastAutosaveError = nil
        autosaveBannerError = nil
        autosaveErrorGeneration = 0
    }

    func resetAutosaveState() {
        bumpAutosaveGenerationAndClearTransientState()
        autosaveDirty = false
        ticksSinceAutosave = 0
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

    func validateFinalizeDrawingsLossy(for engine: TrainingEngine) throws {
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
        let fallbackProtection = inspectCacheTargetProtection()
        let cacheManager = cache
        let factory = dbFactory
        let (items, protection): ([CachedSetDisplayItem], CacheProtectionState) = await Task.detached(
            priority: .userInitiated
        ) { [cacheManager, factory, fallbackProtection, timeZone] in
            let files: [TrainingSetFile]
            let targetProtection: CacheTargetProtectionState
            if let deletionPort = cacheManager as? any CacheDeletionPort {
                do {
                    (files, targetProtection) = try deletionPort.inspectInventoryWithProtection(
                        protectionFallback: fallbackProtection
                    )
                } catch {
                    files = cacheManager.listAvailable()
                    targetProtection = .unknown
                }
            } else {
                files = cacheManager.listAvailable()
                targetProtection = fallbackProtection
            }
            let displayItems = files.map { file in
                let sizeBytes = CacheFileSizeReader.byteSize(at: file.localURL)
                let metadata = CacheSetMetadataReader.read(
                    file: file,
                    dbFactory: factory,
                    cache: cacheManager,
                    timeZone: timeZone
                )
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
            return (displayItems, targetProtection.filenameState)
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
        let pendingReplay = InMemoryPendingReplayRepository()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pending,
                pendingReplay: pendingReplay
            )
        )
        return TrainingSessionCoordinator(
            dbFactory: PreviewTrainingSetDBFactory(),
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: pendingReplay,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: InMemorySessionFinalizationPort(ledger: ledger, records: records, pending: pending),
            settingsDAO: InMemorySettingsDAO(),
            cache: cache,
            settings: SettingsStore.preview()
        )
    }
}
#endif
