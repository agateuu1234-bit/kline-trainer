import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// CacheManifestDAO 纯 GRDB 事务实现（核心查询、行映射与保护上下文）。
/// 约束：所有方法仅运行在 DefaultAppDB.dbQueue 闭包内，绝不回调 CacheManager。
enum CacheManifestDAOImpl {

    struct ProtectionContext {
        let isUnknown: Bool
        let pendingTargets: Set<CacheProtectedTarget>
        let inFlightJournalTargets: Set<CacheProtectedTarget>
        let inFlightJournalShas: Set<String>
        let inFlightJournalPaths: Set<String>

        func isBindingProtected(
            _ binding: CacheBindingRecord,
            storageRelPath: String?,
            activeReaderSha256s: Set<String>
        ) -> Bool {
            if isUnknown { return true }
            let target = CacheProtectedTarget(
                filename: binding.logicalFilename,
                schemaVersion: binding.schemaVersion
            )
            if pendingTargets.contains(target) || inFlightJournalTargets.contains(target) {
                return true
            }
            if let sha = binding.boundSha256,
               activeReaderSha256s.contains(sha) || inFlightJournalShas.contains(sha) {
                return true
            }
            if let storageRelPath, inFlightJournalPaths.contains(storageRelPath) {
                return true
            }
            return false
        }

