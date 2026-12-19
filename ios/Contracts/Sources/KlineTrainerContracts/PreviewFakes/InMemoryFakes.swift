// Kline Trainer Swift Contracts — Wave 0 In-Memory Fakes for E6.preview() path
// Spec: kline_trainer_modules_v1.4.md §11.3 Test Fixture Ports list (line 2195-2206)
// 本 PR 只落 5 个 E6.preview() 调用路径上的 fake；其余 6 个属 PR 5 Fixture/Mock Ports
// `#if DEBUG` 包裹与 spec line 1671-1713 preview Fixture 一致：fakes 不进 Release binary

#if DEBUG

import CryptoKit
import Foundation

// MARK: - P3a fake

/// **Scope: preview/happy-path only.**
/// 此 factory 默认 happy-path 成功（`file` / `expectedSchemaVersion` 被忽略）。
/// 需要测试 .versionMismatch / .fileNotFound 等错误分支的用例请用专属 mock，
/// 不要 fork 本 fake（保 fake 行为面收敛）。
public struct PreviewTrainingSetDBFactory: TrainingSetDBFactory {
    private let meta: TrainingSetMeta
    private let candles: [Period: [KLineCandle]]
    private let schemaVersion: Int
    /// Wave 3 顺位 10b Task 0 knob：命中 file.lastPathComponent → 抛 .persistence(.dbCorrupted)。
    public let corruptFilenames: Set<String>
    /// Wave 3 顺位 10b Task 0 knob：任意 file 抛此错误（测非损坏不删）；优先于 corruptFilenames。
    public let openErrorAll: AppError?

    public init(meta: TrainingSetMeta? = nil,
                candles: [Period: [KLineCandle]] = [:],
                schemaVersion: Int = 2,
                corruptFilenames: Set<String> = [],
                openErrorAll: AppError? = nil) {
        // R4 修订（codex round-4 high-1）：占位 meta 必须满足 production
        // DefaultTrainingSetDBFactory line 65-68 的 sanity check（startDatetime > 0
        // + endDatetime >= startDatetime + 非空 stock fields），否则 fake/production
        // 接受度分叉。startDatetime/endDatetime = 1（最小合法 Unix 秒，避免 0 边界）
        self.meta = meta ?? TrainingSetMeta(
            stockCode: "PREVIEW",
            stockName: "Preview Stock",
            startDatetime: 1,
            endDatetime: 1)
        self.candles = candles
        self.schemaVersion = schemaVersion
        self.corruptFilenames = corruptFilenames
        self.openErrorAll = openErrorAll
    }

    public func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader {
        try openAndVerify(file: file, supportedSchemaVersions: [expectedSchemaVersion])
    }

    public func openAndVerify(file: URL, supportedSchemaVersions: Set<Int>) throws -> TrainingSetReader {
        if let e = openErrorAll { throw e }
        if corruptFilenames.contains(file.lastPathComponent) { throw AppError.persistence(.dbCorrupted) }
        guard SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(schemaVersion),
              supportedSchemaVersions.contains(schemaVersion) else {
            let expected = supportedSchemaVersions.intersection(SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS).sorted().last
                ?? supportedSchemaVersions.sorted().last
                ?? TRAINING_SET_SCHEMA_VERSION
            throw AppError.trainingSet(.versionMismatch(expected: expected, got: schemaVersion))
        }
        // R4 修订（codex round-4 high-1）：每次 openAndVerify 校验注入的 meta
        // mirror DefaultTrainingSetDBFactory sanity check
        try Self.validateMeta(meta)
        return PreviewTrainingSetReader(meta: meta, candles: candles, schemaVersion: schemaVersion)
    }

    private static func validateMeta(_ m: TrainingSetMeta) throws {
        if m.stockCode.isEmpty || m.stockName.isEmpty ||
           m.startDatetime <= 0 || m.endDatetime < m.startDatetime {
            throw AppError.persistence(.dbCorrupted)
        }
    }
}

// MARK: - P4 fakes

public final class InMemoryRecordRepository: RecordRepository, EpochRepository, @unchecked Sendable {
    public let ledger: InMemoryAppLedger
    private let lock = NSLock()
    private var _loadTradeOperationsCallCount = 0
    private var _failNextLoadTradeOperations: AppError?

    public var loadTradeOperationsCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _loadTradeOperationsCallCount
    }

    public var failNextLoadTradeOperations: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextLoadTradeOperations }
        set { lock.lock(); defer { lock.unlock() }; _failNextLoadTradeOperations = newValue }
    }

    public init(ledger: InMemoryAppLedger = InMemoryAppLedger()) {
        self.ledger = ledger
    }

    public func insertRecord(_ rec: TrainingRecord,
                             ops opsIn: [TradeOperation],
                             drawings drawingsIn: [DrawingObject]) throws -> Int64 {
        try ledger.insertRecord(rec, ops: opsIn, drawings: drawingsIn)
    }

    public func listRecords(limit: Int?) throws -> [TrainingRecord] {
        try ledger.listRecords(limit: limit)
    }

    public func loadRecordBundle(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        try ledger.loadRecordBundle(id: id)
    }

    public func loadRecordBundleRawFees(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        try ledger.loadRecordBundleRawFees(id: id)
    }

    public func statistics() throws -> (totalCount: Int, winCount: Int, currentCapital: Double) {
        try ledger.statistics()
    }

    public func loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]] {
        lock.lock()
        _loadTradeOperationsCallCount += 1
        let err = _failNextLoadTradeOperations
        _failNextLoadTradeOperations = nil
        lock.unlock()
        if let err { throw err }
        return ledger.loadTradeOperations(recordIds: recordIds)
    }

    // MARK: - EpochRepository

    public func listEpochs() throws -> [TrainingEpoch] { try ledger.listEpochs() }
    public func activeEpoch() throws -> TrainingEpoch { try ledger.tryActiveEpoch() }
    public func activeBalance() throws -> Double { try ledger.activeBalance() }
    public func listRecords(epochId: Int64, limit: Int?) throws -> [TrainingRecord] {
        try ledger.listRecords(epochId: epochId, limit: limit)
    }
    public func statistics(epochId: Int64) throws -> EpochStatistics {
        try ledger.statistics(epochId: epochId)
    }
    public func loadLedgerSnapshot() throws -> EpochLedgerSnapshot {
        try ledger.loadLedgerSnapshot(validatePending: true)
    }
    public func loadLedgerSnapshotIgnoringPending() throws -> EpochLedgerSnapshot {
        try ledger.loadLedgerSnapshot(validatePending: false)
    }
    public func updateEpochMetadata(id: Int64, customName: String?, note: String?) throws -> TrainingEpoch {
        try ledger.updateEpochMetadata(id: id, customName: customName, note: note)
    }
    public func deleteArchivedEpoch(id: Int64) throws {
        try ledger.deleteArchivedEpoch(id: id)
    }
    public func repairActiveEpochPreservingSettings() throws {
        try ledger.repairActiveEpochPreservingSettings()
    }
}

public final class InMemoryPendingTrainingRepository: PendingTrainingRepository, PendingSlotDiagnosticsPort, @unchecked Sendable {
    let lock = NSLock()
    var pending: PendingTraining?
    weak var ledger: InMemoryAppLedger?

    /// 注入下一次 savePending/clearPending/loadPending 抛错（消费后自动清除）；mirror 生产：抛前零状态变更。lock 保护读写。
    private var _failNextSavePending: AppError?
    public var failNextSavePending: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextSavePending }
        set { lock.lock(); defer { lock.unlock() }; _failNextSavePending = newValue }
    }
    private var _failNextClearPending: AppError?
    public var failNextClearPending: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextClearPending }
        set { lock.lock(); defer { lock.unlock() }; _failNextClearPending = newValue }
    }
    private var _failNextLoadPending: AppError?
    public var failNextLoadPending: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextLoadPending }
        set { lock.lock(); defer { lock.unlock() }; _failNextLoadPending = newValue }
    }
    /// savePending 成功落盘次数（coalescing/cadence 断言用）。lock 保护读。
    private var _saveCount = 0
    public var saveCount: Int {
        lock.lock(); defer { lock.unlock() }; return _saveCount
    }

    public init() {}

    func attachLedger(_ ledger: InMemoryAppLedger) {
        lock.lock(); defer { lock.unlock() }
        self.ledger = ledger
    }

    public func savePending(_ p: PendingTraining) throws {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextSavePending { _failNextSavePending = nil; throw e }
        try InMemoryPendingValidation.validateNormalOwner(schemaVersion: p.trainingSetSchemaVersion, writerVersion: p.writerVersion)
        pending = p
        _saveCount += 1
    }

    public func loadPending() throws -> PendingTraining? {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextLoadPending { _failNextLoadPending = nil; throw e }
        guard let p = pending else { return nil }
        return try InMemoryPendingValidation.decodeNormalPending(p)
    }

    public func clearPending() throws {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextClearPending { _failNextClearPending = nil; throw e }
        pending = nil
    }

    public func clearPending(ifSessionKey sessionKey: String) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextClearPending { _failNextClearPending = nil; throw e }
        guard !sessionKey.isEmpty,
              let p = pending,
              p.sessionKey == sessionKey else {
            return false
        }
        pending = nil
        return true
    }

    public func clearPending(ifCASToken token: PendingSlotCASToken) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextClearPending { _failNextClearPending = nil; throw e }
        guard token.kind == .normal,
              let p = pending,
              try InMemoryPendingValidation.normalCASToken(for: p) == token else {
            return false
        }
        pending = nil
        return true
    }

    public func peekPersistedOwnerSnapshot() -> PendingTraining? {
        lock.lock(); defer { lock.unlock() }
        return pending
    }
}

