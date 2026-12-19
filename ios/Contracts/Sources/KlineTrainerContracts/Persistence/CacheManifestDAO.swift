// Kline Trainer Swift Contracts — WP-A10 Immutable Cache Manifest & Ports
// Spec: docs/superpowers/specs/2026-12-18-wp-a10-immutable-cache-design.md

import Foundation

public enum CacheBindingState: String, Codable, Equatable, Sendable {
    case bound
    case legacyUnbound = "legacy_unbound"
    case conflicted
}

public enum CachePendingSlotOwner: Hashable, Sendable {
    case normal(sessionKey: String)
    case replay(recordId: Int64, startedAt: Int64, replaySessionKey: String? = nil)
}

public extension CachePendingSlotOwner {
    /// Task 4: strict replaySessionKey equality (nil == nil, or identical non-empty trimmed strings).
    static func replayKeysMatch(expected expectedKey: String?, persisted rowKey: String?) -> Bool {
        switch (expectedKey, rowKey) {
        case (.none, .none):
            return true
        case (.some(let expected), .some(let persisted)):
            return LedgerKernel.isNonEmptyTrimmedKey(expected)
                && LedgerKernel.isNonEmptyTrimmedKey(persisted)
                && expected == persisted
        default:
            return false
        }
    }
}

public enum CacheReadPurpose: Hashable, Sendable {
    case freshNormal
    case freshReplay
    case review
    case pendingResume(CachePendingSlotOwner)
    case checkpointValidation(sessionKey: String)
    case metadataInspection
}

public protocol CachePendingSlotOwnerVerifying: Sendable {
    func verifyPendingSlotOwner(
        _ owner: CachePendingSlotOwner,
        logicalFilename: String,
        schemaVersion: Int,
        boundSha256: String?
    ) throws -> Bool
}

public struct CacheObjectRecord: Equatable, Sendable {
    public let contentSha256: String
    public let storageRelPath: String
    public let schemaVersion: Int
    public let byteSize: Int64
    public let stockCode: String
    public let stockName: String
    public let startDatetime: Int64
    public let endDatetime: Int64
    public let lastAccessedAtNs: Int64
    public let createdAt: Int64

    public init(
        contentSha256: String,
        storageRelPath: String,
        schemaVersion: Int,
        byteSize: Int64,
        stockCode: String,
        stockName: String,
        startDatetime: Int64,
        endDatetime: Int64,
        lastAccessedAtNs: Int64,
        createdAt: Int64
    ) {
        self.contentSha256 = contentSha256
        self.storageRelPath = storageRelPath
        self.schemaVersion = schemaVersion
        self.byteSize = byteSize
        self.stockCode = stockCode
        self.stockName = stockName
        self.startDatetime = startDatetime
        self.endDatetime = endDatetime
        self.lastAccessedAtNs = lastAccessedAtNs
        self.createdAt = createdAt
    }
}

public struct CacheBindingRecord: Equatable, Sendable {
    public let logicalFilename: String
    public let schemaVersion: Int
    public let boundSha256: String?
    public let trainingSetId: Int?
    public let bindingState: CacheBindingState
    public let isInstalled: Bool
    public let hasLocalOwner: Bool

    public init(
        logicalFilename: String,
        schemaVersion: Int,
        boundSha256: String?,
        trainingSetId: Int?,
        bindingState: CacheBindingState,
        isInstalled: Bool,
        hasLocalOwner: Bool
    ) {
        self.logicalFilename = logicalFilename
        self.schemaVersion = schemaVersion
        self.boundSha256 = boundSha256
        self.trainingSetId = trainingSetId
        self.bindingState = bindingState
        self.isInstalled = isInstalled
        self.hasLocalOwner = hasLocalOwner
    }

    public var isDeletionTombstone: Bool {
        bindingState == .bound && boundSha256 != nil && !isInstalled && !hasLocalOwner
    }
}

public struct CacheBindingReferences: Equatable, Sendable {
    public let records: [TrainingRecord]
    public let pendingTraining: PendingTraining?
    public let pendingReplay: PendingReplay?

    public init(
        records: [TrainingRecord] = [],
        pendingTraining: PendingTraining? = nil,
        pendingReplay: PendingReplay? = nil
    ) {
        self.records = records
        self.pendingTraining = pendingTraining
        self.pendingReplay = pendingReplay
    }
}

public enum CacheInstallSource: Equatable, Sendable {
    case download(trainingSetId: Int, leaseId: String, contentHash: String, sqliteLocalPath: String)
    case localDirect(trainingSetId: Int)
}

public struct CachePublishCandidate: Equatable, Sendable {
    public let logicalFilename: String
    public let schemaVersion: Int
    public let contentSha256: String
    public let storageRelPath: String
    public let byteSize: Int64
    public let stockCode: String
    public let stockName: String
    public let startDatetime: Int64
    public let endDatetime: Int64
    public let source: CacheInstallSource
    public let maxCachedSets: Int
    public let nowNs: Int64?
    public let nowSec: Int64?

