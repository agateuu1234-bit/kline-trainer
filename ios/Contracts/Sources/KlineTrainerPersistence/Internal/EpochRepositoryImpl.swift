import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// EpochRepository 静态方法实现与 T1–T4 原子账本事务内核。
/// 所有方法在 DefaultAppDB.dbQueue.read / write 闭包内运行，由 DefaultAppDB 负责 GRDB 错误翻译。
enum EpochRepositoryImpl {

    // MARK: - Row Decoding & Active Guards

    static func epochFromRow(_ row: Row) throws -> TrainingEpoch {
        let statusRaw: String = row["status"]
        guard let status = TrainingEpochStatus(rawValue: statusRaw) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let epochNumber: Int = row["epoch_number"]
        let initialCapital: Double = row["initial_capital"]
        let endedAt: Int64? = row["ended_at"]
        let revision: Int64 = row["revision"]
        let statusDatesValid = (status == .active && endedAt == nil)
            || (status == .archived && endedAt != nil)
        guard epochNumber >= 1,
              initialCapital.isFinite, initialCapital > 0,
              revision >= 1,
              statusDatesValid else {
            throw AppError.persistence(.dbCorrupted)
        }
        return TrainingEpoch(
            id: row["id"],
            epochNumber: epochNumber,
            initialCapital: initialCapital,
            startedAt: row["started_at"],
            status: status,
            details: TrainingEpochDetails(
                customName: row["custom_name"],
                note: row["note"],
                endedAt: endedAt,
                revision: revision
            )
        )
    }