public final class InMemoryPendingReplayRepository: PendingReplayRepository, PendingSlotDiagnosticsPort, @unchecked Sendable {
    let lock = NSLock()
    var pending: PendingReplay?
    var sidecarEnvelope: InMemoryReplaySidecarEnvelope?
    weak var ledger: InMemoryAppLedger?

    private var _failNextSaveReplay: AppError?
    public var failNextSaveReplay: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextSaveReplay }
        set { lock.lock(); defer { lock.unlock() }; _failNextSaveReplay = newValue }
    }
    private var _failNextClearReplay: AppError?
    public var failNextClearReplay: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextClearReplay }
        set { lock.lock(); defer { lock.unlock() }; _failNextClearReplay = newValue }
    }
    private var _failNextLoadReplay: AppError?
    public var failNextLoadReplay: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextLoadReplay }
        set { lock.lock(); defer { lock.unlock() }; _failNextLoadReplay = newValue }
    }
    private var _saveCount = 0
    public var saveCount: Int { lock.lock(); defer { lock.unlock() }; return _saveCount }

    public init() {}

    func attachLedger(_ ledger: InMemoryAppLedger) {
        lock.lock(); defer { lock.unlock() }
        self.ledger = ledger
    }

    public func saveReplay(_ p: PendingReplay) throws {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextSaveReplay { _failNextSaveReplay = nil; throw e }
        try InMemoryPendingValidation.validateReplayOwner(
            schemaVersion: p.trainingSetSchemaVersion,
            writerVersion: p.writerVersion,
            replaySessionKey: p.replaySessionKey
        )
        pending = p
        if let state = p.periodPaneState {
            sidecarEnvelope = InMemoryReplaySidecarEnvelope(
                recordId: p.recordId,
                startedAt: p.startedAt,
                replaySessionKey: p.replaySessionKey,
                state: state
            )
        } else {
            sidecarEnvelope = nil
        }
        _saveCount += 1
    }

    public func loadReplay() throws -> PendingReplay? {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextLoadReplay { _failNextLoadReplay = nil; throw e }
        guard let p = pending else { return nil }
        return try InMemoryPendingValidation.decodeReplayPending(p, sidecar: sidecarEnvelope)
    }

    /// 元数据读取**不消费** `failNextLoadReplay`（生产 Impl 只读简单列、不解码 payload，故不受 payload 损坏影响）。
    /// 这样测试可"slotInfo 成功（返 recordId）+ loadReplay 抛 .dbCorrupted"模拟损坏 payload 的本记录槽。
    public func loadReplaySlotInfo() throws -> ReplaySlotInfo? {
        lock.lock(); defer { lock.unlock() }
        guard let p = pending else { return nil }
        return ReplaySlotInfo(
            recordId: p.recordId,
            trainingSetFilename: p.trainingSetFilename,
            trainingSetSchemaVersion: p.trainingSetSchemaVersion,
            writerVersion: p.writerVersion,
            startedAt: p.startedAt,
            replaySessionKey: p.replaySessionKey
        )
    }

    public func clearReplay() throws {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextClearReplay { _failNextClearReplay = nil; throw e }
        pending = nil
        sidecarEnvelope = nil
    }

    public func clearReplay(ifRecordId recordId: Int64) throws {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextClearReplay { _failNextClearReplay = nil; throw e }
        guard pending?.recordId == recordId, pending?.replaySessionKey == nil else { return }
        pending = nil
        sidecarEnvelope = nil
    }

    public func clearReplay(ifReplaySessionKey replaySessionKey: String) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextClearReplay { _failNextClearReplay = nil; throw e }
        guard LedgerKernel.isNonEmptyTrimmedKey(replaySessionKey),
              pending?.replaySessionKey == replaySessionKey else {
            return false
        }
        pending = nil
        sidecarEnvelope = nil
        return true
    }

    public func clearReplay(ifCASToken token: PendingSlotCASToken) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextClearReplay { _failNextClearReplay = nil; throw e }
        guard token.kind == .replay,
              let p = pending,
              try InMemoryPendingValidation.replayCASToken(for: p, sidecar: sidecarEnvelope) == token else {
            return false
        }
        pending = nil
        sidecarEnvelope = nil
        return true
    }

    func clearReplayForDeletedRecord(recordId: Int64) {
        lock.lock(); defer { lock.unlock() }
        if pending?.recordId == recordId {
            pending = nil
            sidecarEnvelope = nil
        }
    }

    public func peekPersistedOwnerSnapshot() -> PendingReplay? {
        lock.lock(); defer { lock.unlock() }
        return pending
    }
}