    public init(
        logicalFilename: String,
        schemaVersion: Int,
        contentSha256: String,
        storageRelPath: String,
        byteSize: Int64,
        stockCode: String,
        stockName: String,
        startDatetime: Int64,
        endDatetime: Int64,
        source: CacheInstallSource,
        maxCachedSets: Int = 20,
        nowNs: Int64? = nil,
        nowSec: Int64? = nil
    ) {
        self.logicalFilename = logicalFilename
        self.schemaVersion = schemaVersion
        self.contentSha256 = contentSha256
        self.storageRelPath = storageRelPath
        self.byteSize = byteSize
        self.stockCode = stockCode
        self.stockName = stockName
        self.startDatetime = startDatetime
        self.endDatetime = endDatetime
        self.source = source
        self.maxCachedSets = maxCachedSets
        self.nowNs = nowNs
        self.nowSec = nowSec
    }
}

public struct CachePublishCommitResult: Equatable, Sendable {
    public let object: CacheObjectRecord
    public let binding: CacheBindingRecord
    public let evictedBindings: [CacheBindingRecord]
    public let unreferencedRelPaths: [String]

    public init(
        object: CacheObjectRecord,
        binding: CacheBindingRecord,
        evictedBindings: [CacheBindingRecord],
        unreferencedRelPaths: [String]
    ) {
        self.object = object
        self.binding = binding
        self.evictedBindings = evictedBindings
        self.unreferencedRelPaths = unreferencedRelPaths
    }
}

public struct CacheDeleteBindingResult: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case deleted
        case notFound
        case blockedByPending
        case blockedByProtectionUnknown
        case shaMismatch
    }

    public let status: Status
    public let deletedBinding: CacheBindingRecord?
    public let unreferencedRelPath: String?
    public let objectByteSize: Int64

    public init(
        status: Status,
        deletedBinding: CacheBindingRecord? = nil,
        unreferencedRelPath: String? = nil,
        objectByteSize: Int64 = 0
    ) {
        self.status = status
        self.deletedBinding = deletedBinding
        self.unreferencedRelPath = unreferencedRelPath
        self.objectByteSize = objectByteSize
    }
}

public protocol CacheManifestDAO: Sendable {
    func fetchObject(sha256: String) throws -> CacheObjectRecord?
    func fetchBinding(logicalFilename: String, schemaVersion: Int) throws -> CacheBindingRecord?
    func listInstalledBindings() throws -> [(binding: CacheBindingRecord, object: CacheObjectRecord)]
    func listFreshEligibleBindings() throws -> [(binding: CacheBindingRecord, object: CacheObjectRecord)]
    func fetchBindingReferences(logicalFilename: String, schemaVersion: Int) throws -> CacheBindingReferences
    func verifyPendingSlotOwner(
        _ owner: CachePendingSlotOwner,
        logicalFilename: String,
        schemaVersion: Int
    ) throws -> Bool
    func commitPublication(
        _ candidate: CachePublishCandidate,
        allowLegacyPromotion: Bool,
        activeReaderSha256s: Set<String>
    ) throws -> CachePublishCommitResult
    func isProtectedBoundRepairEligible(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String,
        activeReaderSha256s: Set<String>
    ) throws -> Bool
    func repairProtectedCorruptPublication(
        _ candidate: CachePublishCandidate,
        activeReaderSha256s: Set<String>,
        staleCorruptRelPath: String?
    ) throws -> CachePublishCommitResult
    func retractRejectedLease(
        trainingSetId: Int,
        leaseId: String,
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        lastError: String,
        activeReaderSha256s: Set<String>
    ) throws -> [String]
    func touchObject(sha256: String, nowNs: Int64?) throws
    func deleteBinding(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        activeReaderSha256s: Set<String>,
        protectionFallback: CacheTargetProtectionState
    ) throws -> CacheDeleteBindingResult
    func evictCorruptBoundSlot(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        activeReaderSha256s: Set<String>
    ) throws -> [String]
    func retireCorruptOrMissingObject(
        sha256: String,
        activeReaderSha256s: Set<String>
    ) throws -> Bool
    func convergeInstalledCapacity(
        maxCachedSets: Int,
        activeReaderSha256s: Set<String>
    ) throws -> [String]
    func runStartupGC(activeReaderSha256s: Set<String>) throws -> [String]
}

public protocol CachePublicationPort: Sendable {
    func publishDownload(
        sqliteURL: URL,
        meta: TrainingSetMetaItem,
        leaseId: String,
        contentSha256: String
    ) throws -> TrainingSetFile
    func retractRejectedLease(
        trainingSetId: Int,
        leaseId: String,
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        lastError: String
    ) throws
}

public protocol CacheLeaseProviding: Sendable {
    func acquirePublishedReader(
        filename: String,
        expectedSchemaVersion: Int,
        purpose: CacheReadPurpose,
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader)
    func acquireRandomPublishedReader(
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader)
    func acquireMetadataReader(
        for file: TrainingSetFile,
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader)
    func evictCorruptBoundSlot(
        filename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        dbFactory: any TrainingSetDBFactory
    ) throws -> Bool
    func convergeInstalledCapacityIfNeeded() throws
}

public protocol CacheDeletionPort: Sendable {
    func inspectInventoryWithProtection(
        protectionFallback: CacheTargetProtectionState
    ) throws -> (items: [TrainingSetFile], protection: CacheTargetProtectionState)
    func deleteCachedBinding(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        protectionFallback: CacheTargetProtectionState
    ) throws -> CacheDeleteOutcome
    func clearDeletableCachedBindings(
        protectionFallback: CacheTargetProtectionState
    ) throws -> CacheClearOutcome
}
