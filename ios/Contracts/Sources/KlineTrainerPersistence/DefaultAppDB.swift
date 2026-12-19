import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// P4 应用数据库 composition root。
/// Spec: kline_trainer_modules_v1.4.md §P4 (line 1863-1948)
///
/// 设计要点（plan §Design Decisions §1, §6, §13）：
/// - 单一 DatabaseQueue for app.sqlite（spec L684 单一 queue 串行化约束）
/// - 所有 protocol 边界统一通过 `performRead` / `performWrite` 翻译 GRDB 错误为 AppError
/// - init 时同步跑 AppDBMigrations.migrate(queue) → 失败抛 AppError
public final class DefaultAppDB: AppDB, TrainingResetPort, PendingReplayRepository,
    ReviewArchiveRepository, PendingSlotAtomicEvicting, PendingSlotDiagnosticsPort {

    /// 唯一 GRDB queue；所有 protocol 方法共享。internal 给同 target 测试与 Epoch extension 使用。
    let dbQueue: DatabaseQueue
    /// 只读不可变测试钩子（仅 same-target 并发测试注入，Sendable 安全）。
    let onLedgerSnapshotAfterFirstQuery: (@Sendable () -> Void)?

    /// 创建 / 打开 app.sqlite at `dbPath`，跑 migrator。
    /// throws AppError.persistence(.ioError) 若 GRDB 打开失败 / migrator 跑失败。
    /// throws AppError.persistence(.diskFull) 若磁盘满。
    public convenience init(dbPath: URL) throws {
        try self.init(
            dbPath: dbPath,
            prepareDatabaseHook: nil,
            busyCallback: nil,
            onLedgerSnapshotAfterFirstQuery: nil
        )
    }

    internal init(
        dbPath: URL,
        prepareDatabaseHook: (@Sendable (Database) throws -> Void)? = nil,
        busyCallback: (@Sendable (Int) -> Bool)? = nil,
        onLedgerSnapshotAfterFirstQuery: (@Sendable () -> Void)? = nil
    ) throws {
        self.onLedgerSnapshotAfterFirstQuery = onLedgerSnapshotAfterFirstQuery
        do {
            self.dbQueue = try Self.openDatabase(
                at: dbPath,
                prepareDatabaseHook: prepareDatabaseHook,
                busyCallback: busyCallback
            )
        } catch {
            // R3 修订（codex med-4）：不传 fileURL —— PersistenceErrorMapping 收到 fileURL+missing
            // 会判 .trainingSet(.fileNotFound)，那是训练组语义；app.sqlite 走 .persistence(.ioError)
            throw (error as? AppError) ?? PersistenceErrorMapping.translate(error)
        }
    }

    private static func ensureParentDirectory(at parent: URL) throws {
        if !FileManager.default.fileExists(atPath: parent.path) {
            do {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                throw PersistenceErrorMapping.translate(error)
            }
        }
    }

    private static func openDatabase(
        at dbPath: URL,
        prepareDatabaseHook: (@Sendable (Database) throws -> Void)?,
        busyCallback: (@Sendable (Int) -> Bool)?
    ) throws -> DatabaseQueue {
        try ensureParentDirectory(at: dbPath.deletingLastPathComponent())
        var config = Configuration()
        if let busyCallback {
            config.busyMode = .callback(busyCallback)
        }
        // foreign_keys 默认 ON：trade_operations / drawings / epoch_id FK 必须强制
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
            try prepareDatabaseHook?(db)
        }
        let queue = try DatabaseQueue(path: dbPath.path, configuration: config)
        try AppDBMigrations.migrate(queue)
        return queue
    }

    func performRead<T>(_ body: (Database) throws -> T) throws -> T {
        do {
            return try dbQueue.read(body)
        } catch {
            throw (error as? AppError) ?? PersistenceErrorMapping.translate(error)
        }
    }

    func performWrite<T>(_ body: (Database) throws -> T) throws -> T {
        do {
            return try dbQueue.write(body)
        } catch {
            throw (error as? AppError) ?? PersistenceErrorMapping.translate(error)
        }
    }

    // MARK: - RecordRepository

    public func insertRecord(_ r: TrainingRecord, ops: [TradeOperation],
                             drawings: [DrawingObject]) throws -> Int64 {
        try performWrite { db in
            try RecordRepositoryImpl.insertRecord(db, record: r, ops: ops, drawings: drawings)
        }
    }

    public func listRecords(limit: Int?) throws -> [TrainingRecord] {
        try performRead { db in
            try RecordRepositoryImpl.listRecords(db, limit: limit)
        }
    }

    public func loadRecordBundle(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        try performRead { db in
            try RecordRepositoryImpl.loadRecordBundle(db, id: id)
        }
    }

    public func loadRecordBundleRawFees(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        try performRead { db in
            try RecordRepositoryImpl.loadRecordBundleRawFees(db, id: id)
        }
    }

    public func statistics() throws -> (totalCount: Int, winCount: Int, currentCapital: Double) {
        try performRead { db in
            try RecordRepositoryImpl.statistics(db)
        }
    }

    public func loadTradeOperations(recordIds: [Int64]) throws -> [Int64: [TradeOperation]] {
        try performRead { db in
            try RecordRepositoryImpl.loadTradeOperations(db, recordIds: recordIds)
        }
    }

    // MARK: - SessionFinalizationPort（T1 原子结算，RFC §4.7b）

    public func reconcileFinalizationReceipt(
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String
    ) throws -> FinalizationReceiptStatus {
        try performRead { db in
            try EpochRepositoryImpl.reconcileFinalizationReceipt(
                db, record: record, ops: ops, drawings: drawings, sessionKey: sessionKey
            )
        }
    }

    public func finalizeSession(record: TrainingRecord, ops: [TradeOperation],
                                drawings: [DrawingObject], sessionKey: String)
        throws -> (id: Int64, totalCapital: Double) {
        try performWrite { db in
            try EpochRepositoryImpl.finalizeSession(
                db, record: record, ops: ops, drawings: drawings, sessionKey: sessionKey
            )
        }
    }

    // MARK: - PendingTrainingRepository

    public func savePending(_ p: PendingTraining) throws {
        try performWrite { db in
            try PendingTrainingRepositoryImpl.savePending(db, pending: p)
        }
    }

    public func loadPending() throws -> PendingTraining? {
        try performRead { db in
            try PendingTrainingRepositoryImpl.loadPending(db)
        }
    }

    public func clearPending() throws {
        try performWrite { db in
            try PendingTrainingRepositoryImpl.clearPending(db)
        }
    }

    public func clearPending(ifSessionKey sessionKey: String) throws -> Bool {
        try performWrite { db in
            try PendingTrainingRepositoryImpl.clearPending(db, ifSessionKey: sessionKey)
        }
    }

    public func clearPending(ifCASToken token: PendingSlotCASToken) throws -> Bool {
        try performWrite { db in
            try PendingTrainingRepositoryImpl.clearPending(db, ifCASToken: token)
        }
    }

    // MARK: - PendingReplayRepository

    public func saveReplay(_ p: PendingReplay) throws {
        try performWrite { db in
            try PendingReplayRepositoryImpl.saveReplay(db, replay: p, requireExistingRecord: true)
        }
    }

    public func loadReplay() throws -> PendingReplay? {
        try performRead { db in
            try PendingReplayRepositoryImpl.loadReplay(db)
        }
    }

    public func loadReplaySlotInfo() throws -> ReplaySlotInfo? {
        try performRead { db in
            try PendingReplayRepositoryImpl.loadReplaySlotInfo(db)
        }
    }

    public func clearReplay() throws {
        try performWrite { db in
            try PendingReplayRepositoryImpl.clearReplay(db)
        }
    }

    public func clearReplay(ifRecordId recordId: Int64) throws {
        try performWrite { db in
            try PendingReplayRepositoryImpl.clearReplay(db, ifRecordId: recordId)
        }
    }

    public func clearReplay(ifReplaySessionKey replaySessionKey: String) throws -> Bool {
        try performWrite { db in
            try PendingReplayRepositoryImpl.clearReplay(db, ifReplaySessionKey: replaySessionKey)
        }
    }

    public func clearReplay(ifCASToken token: PendingSlotCASToken) throws -> Bool {
        try performWrite { db in
            try PendingReplayRepositoryImpl.clearReplay(db, ifCASToken: token)
        }
    }

    // MARK: - PendingSlotDiagnosticsPort

    public func inspectPendingTrainingDiagnostic() throws -> PendingTrainingDiagnostic? {
        try performRead { db in
            try PendingSlotDiagnosticsImpl.inspectPendingTrainingDiagnostic(db)
        }
    }

    public func inspectPendingReplayDiagnostic() throws -> PendingReplayDiagnostic? {
        try performRead { db in
            try PendingSlotDiagnosticsImpl.inspectPendingReplayDiagnostic(db)
        }
    }

    public func upgradePre0014V3PendingAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator
    ) throws -> PendingTraining {
        try performWrite { db in
            try PendingSlotDiagnosticsImpl.upgradePre0014V3PendingAtomically(
                db,
                expectedCasToken: expectedCasToken,
                upgradedDrawdown: upgradedDrawdown
            )
        }
    }

    public func upgradePre0014V3ReplayAtomically(
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator,
        newReplaySessionKey: String
    ) throws -> PendingReplay {
        try performWrite { db in
            try PendingSlotDiagnosticsImpl.upgradePre0014V3ReplayAtomically(
                db,
                expectedCasToken: expectedCasToken,
                upgradedDrawdown: upgradedDrawdown,
                newReplaySessionKey: newReplaySessionKey
            )
        }
    }

    public func clearPendingSlots(matchingFilename filename: String) throws {
        try performWrite { db in
            try db.execute(
                sql: "DELETE FROM pending_training WHERE id = 1 AND training_set_filename = ?",
                arguments: [filename]
            )
            if db.changesCount > 0 {
                try PendingPeriodStateSidecar.clearTrainingState(db)
            }
            try db.execute(
                sql: "DELETE FROM pending_replay WHERE id = 1 AND training_set_filename = ?",
                arguments: [filename]
            )
            if db.changesCount > 0 {
                try PendingPeriodStateSidecar.clearReplayState(db)
            }
        }
    }

    public func clearPendingSlots(matchingFilename filename: String, schemaVersion: Int) throws {
        try performWrite { db in
            try db.execute(
                sql: "DELETE FROM pending_training WHERE id = 1 AND training_set_filename = ? AND training_set_schema_version = ?",
                arguments: [filename, schemaVersion]
            )
            if db.changesCount > 0 {
                try PendingPeriodStateSidecar.clearTrainingState(db)
            }
            try db.execute(
                sql: "DELETE FROM pending_replay WHERE id = 1 AND training_set_filename = ? AND training_set_schema_version = ?",
                arguments: [filename, schemaVersion]
            )
            if db.changesCount > 0 {
                try PendingPeriodStateSidecar.clearReplayState(db)
            }
        }
    }

    // MARK: - ReviewArchiveRepository

    public func loadArchive(recordId: Int64) throws -> ReviewArchive? {
        try performRead { try ReviewArchiveRepositoryImpl.loadArchive($0, recordId: recordId) }
    }

    public func loadWorking(recordId: Int64) throws -> ReviewWorking? {
        try performRead { try ReviewArchiveRepositoryImpl.loadWorking($0, recordId: recordId) }
    }

    public func loadSaved(recordId: Int64) throws -> [DrawingObject]? {
        try performRead { try ReviewArchiveRepositoryImpl.loadSaved($0, recordId: recordId) }
    }

    public func loadSavedLossy(recordId: Int64) throws
        -> (lossy: LossyDrawingArray, hiddenIds: [DrawingID], unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry])? {
        try performRead { try ReviewArchiveRepositoryImpl.loadSavedLossy($0, recordId: recordId) }
    }

    public func saveWorking(recordId: Int64, stepTick: Int, lossy: LossyDrawingArray, hiddenOriginalIds: [DrawingID],
                            unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]) throws {
        try performWrite { db in
            try ReviewArchiveRepositoryImpl.saveWorking(
                db, recordId: recordId, stepTick: stepTick,
                lossy: lossy, hiddenOriginalIds: hiddenOriginalIds,
                unknownTopLevel: unknownTopLevel
            )
        }
    }

    public func commitSaved(recordId: Int64, lossy: LossyDrawingArray, hiddenOriginalIds: [DrawingID],
                            unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]) throws {
        try performWrite { db in
            try ReviewArchiveRepositoryImpl.commitSaved(
                db, recordId: recordId, lossy: lossy,
                hiddenOriginalIds: hiddenOriginalIds,
                unknownTopLevel: unknownTopLevel
            )
        }
    }

    public func clearWorking(recordId: Int64) throws {
        try performWrite { try ReviewArchiveRepositoryImpl.clearWorking($0, recordId: recordId) }
    }

    public func clearSaved(recordId: Int64) throws {
        try performWrite { try ReviewArchiveRepositoryImpl.clearSaved($0, recordId: recordId) }
    }

    public func clearArchive(recordId: Int64) throws {
        try performWrite { try ReviewArchiveRepositoryImpl.clearArchive($0, recordId: recordId) }
    }

    public func loadMarkers() throws -> [Int64: ReviewMarker] {
        try performRead { try ReviewArchiveRepositoryImpl.loadMarkers($0) }
    }

    public func reviewMarker(recordId: Int64) throws -> ReviewMarker {
        try performRead { try ReviewArchiveRepositoryImpl.reviewMarker($0, recordId: recordId) }
    }

    // MARK: - SettingsDAO

    public func loadSettings() throws -> AppSettings {
        try performRead { try SettingsDAOImpl.loadSettings($0) }
    }

    public func saveSettings(_ s: AppSettings) throws {
        try performWrite { try SettingsDAOImpl.saveSettings($0, settings: s) }
    }

    public func resetCapital() throws {
        try performWrite { try EpochRepositoryImpl.resetCapital($0) }
    }

    /// R-plan-24-1：腐坏恢复——写全部键含 total_capital=默认并自愈活跃期。
    public func repairAllToDefaults() throws {
        try performWrite { try EpochRepositoryImpl.repairAllToDefaults($0) }
    }

    // MARK: - TrainingResetPort（T2 原子轮次封存与新期开启）

    public func resetAllTrainingProgress(toCapital: Double) throws {
        try performWrite { try EpochRepositoryImpl.resetAllTrainingProgress($0, toCapital: toCapital) }
    }

    public func updateInitialCapitalAndResetTrainingProgress(toCapital: Double) throws {
        try performWrite {
            try EpochRepositoryImpl.updateInitialCapitalAndResetTrainingProgress($0, toCapital: toCapital)
        }
    }

    // MARK: - AcceptanceJournalDAO

    public func upsert(trainingSetId: Int, leaseId: String, state: P2JournalState,
                       sqliteLocalPath: String?, contentHash: String?,
                       lastError: String?) throws {
        try performWrite { db in
            try AcceptanceJournalDAOImpl.upsert(
                db, trainingSetId: trainingSetId, leaseId: leaseId,
                state: state, sqliteLocalPath: sqliteLocalPath,
                contentHash: contentHash, lastError: lastError
            )
        }
    }

    public func listByState(_ state: P2JournalState) throws -> [AcceptanceJournalRow] {
        try performRead { try AcceptanceJournalDAOImpl.listByState($0, state: state) }
    }

    public func deleteByIdLease(trainingSetId: Int, leaseId: String) throws {
        try performWrite { db in
            try AcceptanceJournalDAOImpl.deleteByIdLease(db, trainingSetId: trainingSetId, leaseId: leaseId)
        }
    }

    #if DEBUG
    func corruptDualPendingSlotsForDebug() throws {
        try performWrite { db in
            try db.execute(sql: "UPDATE pending_training SET position_data = '{corrupt' WHERE id = 1")
            try db.execute(sql: "UPDATE pending_replay SET position_data = '{corrupt' WHERE id = 1")
        }
    }
    #endif
}