/// review-redesign：ReviewArchiveRepository 的 in-memory fake（mirror ReviewArchiveRepositoryImpl 状态机：
/// 独立解码不适用于内存态——本 fake 无 JSON 序列化，saved/working 各自独立存储字段即天然独立）。
public final class InMemoryReviewArchiveRepository: ReviewArchiveRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [Int64: [DrawingObject]] = [:]
    private var savedHidden: [Int64: [DrawingID]] = [:]
    /// codex WB R7 finding 1：mirror `savedHidden`——本 fake 无 JSON 序列化，用独立存储字段天然携带
    /// wrapper 顶层未知 key（同 hiddenIds 范式）供 coordinator 保真回归测试用。
    private var savedUnknownTopLevel: [Int64: [ReviewArchiveWrapper.UnknownTopLevelEntry]] = [:]
    private var working: [Int64: (stepTick: Int, drawings: [DrawingObject])] = [:]
    private var workingHidden: [Int64: [DrawingID]] = [:]
    private var workingUnknownTopLevel: [Int64: [ReviewArchiveWrapper.UnknownTopLevelEntry]] = [:]
    /// review-redesign Task 6：一次性故障注入（mirror `InMemoryPendingReplayRepository` 的 `failNextLoadReplay`
    /// 范式），供 coordinator saved-corrupt 恢复路径测试模拟 `.dbCorrupted` / clearSaved 失败。
    private var _failNextLoadSaved: AppError?
    public var failNextLoadSaved: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextLoadSaved }
        set { lock.lock(); defer { lock.unlock() }; _failNextLoadSaved = newValue }
    }
    private var _failNextClearSaved: AppError?
    public var failNextClearSaved: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextClearSaved }
        set { lock.lock(); defer { lock.unlock() }; _failNextClearSaved = newValue }
    }
    /// final-review T6：一次性故障注入，供测试模拟 `loadWorking` 的 `.dbCorrupted`（working 独立解码坏路径）。
    private var _failNextLoadWorking: AppError?
    public var failNextLoadWorking: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextLoadWorking }
        set { lock.lock(); defer { lock.unlock() }; _failNextLoadWorking = newValue }
    }
    /// codex whole-branch R2：一次性故障注入，供测试模拟 `reviewMarker` 瞬态错误（fail-closed resume 回归测试）。
    private var _failNextReviewMarker: AppError?
    public var failNextReviewMarker: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextReviewMarker }
        set { lock.lock(); defer { lock.unlock() }; _failNextReviewMarker = newValue }
    }
    /// codex whole-branch R2：一次性故障注入，供测试模拟 `clearWorking` 失败（abandonReview 稳健 teardown 回归测试）。
    private var _failNextClearWorking: AppError?
    public var failNextClearWorking: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextClearWorking }
        set { lock.lock(); defer { lock.unlock() }; _failNextClearWorking = newValue }
    }
    /// codex whole-branch R4 finding 1：一次性故障注入，供测试模拟 `saveWorking` 失败（review autosave/flush
    /// 可观察错误回归测试，mirror `failNextClearWorking` 范式）。
    private var _failNextSaveWorking: AppError?
    public var failNextSaveWorking: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextSaveWorking }
        set { lock.lock(); defer { lock.unlock() }; _failNextSaveWorking = newValue }
    }

    public init() {}

    public func loadArchive(recordId: Int64) throws -> ReviewArchive? {
        lock.lock(); defer { lock.unlock() }
        let s = saved[recordId]
        let w = working[recordId]
        guard s != nil || w != nil else { return nil }
        return ReviewArchive(recordId: recordId,
                             savedLossy: try s.map { try LossyDrawingArray(drawings: $0) }, savedHiddenIds: savedHidden[recordId],
                             savedUnknownTopLevel: savedUnknownTopLevel[recordId],
                             workingStepTick: w?.stepTick,
                             workingLossy: try w.map { try LossyDrawingArray(drawings: $0.drawings) }, workingHiddenIds: workingHidden[recordId],
                             workingUnknownTopLevel: workingUnknownTopLevel[recordId])
    }

    public func loadWorking(recordId: Int64) throws -> ReviewWorking? {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextLoadWorking { _failNextLoadWorking = nil; throw e }
        guard let w = working[recordId] else { return nil }
        return ReviewWorking(stepTick: w.stepTick, lossy: try LossyDrawingArray(drawings: w.drawings),
                             hiddenOriginalIds: workingHidden[recordId] ?? [],
                             unknownTopLevel: workingUnknownTopLevel[recordId] ?? [])
    }

    public func loadSaved(recordId: Int64) throws -> [DrawingObject]? {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextLoadSaved { _failNextLoadSaved = nil; throw e }
        return saved[recordId]
    }

    // P1a Task 12（Z1 Critical fix）：fake 无 JSON 序列化（同类注释见上），故无真 unknownRaw 可携带——
    // 与 loadWorking 同款仅 wrap 已知条 + 附带独立存储的 hiddenIds/未知顶层 key（fake 层面已是该方法
    // 能提供的最大保真；codex WB R7 finding 1：unknownTopLevel 同 hiddenIds 范式独立存储携带）。
    public func loadSavedLossy(recordId: Int64) throws
        -> (lossy: LossyDrawingArray, hiddenIds: [DrawingID], unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry])? {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextLoadSaved { _failNextLoadSaved = nil; throw e }
        guard let s = saved[recordId] else { return nil }
        return (try LossyDrawingArray(drawings: s), savedHidden[recordId] ?? [], savedUnknownTopLevel[recordId] ?? [])
    }

    public func saveWorking(recordId: Int64, stepTick: Int, lossy: LossyDrawingArray, hiddenOriginalIds: [DrawingID],
                            unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]) throws {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextSaveWorking { _failNextSaveWorking = nil; throw e }
        working[recordId] = (stepTick, lossy.drawings)
        workingHidden[recordId] = hiddenOriginalIds
        workingUnknownTopLevel[recordId] = unknownTopLevel
    }

    public func commitSaved(recordId: Int64, lossy: LossyDrawingArray, hiddenOriginalIds: [DrawingID],
                            unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]) throws {
        lock.lock(); defer { lock.unlock() }
        saved[recordId] = lossy.drawings
        savedHidden[recordId] = hiddenOriginalIds
        savedUnknownTopLevel[recordId] = unknownTopLevel
        working[recordId] = nil
        workingHidden[recordId] = nil
        workingUnknownTopLevel[recordId] = nil
    }

    public func clearWorking(recordId: Int64) throws {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextClearWorking { _failNextClearWorking = nil; throw e }
        working[recordId] = nil
        workingHidden[recordId] = nil
        workingUnknownTopLevel[recordId] = nil
    }

    public func clearSaved(recordId: Int64) throws {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextClearSaved { _failNextClearSaved = nil; throw e }
        saved[recordId] = nil
        savedHidden[recordId] = nil
        savedUnknownTopLevel[recordId] = nil
    }

    public func clearArchive(recordId: Int64) throws {
        lock.lock(); defer { lock.unlock() }
        saved[recordId] = nil
        savedHidden[recordId] = nil
        savedUnknownTopLevel[recordId] = nil
        working[recordId] = nil
        workingHidden[recordId] = nil
        workingUnknownTopLevel[recordId] = nil
    }

    public func loadMarkers() throws -> [Int64: ReviewMarker] {
        lock.lock(); defer { lock.unlock() }
        var out: [Int64: ReviewMarker] = [:]
        for id in Set(saved.keys).union(working.keys) {
            let marker: ReviewMarker = working[id] != nil ? .inProgress : (saved[id] != nil ? .saved : .none)
            out[id] = marker
        }
        return out.filter { $0.value != .none }
    }

    public func reviewMarker(recordId: Int64) throws -> ReviewMarker {
        lock.lock(); defer { lock.unlock() }
        if let e = _failNextReviewMarker { _failNextReviewMarker = nil; throw e }
        if working[recordId] != nil { return .inProgress }
        if saved[recordId] != nil { return .saved }
        return .none
    }
}

/// Wave 3 顺位 10a：SessionFinalizationPort 的 in-memory fake。
/// 组合既有 record/pending 两 fake（保证 fake 状态一致）；mirror 生产单事务语义：
/// 失败注入时**零状态变更**（原子）；同 sessionKey 重试幂等返已存 id。
/// 通常由 @MainActor 测试驱动；fake 本身标 @unchecked Sendable 以满足协议要求。
public final class InMemorySessionFinalizationPort: SessionFinalizationPort, EpochRepository, @unchecked Sendable {
    private let lock = NSLock()
    private let ledger: InMemoryAppLedger
    private let records: InMemoryRecordRepository
    private let pending: InMemoryPendingTrainingRepository
    /// 注入下一次 finalizeSession 抛错（消费后自动清除）。lock 保护读写。
    private var _failNextFinalize: AppError?
    public var failNextFinalize: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextFinalize }
        set { lock.lock(); defer { lock.unlock() }; _failNextFinalize = newValue }
    }
    private var _failNextReconcile: AppError?
    public var failNextReconcile: AppError? {
        get { lock.lock(); defer { lock.unlock() }; return _failNextReconcile }
        set { lock.lock(); defer { lock.unlock() }; _failNextReconcile = newValue }
    }
    /// 调用计数（review/replay 不触 port 的断言用）。
    public private(set) var finalizeCallCount = 0
    public private(set) var reconcileCallCount = 0

    public init(
        ledger: InMemoryAppLedger,
        records: InMemoryRecordRepository,
        pending: InMemoryPendingTrainingRepository
    ) {
        self.ledger = ledger
        self.records = records
        self.pending = pending
    }

    public convenience init(records: InMemoryRecordRepository, pending: InMemoryPendingTrainingRepository) {
        self.init(ledger: records.ledger, records: records, pending: pending)
    }

    public func reconcileFinalizationReceipt(
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String
    ) throws -> FinalizationReceiptStatus {
        lock.lock()
        reconcileCallCount += 1
        if let err = _failNextReconcile {
            _failNextReconcile = nil
            lock.unlock()
            throw err
        }
        lock.unlock()
        return try ledger.reconcileFinalizationReceipt(
            record: record, ops: ops, drawings: drawings, sessionKey: sessionKey
        )
    }

    public func finalizeSession(record: TrainingRecord, ops: [TradeOperation],
                                drawings: [DrawingObject], sessionKey: String)
        throws -> (id: Int64, totalCapital: Double) {
        lock.lock()
        finalizeCallCount += 1
        if let err = _failNextFinalize {
            _failNextFinalize = nil
            lock.unlock()
            throw err
        }
        lock.unlock()
        return try ledger.finalizeSession(
            record: record, ops: ops, drawings: drawings, sessionKey: sessionKey, pending: pending
        )
    }

    // MARK: - EpochRepository forwarding

    public func listEpochs() throws -> [TrainingEpoch] { try ledger.listEpochs() }
    public func activeEpoch() throws -> TrainingEpoch { try ledger.tryActiveEpoch() }
    public func activeBalance() throws -> Double { try ledger.activeBalance() }
    public func listRecords(epochId: Int64, limit: Int?) throws -> [TrainingRecord] {
        try ledger.listRecords(epochId: epochId, limit: limit)
    }
    public func statistics(epochId: Int64) throws -> EpochStatistics {
        try ledger.statistics(epochId: epochId)
    }
    public func loadLedgerSnapshot() throws -> EpochLedgerSnapshot {
        try ledger.loadLedgerSnapshot(validatePending: true)
    }
    public func loadLedgerSnapshotIgnoringPending() throws -> EpochLedgerSnapshot {
        try ledger.loadLedgerSnapshot(validatePending: false)
    }
    public func updateEpochMetadata(id: Int64, customName: String?, note: String?) throws -> TrainingEpoch {
        try ledger.updateEpochMetadata(id: id, customName: customName, note: note)
    }
    public func deleteArchivedEpoch(id: Int64) throws {
        try ledger.deleteArchivedEpoch(id: id)
    }
    public func repairActiveEpochPreservingSettings() throws {
        try ledger.repairActiveEpochPreservingSettings()
    }
}