        func isObjectProtected(
            _ db: Database,
            sha256: String,
            storageRelPath: String?,
            activeReaderSha256s: Set<String>
        ) throws -> Bool {
            if isUnknown || activeReaderSha256s.contains(sha256) || inFlightJournalShas.contains(sha256) {
                return true
            }
            if let storageRelPath, inFlightJournalPaths.contains(storageRelPath) {
                return true
            }
            let boundRows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM cache_bindings WHERE bound_sha256 = ?",
                arguments: [sha256]
            )
            for row in boundRows {
                let b = try bindingFromRow(row)
                if b.isInstalled { return true }
                let target = CacheProtectedTarget(filename: b.logicalFilename, schemaVersion: b.schemaVersion)
                if pendingTargets.contains(target) || inFlightJournalTargets.contains(target) {
                    return true
                }
            }
            return false
        }
    }

    // MARK: - Shared Internal Helpers

    static func isValidSha256(_ sha: String) -> Bool {
        guard sha.count == 64 else { return false }
        return sha.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }
    }

    static func nowNanoseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000_000_000)
    }

    static func nowSeconds() -> Int64 {
        Int64(Date().timeIntervalSince1970)
    }

    static func objectFromRow(_ row: Row) -> CacheObjectRecord {
        CacheObjectRecord(
            contentSha256: row["content_sha256"],
            storageRelPath: row["storage_rel_path"],
            schemaVersion: row["schema_version"],
            byteSize: row["byte_size"],
            stockCode: row["stock_code"],
            stockName: row["stock_name"],
            startDatetime: row["start_datetime"],
            endDatetime: row["end_datetime"],
            lastAccessedAtNs: row["last_accessed_at_ns"],
            createdAt: row["created_at"]
        )
    }

    static func bindingFromRow(_ row: Row) throws -> CacheBindingRecord {
        let stateRaw: String = row["binding_state"]
        guard let state = CacheBindingState(rawValue: stateRaw) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return CacheBindingRecord(
            logicalFilename: row["logical_filename"],
            schemaVersion: row["schema_version"],
            boundSha256: row["bound_sha256"],
            trainingSetId: row["training_set_id"],
            bindingState: state,
            isInstalled: (row["is_installed"] as Int) == 1,
            hasLocalOwner: (row["has_local_owner"] as Int) == 1
        )
    }

    static func loadProtectionContext(_ db: Database) throws -> ProtectionContext {
        var pendingTargets = Set<CacheProtectedTarget>()
        do {
            if let pending = try PendingTrainingRepositoryImpl.loadPending(db),
               !pending.trainingSetFilename.isEmpty {
                pendingTargets.insert(CacheProtectedTarget(
                    filename: pending.trainingSetFilename,
                    schemaVersion: pending.trainingSetSchemaVersion
                ))
            }
            if let replay = try PendingReplayRepositoryImpl.loadReplaySlotInfo(db),
               !replay.trainingSetFilename.isEmpty {
                pendingTargets.insert(CacheProtectedTarget(
                    filename: replay.trainingSetFilename,
                    schemaVersion: replay.trainingSetSchemaVersion
                ))
            }
        } catch {
            return ProtectionContext(
                isUnknown: true,
                pendingTargets: [],
                inFlightJournalTargets: [],
                inFlightJournalShas: [],
                inFlightJournalPaths: []
            )
        }

        let journalRows = try Row.fetchAll(db, sql: """
            SELECT logical_filename, schema_version, content_sha256, sqlite_local_path
            FROM download_acceptance_journal
            WHERE state IN ('stored', 'confirmPending')
            """)
        var inFlightTargets = Set<CacheProtectedTarget>()
        var inFlightShas = Set<String>()
        var inFlightPaths = Set<String>()
        for row in journalRows {
            if let fname: String = row["logical_filename"], !fname.isEmpty,
               let ver: Int = row["schema_version"] {
                inFlightTargets.insert(CacheProtectedTarget(filename: fname, schemaVersion: ver))
            }
            if let sha: String = row["content_sha256"], !sha.isEmpty {
                inFlightShas.insert(sha)
            }
            if let path: String = row["sqlite_local_path"], !path.isEmpty {
                inFlightPaths.insert(path)
            }
        }
        return ProtectionContext(
            isUnknown: false,
            pendingTargets: pendingTargets,
            inFlightJournalTargets: inFlightTargets,
            inFlightJournalShas: inFlightShas,
            inFlightJournalPaths: inFlightPaths
        )
    }

    static func hasExternalReferences(
        _ db: Database,
        logicalFilename: String,
        schemaVersion: Int
    ) throws -> Bool {
        let queries = [
            """
            SELECT EXISTS(
                SELECT 1 FROM training_records
                WHERE training_set_filename = ? AND training_set_schema_version = ?
            )
            """,
            """
            SELECT EXISTS(
                SELECT 1 FROM pending_training
                WHERE id = 1 AND training_set_filename = ? AND training_set_schema_version = ?
            )
            """,
            """
            SELECT EXISTS(
                SELECT 1 FROM pending_replay
                WHERE id = 1 AND training_set_filename = ? AND training_set_schema_version = ?
            )
            """
        ]
        for sql in queries where (try Int.fetchOne(db, sql: sql, arguments: [logicalFilename, schemaVersion]) ?? 0) == 1 {
            return true
        }
        return false
    }

    static func hasLiveJournalOwner(
        _ db: Database,
        logicalFilename: String,
        schemaVersion: Int,
        sha256: String
    ) throws -> Bool {
        let exists = try Int.fetchOne(
            db,
            sql: """
                SELECT EXISTS(
                    SELECT 1 FROM download_acceptance_journal
                    WHERE state IN ('stored', 'confirmPending', 'confirmed')
                      AND logical_filename = ?
                      AND schema_version = ?
                      AND content_sha256 = ?
                )
                """,
            arguments: [logicalFilename, schemaVersion, sha256]
        ) ?? 0
        return exists == 1
    }

    static func deleteObjectIfUnreferenced(
        _ db: Database,
        sha256: String,
        protection: ProtectionContext,
        activeReaderSha256s: Set<String>
    ) throws -> String? {
        guard let obj = try fetchObject(db, sha256: sha256) else { return nil }
        let isProtected = try protection.isObjectProtected(
            db,
            sha256: sha256,
            storageRelPath: obj.storageRelPath,
            activeReaderSha256s: activeReaderSha256s
        )
        guard !isProtected else { return nil }
        try db.execute(
            sql: "DELETE FROM cache_objects WHERE content_sha256 = ?",
            arguments: [sha256]
        )
        return obj.storageRelPath
    }

    // MARK: - Queries

    static func fetchObject(_ db: Database, sha256: String) throws -> CacheObjectRecord? {
        guard isValidSha256(sha256) else { return nil }
        return try Row.fetchOne(
            db,
            sql: "SELECT * FROM cache_objects WHERE content_sha256 = ?",
            arguments: [sha256]
        ).map(objectFromRow)
    }

    static func fetchBinding(
        _ db: Database,
        logicalFilename: String,
        schemaVersion: Int
    ) throws -> CacheBindingRecord? {
        try Row.fetchOne(
            db,
            sql: "SELECT * FROM cache_bindings WHERE logical_filename = ? AND schema_version = ?",
            arguments: [logicalFilename, schemaVersion]
        ).map(bindingFromRow)
    }

    static func listInstalledBindings(
        _ db: Database
    ) throws -> [(binding: CacheBindingRecord, object: CacheObjectRecord)] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT b.*, o.*
            FROM cache_bindings b
            INNER JOIN cache_objects o ON o.content_sha256 = b.bound_sha256
            WHERE b.is_installed = 1 AND b.binding_state = 'bound'
            ORDER BY o.last_accessed_at_ns DESC, o.content_sha256 ASC, b.logical_filename ASC, b.schema_version ASC
            """)
        return try rows.map { (try bindingFromRow($0), objectFromRow($0)) }
    }

    static func listFreshEligibleBindings(
        _ db: Database
    ) throws -> [(binding: CacheBindingRecord, object: CacheObjectRecord)] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT b.*, o.*
            FROM cache_bindings b
            INNER JOIN cache_objects o ON o.content_sha256 = b.bound_sha256
            WHERE b.is_installed = 1
              AND b.binding_state = 'bound'
              AND (
                b.has_local_owner = 1
                OR EXISTS (
                  SELECT 1 FROM download_acceptance_journal j
                  WHERE j.state IN ('stored', 'confirmPending', 'confirmed')
                    AND j.content_sha256 = b.bound_sha256
                    AND j.logical_filename = b.logical_filename
                    AND j.schema_version = b.schema_version
                )
              )
            ORDER BY o.last_accessed_at_ns DESC, o.content_sha256 ASC, b.logical_filename ASC, b.schema_version ASC
            """)
        return try rows.map { (try bindingFromRow($0), objectFromRow($0)) }
    }

    static func fetchBindingReferences(
        _ db: Database,
        logicalFilename: String,
        schemaVersion: Int
    ) throws -> CacheBindingReferences {
        let recordRows = try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM training_records
                WHERE training_set_filename = ? AND training_set_schema_version = ?
                ORDER BY id ASC
                """,
            arguments: [logicalFilename, schemaVersion]
        )
        let records = try recordRows.map { try RecordRepositoryImpl.recordFromRow($0) }
        let pendingTraining = try PendingTrainingRepositoryImpl.loadPending(db).flatMap {
            $0.trainingSetFilename == logicalFilename && $0.trainingSetSchemaVersion == schemaVersion ? $0 : nil
        }
        let pendingReplay = try PendingReplayRepositoryImpl.loadReplay(db).flatMap {
            $0.trainingSetFilename == logicalFilename && $0.trainingSetSchemaVersion == schemaVersion ? $0 : nil
        }
        return CacheBindingReferences(
            records: records,
            pendingTraining: pendingTraining,
            pendingReplay: pendingReplay
        )
    }

    static func verifyPendingSlotOwner(
        _ db: Database,
        owner: CachePendingSlotOwner,
        logicalFilename: String,
        schemaVersion: Int
    ) throws -> Bool {
        switch owner {
        case .normal(let sessionKey):
            guard !sessionKey.isEmpty,
                  let pending = try PendingTrainingRepositoryImpl.loadPending(db) else {
                return false
            }
            return pending.sessionKey == sessionKey
                && pending.trainingSetFilename == logicalFilename
                && pending.trainingSetSchemaVersion == schemaVersion
        case .replay(let recordId, let startedAt):
            guard let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT record_id, started_at, training_set_filename, training_set_schema_version
                    FROM pending_replay
                    WHERE id = 1
                    """
            ) else {
                return false
            }
            let rowRecordId: Int64 = row["record_id"]
            let rowStartedAt: Int64 = row["started_at"]
            let rowFilename: String = row["training_set_filename"]
            let rowSchemaVersion: Int = row["training_set_schema_version"] ?? 2
            return rowRecordId == recordId
                && rowStartedAt == startedAt
                && rowFilename == logicalFilename
                && rowSchemaVersion == schemaVersion
        }
    }
}
