import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// CacheManifestDAO 发布提交与租约撤回事务（在单次 DefaultAppDB.dbQueue 写事务内运行）。
extension CacheManifestDAOImpl {

    private struct RepairCommitContext {
        let staleCorruptRelPath: String?
    }

    static func isProtectedBoundRepairEligible(
        _ db: Database,
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String,
        activeReaderSha256s: Set<String>
    ) throws -> Bool {
        let protection = try loadProtectionContext(db)
        guard !protection.isUnknown,
              schemaVersion == 3,
              isValidSha256(expectedSha256),
              !activeReaderSha256s.contains(expectedSha256) else {
            return false
        }
        let target = CacheProtectedTarget(filename: logicalFilename, schemaVersion: schemaVersion)
        guard !protection.inFlightJournalShas.contains(expectedSha256),
              !protection.inFlightJournalTargets.contains(target),
              let binding = try fetchBinding(db, logicalFilename: logicalFilename, schemaVersion: schemaVersion),
              binding.bindingState == .bound,
              binding.boundSha256 == expectedSha256 else {
            return false
        }
        let boundRows = try Row.fetchAll(
            db,
            sql: "SELECT * FROM cache_bindings WHERE bound_sha256 = ?",
            arguments: [expectedSha256]
        )
        var hasMatchingM1Pending = false
        for row in boundRows {
            let b = try bindingFromRow(row)
            let bTarget = CacheProtectedTarget(filename: b.logicalFilename, schemaVersion: b.schemaVersion)
            if protection.inFlightJournalTargets.contains(bTarget) {
                return false
            }
            if protection.pendingTargets.contains(bTarget) {
                guard b.schemaVersion == 3 else { return false }
                hasMatchingM1Pending = true
            }
        }
        return hasMatchingM1Pending
    }

    static func commitPublication(
        _ db: Database,
        candidate: CachePublishCandidate,
        allowLegacyPromotion: Bool,
        activeReaderSha256s: Set<String>
    ) throws -> CachePublishCommitResult {
        try commitPublicationCore(
            db,
            candidate: candidate,
            allowLegacyPromotion: allowLegacyPromotion,
            activeReaderSha256s: activeReaderSha256s,
            repairContext: nil
        )
    }

    static func repairProtectedCorruptPublication(
        _ db: Database,
        candidate: CachePublishCandidate,
        activeReaderSha256s: Set<String>,
        staleCorruptRelPath: String?
    ) throws -> CachePublishCommitResult {
        try commitPublicationCore(
            db,
            candidate: candidate,
            allowLegacyPromotion: false,
            activeReaderSha256s: activeReaderSha256s,
            repairContext: RepairCommitContext(staleCorruptRelPath: staleCorruptRelPath)
        )
    }