public final class InMemorySettingsDAO: SettingsDAO, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: AppSettings = AppSettings(
        commissionRate: 0,
        minCommissionEnabled: false,
        totalCapital: 0,
        displayMode: .system)

    public init() {}

    public func loadSettings() throws -> AppSettings {
        lock.lock(); defer { lock.unlock() }
        return settings
    }

    public func saveSettings(_ s: AppSettings) throws {
        // R2 修订（codex round-2 med-2）：mirror production SettingsDAOImpl.saveSettings
        // 在 lock 外做 guard：拒收时不应锁也不应改字段
        guard s.commissionRate.isFinite, s.commissionRate >= 0 else {
            throw AppError.internalError(
                module: "PR5a-InMemorySettingsDAO",
                detail: "saveSettings refused: commissionRate invalid (\(s.commissionRate))")
        }
        guard s.totalCapital.isFinite, s.totalCapital >= 0 else {
            throw AppError.internalError(
                module: "PR5a-InMemorySettingsDAO",
                detail: "saveSettings refused: totalCapital invalid (\(s.totalCapital))")
        }
        guard s.initialCapital.isFinite, s.initialCapital > 0 else {
            throw AppError.internalError(
                module: "PR5a-InMemorySettingsDAO",
                detail: "saveSettings refused: initialCapital invalid (\(s.initialCapital))")
        }
        var normalized = s
        normalized.drawingGlobalDefaults = s.drawingGlobalDefaults.normalized()
        normalized.chartIndicatorConfig = s.chartIndicatorConfig.normalized()
        normalized.positionPresetsConfig = s.positionPresetsConfig.normalized()
        if let rawBackendBaseURL = s.backendBaseURL {
            guard case .valid(let url, _) = BackendURLConfig.validate(rawBackendBaseURL) else {
                throw AppError.internalError(
                    module: "PR5a-InMemorySettingsDAO",
                    detail: "saveSettings refused: backendBaseURL invalid"
                )
            }
            normalized.backendBaseURL = url.absoluteString
        }
        lock.lock(); defer { lock.unlock() }
        settings = normalized
    }

    public func resetCapital() throws {
        lock.lock(); defer { lock.unlock() }
        // mirror production: resetCapital→用户自定义 initialCapital（与 SettingsDAOImpl.resetCapital 一致）
        settings = AppSettings(commissionRate: settings.commissionRate,
                               minCommissionEnabled: settings.minCommissionEnabled,
                               totalCapital: settings.initialCapital,
                               displayMode: settings.displayMode,
                               initialCapital: settings.initialCapital,
                               backendBaseURL: settings.backendBaseURL,
                               drawingGlobalDefaults: settings.drawingGlobalDefaults,
                               chartIndicatorConfig: settings.chartIndicatorConfig,
                               periodPaneConfig: settings.periodPaneConfig,
                               candleGlyphStyle: settings.candleGlyphStyle,
                               subChartBarStyle: settings.subChartBarStyle,
                               chartSkin: settings.chartSkin,
                               copySanitizationMode: settings.copySanitizationMode,
                               positionPresetsConfig: settings.positionPresetsConfig)
    }

    /// R-plan-24-1：腐坏恢复——写全部键为默认（含 total_capital=默认 10 万）。
    public func repairAllToDefaults() throws {
        lock.lock(); defer { lock.unlock() }
        settings = .default
    }
}

// R1 修订（codex round-1 high-1）：fake 必须镜像 AcceptanceJournalDAOImpl 的 state machine + invariants + COALESCE
// 否则 P2 runner / E6 coordinator 等使用 fake 写的测试会接受 production 拒绝的非法 sequence。
// 镜像源：ios/Contracts/Sources/KlineTrainerPersistence/Internal/AcceptanceJournalDAOImpl.swift line 14-138
// 维护契约：production 的 nextAllowed / canApply / validateInvariants / isValidCRC32Hex 改了 → 这里同步改。
public final class InMemoryAcceptanceJournalDAO: AcceptanceJournalDAO, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [String: AcceptanceJournalRow] = [:]
    private var nextId: Int64 = 1

    public init() {}

    private static func key(_ trainingSetId: Int, _ leaseId: String) -> String {
        "\(trainingSetId)::\(leaseId)"
    }

    // mirror production line 18-29
    private static func nextAllowed(_ s: P2JournalState) -> Set<P2JournalState> {
        switch s {
        case .downloaded:     return [.crcOK, .rejected]
        case .crcOK:          return [.unzipped, .rejected]
        case .unzipped:       return [.dbVerified, .rejected]
        case .dbVerified:     return [.stored, .rejected]
        case .stored:         return [.confirmPending, .rejected]
        case .confirmPending: return [.confirmed, .rejected]
        case .confirmed:      return []
        case .rejected:       return []
        }
    }

    // mirror production line 35-38
    private static func canApply(new: P2JournalState, over old: P2JournalState) -> Bool {
        if new == old { return true }
        return nextAllowed(old).contains(new)
    }

    // mirror production line 43-63
    private static func validateInvariants(state: P2JournalState,
                                            existingPath: String?, existingHash: String?,
                                            newPath: String?, newHash: String?) throws {
        let resolvedPath = newPath ?? existingPath
        let resolvedHash = newHash ?? existingHash
        let needsPath: Set<P2JournalState> = [.stored, .confirmPending, .confirmed]
        if needsPath.contains(state), resolvedPath == nil {
            throw AppError.internalError(
                module: "PR5a-InMemoryAcceptanceJournalDAO",
                detail: "state \(state.rawValue) requires sqliteLocalPath but neither new nor existing has it")
        }
        if state == .stored {
            guard let h = resolvedHash, isValidCRC32Hex(h) else {
                throw AppError.internalError(
                    module: "PR5a-InMemoryAcceptanceJournalDAO",
                    detail: ".stored requires contentHash matching 8-char lowercase hex (CRC32)")
            }
        }
    }

    // mirror production line 66-69
    private static func isValidCRC32Hex(_ s: String) -> Bool {
        guard s.count == 8 else { return false }
        return s.allSatisfy { $0.isHexDigit && (!$0.isLetter || $0.isLowercase) }
    }

    public func upsert(trainingSetId: Int, leaseId: String,
                       state: P2JournalState,
                       sqliteLocalPath: String?,
                       contentHash: String?,
                       lastError: String?) throws {
        lock.lock(); defer { lock.unlock() }
        let k = Self.key(trainingSetId, leaseId)
        let stamp = Int64(Date().timeIntervalSince1970)

        if let existing = rows[k] {
            // 已存在 → 检查 transition 是否合法（mirror production line 90-92：不合法 = silent NOOP）
            if !Self.canApply(new: state, over: existing.state) {
                return  // NOOP（不抛、不修改）
            }
            try Self.validateInvariants(state: state,
                                        existingPath: existing.sqliteLocalPath,
                                        existingHash: existing.contentHash,
                                        newPath: sqliteLocalPath,
                                        newHash: contentHash)
            // COALESCE：nil 入参保留 existing 字段（mirror production line 131-133）
            rows[k] = AcceptanceJournalRow(
                id: existing.id,  // 保留 id（mirror UNIQUE + UPDATE）
                trainingSetId: trainingSetId, leaseId: leaseId,
                state: state, stateEnteredAt: stamp,
                lastError: lastError ?? existing.lastError,
                sqliteLocalPath: sqliteLocalPath ?? existing.sqliteLocalPath,
                contentHash: contentHash ?? existing.contentHash,
                contentSha256: existing.contentSha256,
                logicalFilename: existing.logicalFilename,
                schemaVersion: existing.schemaVersion)
        } else {
            // 首插：mirror production line 102-106：state 必须 .downloaded
            guard state == .downloaded else {
                throw AppError.internalError(
                    module: "PR5a-InMemoryAcceptanceJournalDAO",
                    detail: "first INSERT must be .downloaded; got .\(state.rawValue) for tid=\(trainingSetId) lid=\(leaseId)")
            }
            try Self.validateInvariants(state: state,
                                        existingPath: nil, existingHash: nil,
                                        newPath: sqliteLocalPath, newHash: contentHash)
            let id = nextId
            nextId += 1
            rows[k] = AcceptanceJournalRow(
                id: id, trainingSetId: trainingSetId, leaseId: leaseId,
                state: state, stateEnteredAt: stamp,
                lastError: lastError, sqliteLocalPath: sqliteLocalPath, contentHash: contentHash)
        }
    }

    public func listByState(_ state: P2JournalState) throws -> [AcceptanceJournalRow] {
        lock.lock(); defer { lock.unlock() }
        return rows.values.filter { $0.state == state }.sorted { $0.id < $1.id }
    }

    public func deleteByIdLease(trainingSetId: Int, leaseId: String) throws {
        lock.lock(); defer { lock.unlock() }
        rows.removeValue(forKey: Self.key(trainingSetId, leaseId))
    }
}

// MARK: - P5 fake

