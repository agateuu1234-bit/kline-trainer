import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

struct CacheAdoptionDBSnapshot {
    let journalRows: [AcceptanceJournalRow]
    let bindingsByKey: [CacheProtectedTarget: CacheBindingRecord]
    let objectsBySha: [String: CacheObjectRecord]
    let protection: CacheManifestDAOImpl.ProtectionContext
}

struct CacheAdoptionObjectInsert {
    let contentSha256: String
    let storageRelPath: String
    let schemaVersion: Int
    let byteSize: Int64
    let stockCode: String
    let stockName: String
    let startDatetime: Int64
    let endDatetime: Int64
    let lastAccessedAtNs: Int64
    let createdAt: Int64
}

struct CacheAdoptionBindingUpsert {
    let logicalFilename: String
    let schemaVersion: Int
    let boundSha256: String?
    let trainingSetId: Int?
    let bindingState: CacheBindingState
    let isInstalled: Bool
    let hasLocalOwner: Bool
}

struct CacheAdoptionJournalBackfill {
    let rowId: Int64
    let contentSha256: String
    let logicalFilename: String
    let schemaVersion: Int
}

struct CacheAdoptionWriteBatch {
    let conflictedTargets: [(logicalFilename: String, schemaVersion: Int, trainingSetId: Int?)]
    let objectsToEnsure: [CacheAdoptionObjectInsert]
    let bindingsToUpsert: [CacheAdoptionBindingUpsert]
    let journalBackfills: [CacheAdoptionJournalBackfill]
}

struct CacheGCUnlinkCandidate {
    let relPath: String
    let logicalFilename: String
    let schemaVersion: Int
    let expectedSha256: String?
    let allowProtectedObjectShare: Bool
}

protocol CacheManifestAdoptionStore: Sendable {
    func fetchAdoptionSnapshot() throws -> CacheAdoptionDBSnapshot
    func applyAdoptionWriteBatch(_ batch: CacheAdoptionWriteBatch) throws
    func filterSafeUnlinkPaths(
        candidates: [CacheGCUnlinkCandidate],
        activeReaderSha256s: Set<String>
    ) throws -> [String]
    func listInstalledBindingsWithProtection(
        activeReaderSha256s: Set<String>
    ) throws -> (entries: [(binding: CacheBindingRecord, object: CacheObjectRecord)], protection: CacheTargetProtectionState)
    func reclaimUnreferencedObjects(activeReaderSha256s: Set<String>) throws -> [String]
}

extension CacheManifestDAOImpl {

    static func fetchAdoptionSnapshot(_ db: Database) throws -> CacheAdoptionDBSnapshot {
        let jRows = try Row.fetchAll(db, sql: "SELECT * FROM download_acceptance_journal ORDER BY id ASC")
        var journalRows: [AcceptanceJournalRow] = []
        journalRows.reserveCapacity(jRows.count)
        for row in jRows {
            let stateRaw: String = row["state"]
            guard let state = P2JournalState(rawValue: stateRaw) else { continue }
            journalRows.append(AcceptanceJournalRow(
                id: row["id"],
                trainingSetId: row["training_set_id"],
                leaseId: row["lease_id"],
                state: state,
                stateEnteredAt: row["state_entered_at"],
                lastError: row["last_error"],
                sqliteLocalPath: row["sqlite_local_path"],
                contentHash: row["content_hash"],
                contentSha256: row["content_sha256"],
                logicalFilename: row["logical_filename"],
                schemaVersion: row["schema_version"]
            ))
        }

        let bRows = try Row.fetchAll(db, sql: "SELECT * FROM cache_bindings")
        var bindingsByKey: [CacheProtectedTarget: CacheBindingRecord] = [:]
        for row in bRows {
            let b = try bindingFromRow(row)
            bindingsByKey[CacheProtectedTarget(filename: b.logicalFilename, schemaVersion: b.schemaVersion)] = b
        }

        let oRows = try Row.fetchAll(db, sql: "SELECT * FROM cache_objects")
        var objectsBySha: [String: CacheObjectRecord] = [:]
        for row in oRows {
            let o = objectFromRow(row)
            objectsBySha[o.contentSha256] = o
        }

        let protection = try loadProtectionContext(db)
        return CacheAdoptionDBSnapshot(
            journalRows: journalRows,
            bindingsByKey: bindingsByKey,
            objectsBySha: objectsBySha,
            protection: protection
        )
    }

    static func applyAdoptionWriteBatch(_ db: Database, batch: CacheAdoptionWriteBatch) throws {
        for conflict in batch.conflictedTargets {
            try db.execute(
                sql: """
                    INSERT INTO cache_bindings
                      (logical_filename, schema_version, bound_sha256, training_set_id,
                       binding_state, is_installed, has_local_owner)
                    VALUES (?, ?, NULL, ?, 'conflicted', 0, 0)
                    ON CONFLICT(logical_filename, schema_version) DO UPDATE SET
                        bound_sha256 = NULL,
                        training_set_id = COALESCE(excluded.training_set_id, cache_bindings.training_set_id),
                        binding_state = 'conflicted',
                        is_installed = 0,
                        has_local_owner = 0
                    WHERE cache_bindings.binding_state != 'bound'
                    """,
                arguments: [conflict.logicalFilename, conflict.schemaVersion, conflict.trainingSetId]
            )
        }

        for obj in batch.objectsToEnsure {
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO cache_objects
                      (content_sha256, storage_rel_path, schema_version, byte_size,
                       stock_code, stock_name, start_datetime, end_datetime,
                       last_accessed_at_ns, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    obj.contentSha256, obj.storageRelPath, obj.schemaVersion, obj.byteSize,
                    obj.stockCode, obj.stockName, obj.startDatetime, obj.endDatetime,
                    obj.lastAccessedAtNs, obj.createdAt
                ]
            )
        }

