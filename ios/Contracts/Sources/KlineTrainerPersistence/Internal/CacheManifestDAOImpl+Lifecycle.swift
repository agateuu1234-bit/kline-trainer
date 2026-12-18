import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// CacheManifestDAO 容量淘汰、单删 tombstone、坏档清槽、对象退役与启动 GC 事务。
extension CacheManifestDAOImpl {

    static func evictCapacityExcess(
        _ db: Database,
        maxCachedSets: Int,
        excludingTarget: CacheProtectedTarget?,
        activeReaderSha256s: Set<String>
    ) throws -> (evicted: [CacheBindingRecord], unreferencedRelPaths: [String]) {
        let result = try evictCapacityExcessBindings(
            db,
            maxCachedSets: maxCachedSets,
            excludingTarget: excludingTarget,
            activeReaderSha256s: activeReaderSha256s
        )
        guard !result.candidateShas.isEmpty else { return (result.evicted, []) }
        let protection = try loadProtectionContext(db)
        if protection.isUnknown { throw AppError.persistence(.dbCorrupted) }
        let unreferenced = try reclaimUnreferencedShas(
            db,
            shas: result.candidateShas,
            protection: protection,
            activeReaderSha256s: activeReaderSha256s
        )
        return (result.evicted, unreferenced)
    }

    static func evictCapacityExcessBindings(
        _ db: Database,
        maxCachedSets: Int,
        excludingTarget: CacheProtectedTarget?,
        activeReaderSha256s: Set<String>
    ) throws -> (evicted: [CacheBindingRecord], candidateShas: Set<String>) {
        let rows = try Row.fetchAll(db, sql: """
            SELECT b.*, o.storage_rel_path, o.last_accessed_at_ns
            FROM cache_bindings b
            INNER JOIN cache_objects o ON o.content_sha256 = b.bound_sha256
            WHERE b.is_installed = 1 AND b.binding_state = 'bound'
            ORDER BY o.last_accessed_at_ns ASC, o.content_sha256 ASC, b.logical_filename ASC, b.schema_version ASC
            """)
        let targetBudget = capacityTargetBudget(
            rows: rows,
            maxCachedSets: maxCachedSets,
            excludingTarget: excludingTarget
        )
        guard rows.count > max(0, targetBudget) else { return ([], []) }

        let protection = try loadProtectionContext(db)
        if protection.isUnknown { throw AppError.persistence(.dbCorrupted) }

        var remaining = rows.count
        var evicted: [CacheBindingRecord] = []
        var candidateShas = Set<String>()
        for row in rows where remaining > targetBudget {
            let binding = try bindingFromRow(row)
            if isExcludedOrProtected(
                binding,
                storageRelPath: row["storage_rel_path"],
                excludingTarget: excludingTarget,
                protection: protection,
                activeReaderSha256s: activeReaderSha256s
            ) {
                continue
            }
            try markBindingEvicted(db, binding: binding)
            evicted.append(evictedSnapshot(of: binding))
            if let sha = binding.boundSha256 { candidateShas.insert(sha) }
            remaining -= 1
        }
        guard remaining <= targetBudget else {
            throw AppError.internalError(
                module: "P4-CacheManifestDAO",
                detail: "cache capacity \(maxCachedSets) exceeded and all remaining installed bindings are protected"
            )
        }
        return (evicted, candidateShas)
    }