/// **Scope: preview/happy-path only.**
///
/// 此 fake 不读 sqlite 文件——`schemaVersion` 来自 caller 注入的 `meta.schemaVersion`，
/// `downloadedZip` URL 不被读取（只存进 `TrainingSetFile.localURL` 字段供 caller 持有）。
///
/// 镜像 production `DefaultFileSystemCacheManager` 行为（plan §2 8 条）：
/// - filename safety check（拒空 / `/` / `\` / `..` / `\0` / `.staging-` 前缀）
/// - `.zip → .sqlite` 文件名规范化（codex post-impl R7）
/// - listAvailable 排序：lastAccessedAt desc → downloadedAt desc → **basename desc**（R1-H2 修订；basename = `"\(id)__\(filename)"`，mirror production line 256）
/// - store: 同 id 替换；新插入 mtime = now；替换保留原 downloadedAt，lastAccessedAt = now
/// - maxCachedSets = 20；超容量驱逐尾部
/// - touch: best-effort，缺失 silent no-op
/// - delete: 缺失抛 **`.trainingSet(.fileNotFound)`**（R1-H1 修订；mirror `Internal/CacheErrorMapping.swift:24-25` `NSFileNoSuchFileError → .trainingSet(.fileNotFound)`）
/// - 全部 method 走 NSLock 串行
///
/// **不镜像**（fake-specific 简化）：
/// - PRAGMA user_version 读取（用 caller 注入 schemaVersion）
/// - 文件系统 stage / replaceItemAt / staging orphan 清扫
/// - 同 id 多 filename 共存（dict 单 id 唯一；后写覆盖前写）
/// - replaceItemAt ctime swap 边界
///
/// 需要测试真 sqlite IO 错误（diskFull / dbCorrupted via PRAGMA failure）的用例，
/// 请用 `DefaultFileSystemCacheManager` + 真临时目录 fixture，不要 fork 本 fake。
public final class RepositoryBackedPendingSlotVerifier: CachePendingSlotOwnerVerifying, @unchecked Sendable {
    private let pendingTraining: InMemoryPendingTrainingRepository?
    private let pendingReplay: InMemoryPendingReplayRepository?

    public init(
        pendingTraining: InMemoryPendingTrainingRepository? = nil,
        pendingReplay: InMemoryPendingReplayRepository? = nil
    ) {
        self.pendingTraining = pendingTraining
        self.pendingReplay = pendingReplay
    }

    public func verifyPendingSlotOwner(
        _ owner: CachePendingSlotOwner,
        logicalFilename: String,
        schemaVersion: Int,
        boundSha256: String?
    ) throws -> Bool {
        _ = boundSha256
        switch owner {
        case .normal(let sessionKey):
            guard !sessionKey.isEmpty,
                  let pending = pendingTraining?.peekPersistedOwnerSnapshot() else {
                return false
            }
            return pending.sessionKey == sessionKey
                && pending.trainingSetFilename == logicalFilename
                && pending.trainingSetSchemaVersion == schemaVersion
        case .replay(let recordId, let startedAt, let replaySessionKey):
            guard let replay = pendingReplay?.peekPersistedOwnerSnapshot() else {
                return false
            }
            return replay.recordId == recordId
                && replay.startedAt == startedAt
                && replay.trainingSetFilename == logicalFilename
                && replay.trainingSetSchemaVersion == schemaVersion
                && CachePendingSlotOwner.replayKeysMatch(
                    expected: replaySessionKey,
                    persisted: replay.replaySessionKey
                )
        }
    }

    internal func currentProtectedTargets() -> Set<CacheProtectedTarget> {
        var targets = Set<CacheProtectedTarget>()
        if let pending = pendingTraining?.peekPersistedOwnerSnapshot(),
           !pending.trainingSetFilename.isEmpty {
            targets.insert(CacheProtectedTarget(
                filename: pending.trainingSetFilename,
                schemaVersion: pending.trainingSetSchemaVersion
            ))
        }
        if let replay = pendingReplay?.peekPersistedOwnerSnapshot(),
           !replay.trainingSetFilename.isEmpty {
            targets.insert(CacheProtectedTarget(
                filename: replay.trainingSetFilename,
                schemaVersion: replay.trainingSetSchemaVersion
            ))
        }
        return targets
    }
}

internal protocol TrainingSetReaderWrapping {
    var wrappedReader: any TrainingSetReader { get }
}

public final class InMemoryCacheManager: CacheManager, CacheLeaseProviding, CacheDeletionPort, @unchecked Sendable {

    public static let maxCachedSets = 20

    private final class LeasedInMemoryReader: TrainingSetReader, TrainingSetReaderWrapping, @unchecked Sendable {
        private let underlying: any TrainingSetReader
        private let cacheManager: InMemoryCacheManager
        private let sha256: String
        private let lock = NSLock()
        private var released = false

        init(underlying: any TrainingSetReader, cacheManager: InMemoryCacheManager, sha256: String) {
            self.underlying = underlying
            self.cacheManager = cacheManager
            self.sha256 = sha256
        }

        var wrappedReader: any TrainingSetReader { underlying }
        var schemaVersion: Int { underlying.schemaVersion }
        func loadMeta() throws -> TrainingSetMeta { try underlying.loadMeta() }
        func loadAllCandles() throws -> [Period: [KLineCandle]] { try underlying.loadAllCandles() }

        func close() {
            let shouldRelease: Bool
            lock.lock()
            if released { shouldRelease = false } else { released = true; shouldRelease = true }
            lock.unlock()
            guard shouldRelease else { return }
            underlying.close()
            cacheManager.releaseLease(sha256: sha256)
        }

        deinit {
            let shouldRelease: Bool
            lock.lock()
            if released { shouldRelease = false } else { released = true; shouldRelease = true }
            lock.unlock()
            guard shouldRelease else { return }
            underlying.close()
            cacheManager.releaseLease(sha256: sha256)
        }
    }

    private struct StoreKey: Hashable {
        let id: Int
        let generationBucket: Int
    }

    private struct LogicalKey: Hashable {
        let filename: String
        let schemaVersion: Int
    }

    private static func generationBucket(for schemaVersion: Int) -> Int {
        schemaVersion <= 2 ? 0 : schemaVersion
    }

    private let lock = NSLock()
    private var store: [StoreKey: TrainingSetFile] = [:]
    private var boundShaByLogicalKey: [LogicalKey: String] = [:]
    private var rejectedOnlyByLogicalKey: [LogicalKey: TrainingSetFile] = [:]
    private var tombstonedLogicalKeys: Set<LogicalKey> = []
    private var activeReaderCounts: [String: Int] = [:]
    private var _pendingOwnerVerifier: (any CachePendingSlotOwnerVerifying)?
    private var _protectedTargets: Set<CacheProtectedTarget> = []
    private var _protectedSha256s: Set<String> = []

    /// Wave 3 顺位 10b Task 0 knob：测试可注入确定性选取（默认 nil = randomElement）。根治 provenance 测试 flake。lock 保护读写。
    private var _pickOverride: (([TrainingSetFile]) -> TrainingSetFile?)?
    public var pickOverride: (([TrainingSetFile]) -> TrainingSetFile?)? {
        get { lock.lock(); defer { lock.unlock() }; return _pickOverride }
        set { lock.lock(); defer { lock.unlock() }; _pickOverride = newValue }
    }
    /// Wave 3 顺位 10b Task 0 spy：delete 调用文件名记录（provenance 删重试断言）。lock 保护读。
    private var _deletedFilenames: [String] = []
    public var deletedFilenames: [String] {
        lock.lock(); defer { lock.unlock() }; return _deletedFilenames
    }
    /// Wave 3 PR 13a §A spy：touch 调用文件名记录（touch-on-use 断言）。lock 保护读。
    private var _touchedFilenames: [String] = []
    public var touchedFilenames: [String] {
        lock.lock(); defer { lock.unlock() }; return _touchedFilenames
    }

    public func setProtectedTargetsForTesting(
        _ targets: Set<CacheProtectedTarget>,
        sha256s: Set<String> = []
    ) {
        lock.lock(); defer { lock.unlock() }
        _protectedTargets = targets
        _protectedSha256s = sha256s
    }

    public init(pendingOwnerVerifier: (any CachePendingSlotOwnerVerifying)? = nil) {
        self._pendingOwnerVerifier = pendingOwnerVerifier
    }

    public func attachPendingRepositories(
        training: InMemoryPendingTrainingRepository? = nil,
        replay: InMemoryPendingReplayRepository? = nil
    ) {
        lock.lock(); defer { lock.unlock() }
        _pendingOwnerVerifier = RepositoryBackedPendingSlotVerifier(
            pendingTraining: training,
            pendingReplay: replay
        )
    }

    public func listAvailable() -> [TrainingSetFile] {
        lock.lock(); defer { lock.unlock() }
        return sortedLocked()
    }

    public func pickRandom() -> TrainingSetFile? {
        lock.lock(); defer { lock.unlock() }
        let fs = sortedLocked()
        if let o = _pickOverride { return o(fs) }
        return fs.randomElement()
    }