    static func activeEpoch(_ db: Database) throws -> TrainingEpoch {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, epoch_number, custom_name, note, initial_capital,
                   started_at, ended_at, status, revision
            FROM training_epochs
            WHERE status = 'active'
            """)
        guard rows.count == 1, let row = rows.first else {
            throw AppError.persistence(.dbCorrupted)
        }
        return try epochFromRow(row)
    }

    static func assertActiveEpoch(_ db: Database, id: Int64) throws {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT status FROM training_epochs WHERE id = ?
            """, arguments: [id]),
              let statusRaw: String = row["status"],
              statusRaw == TrainingEpochStatus.active.rawValue else {
            throw AppError.internalError(module: "P4-Epoch", detail: "epoch \(id) is not active")
        }
    }

    /// 单一活跃资金真值裁决（Spec §3.3）。
    static func authoritativeActiveCapital(_ db: Database, activeEpoch: TrainingEpoch) throws -> Double {
        if let txt = try String.fetchOne(
            db, sql: "SELECT value FROM settings WHERE key = 'total_capital'"
        ) {
            guard let v = Double(txt), v.isFinite, v >= 0 else {
                throw AppError.persistence(.dbCorrupted)
            }
            return v
        }
        let allowsMissing = try Int.fetchOne(
            db, sql: "SELECT allows_missing_total_capital FROM training_epoch_sequence WHERE id = 1"
        ) ?? 0
        let activeRecCount = try Int.fetchOne(
            db, sql: "SELECT COUNT(*) FROM training_records WHERE epoch_id = ?", arguments: [activeEpoch.id]
        ) ?? 0
        let totalRecCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM training_records") ?? 0
        let totalEpochCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM training_epochs") ?? 0
        guard allowsMissing == 1,
              activeEpoch.epochNumber == 1,
              activeEpoch.revision == 1,
              activeRecCount == 0,
              totalRecCount == 0,
              totalEpochCount == 1 else {
            throw AppError.persistence(.dbCorrupted)
        }
        return activeEpoch.initialCapital
    }

    // MARK: - Queries

    static func listEpochs(_ db: Database) throws -> [TrainingEpoch] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, epoch_number, custom_name, note, initial_capital,
                   started_at, ended_at, status, revision
            FROM training_epochs
            ORDER BY CASE WHEN status = 'active' THEN 0 ELSE 1 END ASC, epoch_number DESC
            """)
        return try rows.map { try epochFromRow($0) }
    }

    static func activeBalance(_ db: Database) throws -> Double {
        let ep = try activeEpoch(db)
        return try authoritativeActiveCapital(db, activeEpoch: ep)
    }

    static func listRecords(_ db: Database, epochId: Int64, limit: Int?) throws -> [TrainingRecord] {
        let baseSQL = "SELECT * FROM training_records WHERE epoch_id = ? ORDER BY created_at DESC, id DESC"
        let sql = limit != nil ? baseSQL + " LIMIT ?" : baseSQL
        var args: [DatabaseValueConvertible] = [epochId]
        if let limit { args.append(limit) }
        let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        return try rows.map { try RecordRepositoryImpl.recordFromRow($0) }
    }

    static func statistics(_ db: Database, epochId: Int64) throws -> EpochStatistics {
        guard let epochRow = try Row.fetchOne(db, sql: """
            SELECT id, epoch_number, custom_name, note, initial_capital,
                   started_at, ended_at, status, revision
            FROM training_epochs WHERE id = ?
            """, arguments: [epochId]) else {
            throw AppError.internalError(module: "P4-Epoch", detail: "epoch id=\(epochId) not found")
        }
        let epoch = try epochFromRow(epochRow)
        let agg = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS total_count,
                   COALESCE(SUM(CASE WHEN profit > 0 THEN 1 ELSE 0 END), 0) AS win_count
            FROM training_records WHERE epoch_id = ?
            """, arguments: [epochId])
        let totalCount: Int = agg?["total_count"] ?? 0
        let winCount: Int = agg?["win_count"] ?? 0
        let capital: Double
        if epoch.isActive {
            capital = try authoritativeActiveCapital(db, activeEpoch: epoch)
        } else if let lastRow = try Row.fetchOne(db, sql: """
            SELECT total_capital, profit FROM training_records
            WHERE epoch_id = ? ORDER BY id DESC LIMIT 1
            """, arguments: [epochId]) {
            let tc: Double = lastRow["total_capital"]
            let p: Double = lastRow["profit"]
            if tc.isFinite, tc >= 0, p.isFinite, (tc + p).isFinite {
                capital = max(0, tc + p)
            } else {
                capital = epoch.initialCapital
            }
        } else {
            capital = epoch.initialCapital
        }
        return EpochStatistics(totalCount: totalCount, winCount: winCount, currentCapital: capital)
    }

    static func loadLedgerSnapshot(
        _ db: Database,
        validatePending: Bool = true,
        afterFirstQuery: (@Sendable () -> Void)? = nil
    ) throws -> EpochLedgerSnapshot {
        let epochs = try listEpochs(db)
        afterFirstQuery?()
        let active = try activeEpoch(db)
        let activeRecords = try listRecords(db, epochId: active.id, limit: nil)
        let activeStats = try statistics(db, epochId: active.id)
        let allRecords = try RecordRepositoryImpl.listRecords(db, limit: nil)
        let hasPending: Bool = validatePending
            ? (try PendingTrainingRepositoryImpl.loadPending(db) != nil)
            : false
        let replaySlotRecordId = try PendingReplayRepositoryImpl.loadReplaySlotInfo(db)?.recordId
        let reviewMarkers = try ReviewArchiveRepositoryImpl.loadMarkers(db)
        return EpochLedgerSnapshot(
            epochs: epochs,
            activeEpoch: active,
            activeRecords: activeRecords,
            activeStatistics: activeStats,
            allRecords: allRecords,
            auxiliary: EpochAuxiliaryContext(
                hasPending: hasPending,
                reviewMarkers: reviewMarkers,
                replaySlotRecordId: replaySlotRecordId
            )
        )
    }

    // MARK: - T1 Finalization

    static func finalizeSession(
        _ db: Database,
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String
    ) throws -> (id: Int64, totalCapital: Double) {
        let existingId = try Int64.fetchOne(
            db, sql: "SELECT id FROM training_records WHERE session_key = ?", arguments: [sessionKey]
        )
        let pendingKey = try String.fetchOne(db, sql: "SELECT session_key FROM pending_training WHERE id = 1")
        if let existingId {
            if pendingKey == sessionKey {
                try PendingTrainingRepositoryImpl.clearPending(db)
            }
            let txt = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'total_capital'")
            guard let txt, let v = Double(txt), v.isFinite, v >= 0 else {
                throw AppError.persistence(.dbCorrupted)
            }
            return (existingId, v)
        }
        let active = try activeEpoch(db)
        guard record.epochId == active.id, record.epochRevision == active.revision else {
            throw AppError.internalError(module: "P4-Epoch", detail: "stale or unbound epoch settlement")
        }
        let canonicalOpening = try authoritativeActiveCapital(db, activeEpoch: active)
        guard canonicalOpening > 0 else {
            throw AppError.trade(.insufficientCash)
        }
        guard LedgerNumericBounds.openingCapitalMatches(record.totalCapital, expected: canonicalOpening),
              record.profit.isFinite,
              (canonicalOpening + record.profit).isFinite else {
            throw AppError.internalError(
                module: "P4-Epoch",
                detail: "opening capital drift (\(record.totalCapital) != \(canonicalOpening))"
            )
        }
        let id = try RecordRepositoryImpl.insertRecord(
            db, record: record, ops: ops, drawings: drawings, sessionKey: sessionKey
        )
        if pendingKey == sessionKey {
            try PendingTrainingRepositoryImpl.clearPending(db)
        }
        let authoritativeCapital = max(0, canonicalOpening + record.profit)
        try SettingsDAOImpl.setTotalCapital(db, authoritativeCapital)
        try db.execute(sql: "UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1")
        return (id, authoritativeCapital)
    }

    // MARK: - T2 Resets & Repair

    static func clearTransientWorkingSlots(_ db: Database) throws {
        try PendingTrainingRepositoryImpl.clearPending(db)
        try PendingReplayRepositoryImpl.clearReplay(db)
        let now = Int64(Date().timeIntervalSince1970)
        try db.execute(
            sql: """
                UPDATE review_archive
                SET working_step_tick = NULL, working_drawings = NULL, updated_at = ?
                WHERE working_step_tick IS NOT NULL
                """,
            arguments: [now]
        )
        try db.execute(
            sql: "DELETE FROM review_archive WHERE working_step_tick IS NULL AND saved_drawings IS NULL"
        )
    }

    static func allocateNextEpochNumber(_ db: Database) throws -> Int {
        let seqNext = try Int.fetchOne(
            db, sql: "SELECT next_number FROM training_epoch_sequence WHERE id = 1"
        ) ?? 1
        let maxNext = (try Int.fetchOne(
            db, sql: "SELECT COALESCE(MAX(epoch_number), 0) FROM training_epochs"
        ) ?? 0) + 1
        let nextNumber = max(seqNext, maxNext)
        let allowsMissing = try Int.fetchOne(
            db, sql: "SELECT allows_missing_total_capital FROM training_epoch_sequence WHERE id = 1"
        ) ?? 0
        try db.execute(
            sql: """
                INSERT OR REPLACE INTO training_epoch_sequence(id, next_number, allows_missing_total_capital)
                VALUES (1, ?, ?)
                """,
            arguments: [nextNumber + 1, allowsMissing]
        )
        return nextNumber
    }

    static func rolloverOrUpdateActiveEpoch(_ db: Database, toCapital: Double) throws {
        let active = try activeEpoch(db)
        let count = try Int.fetchOne(
            db, sql: "SELECT COUNT(*) FROM training_records WHERE epoch_id = ?", arguments: [active.id]
        ) ?? 0
        let now = Int64(Date().timeIntervalSince1970)
        if count == 0 {
            try db.execute(
                sql: "UPDATE training_epochs SET initial_capital = ?, started_at = ?, revision = revision + 1 WHERE id = ?",
                arguments: [toCapital, now, active.id]
            )
            return
        }
        let endedAt = max(now, active.startedAt)
        try db.execute(
            sql: "UPDATE training_epochs SET ended_at = ?, status = 'archived' WHERE id = ?",
            arguments: [endedAt, active.id]
        )
        let nextNumber = try allocateNextEpochNumber(db)
        try db.execute(
            sql: """
                INSERT INTO training_epochs
                  (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                VALUES (?, NULL, NULL, ?, ?, NULL, 'active', 1)
                """,
            arguments: [nextNumber, toCapital, max(now, endedAt)]
        )
    }

    static func repairEpochsToDefault(_ db: Database, defaultCapital: Double) throws {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, epoch_number, custom_name, note, initial_capital,
                   started_at, ended_at, status, revision
            FROM training_epochs ORDER BY id ASC
            """)
        let activeRows = rows.filter { ($0["status"] as String?) == TrainingEpochStatus.active.rawValue }
        if activeRows.count == 1,
           (try? epochFromRow(activeRows[0])) != nil,
           rows.allSatisfy({ (try? epochFromRow($0)) != nil }) {
            try rolloverOrUpdateActiveEpoch(db, toCapital: defaultCapital)
            return
        }
        let now = Int64(Date().timeIntervalSince1970)
        var usedNumbers = Set(rows.compactMap { row -> Int? in
            guard (try? epochFromRow(row)) != nil,
                  let st = row["status"] as String?,
                  st == TrainingEpochStatus.archived.rawValue else { return nil }
            return row["epoch_number"]
        })
        for row in rows {
            let isCorrupt = (try? epochFromRow(row)) == nil
            let isActive = (row["status"] as String?) == TrainingEpochStatus.active.rawValue
            guard isActive || isCorrupt else { continue }
            try sanitizeOrDeleteEpochRow(db, row: row, now: now, defaultCapital: defaultCapital, usedNumbers: &usedNumbers)
        }
        let nextNumber = try allocateNextEpochNumber(db)
        try db.execute(
            sql: """
                INSERT INTO training_epochs
                  (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                VALUES (?, NULL, NULL, ?, ?, NULL, 'active', 1)
                """,
            arguments: [nextNumber, defaultCapital, now]
        )
        _ = try activeEpoch(db)
        _ = try listEpochs(db)
    }

    private static func sanitizeOrDeleteEpochRow(
        _ db: Database,
        row: Row,
        now: Int64,
        defaultCapital: Double,
        usedNumbers: inout Set<Int>
    ) throws {
        let rowId: Int64 = row["id"]
        let count = try Int.fetchOne(
            db, sql: "SELECT COUNT(*) FROM training_records WHERE epoch_id = ?", arguments: [rowId]
        ) ?? 0
        if count == 0 {
            try db.execute(sql: "DELETE FROM training_epochs WHERE id = ?", arguments: [rowId])
            return
        }
        let rawNum = Int.fromDatabaseValue(row["epoch_number"]) ?? 0
        let epochNum = (rawNum >= 1 && !usedNumbers.contains(rawNum)) ? rawNum : (try allocateNextEpochNumber(db))
        usedNumbers.insert(epochNum)
        let rawCap = Double.fromDatabaseValue(row["initial_capital"])
        let recCap = try Double.fetchOne(
            db, sql: "SELECT total_capital FROM training_records WHERE epoch_id = ? ORDER BY id ASC LIMIT 1", arguments: [rowId]
        )
        let initialCap = [rawCap, recCap, defaultCapital].compactMap { $0 }.first { $0.isFinite && $0 > 0 } ?? defaultCapital
        let minCreated = try Int64.fetchOne(
            db, sql: "SELECT MIN(created_at) FROM training_records WHERE epoch_id = ?", arguments: [rowId]
        ) ?? now
        let maxCreated = try Int64.fetchOne(
            db, sql: "SELECT MAX(created_at) FROM training_records WHERE epoch_id = ?", arguments: [rowId]
        ) ?? minCreated
        let startedAt = Int64.fromDatabaseValue(row["started_at"]) ?? minCreated
        let endedAt = max(now, max(startedAt, maxCreated))
        let rawRev = Int64.fromDatabaseValue(row["revision"]) ?? 1
        let revision: Int64 = rawRev >= 1 ? rawRev : 1
        try db.execute(
            sql: """
                UPDATE training_epochs
                SET epoch_number = ?, initial_capital = ?, started_at = ?, ended_at = ?, status = 'archived', revision = ?
                WHERE id = ?
                """,
            arguments: [epochNum, initialCap, startedAt, endedAt, revision, rowId]
        )
    }

    static func resetAllTrainingProgress(_ db: Database, toCapital: Double) throws {
        guard toCapital.isFinite, toCapital > 0 else {
            throw AppError.internalError(module: "P4-Reset", detail: "invalid reset capital \(toCapital)")
        }
        try clearTransientWorkingSlots(db)
        try rolloverOrUpdateActiveEpoch(db, toCapital: toCapital)
        try SettingsDAOImpl.setTotalCapital(db, toCapital)
        try db.execute(sql: "UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1")
    }

    static func updateInitialCapitalAndResetTrainingProgress(_ db: Database, toCapital: Double) throws {
        guard toCapital.isFinite, AppSettings.initialCapitalRange.contains(toCapital) else {
            throw AppError.internalError(module: "P4-Reset", detail: "initialCapital out of range (\(toCapital))")
        }
        try SettingsDAOImpl.setInitialCapital(db, toCapital)
        try resetAllTrainingProgress(db, toCapital: toCapital)
    }

    static func resetCapital(_ db: Database) throws {
        try clearTransientWorkingSlots(db)
        try SettingsDAOImpl.resetCapital(db)
        let target = try SettingsDAOImpl.loadInitialCapitalOrDefault(db)
        try repairEpochsToDefault(db, defaultCapital: target)
        try db.execute(sql: "UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1")
    }

    static func repairActiveEpochPreservingSettings(_ db: Database) throws {
        do {
            _ = try activeEpoch(db)
            _ = try listEpochs(db)
            return
        } catch {
            guard case .persistence(.dbCorrupted) = error as? AppError else {
                throw (error as? AppError) ?? PersistenceErrorMapping.translate(error)
            }
        }
        try clearTransientWorkingSlots(db)
        let target = try SettingsDAOImpl.loadInitialCapitalOrDefault(db)
        try repairEpochsToDefault(db, defaultCapital: target)
        try SettingsDAOImpl.setTotalCapital(db, target)
        try db.execute(sql: "UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1")
    }

    static func repairAllToDefaults(_ db: Database) throws {
        try clearTransientWorkingSlots(db)
        try SettingsDAOImpl.repairAllToDefaults(db)
        try repairEpochsToDefault(db, defaultCapital: AppSettings.defaultTotalCapital)
        try db.execute(sql: "UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1")
    }

    // MARK: - T3 Delete Archived Epoch & T4 Metadata Update

    static func deleteArchivedEpoch(_ db: Database, id: Int64) throws {
        guard let statusRaw = try String.fetchOne(
            db, sql: "SELECT status FROM training_epochs WHERE id = ?", arguments: [id]
        ) else {
            throw AppError.internalError(module: "P4-Epoch", detail: "epoch id=\(id) not found")
        }
        guard statusRaw == TrainingEpochStatus.archived.rawValue else {
            throw AppError.internalError(module: "P4-Epoch", detail: "cannot delete active epoch")
        }
        let recFilter = "WHERE record_id IN (SELECT id FROM training_records WHERE epoch_id = ?)"
        try db.execute(sql: "DELETE FROM pending_replay \(recFilter)", arguments: [id])
        try db.execute(sql: "DELETE FROM review_archive \(recFilter)", arguments: [id])
        try db.execute(sql: "DELETE FROM drawings \(recFilter)", arguments: [id])
        try db.execute(sql: "DELETE FROM trade_operations \(recFilter)", arguments: [id])
        try db.execute(sql: "DELETE FROM training_records WHERE epoch_id = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM training_epochs WHERE id = ?", arguments: [id])
        guard db.changesCount == 1 else {
            throw AppError.internalError(module: "P4-Epoch", detail: "deleteArchivedEpoch deleted \(db.changesCount) rows")
        }
    }

    static func updateEpochMetadata(
        _ db: Database,
        id: Int64,
        customName: String?,
        note: String?
    ) throws -> TrainingEpoch {
        let normalizedName = try TrainingEpochMetadataLimits.normalizeName(customName)
        let normalizedNote = try TrainingEpochMetadataLimits.normalizeNote(note)
        try db.execute(
            sql: "UPDATE training_epochs SET custom_name = ?, note = ? WHERE id = ?",
            arguments: [normalizedName, normalizedNote, id]
        )
        guard db.changesCount == 1 else {
            throw AppError.internalError(module: "P4-Epoch", detail: "epoch id=\(id) not found")
        }
        guard let row = try Row.fetchOne(db, sql: """
            SELECT id, epoch_number, custom_name, note, initial_capital,
                   started_at, ended_at, status, revision
            FROM training_epochs WHERE id = ?
            """, arguments: [id]) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return try epochFromRow(row)
    }
}