    static func deleteBinding(
        _ db: Database,
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        activeReaderSha256s: Set<String>,
        protectionFallback: CacheTargetProtectionState
    ) throws -> CacheDeleteBindingResult {
        // DefaultAppDB 权威读取同事务内的 pending_training / pending_replay；仅在读取损坏时 fail-closed。
        _ = protectionFallback
        let protection = try loadProtectionContext(db)
        if protection.isUnknown {
            return CacheDeleteBindingResult(status: .blockedByProtectionUnknown)
        }
        guard let binding = try fetchBinding(db, logicalFilename: logicalFilename, schemaVersion: schemaVersion),
              binding.isInstalled,
              binding.bindingState == .bound,
              let sha = binding.boundSha256 else {
            return CacheDeleteBindingResult(status: .notFound)
        }
        if let expectedSha256, sha != expectedSha256 {
            return CacheDeleteBindingResult(status: .shaMismatch)
        }
        let obj = try fetchObject(db, sha256: sha)
        if protection.isBindingProtected(
            binding,
            storageRelPath: obj?.storageRelPath,
            activeReaderSha256s: activeReaderSha256s
        ) {
            return CacheDeleteBindingResult(status: .blockedByPending)
        }
        try markBindingEvicted(db, binding: binding)
        let unrefPath = try deleteObjectIfUnreferenced(
            db,
            sha256: sha,
            protection: protection,
            activeReaderSha256s: activeReaderSha256s
        )
        return CacheDeleteBindingResult(
            status: .deleted,
            deletedBinding: evictedSnapshot(of: binding),
            unreferencedRelPath: unrefPath,
            objectByteSize: unrefPath != nil ? (obj?.byteSize ?? 0) : 0
        )
    }

    static func evictCorruptBoundSlot(
        _ db: Database,
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        guard let binding = try fetchBinding(db, logicalFilename: logicalFilename, schemaVersion: schemaVersion),
              binding.bindingState == .bound,
              let boundSha = binding.boundSha256 else {
            return []
        }
        if let expectedSha256, boundSha != expectedSha256 {
            return []
        }
        guard !activeReaderSha256s.contains(boundSha) else {
            return []
        }
        let preEvictProtection = try loadProtectionContext(db)
        guard !preEvictProtection.isUnknown else {
            return []
        }

        if schemaVersion != 3 {
            // #303 v2 (.m3): 确认损坏时清除匹配的 pending 槽位及 sidecar；.m1 (schemaVersion == 3) 绝不自动清槽。
            try db.execute(
                sql: "DELETE FROM pending_training WHERE id = 1 AND training_set_filename = ? AND training_set_schema_version = ?",
                arguments: [logicalFilename, schemaVersion]
            )
            if db.changesCount > 0 {
                try PendingPeriodStateSidecar.clearTrainingState(db)
            }
            try db.execute(
                sql: "DELETE FROM pending_replay WHERE id = 1 AND training_set_filename = ? AND training_set_schema_version = ?",
                arguments: [logicalFilename, schemaVersion]
            )
            if db.changesCount > 0 {
                try PendingPeriodStateSidecar.clearReplayState(db)
            }
        }

        try markBindingEvicted(db, binding: binding)
        let postEvictProtection = try loadProtectionContext(db)
        if let unref = try deleteObjectIfUnreferenced(
            db,
            sha256: boundSha,
            protection: postEvictProtection,
            activeReaderSha256s: activeReaderSha256s
        ) {
            return [unref]
        }
        return []
    }

    static func retireCorruptOrMissingObject(
        _ db: Database,
        sha256: String,
        activeReaderSha256s: Set<String>
    ) throws -> Bool {
        guard isValidSha256(sha256) else { return false }
        let protection = try loadProtectionContext(db)
        if protection.isUnknown || activeReaderSha256s.contains(sha256) || protection.inFlightJournalShas.contains(sha256) {
            return false
        }
        let rows = try Row.fetchAll(
            db,
            sql: "SELECT * FROM cache_bindings WHERE bound_sha256 = ?",
            arguments: [sha256]
        )
        for row in rows {
            let b = try bindingFromRow(row)
            let target = CacheProtectedTarget(filename: b.logicalFilename, schemaVersion: b.schemaVersion)
            if protection.pendingTargets.contains(target) || protection.inFlightJournalTargets.contains(target) {
                return false
            }
        }
        try db.execute(
            sql: "UPDATE cache_bindings SET is_installed = 0, has_local_owner = 0 WHERE bound_sha256 = ?",
            arguments: [sha256]
        )
        try db.execute(
            sql: "DELETE FROM cache_objects WHERE content_sha256 = ?",
            arguments: [sha256]
        )
        return true
    }

    static func convergeInstalledCapacity(
        _ db: Database,
        maxCachedSets: Int,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        do {
            let res = try evictCapacityExcess(
                db,
                maxCachedSets: maxCachedSets,
                excludingTarget: nil,
                activeReaderSha256s: activeReaderSha256s
            )
            return res.unreferencedRelPaths
        } catch {
            // 退护收敛时若仍有保护项导致 > maxCachedSets，保持安全不强删。
            return []
        }
    }