    public func store(downloadedZip: URL, meta: TrainingSetMetaItem) throws -> TrainingSetFile {
        lock.lock(); defer { lock.unlock() }
        let cacheFilename = try Self.normalizedFilename(meta.filename)
        let sha256 = Self.deriveSha256(for: downloadedZip)
        let logicalKey = LogicalKey(filename: cacheFilename, schemaVersion: meta.schemaVersion)
        if let existingSha = boundShaByLogicalKey[logicalKey], existingSha != sha256 {
            throw AppError.internalError(
                module: "PR5b-InMemoryCacheManager",
                detail: "bound digest mismatch for \(cacheFilename) v\(meta.schemaVersion)"
            )
        }
        let now = Int64(Date().timeIntervalSince1970)
        let key = StoreKey(id: meta.id, generationBucket: Self.generationBucket(for: meta.schemaVersion))
        let previousSlot = self.store[key]
        let previousBoundSha = boundShaByLogicalKey[logicalKey]
        let preservedDownloadedAt = previousSlot?.downloadedAt ?? now
        let file = TrainingSetFile(
            id: meta.id,
            filename: cacheFilename,
            localURL: downloadedZip,
            schemaVersion: meta.schemaVersion,
            lastAccessedAt: now,
            downloadedAt: preservedDownloadedAt,
            contentSha256: sha256
        )
        self.store[key] = file
        boundShaByLogicalKey[logicalKey] = sha256
        rejectedOnlyByLogicalKey.removeValue(forKey: logicalKey)
        tombstonedLogicalKeys.remove(logicalKey)
        do {
            try evictIfNeededLocked(excludingKey: key)
        } catch {
            self.store[key] = previousSlot
            if let previousBoundSha {
                boundShaByLogicalKey[logicalKey] = previousBoundSha
            } else {
                boundShaByLogicalKey.removeValue(forKey: logicalKey)
            }
            throw error
        }
        return file
    }

    public func touch(_ file: TrainingSetFile) {
        lock.lock(); defer { lock.unlock() }
        let key = StoreKey(id: file.id, generationBucket: Self.generationBucket(for: file.schemaVersion))
        guard let existing = self.store[key] else { return }   // best-effort silent no-op
        let now = Int64(Date().timeIntervalSince1970)
        self.store[key] = TrainingSetFile(
            id: existing.id, filename: existing.filename, localURL: existing.localURL,
            schemaVersion: existing.schemaVersion,
            lastAccessedAt: now,
            downloadedAt: existing.downloadedAt,
            contentSha256: existing.contentSha256
        )
        _touchedFilenames.append(existing.filename)
    }

    public func delete(_ file: TrainingSetFile) throws {
        lock.lock(); defer { lock.unlock() }
        let key = StoreKey(id: file.id, generationBucket: Self.generationBucket(for: file.schemaVersion))
        guard let existing = self.store[key] else {
            throw AppError.trainingSet(.fileNotFound)
        }
        let logicalKey = LogicalKey(filename: existing.filename, schemaVersion: existing.schemaVersion)
        self.store.removeValue(forKey: key)
        tombstonedLogicalKeys.insert(logicalKey)
        _deletedFilenames.append(file.filename)
    }

    // MARK: - CacheLeaseProviding

    public func acquirePublishedReader(
        filename: String,
        expectedSchemaVersion: Int,
        purpose: CacheReadPurpose,
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader) {
        let logicalKey = LogicalKey(filename: filename, schemaVersion: expectedSchemaVersion)
        let resolved: (file: TrainingSetFile, sha: String) = try {
            lock.lock(); defer { lock.unlock() }
            switch purpose {
            case .freshNormal, .freshReplay, .review:
                guard !tombstonedLogicalKeys.contains(logicalKey),
                      rejectedOnlyByLogicalKey[logicalKey] == nil,
                      let entry = findInstalledEntryLocked(filename: filename, schemaVersion: expectedSchemaVersion) else {
                    throw AppError.trainingSet(.fileNotFound)
                }
                let sha = entry.contentSha256 ?? boundShaByLogicalKey[logicalKey] ?? Self.deriveSha256(for: entry.localURL)
                return (entry, sha)

            case .metadataInspection:
                guard !tombstonedLogicalKeys.contains(logicalKey),
                      let entry = findInstalledEntryLocked(filename: filename, schemaVersion: expectedSchemaVersion) else {
                    throw AppError.trainingSet(.fileNotFound)
                }
                let sha = entry.contentSha256 ?? boundShaByLogicalKey[logicalKey] ?? Self.deriveSha256(for: entry.localURL)
                return (entry, sha)

            case .pendingResume(let owner):
                return try resolvePendingEntryLocked(
                    owner: owner,
                    logicalKey: logicalKey
                )

            case .checkpointValidation(let sessionKey):
                return try resolvePendingEntryLocked(
                    owner: .normal(sessionKey: sessionKey),
                    logicalKey: logicalKey
                )
            }
        }()

        let rawReader = try dbFactory.openAndVerify(
            file: resolved.file.localURL,
            expectedSchemaVersion: resolved.file.schemaVersion
        )
        lock.lock()
        activeReaderCounts[resolved.sha, default: 0] += 1
        lock.unlock()
        let leased = LeasedInMemoryReader(
            underlying: rawReader,
            cacheManager: self,
            sha256: resolved.sha
        )
        return (resolved.file, leased)
    }

    public func acquireRandomPublishedReader(
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader) {
        var remaining: [TrainingSetFile] = {
            lock.lock(); defer { lock.unlock() }
            return sortedLocked().filter { entry in
                let lk = LogicalKey(filename: entry.filename, schemaVersion: entry.schemaVersion)
                return !tombstonedLogicalKeys.contains(lk) && rejectedOnlyByLogicalKey[lk] == nil
            }
        }()

        while !remaining.isEmpty {
            let pick: TrainingSetFile? = {
                lock.lock(); defer { lock.unlock() }
                if let override = _pickOverride { return override(remaining) }
                return remaining.randomElement()
            }()
            guard let candidate = pick else { break }
            do {
                let rawReader = try dbFactory.openAndVerify(
                    file: candidate.localURL,
                    expectedSchemaVersion: candidate.schemaVersion
                )
                let lk = LogicalKey(filename: candidate.filename, schemaVersion: candidate.schemaVersion)
                let sha: String = {
                    lock.lock(); defer { lock.unlock() }
                    let s = candidate.contentSha256 ?? boundShaByLogicalKey[lk] ?? Self.deriveSha256(for: candidate.localURL)
                    activeReaderCounts[s, default: 0] += 1
                    return s
                }()
                let leased = LeasedInMemoryReader(
                    underlying: rawReader,
                    cacheManager: self,
                    sha256: sha
                )
                return (candidate, leased)
            } catch let error where Self.isCorruptTrainingSetError(error) {
                let confirmedCorrupt = (try? Self.checkDiskFileIsCorrupt(
                    entry: candidate,
                    expectedSchemaVersion: candidate.schemaVersion,
                    dbFactory: dbFactory,
                    allowMissingForV3: candidate.schemaVersion == 3
                )) == true
                if confirmedCorrupt {
                    demoteOrRemoveCorruptLocked(entry: candidate)
                }
                remaining.removeAll { $0.id == candidate.id && $0.filename == candidate.filename && $0.schemaVersion == candidate.schemaVersion }
                continue
            } catch let error as AppError where error == .trainingSet(.fileNotFound) {
                if candidate.schemaVersion == 3 {
                    demoteOrRemoveCorruptLocked(entry: candidate)
                }
                remaining.removeAll { $0.id == candidate.id && $0.filename == candidate.filename && $0.schemaVersion == candidate.schemaVersion }
                continue
            }
        }
        throw AppError.trainingSet(.fileNotFound)
    }

    public func acquireMetadataReader(
        for file: TrainingSetFile,
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader) {
        try acquirePublishedReader(
            filename: file.filename,
            expectedSchemaVersion: file.schemaVersion,
            purpose: .metadataInspection,
            dbFactory: dbFactory
        )
    }

    public func evictCorruptBoundSlot(
        filename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        dbFactory: any TrainingSetDBFactory
    ) throws -> Bool {
        let entry = try lookupCorruptCandidateLocked(
            filename: filename,
            schemaVersion: schemaVersion,
            expectedSha256: expectedSha256,
            requireZeroActiveReaders: true
        )

        let confirmedCorrupt = try Self.checkDiskFileIsCorrupt(
            entry: entry,
            expectedSchemaVersion: schemaVersion,
            dbFactory: dbFactory,
            allowMissingForV3: schemaVersion == 3
        )
        guard confirmedCorrupt else {
            throw AppError.persistence(.ioError("corrupt_revalidation_healthy_retry"))
        }

        lock.lock(); defer { lock.unlock() }
        let logicalKey = LogicalKey(filename: filename, schemaVersion: schemaVersion)
        let sha = resolvedShaLocked(for: entry, logicalKey: logicalKey)
        boundShaByLogicalKey[logicalKey] = sha
        let key = StoreKey(id: entry.id, generationBucket: Self.generationBucket(for: entry.schemaVersion))
        if schemaVersion == 3 && isEntryProtectedByPendingOrManualLocked(entry) {
            store.removeValue(forKey: key)
            rejectedOnlyByLogicalKey[logicalKey] = entry
        } else {
            let removedStore = store.removeValue(forKey: key) != nil
            let removedRejected = rejectedOnlyByLogicalKey.removeValue(forKey: logicalKey) != nil
            if removedStore || removedRejected {
                _deletedFilenames.append(entry.filename)
            }
        }
        try? evictIfNeededLocked(excludingKey: nil)
        return true
    }