    private static func commitPublicationCore(
        _ db: Database,
        candidate: CachePublishCandidate,
        allowLegacyPromotion: Bool,
        activeReaderSha256s: Set<String>,
        repairContext: RepairCommitContext?
    ) throws -> CachePublishCommitResult {
        try validatePublishCandidate(candidate)
        if repairContext != nil {
            guard try isProtectedBoundRepairEligible(
                db,
                logicalFilename: candidate.logicalFilename,
                schemaVersion: candidate.schemaVersion,
                expectedSha256: candidate.contentSha256,
                activeReaderSha256s: activeReaderSha256s
            ) else {
                throw AppError.internalError(
                    module: "P4-CacheManifestDAO",
                    detail: "protected same-SHA repair eligibility check failed"
                )
            }
        }
        let existingBinding = try validateExistingBindingForPublish(
            db,
            candidate: candidate,
            allowLegacyPromotion: allowLegacyPromotion
        )
        let target = CacheProtectedTarget(
            filename: candidate.logicalFilename,
            schemaVersion: candidate.schemaVersion
        )
        let eviction = try evictCapacityExcessBindings(
            db,
            maxCachedSets: candidate.maxCachedSets,
            excludingTarget: target,
            activeReaderSha256s: activeReaderSha256s
        )
        let resolvedObject = try upsertPublishedObject(
            db,
            candidate: candidate,
            updateStorageForRepair: repairContext != nil
        )
        let ownership = try bindDownloadJournalIfNeeded(
            db,
            candidate: candidate,
            existingBinding: existingBinding,
            fallbackRelPath: resolvedObject.storageRelPath
        )
        let finalBinding = try upsertPublishedBinding(
            db,
            candidate: candidate,
            existingBinding: existingBinding,
            trainingSetId: ownership.trainingSetId,
            hasLocalOwner: ownership.hasLocalOwner
        )
        var unreferencedRelPaths: [String]
        if eviction.candidateShas.isEmpty {
            unreferencedRelPaths = []
        } else {
            let finalProtection = try loadProtectionContext(db)
            if finalProtection.isUnknown { throw AppError.persistence(.dbCorrupted) }
            unreferencedRelPaths = try reclaimUnreferencedShas(
                db,
                shas: eviction.candidateShas,
                protection: finalProtection,
                activeReaderSha256s: activeReaderSha256s
            )
        }
        if let stale = repairContext?.staleCorruptRelPath,
           stale != candidate.storageRelPath {
            let postRepairProtection = try loadProtectionContext(db)
            if postRepairProtection.isUnknown { throw AppError.persistence(.dbCorrupted) }
            let stillUsed = (try Int.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM cache_objects WHERE storage_rel_path = ?)",
                arguments: [stale]
            ) ?? 0) == 1
            if !stillUsed && !postRepairProtection.inFlightJournalPaths.contains(stale) {
                unreferencedRelPaths.append(stale)
            }
        }
        return CachePublishCommitResult(
            object: resolvedObject,
            binding: finalBinding,
            evictedBindings: eviction.evicted,
            unreferencedRelPaths: unreferencedRelPaths
        )
    }

    static func retractRejectedLease(
        _ db: Database,
        trainingSetId: Int,
        leaseId: String,
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        lastError: String,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        try markJournalRejected(
            db,
            trainingSetId: trainingSetId,
            leaseId: leaseId,
            target: CacheProtectedTarget(filename: logicalFilename, schemaVersion: schemaVersion),
            expectedSha256: expectedSha256,
            lastError: lastError
        )
        let existingBinding = try fetchBinding(
            db,
            logicalFilename: logicalFilename,
            schemaVersion: schemaVersion
        )
        if let existingBinding {
            try clearUnownedBindingInstallation(
                db,
                existingBinding: existingBinding,
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion
            )
        }
        guard let sha = expectedSha256 ?? existingBinding?.boundSha256 else { return [] }
        return try reclaimRejectedObjectIfUnreferenced(
            db,
            sha256: sha,
            existingBinding: existingBinding,
            logicalFilename: logicalFilename,
            schemaVersion: schemaVersion,
            activeReaderSha256s: activeReaderSha256s
        )
    }

    static func touchObject(_ db: Database, sha256: String, nowNs: Int64?) throws {
        guard isValidSha256(sha256) else { return }
        try db.execute(
            sql: "UPDATE cache_objects SET last_accessed_at_ns = ? WHERE content_sha256 = ?",
            arguments: [nowNs ?? nowNanoseconds(), sha256]
        )
    }

    // MARK: - Publication Domain Steps

    private static func validatePublishCandidate(_ candidate: CachePublishCandidate) throws {
        guard isValidSha256(candidate.contentSha256),
              !candidate.logicalFilename.isEmpty,
              candidate.schemaVersion >= 2,
              candidate.byteSize > 0,
              candidate.maxCachedSets > 0 else {
            throw AppError.internalError(
                module: "P4-CacheManifestDAO",
                detail: "invalid publish candidate parameters"
            )
        }
    }

    private static func validateExistingBindingForPublish(
        _ db: Database,
        candidate: CachePublishCandidate,
        allowLegacyPromotion: Bool
    ) throws -> CacheBindingRecord? {
        guard let existing = try fetchBinding(
            db,
            logicalFilename: candidate.logicalFilename,
            schemaVersion: candidate.schemaVersion
        ) else {
            return nil
        }
        switch existing.bindingState {
        case .bound:
            guard existing.boundSha256 == candidate.contentSha256 else {
                throw AppError.internalError(
                    module: "P4-CacheManifestDAO",
                    detail: "bound digest mismatch for \(candidate.logicalFilename) v\(candidate.schemaVersion)"
                )
            }
        case .conflicted:
            throw AppError.internalError(
                module: "P4-CacheManifestDAO",
                detail: "binding is conflicted for \(candidate.logicalFilename) v\(candidate.schemaVersion)"
            )
        case .legacyUnbound:
            guard allowLegacyPromotion else {
                throw AppError.internalError(
                    module: "P4-CacheManifestDAO",
                    detail: "legacy_unbound promotion requires compatibility approval"
                )
            }
        }
        return existing
    }

    private static func upsertPublishedObject(
        _ db: Database,
        candidate: CachePublishCandidate,
        updateStorageForRepair: Bool
    ) throws -> CacheObjectRecord {
        let accessNs = candidate.nowNs ?? nowNanoseconds()
        let createdSec = candidate.nowSec ?? nowSeconds()
        if let existingObj = try fetchObject(db, sha256: candidate.contentSha256) {
            if updateStorageForRepair {
                try db.execute(
                    sql: """
                        UPDATE cache_objects
                        SET storage_rel_path = ?, byte_size = ?, last_accessed_at_ns = ?
                        WHERE content_sha256 = ?
                        """,
                    arguments: [
                        candidate.storageRelPath,
                        candidate.byteSize,
                        accessNs,
                        candidate.contentSha256
                    ]
                )
                return CacheObjectRecord(
                    contentSha256: existingObj.contentSha256,
                    storageRelPath: candidate.storageRelPath,
                    schemaVersion: existingObj.schemaVersion,
                    byteSize: candidate.byteSize,
                    stockCode: existingObj.stockCode,
                    stockName: existingObj.stockName,
                    startDatetime: existingObj.startDatetime,
                    endDatetime: existingObj.endDatetime,
                    lastAccessedAtNs: accessNs,
                    createdAt: existingObj.createdAt
                )
            }
            try db.execute(
                sql: "UPDATE cache_objects SET last_accessed_at_ns = ? WHERE content_sha256 = ?",
                arguments: [accessNs, candidate.contentSha256]
            )
            return CacheObjectRecord(
                contentSha256: existingObj.contentSha256,
                storageRelPath: existingObj.storageRelPath,
                schemaVersion: existingObj.schemaVersion,
                byteSize: existingObj.byteSize,
                stockCode: existingObj.stockCode,
                stockName: existingObj.stockName,
                startDatetime: existingObj.startDatetime,
                endDatetime: existingObj.endDatetime,
                lastAccessedAtNs: accessNs,
                createdAt: existingObj.createdAt
            )
        }
        try db.execute(
            sql: """
                INSERT INTO cache_objects
                  (content_sha256, storage_rel_path, schema_version, byte_size,
                   stock_code, stock_name, start_datetime, end_datetime,
                   last_accessed_at_ns, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                candidate.contentSha256, candidate.storageRelPath,
                candidate.schemaVersion, candidate.byteSize,
                candidate.stockCode, candidate.stockName,
                candidate.startDatetime, candidate.endDatetime,
                accessNs, createdSec
            ]
        )
        return CacheObjectRecord(
            contentSha256: candidate.contentSha256,
            storageRelPath: candidate.storageRelPath,
            schemaVersion: candidate.schemaVersion,
            byteSize: candidate.byteSize,
            stockCode: candidate.stockCode,
            stockName: candidate.stockName,
            startDatetime: candidate.startDatetime,
            endDatetime: candidate.endDatetime,
            lastAccessedAtNs: accessNs,
            createdAt: createdSec
        )
    }

    private static func bindDownloadJournalIfNeeded(
        _ db: Database,
        candidate: CachePublishCandidate,
        existingBinding: CacheBindingRecord?,
        fallbackRelPath: String
    ) throws -> (trainingSetId: Int?, hasLocalOwner: Bool) {
        switch candidate.source {
        case .localDirect(let trainingSetId):
            return (trainingSetId, true)
        case .download(let trainingSetId, let leaseId, let contentHash, let sqliteLocalPath):
            let resolvedPath = sqliteLocalPath.isEmpty ? fallbackRelPath : sqliteLocalPath
            try AcceptanceJournalDAOImpl.upsert(
                db,
                trainingSetId: trainingSetId,
                leaseId: leaseId,
                state: .stored,
                sqliteLocalPath: resolvedPath,
                contentHash: contentHash,
                lastError: nil
            )
            let journalState = try String.fetchOne(
                db,
                sql: "SELECT state FROM download_acceptance_journal WHERE training_set_id = ? AND lease_id = ?",
                arguments: [trainingSetId, leaseId]
            )
            guard journalState == P2JournalState.stored.rawValue else {
                throw AppError.internalError(
                    module: "P4-CacheManifestDAO",
                    detail: "journal state \(journalState ?? "nil") cannot transition to stored"
                )
            }
            try db.execute(
                sql: """
                    UPDATE download_acceptance_journal
                    SET content_sha256 = ?, logical_filename = ?, schema_version = ?
                    WHERE training_set_id = ? AND lease_id = ?
                    """,
                arguments: [
                    candidate.contentSha256, candidate.logicalFilename, candidate.schemaVersion,
                    trainingSetId, leaseId
                ]
            )
            return (trainingSetId, existingBinding?.hasLocalOwner ?? false)
        }
    }

    private static func upsertPublishedBinding(
        _ db: Database,
        candidate: CachePublishCandidate,
        existingBinding: CacheBindingRecord?,
        trainingSetId: Int?,
        hasLocalOwner: Bool
    ) throws -> CacheBindingRecord {
        try db.execute(
            sql: """
                INSERT INTO cache_bindings
                  (logical_filename, schema_version, bound_sha256, training_set_id,
                   binding_state, is_installed, has_local_owner)
                VALUES (?, ?, ?, ?, 'bound', 1, ?)
                ON CONFLICT(logical_filename, schema_version) DO UPDATE SET
                    bound_sha256 = excluded.bound_sha256,
                    training_set_id = COALESCE(excluded.training_set_id, cache_bindings.training_set_id),
                    binding_state = 'bound',
                    is_installed = 1,
                    has_local_owner = excluded.has_local_owner
                """,
            arguments: [
                candidate.logicalFilename,
                candidate.schemaVersion,
                candidate.contentSha256,
                trainingSetId,
                hasLocalOwner ? 1 : 0
            ]
        )
        return CacheBindingRecord(
            logicalFilename: candidate.logicalFilename,
            schemaVersion: candidate.schemaVersion,
            boundSha256: candidate.contentSha256,
            trainingSetId: trainingSetId ?? existingBinding?.trainingSetId,
            bindingState: .bound,
            isInstalled: true,
            hasLocalOwner: hasLocalOwner
        )
    }

    // MARK: - Retract Steps

    private static func markJournalRejected(
        _ db: Database,
        trainingSetId: Int,
        leaseId: String,
        target: CacheProtectedTarget,
        expectedSha256: String?,
        lastError: String
    ) throws {
        try AcceptanceJournalDAOImpl.upsert(
            db,
            trainingSetId: trainingSetId,
            leaseId: leaseId,
            state: .rejected,
            sqliteLocalPath: nil,
            contentHash: nil,
            lastError: lastError
        )
        try db.execute(
            sql: """
                UPDATE download_acceptance_journal
                SET content_sha256 = COALESCE(content_sha256, ?),
                    logical_filename = COALESCE(logical_filename, ?),
                    schema_version = COALESCE(schema_version, ?)
                WHERE training_set_id = ? AND lease_id = ?
                """,
            arguments: [expectedSha256, target.filename, target.schemaVersion, trainingSetId, leaseId]
        )
    }

    private static func clearUnownedBindingInstallation(
        _ db: Database,
        existingBinding: CacheBindingRecord,
        logicalFilename: String,
        schemaVersion: Int
    ) throws {
        guard let boundSha = existingBinding.boundSha256,
              !existingBinding.hasLocalOwner else {
            return
        }
        let hasOtherLiveJournal = try hasLiveJournalOwner(
            db,
            logicalFilename: logicalFilename,
            schemaVersion: schemaVersion,
            sha256: boundSha
        )
        guard !hasOtherLiveJournal else { return }
        try db.execute(
            sql: """
                UPDATE cache_bindings
                SET is_installed = 0, has_local_owner = 0
                WHERE logical_filename = ? AND schema_version = ?
                """,
            arguments: [logicalFilename, schemaVersion]
        )
    }

    private static func reclaimRejectedObjectIfUnreferenced(
        _ db: Database,
        sha256: String,
        existingBinding: CacheBindingRecord?,
        logicalFilename: String,
        schemaVersion: Int,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        let protection = try loadProtectionContext(db)
        guard let unref = try deleteObjectIfUnreferenced(
            db,
            sha256: sha256,
            protection: protection,
            activeReaderSha256s: activeReaderSha256s
        ) else {
            return []
        }
        if let existingBinding,
           !existingBinding.hasLocalOwner,
           try !hasExternalReferences(db, logicalFilename: logicalFilename, schemaVersion: schemaVersion) {
            try db.execute(
                sql: """
                    DELETE FROM cache_bindings
                    WHERE logical_filename = ? AND schema_version = ? AND is_installed = 0
                    """,
                arguments: [logicalFilename, schemaVersion]
            )
        }
        return [unref]
    }
}
