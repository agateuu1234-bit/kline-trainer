import Foundation
import KlineTrainerContracts

extension DefaultAppDB: CacheManifestDAO {

    public func fetchObject(sha256: String) throws -> CacheObjectRecord? {
        try performRead { try CacheManifestDAOImpl.fetchObject($0, sha256: sha256) }
    }

    public func fetchBinding(logicalFilename: String, schemaVersion: Int) throws -> CacheBindingRecord? {
        try performRead {
            try CacheManifestDAOImpl.fetchBinding($0, logicalFilename: logicalFilename, schemaVersion: schemaVersion)
        }
    }

    public func listInstalledBindings() throws -> [(binding: CacheBindingRecord, object: CacheObjectRecord)] {
        try performRead { try CacheManifestDAOImpl.listInstalledBindings($0) }
    }

    public func listFreshEligibleBindings() throws -> [(binding: CacheBindingRecord, object: CacheObjectRecord)] {
        try performRead { try CacheManifestDAOImpl.listFreshEligibleBindings($0) }
    }

    public func fetchBindingReferences(
        logicalFilename: String,
        schemaVersion: Int
    ) throws -> CacheBindingReferences {
        try performRead {
            try CacheManifestDAOImpl.fetchBindingReferences(
                $0,
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion
            )
        }
    }

    public func verifyPendingSlotOwner(
        _ owner: CachePendingSlotOwner,
        logicalFilename: String,
        schemaVersion: Int
    ) throws -> Bool {
        try performRead {
            try CacheManifestDAOImpl.verifyPendingSlotOwner(
                $0,
                owner: owner,
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion
            )
        }
    }

    public func commitPublication(
        _ candidate: CachePublishCandidate,
        allowLegacyPromotion: Bool,
        activeReaderSha256s: Set<String>
    ) throws -> CachePublishCommitResult {
        try performWrite {
            try CacheManifestDAOImpl.commitPublication(
                $0,
                candidate: candidate,
                allowLegacyPromotion: allowLegacyPromotion,
                activeReaderSha256s: activeReaderSha256s
            )
        }
    }

    public func isProtectedBoundRepairEligible(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String,
        activeReaderSha256s: Set<String>
    ) throws -> Bool {
        try performRead {
            try CacheManifestDAOImpl.isProtectedBoundRepairEligible(
                $0,
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion,
                expectedSha256: expectedSha256,
                activeReaderSha256s: activeReaderSha256s
            )
        }
    }

    public func repairProtectedCorruptPublication(
        _ candidate: CachePublishCandidate,
        activeReaderSha256s: Set<String>,
        staleCorruptRelPath: String?
    ) throws -> CachePublishCommitResult {
        try performWrite {
            try CacheManifestDAOImpl.repairProtectedCorruptPublication(
                $0,
                candidate: candidate,
                activeReaderSha256s: activeReaderSha256s,
                staleCorruptRelPath: staleCorruptRelPath
            )
        }
    }

    public func retractRejectedLease(
        trainingSetId: Int,
        leaseId: String,
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        lastError: String,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        try performWrite {
            try CacheManifestDAOImpl.retractRejectedLease(
                $0,
                trainingSetId: trainingSetId,
                leaseId: leaseId,
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion,
                expectedSha256: expectedSha256,
                lastError: lastError,
                activeReaderSha256s: activeReaderSha256s
            )
        }
    }

    public func touchObject(sha256: String, nowNs: Int64?) throws {
        try performWrite {
            try CacheManifestDAOImpl.touchObject($0, sha256: sha256, nowNs: nowNs)
        }
    }

    public func deleteBinding(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        activeReaderSha256s: Set<String>,
        protectionFallback: CacheTargetProtectionState
    ) throws -> CacheDeleteBindingResult {
        try performWrite {
            try CacheManifestDAOImpl.deleteBinding(
                $0,
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion,
                expectedSha256: expectedSha256,
                activeReaderSha256s: activeReaderSha256s,
                protectionFallback: protectionFallback
            )
        }
    }

    public func evictCorruptBoundSlot(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        try performWrite {
            try CacheManifestDAOImpl.evictCorruptBoundSlot(
                $0,
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion,
                expectedSha256: expectedSha256,
                activeReaderSha256s: activeReaderSha256s
            )
        }
    }

    public func retireCorruptOrMissingObject(
        sha256: String,
        activeReaderSha256s: Set<String>
    ) throws -> Bool {
        try performWrite {
            try CacheManifestDAOImpl.retireCorruptOrMissingObject(
                $0,
                sha256: sha256,
                activeReaderSha256s: activeReaderSha256s
            )
        }
    }

    public func convergeInstalledCapacity(
        maxCachedSets: Int,
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        try performWrite {
            try CacheManifestDAOImpl.convergeInstalledCapacity(
                $0,
                maxCachedSets: maxCachedSets,
                activeReaderSha256s: activeReaderSha256s
            )
        }
    }

    public func runStartupGC(activeReaderSha256s: Set<String>) throws -> [String] {
        try performWrite {
            try CacheManifestDAOImpl.runStartupGC($0, activeReaderSha256s: activeReaderSha256s)
        }
    }
}

extension DefaultAppDB: CachePendingSlotOwnerVerifying {
    public func verifyPendingSlotOwner(
        _ owner: CachePendingSlotOwner,
        logicalFilename: String,
        schemaVersion: Int,
        boundSha256: String?
    ) throws -> Bool {
        _ = boundSha256
        return try verifyPendingSlotOwner(
            owner,
            logicalFilename: logicalFilename,
            schemaVersion: schemaVersion
        )
    }
}

extension DefaultAppDB: CacheManifestAdoptionStore {

    func fetchAdoptionSnapshot() throws -> CacheAdoptionDBSnapshot {
        try performRead {
            try CacheManifestDAOImpl.fetchAdoptionSnapshot($0)
        }
    }

    func applyAdoptionWriteBatch(_ batch: CacheAdoptionWriteBatch) throws {
        try performWrite {
            try CacheManifestDAOImpl.applyAdoptionWriteBatch($0, batch: batch)
        }
    }

    func filterSafeUnlinkPaths(
        candidates: [CacheGCUnlinkCandidate],
        activeReaderSha256s: Set<String>
    ) throws -> [String] {
        try performRead {
            try CacheManifestDAOImpl.filterSafeUnlinkPaths(
                $0,
                candidates: candidates,
                activeReaderSha256s: activeReaderSha256s
            )
        }
    }

    func listInstalledBindingsWithProtection(
        activeReaderSha256s: Set<String>
    ) throws -> (entries: [(binding: CacheBindingRecord, object: CacheObjectRecord)], protection: CacheTargetProtectionState) {
        try performRead {
            try CacheManifestDAOImpl.listInstalledBindingsWithProtection(
                $0,
                activeReaderSha256s: activeReaderSha256s
            )
        }
    }

    func reclaimUnreferencedObjects(activeReaderSha256s: Set<String>) throws -> [String] {
        try performWrite {
            try CacheManifestDAOImpl.reclaimUnreferencedObjects($0, activeReaderSha256s: activeReaderSha256s)
        }
    }
}