    private func isEntryProtectedByPendingOrManualLocked(_ entry: TrainingSetFile) -> Bool {
        if isProtectedLocked(entry) {
            return true
        }
        if let repoVerifier = _pendingOwnerVerifier as? RepositoryBackedPendingSlotVerifier {
            let target = CacheProtectedTarget(filename: entry.filename, schemaVersion: entry.schemaVersion)
            return repoVerifier.currentProtectedTargets().contains(target)
        }
        return false
    }

    private func demoteOrRemoveCorruptLocked(entry: TrainingSetFile) {
        lock.lock(); defer { lock.unlock() }
        let lk = LogicalKey(filename: entry.filename, schemaVersion: entry.schemaVersion)
        let sha = resolvedShaLocked(for: entry, logicalKey: lk)
        guard activeReaderCounts[sha, default: 0] == 0 else { return }
        boundShaByLogicalKey[lk] = sha
        let key = StoreKey(id: entry.id, generationBucket: Self.generationBucket(for: entry.schemaVersion))
        if entry.schemaVersion == 3 && isEntryProtectedByPendingOrManualLocked(entry) {
            store.removeValue(forKey: key)
            rejectedOnlyByLogicalKey[lk] = entry
        } else if store.removeValue(forKey: key) != nil {
            _deletedFilenames.append(entry.filename)
        }
    }

    public func convergeInstalledCapacityIfNeeded() throws {
        lock.lock(); defer { lock.unlock() }
        try? evictIfNeededLocked(excludingKey: nil)
    }

    // MARK: - CacheDeletionPort

    public func inspectInventoryWithProtection(
        protectionFallback: CacheTargetProtectionState
    ) throws -> (items: [TrainingSetFile], protection: CacheTargetProtectionState) {
        lock.lock(); defer { lock.unlock() }
        let items = sortedLocked()
        guard case .known(let fallbackTargets) = protectionFallback else {
            return (items, .unknown)
        }
        var protectedTargets = fallbackTargets.union(_protectedTargets)
        if let repoVerifier = _pendingOwnerVerifier as? RepositoryBackedPendingSlotVerifier {
            protectedTargets.formUnion(repoVerifier.currentProtectedTargets())
        }
        for item in items where isProtectedLocked(item) {
            protectedTargets.insert(CacheProtectedTarget(
                filename: item.filename,
                schemaVersion: item.schemaVersion
            ))
        }
        return (items, .known(protectedTargets))
    }

    public func deleteCachedBinding(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        protectionFallback: CacheTargetProtectionState
    ) throws -> CacheDeleteOutcome {
        lock.lock(); defer { lock.unlock() }
        return deleteCachedBindingLocked(
            logicalFilename: logicalFilename,
            schemaVersion: schemaVersion,
            expectedSha256: expectedSha256,
            protectionFallback: protectionFallback
        )
    }

    public func clearDeletableCachedBindings(
        protectionFallback: CacheTargetProtectionState
    ) throws -> CacheClearOutcome {
        lock.lock(); defer { lock.unlock() }
        let items = sortedLocked()
        guard case .known = protectionFallback else {
            return CacheClearOutcome(
                deletedCount: 0,
                skippedProtectedCount: items.count,
                failedCount: 0,
                freedBytes: 0
            )
        }
        var deletedCount = 0
        var skippedProtectedCount = 0
        var failedCount = 0
        var freedBytes: Int64 = 0
        for item in items {
            let outcome = deleteCachedBindingLocked(
                logicalFilename: item.filename,
                schemaVersion: item.schemaVersion,
                expectedSha256: item.contentSha256,
                protectionFallback: protectionFallback
            )
            switch outcome {
            case .deleted(let bytes):
                deletedCount += 1
                freedBytes += bytes
            case .blockedByPending, .blockedByProtectionUnknown:
                skippedProtectedCount += 1
            case .blockedByActiveTraining, .failed:
                failedCount += 1
            }
        }
        return CacheClearOutcome(
            deletedCount: deletedCount,
            skippedProtectedCount: skippedProtectedCount,
            failedCount: failedCount,
            freedBytes: freedBytes
        )
    }

    private func deleteCachedBindingLocked(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        protectionFallback: CacheTargetProtectionState
    ) -> CacheDeleteOutcome {
        guard case .known(let fallbackTargets) = protectionFallback else {
            return .blockedByProtectionUnknown
        }
        let logicalKey = LogicalKey(filename: logicalFilename, schemaVersion: schemaVersion)
        guard !tombstonedLogicalKeys.contains(logicalKey),
              let existing = findInstalledEntryLocked(filename: logicalFilename, schemaVersion: schemaVersion) else {
            return .failed(.trainingSet(.fileNotFound))
        }
        let sha = resolvedShaLocked(for: existing, logicalKey: logicalKey)
        if let expectedSha256, sha != expectedSha256 {
            return .failed(.internalError(
                module: "PR5b-InMemoryCacheManager",
                detail: "expectedSha256 mismatch for \(logicalFilename) v\(schemaVersion)"
            ))
        }
        let target = CacheProtectedTarget(filename: existing.filename, schemaVersion: existing.schemaVersion)
        if fallbackTargets.contains(target) || isProtectedLocked(existing) {
            return .blockedByPending
        }
        let key = StoreKey(id: existing.id, generationBucket: Self.generationBucket(for: existing.schemaVersion))
        store.removeValue(forKey: key)
        tombstonedLogicalKeys.insert(logicalKey)
        boundShaByLogicalKey[logicalKey] = sha
        _deletedFilenames.append(existing.filename)

        let freedBytes = isShaReferencedLocked(sha) ? 0 : CacheFileSizeReader.byteSize(at: existing.localURL)
        return .deleted(freedBytes: freedBytes)
    }

    private func resolvedShaLocked(for entry: TrainingSetFile, logicalKey: LogicalKey) -> String {
        entry.contentSha256 ?? boundShaByLogicalKey[logicalKey] ?? Self.deriveSha256(for: entry.localURL)
    }

    private func isShaReferencedLocked(_ sha: String) -> Bool {
        let hasOtherInstalled = store.values.contains { entry in
            resolvedShaLocked(
                for: entry,
                logicalKey: LogicalKey(filename: entry.filename, schemaVersion: entry.schemaVersion)
            ) == sha
        }
        let hasRejected = rejectedOnlyByLogicalKey.contains { entryKey, entry in
            resolvedShaLocked(for: entry, logicalKey: entryKey) == sha
        }
        return hasOtherInstalled
            || hasRejected
            || _protectedSha256s.contains(sha)
            || activeReaderCounts[sha, default: 0] > 0
    }

    private func lookupCorruptCandidateLocked(
        filename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        requireZeroActiveReaders: Bool
    ) throws -> TrainingSetFile {
        lock.lock(); defer { lock.unlock() }
        let logicalKey = LogicalKey(filename: filename, schemaVersion: schemaVersion)
        guard let found = findAnyRetainedEntryLocked(filename: filename, schemaVersion: schemaVersion) else {
            throw AppError.persistence(.ioError("corrupt_revalidation_missing_binding_retry"))
        }
        let sha = resolvedShaLocked(for: found, logicalKey: logicalKey)
        if let expectedSha256, sha != expectedSha256 {
            throw AppError.persistence(.ioError("corrupt_revalidation_rebound_retry"))
        }
        if requireZeroActiveReaders && activeReaderCounts[sha, default: 0] != 0 {
            throw AppError.persistence(.ioError("corrupt_revalidation_active_reader_retry"))
        }
        return found
    }

    internal func confirmCorruptBeforeSplitSlotClear(
        filename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        dbFactory: any TrainingSetDBFactory
    ) throws {
        let entry = try lookupCorruptCandidateLocked(
            filename: filename,
            schemaVersion: schemaVersion,
            expectedSha256: expectedSha256,
            requireZeroActiveReaders: false
        )
        let confirmedCorrupt = try Self.checkDiskFileIsCorrupt(
            entry: entry,
            expectedSchemaVersion: schemaVersion,
            dbFactory: dbFactory
        )
        guard confirmedCorrupt else {
            throw AppError.persistence(.ioError("corrupt_revalidation_healthy_retry"))
        }
    }

    // MARK: - Internal helpers

    private func releaseLease(sha256: String) {
        lock.lock(); defer { lock.unlock() }
        let current = activeReaderCounts[sha256, default: 0]
        if current <= 1 {
            activeReaderCounts.removeValue(forKey: sha256)
        } else {
            activeReaderCounts[sha256] = current - 1
            return
        }
        try? evictIfNeededLocked(excludingKey: nil)
    }

    private func resolvePendingEntryLocked(
        owner: CachePendingSlotOwner,
        logicalKey: LogicalKey
    ) throws -> (file: TrainingSetFile, sha: String) {
        guard !tombstonedLogicalKeys.contains(logicalKey),
              let verifier = _pendingOwnerVerifier,
              let entry = findAnyRetainedEntryLocked(
                  filename: logicalKey.filename,
                  schemaVersion: logicalKey.schemaVersion
              ) else {
            throw AppError.trainingSet(.fileNotFound)
        }
        let sha = entry.contentSha256 ?? boundShaByLogicalKey[logicalKey] ?? Self.deriveSha256(for: entry.localURL)
        let allowed = (try? verifier.verifyPendingSlotOwner(
            owner,
            logicalFilename: logicalKey.filename,
            schemaVersion: logicalKey.schemaVersion,
            boundSha256: sha
        )) ?? false
        guard allowed else {
            throw AppError.trainingSet(.fileNotFound)
        }
        return (entry, sha)
    }

