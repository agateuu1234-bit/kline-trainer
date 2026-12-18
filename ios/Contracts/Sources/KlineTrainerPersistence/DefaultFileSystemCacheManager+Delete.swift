import Foundation
import KlineTrainerContracts

extension DefaultFileSystemCacheManager: CacheDeletionPort {

    enum InternalDeleteOutcome: Equatable {
        case deleted(freedBytes: Int64)
        case notFound
        case blockedByPending
        case blockedByProtectionUnknown
        case failed(AppError)
    }

    public func inspectInventoryWithProtection(
        protectionFallback: CacheTargetProtectionState
    ) throws -> (items: [TrainingSetFile], protection: CacheTargetProtectionState) {
        try queue.sync {
            let activeShas = activeReaderShaSetLocked()
            if let adoptionStore = manifestStore as? any CacheManifestAdoptionStore {
                let snapshot = try adoptionStore.listInstalledBindingsWithProtection(
                    activeReaderSha256s: activeShas
                )
                let items = snapshot.entries.compactMap { entry in
                    makeTrainingSetFileLocked(binding: entry.binding, object: entry.object)
                }
                return (items, snapshot.protection)
            }

            let entries = try manifestStore.listInstalledBindings()
            let items = entries.compactMap { entry in
                makeTrainingSetFileLocked(binding: entry.binding, object: entry.object)
            }
            switch protectionFallback {
            case .unknown:
                return (items, .unknown)
            case .known(var targets):
                for entry in entries where activeShas.contains(entry.object.contentSha256) {
                    targets.insert(CacheProtectedTarget(
                        filename: entry.binding.logicalFilename,
                        schemaVersion: entry.binding.schemaVersion
                    ))
                }
                return (items, .known(targets))
            }
        }
    }

    public func deleteCachedBinding(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        protectionFallback: CacheTargetProtectionState
    ) throws -> CacheDeleteOutcome {
        try queue.sync {
            do {
                try CacheSHA256.validateFilenameSafety(logicalFilename)
            } catch let error as AppError {
                return .failed(error)
            }
            let outcome = try deleteCachedBindingLocked(
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion,
                expectedSha256: expectedSha256,
                protectionFallback: protectionFallback
            )
            switch outcome {
            case .deleted(let freedBytes):
                return .deleted(freedBytes: freedBytes)
            case .notFound:
                return .failed(AppError.trainingSet(.fileNotFound))
            case .blockedByPending:
                return .blockedByPending
            case .blockedByProtectionUnknown:
                return .blockedByProtectionUnknown
            case .failed(let error):
                return .failed(error)
            }
        }
    }

    public func clearDeletableCachedBindings(
        protectionFallback: CacheTargetProtectionState
    ) throws -> CacheClearOutcome {
        try queue.sync {
            let entries = try manifestStore.listInstalledBindings()
            guard !entries.isEmpty else {
                return CacheClearOutcome(deletedCount: 0, skippedProtectedCount: 0, failedCount: 0, freedBytes: 0)
            }

            var deletedCount = 0
            var skippedProtectedCount = 0
            var failedCount = 0
            var freedBytes: Int64 = 0

            for entry in entries {
                let outcome = clearSingleBindingLocked(
                    logicalFilename: entry.binding.logicalFilename,
                    schemaVersion: entry.binding.schemaVersion,
                    expectedSha256: entry.object.contentSha256,
                    protectionFallback: protectionFallback
                )
                switch outcome {
                case .deleted(let bytes):
                    deletedCount += 1
                    freedBytes += bytes
                case .blockedByProtectionUnknown:
                    if deletedCount == 0 && failedCount == 0 {
                        return CacheClearOutcome(
                            deletedCount: 0,
                            skippedProtectedCount: entries.count,
                            failedCount: 0,
                            freedBytes: 0
                        )
                    }
                    skippedProtectedCount += 1
                case .blockedByPending:
                    skippedProtectedCount += 1
                case .notFound, .failed:
                    failedCount += 1
                }
            }

            return CacheClearOutcome(
                deletedCount: deletedCount,
                skippedProtectedCount: skippedProtectedCount,
                failedCount: failedCount,
                freedBytes: freedBytes
            )
        }
    }

    private func clearSingleBindingLocked(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String,
        protectionFallback: CacheTargetProtectionState
    ) -> InternalDeleteOutcome {
        do {
            return try deleteCachedBindingLocked(
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion,
                expectedSha256: expectedSha256,
                protectionFallback: protectionFallback
            )
        } catch {
            return .failed(AppError.persistence(.ioError(String(describing: error))))
        }
    }

    func deleteCachedBindingLocked(
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        protectionFallback: CacheTargetProtectionState
    ) throws -> InternalDeleteOutcome {
        let result = try manifestStore.deleteBinding(
            logicalFilename: logicalFilename,
            schemaVersion: schemaVersion,
            expectedSha256: expectedSha256,
            activeReaderSha256s: activeReaderShaSetLocked(),
            protectionFallback: protectionFallback
        )
        switch result.status {
        case .deleted:
            guard let unrefRelPath = result.unreferencedRelPath else {
                return .deleted(freedBytes: 0)
            }
            let freedBytes = try unlinkObjectAfterManifestDeleteLocked(
                relPath: unrefRelPath,
                fallbackByteSize: result.objectByteSize
            )
            return .deleted(freedBytes: freedBytes)
        case .notFound:
            return .notFound
        case .blockedByPending:
            return .blockedByPending
        case .blockedByProtectionUnknown:
            return .blockedByProtectionUnknown
        case .shaMismatch:
            return .failed(AppError.internalError(
                module: "P5-cache",
                detail: "expectedSha256 mismatch for \(logicalFilename) v\(schemaVersion)"
            ))
        }
    }

    private func unlinkObjectAfterManifestDeleteLocked(relPath: String, fallbackByteSize: Int64) throws -> Int64 {
        let targetURL = try CacheSHA256.resolveSafeCacheChild(cacheRoot: cacheRoot, relPath: relPath)
        let diskBytes = Self.regularFileByteSize(at: targetURL)
        try invokeCrashHookLocked(.afterManifestDeleteBeforeUnlink)
        do {
            let didUnlink = try CacheSHA256.unlinkIfExists(at: targetURL)
            return didUnlink ? (diskBytes > 0 ? diskBytes : fallbackByteSize) : 0
        } catch {
            log.error(
                "cache unlink failed for \(relPath, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            return 0
        }
    }

    private static func regularFileByteSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return max(0, (attrs?[.size] as? NSNumber)?.int64Value ?? 0)
    }
}