    static func reclaimUnreferencedObjects(
        _ db: Database,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        let protection = try loadProtectionContext(db)
        guard !protection.isUnknown else { return [] }

        let objects = try Row.fetchAll(db, sql: "SELECT * FROM cache_objects ORDER BY content_sha256 ASC")
        var unreferencedPaths: [String] = []
        for row in objects {
            let obj = objectFromRow(row)
            if let unref = try deleteObjectIfUnreferenced(
                db,
                sha256: obj.contentSha256,
                protection: protection,
                activeReaderSha256s: activeReaderSha256s
            ) {
                unreferencedPaths.append(unref)
            }
        }
        return unreferencedPaths
    }

    static func runStartupGC(
        _ db: Database,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        let protection = try loadProtectionContext(db)
        guard !protection.isUnknown else { return [] }

        let unreferencedPaths = try reclaimUnreferencedObjects(db, activeReaderSha256s: activeReaderSha256s)

        let unboundRows = try Row.fetchAll(db, sql: """
            SELECT * FROM cache_bindings
            WHERE binding_state != 'bound' AND is_installed = 0
            """)
        for row in unboundRows {
            let b = try bindingFromRow(row)
            if try !hasExternalReferences(db, logicalFilename: b.logicalFilename, schemaVersion: b.schemaVersion) {
                try db.execute(
                    sql: "DELETE FROM cache_bindings WHERE logical_filename = ? AND schema_version = ?",
                    arguments: [b.logicalFilename, b.schemaVersion]
                )
            }
        }
        return unreferencedPaths
    }

    // MARK: - Private Eviction Helpers

    private static func capacityTargetBudget(
        rows: [Row],
        maxCachedSets: Int,
        excludingTarget: CacheProtectedTarget?
    ) -> Int {
        guard let excludingTarget else { return maxCachedSets }
        let targetIncluded = rows.contains {
            ($0["logical_filename"] as String) == excludingTarget.filename
                && ($0["schema_version"] as Int) == excludingTarget.schemaVersion
        }
        return targetIncluded ? maxCachedSets : maxCachedSets - 1
    }

    private static func isExcludedOrProtected(
        _ binding: CacheBindingRecord,
        storageRelPath: String,
        excludingTarget: CacheProtectedTarget?,
        protection: ProtectionContext,
        activeReaderSha256s: Set<String>
    ) -> Bool {
        if let excludingTarget,
           binding.logicalFilename == excludingTarget.filename,
           binding.schemaVersion == excludingTarget.schemaVersion {
            return true
        }
        return protection.isBindingProtected(
            binding,
            storageRelPath: storageRelPath,
            activeReaderSha256s: activeReaderSha256s
        )
    }

    private static func markBindingEvicted(_ db: Database, binding: CacheBindingRecord) throws {
        try db.execute(
            sql: """
                UPDATE cache_bindings
                SET is_installed = 0, has_local_owner = 0
                WHERE logical_filename = ? AND schema_version = ?
                """,
            arguments: [binding.logicalFilename, binding.schemaVersion]
        )
    }

    private static func evictedSnapshot(of binding: CacheBindingRecord) -> CacheBindingRecord {
        CacheBindingRecord(
            logicalFilename: binding.logicalFilename,
            schemaVersion: binding.schemaVersion,
            boundSha256: binding.boundSha256,
            trainingSetId: binding.trainingSetId,
            bindingState: binding.bindingState,
            isInstalled: false,
            hasLocalOwner: false
        )
    }

    static func reclaimUnreferencedShas(
        _ db: Database,
        shas: Set<String>,
        protection: ProtectionContext,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        var unreferencedPaths: [String] = []
        for sha in shas.sorted() {
            if let rel = try deleteObjectIfUnreferenced(
                db,
                sha256: sha,
                protection: protection,
                activeReaderSha256s: activeReaderSha256s
            ) {
                unreferencedPaths.append(rel)
            }
        }
        return unreferencedPaths
    }
}