    private func findInstalledEntryLocked(filename: String, schemaVersion: Int) -> TrainingSetFile? {
        sortedLocked().first { $0.filename == filename && $0.schemaVersion == schemaVersion }
    }

    private func findAnyRetainedEntryLocked(filename: String, schemaVersion: Int) -> TrainingSetFile? {
        if let installed = findInstalledEntryLocked(filename: filename, schemaVersion: schemaVersion) {
            return installed
        }
        return rejectedOnlyByLogicalKey[LogicalKey(filename: filename, schemaVersion: schemaVersion)]
    }

    private static func checkDiskFileIsCorrupt(
        entry: TrainingSetFile,
        expectedSchemaVersion: Int,
        dbFactory: any TrainingSetDBFactory,
        allowMissingForV3: Bool = false
    ) throws -> Bool {
        if allowMissingForV3 && !FileManager.default.fileExists(atPath: entry.localURL.path) {
            return true
        }
        do {
            let reader = try dbFactory.openAndVerify(
                file: entry.localURL,
                expectedSchemaVersion: expectedSchemaVersion
            )
            let allCandles: [Period: [KLineCandle]]
            do {
                _ = try reader.loadMeta()
                allCandles = try reader.loadAllCandles()
                reader.close()
            } catch {
                reader.close()
                throw error
            }
            guard let (_, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
                  let last = atomic.last,
                  last.endGlobalIndex >= 0 else {
                return true
            }
            return false
        } catch let error as AppError where allowMissingForV3 && error == .trainingSet(.fileNotFound) {
            return true
        } catch let error where isCorruptTrainingSetError(error) {
            return true
        }
    }

    private static func isCorruptTrainingSetError(_ error: Error) -> Bool {
        switch error as? AppError {
        case .persistence(.dbCorrupted):
            return true
        case .trainingSet(.emptyData), .trainingSet(.versionMismatch),
             .trainingSet(.crcFailed), .trainingSet(.unzipFailed):
            return true
        default:
            return false
        }
    }

    /// `.zip → .sqlite` 规范化 + filename safety；mirror `DefaultFileSystemCacheManager.normalizedCacheFilename` (line 148-159) + `validateFilenameSafety` (line 132-143)
    private static func normalizedFilename(_ raw: String) throws -> String {
        // safety check（先于扩展名规范化，避免被规范化掩盖）
        if raw.isEmpty
            || raw.contains("/")
            || raw.contains("\\")
            || raw.contains("..")
            || raw.contains("\0")
            || raw.hasPrefix(".staging-") {
            throw AppError.internalError(
                module: "PR5b-InMemoryCacheManager",
                detail: "invalid filename rejected: \(raw)"
            )
        }
        let lower = raw.lowercased()
        if lower.hasSuffix(".sqlite") {
            return raw
        }
        if lower.hasSuffix(".zip") {
            return String(raw.dropLast(4)) + ".sqlite"
        }
        throw AppError.internalError(
            module: "PR5b-InMemoryCacheManager",
            detail: "filename must end in .sqlite or .zip (case-insensitive): \(raw)"
        )
    }

    /// caller 已 lock。listAvailable 排序：lastAccessedAt desc → downloadedAt desc → basename desc。
    /// R1-H2 修订：mirror production `DefaultFileSystemCacheManager.swift:253-257`
    /// （basename = `entry.deletingPathExtension().lastPathComponent` = `"\(id)__\(filename_no_ext)"`；
    /// fake 等价比较 `"\(id)__\(filename)"` —— 所有项同 `.sqlite` 后缀，字符串 `>` 与 production 同序）。
    private func sortedLocked() -> [TrainingSetFile] {
        store.values.sorted { lhs, rhs in
            if lhs.lastAccessedAt != rhs.lastAccessedAt { return lhs.lastAccessedAt > rhs.lastAccessedAt }
            if lhs.downloadedAt != rhs.downloadedAt { return lhs.downloadedAt > rhs.downloadedAt }
            return Self.basename(lhs) > Self.basename(rhs)
        }
    }

    private static func basename(_ f: TrainingSetFile) -> String {
        f.schemaVersion <= 2 ? "\(f.id)__\(f.filename)" : "\(f.id)__v\(f.schemaVersion)__\(f.filename)"
    }

    private static func deriveSha256(for url: URL) -> String {
        let payload: Data
        if FileManager.default.fileExists(atPath: url.path),
           let fileData = try? Data(contentsOf: url),
           !fileData.isEmpty {
            payload = fileData
        } else {
            payload = Data(url.standardizedFileURL.path.utf8)
        }
        return SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    }

    private func isProtectedLocked(_ file: TrainingSetFile) -> Bool {
        let target = CacheProtectedTarget(filename: file.filename, schemaVersion: file.schemaVersion)
        if _protectedTargets.contains(target) {
            return true
        }
        if let repoVerifier = _pendingOwnerVerifier as? RepositoryBackedPendingSlotVerifier,
           repoVerifier.currentProtectedTargets().contains(target) {
            return true
        }
        let lk = LogicalKey(filename: file.filename, schemaVersion: file.schemaVersion)
        if let sha = file.contentSha256 ?? boundShaByLogicalKey[lk] {
            if _protectedSha256s.contains(sha) || activeReaderCounts[sha, default: 0] > 0 {
                return true
            }
        }
        return false
    }

    /// caller 已 lock。20-cap 驱逐：按最旧未受保护逐项驱逐；全部受保护时抛错拒绝超容。
    private func evictIfNeededLocked(excludingKey: StoreKey?) throws {
        if store.count <= Self.maxCachedSets { return }
        let oldestFirst = sortedLocked().reversed()
        for candidate in oldestFirst where store.count > Self.maxCachedSets {
            let key = StoreKey(id: candidate.id, generationBucket: Self.generationBucket(for: candidate.schemaVersion))
            if key == excludingKey || isProtectedLocked(candidate) {
                continue
            }
            store.removeValue(forKey: key)
        }
        if store.count > Self.maxCachedSets {
            throw AppError.internalError(
                module: "PR5b-InMemoryCacheManager",
                detail: "cache capacity \(Self.maxCachedSets) exceeded and all remaining items are protected"
            )
        }
    }
}

/// 仅供 InMemoryCacheManagerTests 直接灌入预构造 file（绕过 store 路径，
/// 用于测 listAvailable tiebreaker / 20-cap 驱逐边界）。
/// R1-M2 修订：不嵌套 `#if DEBUG`——本 extension 已在文件级 `#if DEBUG` 块内（line 6 起）。
///
/// **Invariant (post-impl R1-L3)**：caller 必须传 `filename` 已是 `.sqlite` 后缀的 `TrainingSetFile`
/// （绕过 normalizedFilename 的 caller 自负）。否则 listAvailable basename tiebreaker 与 production
/// 行为发散（production 入口 `normalizedCacheFilename` 强制后缀）。
///
/// **Capacity note (self-review minor #1)**：`_seedForTesting` 不调用 `evictIfNeededLocked`。
/// 灌入超 `maxCachedSets`（20）项后 dict 暂时超容量，直到下一次 `store()` 调用才触发驱逐；
/// 当前 test #16 故意灌 20 + 走 store 第 21 验 evict，符合该 invariant。
internal extension InMemoryCacheManager {
    func _seedForTesting(_ files: [TrainingSetFile]) {
        lock.lock(); defer { lock.unlock() }
        for f in files {
            let key = StoreKey(id: f.id, generationBucket: Self.generationBucket(for: f.schemaVersion))
            let lk = LogicalKey(filename: f.filename, schemaVersion: f.schemaVersion)
            let sha = f.contentSha256 ?? Self.deriveSha256(for: f.localURL)
            let normalized = TrainingSetFile(
                id: f.id,
                filename: f.filename,
                localURL: f.localURL,
                schemaVersion: f.schemaVersion,
                lastAccessedAt: f.lastAccessedAt,
                downloadedAt: f.downloadedAt,
                contentSha256: sha
            )
            store[key] = normalized
            boundShaByLogicalKey[lk] = sha
            rejectedOnlyByLogicalKey.removeValue(forKey: lk)
            tombstonedLogicalKeys.remove(lk)
        }
    }

    func _markRejectedOnlyForTesting(_ file: TrainingSetFile) {
        lock.lock(); defer { lock.unlock() }
        let key = StoreKey(id: file.id, generationBucket: Self.generationBucket(for: file.schemaVersion))
        let lk = LogicalKey(filename: file.filename, schemaVersion: file.schemaVersion)
        store.removeValue(forKey: key)
        rejectedOnlyByLogicalKey[lk] = file
        if let sha = file.contentSha256 {
            boundShaByLogicalKey[lk] = sha
        }
    }
}

#endif
