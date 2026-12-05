import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// 0011（v1.17→v1.18）资金轮次与战绩存档迁移实现；拆分阶段函数保持单文件与单函数复杂度受控。
extension AppDBMigrations {
    struct LegacyRecordSlice {
        let createdAt: Int64
        let totalCapital: Double
        let profit: Double
    }

    private struct Legacy0011Context {
        let recs: [LegacyRecordSlice]
        let totalRaw: String?
        let hasPending: Bool
        let pendingAccumulated: Double?
        let isPristineFreshInstall: Bool
        let validInitial: Double
    }

    private struct Seed0011Result {
        let legacyEpochId: Int64
        let currentActiveEpochId: Int64
        let pendingCompatible: Bool
    }

    static func migrate0011TrainingEpochs(_ db: Database, effectiveIsFresh: Bool) throws {
        try create0011EpochTables(db)
        let context = try load0011LegacyContext(db, effectiveIsFresh: effectiveIsFresh)
        let seed = try seed0011Epochs(db, context: context)
        try attach0011ForeignKeysAndTriggers(db, context: context, seed: seed)
    }

    private static func create0011EpochTables(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS training_epochs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                epoch_number INTEGER NOT NULL UNIQUE CHECK(epoch_number >= 1),
                custom_name TEXT,
                note TEXT,
                initial_capital REAL NOT NULL CHECK(initial_capital > 0),
                started_at INTEGER NOT NULL,
                ended_at INTEGER,
                status TEXT NOT NULL CHECK(status IN ('active', 'archived')),
                revision INTEGER NOT NULL DEFAULT 1 CHECK(revision >= 1),
                CHECK ((status = 'active' AND ended_at IS NULL) OR (status = 'archived' AND ended_at IS NOT NULL))
            );

            CREATE UNIQUE INDEX IF NOT EXISTS idx_training_epochs_single_active
            ON training_epochs(status) WHERE status = 'active';

