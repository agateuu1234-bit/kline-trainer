import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// EpochRepository 定向损坏修复与资金重置辅助方法（与主实现拆分以满足模块化行数约束）。
extension EpochRepositoryImpl {
    static func repairEpochsToDefault(_ db: Database, defaultCapital: Double) throws {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, epoch_number, custom_name, note, initial_capital,
                   started_at, ended_at, status, revision
            FROM training_epochs ORDER BY id ASC
            """)
        let activeRows = rows.filter {
            String.fromDatabaseValue($0["status"]) == TrainingEpochStatus.active.rawValue
        }
        if activeRows.count == 1,
           let validActive = try? epochFromRow(activeRows[0]) {
            if !rows.allSatisfy({ (try? epochFromRow($0)) != nil }) {
                try sanitizeCorruptArchivedRows(
                    db,
                    excludingEpochId: validActive.id,
                    defaultCapital: defaultCapital
                )
            }
            try rolloverOrUpdateActiveEpoch(db, toCapital: defaultCapital)
            _ = try activeEpoch(db)
            _ = try listEpochs(db)
            return
        }
        let now = Int64(Date().timeIntervalSince1970)
        var usedNumbers = Set(rows.compactMap { row -> Int? in
            guard (try? epochFromRow(row)) != nil,
                  String.fromDatabaseValue(row["status"]) == TrainingEpochStatus.archived.rawValue else { return nil }
            return Int.fromDatabaseValue(row["epoch_number"])
        })
        for row in rows {
            let isCorrupt = (try? epochFromRow(row)) == nil
            let isActive = String.fromDatabaseValue(row["status"]) == TrainingEpochStatus.active.rawValue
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

    static func sanitizeCorruptArchivedRows(
        _ db: Database,
        excludingEpochId: Int64,
        defaultCapital: Double
    ) throws {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, epoch_number, custom_name, note, initial_capital,
                   started_at, ended_at, status, revision
            FROM training_epochs ORDER BY id ASC
            """)
        let now = Int64(Date().timeIntervalSince1970)
        var usedNumbers = Set(rows.compactMap { row -> Int? in
            guard (try? epochFromRow(row)) != nil else { return nil }
            return Int.fromDatabaseValue(row["epoch_number"])
        })
        for row in rows {
            guard let rowId = Int64.fromDatabaseValue(row["id"]),
                  rowId != excludingEpochId,
                  (try? epochFromRow(row)) == nil else {
                continue
            }
            try sanitizeOrDeleteEpochRow(
                db,
                row: row,
                now: now,
                defaultCapital: defaultCapital,
                usedNumbers: &usedNumbers
            )
        }
    }

    private static func sanitizeOrDeleteEpochRow(
        _ db: Database,
        row: Row,
        now: Int64,
        defaultCapital: Double,
        usedNumbers: inout Set<Int>
    ) throws {
        guard let rowId = Int64.fromDatabaseValue(row["id"]) else {
            throw AppError.persistence(.dbCorrupted)
        }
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
        let customName = String.fromDatabaseValue(row["custom_name"])
        let note = String.fromDatabaseValue(row["note"])
        try db.execute(
            sql: """
                UPDATE training_epochs
                SET epoch_number = ?, custom_name = ?, note = ?, initial_capital = ?,
                    started_at = ?, ended_at = ?, status = 'archived', revision = ?
                WHERE id = ?
                """,
            arguments: [epochNum, customName, note, initialCap, startedAt, endedAt, revision, rowId]
        )
    }

    static func resetCapital(_ db: Database) throws {
        try clearTransientWorkingSlots(db)
        try SettingsDAOImpl.resetCapital(db)
        let target = try SettingsDAOImpl.loadInitialCapitalOrDefault(db)
        try repairEpochsToDefault(db, defaultCapital: target)
        try db.execute(sql: "UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1")
    }

    static func repairActiveEpochPreservingSettings(_ db: Database) throws {
        let validActive: TrainingEpoch
        do {
            validActive = try activeEpoch(db)
        } catch {
            guard case .persistence(.dbCorrupted) = error as? AppError else {
                throw (error as? AppError) ?? PersistenceErrorMapping.translate(error)
            }
            try clearTransientWorkingSlots(db)
            let target = try SettingsDAOImpl.loadInitialCapitalOrDefault(db)
            try repairEpochsToDefault(db, defaultCapital: target)
            try SettingsDAOImpl.setTotalCapital(db, target)
            try db.execute(sql: "UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1")
            return
        }
        do {
            _ = try listEpochs(db)
            return
        } catch {
            guard case .persistence(.dbCorrupted) = error as? AppError else {
                throw (error as? AppError) ?? PersistenceErrorMapping.translate(error)
            }
        }
        let target = try SettingsDAOImpl.loadInitialCapitalOrDefault(db)
        try sanitizeCorruptArchivedRows(db, excludingEpochId: validActive.id, defaultCapital: target)
        _ = try activeEpoch(db)
        _ = try listEpochs(db)
    }

    static func repairAllToDefaults(_ db: Database) throws {
        try clearTransientWorkingSlots(db)
        try SettingsDAOImpl.repairAllToDefaults(db)
        try repairEpochsToDefault(db, defaultCapital: AppSettings.defaultTotalCapital)
        try db.execute(sql: "UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1")
    }
}