        for b in batch.bindingsToUpsert {
            switch b.bindingState {
            case .bound:
                guard let sha = b.boundSha256, isValidSha256(sha) else { continue }
                try db.execute(
                    sql: """
                        INSERT INTO cache_bindings
                          (logical_filename, schema_version, bound_sha256, training_set_id,
                           binding_state, is_installed, has_local_owner)
                        VALUES (?, ?, ?, ?, 'bound', ?, ?)
                        ON CONFLICT(logical_filename, schema_version) DO UPDATE SET
                            bound_sha256 = excluded.bound_sha256,
                            training_set_id = COALESCE(excluded.training_set_id, cache_bindings.training_set_id),
                            binding_state = 'bound',
                            is_installed = CASE
                                WHEN cache_bindings.binding_state = 'bound' AND cache_bindings.is_installed = 0
                                    THEN 0
                                ELSE MAX(cache_bindings.is_installed, excluded.is_installed)
                            END,
                            has_local_owner = CASE
                                WHEN cache_bindings.binding_state = 'bound' AND cache_bindings.is_installed = 0
                                    THEN cache_bindings.has_local_owner
                                ELSE MAX(cache_bindings.has_local_owner, excluded.has_local_owner)
                            END
                        WHERE cache_bindings.binding_state = 'legacy_unbound'
                           OR (cache_bindings.binding_state = 'bound' AND cache_bindings.bound_sha256 = excluded.bound_sha256)
                        """,
                    arguments: [
                        b.logicalFilename, b.schemaVersion, sha, b.trainingSetId,
                        b.isInstalled ? 1 : 0, b.hasLocalOwner ? 1 : 0
                    ]
                )
            case .legacyUnbound:
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO cache_bindings
                          (logical_filename, schema_version, bound_sha256, training_set_id,
                           binding_state, is_installed, has_local_owner)
                        VALUES (?, ?, NULL, ?, 'legacy_unbound', 0, 0)
                        """,
                    arguments: [b.logicalFilename, b.schemaVersion, b.trainingSetId]
                )
            case .conflicted:
                try db.execute(
                    sql: """
                        INSERT INTO cache_bindings
                          (logical_filename, schema_version, bound_sha256, training_set_id,
                           binding_state, is_installed, has_local_owner)
                        VALUES (?, ?, NULL, ?, 'conflicted', 0, 0)
                        ON CONFLICT(logical_filename, schema_version) DO UPDATE SET
                            bound_sha256 = NULL,
                            training_set_id = COALESCE(excluded.training_set_id, cache_bindings.training_set_id),
                            binding_state = 'conflicted',
                            is_installed = 0,
                            has_local_owner = 0
                        WHERE cache_bindings.binding_state != 'bound'
                        """,
                    arguments: [b.logicalFilename, b.schemaVersion, b.trainingSetId]
                )
            }
        }

        for j in batch.journalBackfills {
            try db.execute(
                sql: """
                    UPDATE download_acceptance_journal
                    SET content_sha256 = COALESCE(content_sha256, ?),
                        logical_filename = COALESCE(logical_filename, ?),
                        schema_version = COALESCE(schema_version, ?)
                    WHERE id = ?
                    """,
                arguments: [j.contentSha256, j.logicalFilename, j.schemaVersion, j.rowId]
            )
        }
    }

    static func filterSafeUnlinkPaths(
        _ db: Database,
        candidates: [CacheGCUnlinkCandidate],
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        guard !candidates.isEmpty else { return [] }
        let protection = try loadProtectionContext(db)
        guard !protection.isUnknown else { return [] }

        let objectPaths = Set(try String.fetchAll(db, sql: "SELECT storage_rel_path FROM cache_objects"))
        var safePaths: [String] = []
        for c in candidates {
            if objectPaths.contains(c.relPath) { continue }
            if protection.inFlightJournalPaths.contains(c.relPath) { continue }
            if let sha = c.expectedSha256, activeReaderSha256s.contains(sha) { continue }
            if !c.allowProtectedObjectShare {
                let target = CacheProtectedTarget(filename: c.logicalFilename, schemaVersion: c.schemaVersion)
                if protection.pendingTargets.contains(target) || protection.inFlightJournalTargets.contains(target) {
                    continue
                }
                if let sha = c.expectedSha256, protection.inFlightJournalShas.contains(sha) {
                    continue
                }
            }
            safePaths.append(c.relPath)
        }
        return safePaths
    }

    static func listInstalledBindingsWithProtection(
        _ db: Database,
        activeReaderSha256s: Set<String>
    ) throws -> (entries: [(binding: CacheBindingRecord, object: CacheObjectRecord)], protection: CacheTargetProtectionState) {
        let entries = try listInstalledBindings(db)
        let protectionCtx = try loadProtectionContext(db)
        if protectionCtx.isUnknown {
            return (entries, .unknown)
        }
        var protectedTargets = protectionCtx.pendingTargets.union(protectionCtx.inFlightJournalTargets)
        for (binding, object) in entries {
            if activeReaderSha256s.contains(object.contentSha256)
                || protectionCtx.inFlightJournalShas.contains(object.contentSha256)
                || protectionCtx.inFlightJournalPaths.contains(object.storageRelPath) {
                protectedTargets.insert(CacheProtectedTarget(
                    filename: binding.logicalFilename,
                    schemaVersion: binding.schemaVersion
                ))
            }
        }
        return (entries, .known(protectedTargets))
    }
}