            CREATE TABLE IF NOT EXISTS training_epoch_sequence (
                id INTEGER PRIMARY KEY CHECK(id = 1),
                next_number INTEGER NOT NULL CHECK(next_number >= 1),
                allows_missing_total_capital INTEGER NOT NULL DEFAULT 0 CHECK(allows_missing_total_capital IN (0, 1))
            );
            """)
    }

    private static func load0011LegacyContext(_ db: Database, effectiveIsFresh: Bool) throws -> Legacy0011Context {
        let recRows = try Row.fetchAll(db, sql: """
            SELECT id, created_at, total_capital, profit
            FROM training_records
            ORDER BY id ASC
            """)
        let recs: [LegacyRecordSlice] = try recRows.map { row in
            guard let createdAt = Int64.fromDatabaseValue(row["created_at"]),
                  let totalCapital = Double.fromDatabaseValue(row["total_capital"]),
                  let profit = Double.fromDatabaseValue(row["profit"]) else {
                throw AppError.persistence(.dbCorrupted)
            }
            return LegacyRecordSlice(createdAt: createdAt, totalCapital: totalCapital, profit: profit)
        }
        let settingsRowCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings") ?? 0
        let initialRaw = try String.fetchOne(
            db, sql: "SELECT value FROM settings WHERE key = 'initial_capital'")
        let totalRaw = try String.fetchOne(
            db, sql: "SELECT value FROM settings WHERE key = 'total_capital'")
        let pendingRow = try Row.fetchOne(
            db, sql: "SELECT accumulated_capital FROM pending_training WHERE id = 1")
        let hasPending = pendingRow != nil
        let pendingAccumulated = pendingRow.flatMap { Double.fromDatabaseValue($0["accumulated_capital"]) }
        let isPristineFreshInstall = effectiveIsFresh && recs.isEmpty && settingsRowCount == 0 && !hasPending

        let validInitial: Double = {
            if let initialRaw, let parsed = Double(initialRaw), parsed.isFinite, parsed > 0 {
                return parsed
            }
            return AppSettings.defaultTotalCapital
        }()
        if !isPristineFreshInstall, let initialRaw {
            let parsed = Double(initialRaw)
            if parsed == nil || !(parsed?.isFinite == true && (parsed ?? 0) > 0) {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO settings (key, value) VALUES ('initial_capital', ?)",
                    arguments: [String(validInitial)])
            }
        }
        return Legacy0011Context(
            recs: recs,
            totalRaw: totalRaw,
            hasPending: hasPending,
            pendingAccumulated: pendingAccumulated,
            isPristineFreshInstall: isPristineFreshInstall,
            validInitial: validInitial
        )
    }

    private static func seed0011Epochs(_ db: Database, context: Legacy0011Context) throws -> Seed0011Result {
        if context.isPristineFreshInstall {
            return try seed0011PristineFresh(db)
        }
        if context.recs.isEmpty {
            return try seed0011EmptyRecords(db, context: context)
        }
        return try seed0011WithRecords(db, context: context)
    }

    private static func seed0011PristineFresh(_ db: Database) throws -> Seed0011Result {
        let now = Int64(Date().timeIntervalSince1970)
        try db.execute(sql: """
            INSERT INTO training_epochs
              (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
            VALUES (1, NULL, NULL, ?, ?, NULL, 'active', 1)
            """, arguments: [AppSettings.defaultTotalCapital, now])
        let epochId = db.lastInsertedRowID
        try db.execute(sql: """
            INSERT INTO training_epoch_sequence (id, next_number, allows_missing_total_capital)
            VALUES (1, 2, 1)
            """)
        return Seed0011Result(legacyEpochId: epochId, currentActiveEpochId: epochId, pendingCompatible: false)
    }

    private static func seed0011EmptyRecords(_ db: Database, context: Legacy0011Context) throws -> Seed0011Result {
        let liveTotal: Double
        if let totalRaw = context.totalRaw, let parsed = Double(totalRaw), parsed.isFinite, parsed >= 0 {
            liveTotal = parsed
        } else {
            liveTotal = context.validInitial
            try db.execute(
                sql: "INSERT OR REPLACE INTO settings (key, value) VALUES ('total_capital', ?)",
                arguments: [String(context.validInitial)])
        }
        let epoch1Initial = liveTotal > 0 ? liveTotal : context.validInitial
        let now = Int64(Date().timeIntervalSince1970)
        try db.execute(sql: """
            INSERT INTO training_epochs
              (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
            VALUES (1, NULL, NULL, ?, ?, NULL, 'active', 1)
            """, arguments: [epoch1Initial, now])
        let epochId = db.lastInsertedRowID
        try db.execute(sql: """
            INSERT INTO training_epoch_sequence (id, next_number, allows_missing_total_capital)
            VALUES (1, 2, 0)
            """)
        let pendingCompatible = context.pendingAccumulated.map {
            LedgerNumericBounds.openingCapitalMatches($0, expected: liveTotal)
        } ?? false
        return Seed0011Result(legacyEpochId: epochId, currentActiveEpochId: epochId, pendingCompatible: pendingCompatible)
    }

    private static func seed0011WithRecords(_ db: Database, context: Legacy0011Context) throws -> Seed0011Result {
        let firstRec = context.recs[0]
        let epoch1Initial = (firstRec.totalCapital.isFinite && firstRec.totalCapital > 0)
            ? firstRec.totalCapital : context.validInitial
        let epoch1StartedAt = context.recs.map(\.createdAt).min() ?? firstRec.createdAt
        let chain = evaluate0011RecordChain(
            recs: context.recs,
            epoch1Initial: epoch1Initial,
            validInitial: context.validInitial
        )
        let liveTotal = try resolve0011LiveTotal(db, totalRaw: context.totalRaw, chain: chain, validInitial: context.validInitial)
        let chainIntact = chain.allStepsIntact
            && abs(liveTotal - chain.canonical) <= LedgerNumericBounds.openingCapitalTolerance
        let legacyEpochId: Int64
        let currentActiveEpochId: Int64
        if chainIntact {
            try db.execute(sql: """
                INSERT INTO training_epochs
                  (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                VALUES (1, NULL, NULL, ?, ?, NULL, 'active', 1)
                """, arguments: [epoch1Initial, epoch1StartedAt])
            legacyEpochId = db.lastInsertedRowID
            currentActiveEpochId = legacyEpochId
            try db.execute(sql: """
                INSERT INTO training_epoch_sequence (id, next_number, allows_missing_total_capital)
                VALUES (1, 2, 0)
                """)
        } else {
            let endedAt1 = max(epoch1StartedAt, context.recs.map(\.createdAt).max() ?? epoch1StartedAt)
            try db.execute(sql: """
                INSERT INTO training_epochs
                  (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                VALUES (1, NULL, NULL, ?, ?, ?, 'archived', 1)
                """, arguments: [epoch1Initial, epoch1StartedAt, endedAt1])
            legacyEpochId = db.lastInsertedRowID
            let newEpochInitial = liveTotal > 0 ? liveTotal : context.validInitial
            let startedAt2 = max(endedAt1, Int64(Date().timeIntervalSince1970))
            try db.execute(sql: """
                INSERT INTO training_epochs
                  (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                VALUES (2, NULL, NULL, ?, ?, NULL, 'active', 1)
                """, arguments: [newEpochInitial, startedAt2])
            currentActiveEpochId = db.lastInsertedRowID
            try db.execute(sql: """
                INSERT INTO training_epoch_sequence (id, next_number, allows_missing_total_capital)
                VALUES (1, 3, 0)
                """)
        }
        let pendingCompatible = context.pendingAccumulated.map {
            LedgerNumericBounds.openingCapitalMatches($0, expected: liveTotal)
        } ?? false
        return Seed0011Result(
            legacyEpochId: legacyEpochId,
            currentActiveEpochId: currentActiveEpochId,
            pendingCompatible: pendingCompatible
        )
    }

    private static func evaluate0011RecordChain(
        recs: [LegacyRecordSlice],
        epoch1Initial: Double,
        validInitial: Double
    ) -> (canonical: Double, allStepsIntact: Bool, lastRecordEnding: Double) {
        var canonical = epoch1Initial
        var allStepsIntact = true
        let lastRec = recs[recs.count - 1]
        let sum = lastRec.totalCapital + lastRec.profit
        let lastRecordEnding = (lastRec.totalCapital.isFinite && lastRec.totalCapital >= 0 && lastRec.profit.isFinite && sum.isFinite)
            ? max(0, sum) : validInitial
        for rec in recs {
            let recEnding = rec.totalCapital + rec.profit
            let nextCanonical = canonical + rec.profit
            guard rec.totalCapital.isFinite, rec.totalCapital >= 0,
                  rec.profit.isFinite, recEnding.isFinite, nextCanonical.isFinite,
                  abs(rec.totalCapital - canonical) <= LedgerNumericBounds.openingCapitalTolerance else {
                allStepsIntact = false
                break
            }
            canonical = max(0, nextCanonical)
        }
        return (canonical, allStepsIntact, lastRecordEnding)
    }

    private static func resolve0011LiveTotal(
        _ db: Database,
        totalRaw: String?,
        chain: (canonical: Double, allStepsIntact: Bool, lastRecordEnding: Double),
        validInitial: Double
    ) throws -> Double {
        if let totalRaw, let parsed = Double(totalRaw), parsed.isFinite, parsed >= 0 {
            return parsed
        }
        let resolved: Double = (totalRaw == nil)
            ? (chain.allStepsIntact ? chain.canonical : chain.lastRecordEnding)
            : (chain.allStepsIntact ? chain.canonical : validInitial)
        try db.execute(
            sql: "INSERT OR REPLACE INTO settings (key, value) VALUES ('total_capital', ?)",
            arguments: [String(resolved)])
        return resolved
    }

    private static func attach0011ForeignKeysAndTriggers(
        _ db: Database,
        context: Legacy0011Context,
        seed: Seed0011Result
    ) throws {
        if context.hasPending && !seed.pendingCompatible {
            try db.execute(sql: "DELETE FROM pending_training WHERE id = 1")
        }
        try db.execute(sql: "ALTER TABLE training_records ADD COLUMN epoch_id INTEGER REFERENCES training_epochs(id);")
        try db.execute(sql: "UPDATE training_records SET epoch_id = ? WHERE epoch_id IS NULL", arguments: [seed.legacyEpochId])
        try db.execute(sql: """
            ALTER TABLE pending_training ADD COLUMN epoch_id INTEGER REFERENCES training_epochs(id);
            ALTER TABLE pending_training ADD COLUMN epoch_revision INTEGER;
            """)
        if context.hasPending && seed.pendingCompatible {
            try db.execute(
                sql: "UPDATE pending_training SET epoch_id = ?, epoch_revision = 1 WHERE id = 1 AND epoch_id IS NULL",
                arguments: [seed.currentActiveEpochId])
        }
        let nullEpochCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM training_records WHERE epoch_id IS NULL") ?? 0
        guard nullEpochCount == 0 else {
            throw AppError.persistence(.dbCorrupted)
        }
        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS trg_training_records_epoch_id_not_null_insert
            BEFORE INSERT ON training_records
            FOR EACH ROW
            WHEN NEW.epoch_id IS NULL
            BEGIN
                SELECT RAISE(ABORT, 'training_records.epoch_id cannot be NULL');
            END;

            CREATE TRIGGER IF NOT EXISTS trg_training_records_epoch_id_not_null_update
            BEFORE UPDATE OF epoch_id ON training_records
            FOR EACH ROW
            WHEN NEW.epoch_id IS NULL
            BEGIN
                SELECT RAISE(ABORT, 'training_records.epoch_id cannot be NULL');
            END;

            CREATE INDEX IF NOT EXISTS idx_training_records_epoch_created
            ON training_records(epoch_id, created_at DESC, id DESC);

            CREATE INDEX IF NOT EXISTS idx_trade_operations_record_id
            ON trade_operations(record_id, id ASC);

            CREATE INDEX IF NOT EXISTS idx_drawings_record_id
            ON drawings(record_id, id ASC);

            PRAGMA user_version = 9;
            """)
    }
}
