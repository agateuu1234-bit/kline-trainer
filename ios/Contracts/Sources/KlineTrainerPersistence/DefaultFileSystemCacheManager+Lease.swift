import Foundation
import KlineTrainerContracts

extension DefaultFileSystemCacheManager: CacheLeaseProviding {

    public func acquirePublishedReader(
        filename: String,
        expectedSchemaVersion: Int,
        purpose: CacheReadPurpose,
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader) {
        try queue.sync {
            let candidate = try resolveLeaseCandidateLocked(
                filename: filename,
                expectedSchemaVersion: expectedSchemaVersion,
                purpose: purpose
            )
            return try openVerifiedLeaseLocked(
                binding: candidate.binding,
                object: candidate.object,
                updateAccessTime: purpose != .metadataInspection,
                dbFactory: dbFactory
            )
        }
    }

    public func acquireRandomPublishedReader(
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader) {
        try queue.sync {
            let eligible = try manifestStore.listFreshEligibleBindings()
            guard !eligible.isEmpty else {
                throw AppError.trainingSet(.fileNotFound)
            }
            for entry in eligible.shuffled() {
                do {
                    return try openVerifiedLeaseLocked(
                        binding: entry.binding,
                        object: entry.object,
                        updateAccessTime: true,
                        dbFactory: dbFactory
                    )
                } catch let error where isCorruptTrainingSetError(error) {
                    _ = try? evictConfirmedCorruptBoundSlotLocked(
                        filename: entry.binding.logicalFilename,
                        schemaVersion: entry.binding.schemaVersion,
                        expectedSha256: entry.object.contentSha256,
                        dbFactory: dbFactory
                    )
                    continue
                } catch let error as AppError where error == .trainingSet(.fileNotFound) {
                    continue
                }
            }
            throw AppError.trainingSet(.fileNotFound)
        }
    }

    public func acquireMetadataReader(
        for file: TrainingSetFile,
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader) {
        try acquirePublishedReader(
            filename: file.filename,
            expectedSchemaVersion: file.schemaVersion,
            purpose: .metadataInspection,
            dbFactory: dbFactory
        )
    }

    public func evictCorruptBoundSlot(
        filename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        dbFactory: any TrainingSetDBFactory
    ) throws -> Bool {
        try queue.sync {
            try evictConfirmedCorruptBoundSlotLocked(
                filename: filename,
                schemaVersion: schemaVersion,
                expectedSha256: expectedSha256,
                dbFactory: dbFactory
            )
        }
    }

    public func convergeInstalledCapacityIfNeeded() throws {
        try queue.sync {
            try convergeInstalledCapacityLocked()
        }
    }

    func releaseReaderLease(sha256: String, synchronous: Bool) {
        let work: @Sendable () -> Void = {
            let current = self.activeReaderCounts[sha256, default: 0]
            if current <= 1 {
                self.activeReaderCounts.removeValue(forKey: sha256)
            } else {
                self.activeReaderCounts[sha256] = current - 1
                return
            }
            do {
                let activeShas = self.activeReaderShaSetLocked()
                let gcPaths: [String]
                if let adoptionStore = self.manifestStore as? any CacheManifestAdoptionStore {
                    gcPaths = try adoptionStore.reclaimUnreferencedObjects(
                        activeReaderSha256s: activeShas
                    )
                } else {
                    gcPaths = try self.manifestStore.runStartupGC(
                        activeReaderSha256s: activeShas
                    )
                }
                self.unlinkRelPathsLocked(gcPaths, logContext: "lease-release-gc")
                try self.convergeInstalledCapacityLocked()
            } catch {
                self.log.error("lease release cleanup failed for \(sha256, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        if synchronous {
            queue.sync(execute: work)
        } else {
            queue.async(execute: work)
        }
    }

    // MARK: - Private Lease Helpers

    private func resolveLeaseCandidateLocked(
        filename: String,
        expectedSchemaVersion: Int,
        purpose: CacheReadPurpose
    ) throws -> (binding: CacheBindingRecord, object: CacheObjectRecord) {
        switch purpose {
        case .freshNormal, .freshReplay, .review:
            let eligible = try manifestStore.listFreshEligibleBindings()
            guard let match = eligible.first(where: {
                $0.binding.logicalFilename == filename && $0.binding.schemaVersion == expectedSchemaVersion
            }) else {
                throw AppError.trainingSet(.fileNotFound)
            }
            return match

        case .metadataInspection:
            guard let binding = try manifestStore.fetchBinding(
                logicalFilename: filename,
                schemaVersion: expectedSchemaVersion
            ),
            binding.bindingState == .bound,
            binding.isInstalled,
            let sha = binding.boundSha256,
            let object = try manifestStore.fetchObject(sha256: sha) else {
                throw AppError.trainingSet(.fileNotFound)
            }
            return (binding, object)

        case .pendingResume(let owner):
            return try resolvePendingLeaseCandidateLocked(
                owner: owner,
                filename: filename,
                expectedSchemaVersion: expectedSchemaVersion
            )

        case .checkpointValidation(let sessionKey):
            return try resolvePendingLeaseCandidateLocked(
                owner: .normal(sessionKey: sessionKey),
                filename: filename,
                expectedSchemaVersion: expectedSchemaVersion
            )
        }
    }

    private func resolvePendingLeaseCandidateLocked(
        owner: CachePendingSlotOwner,
        filename: String,
        expectedSchemaVersion: Int
    ) throws -> (binding: CacheBindingRecord, object: CacheObjectRecord) {
        guard let binding = try manifestStore.fetchBinding(
            logicalFilename: filename,
            schemaVersion: expectedSchemaVersion
        ),
        binding.bindingState == .bound,
        let sha = binding.boundSha256,
        try manifestStore.verifyPendingSlotOwner(
            owner,
            logicalFilename: filename,
            schemaVersion: expectedSchemaVersion
        ),
        let object = try manifestStore.fetchObject(sha256: sha) else {
            throw AppError.trainingSet(.fileNotFound)
        }
        return (binding, object)
    }

    private func openVerifiedLeaseLocked(
        binding: CacheBindingRecord,
        object: CacheObjectRecord,
        updateAccessTime: Bool,
        dbFactory: any TrainingSetDBFactory
    ) throws -> (file: TrainingSetFile, reader: any TrainingSetReader) {
        let fileURL = try CacheSHA256.resolveSafeCacheChild(
            cacheRoot: cacheRoot,
            relPath: object.storageRelPath
        )
        guard let file = makeTrainingSetFileLocked(binding: binding, object: object) else {
            throw AppError.trainingSet(.fileNotFound)
        }
        let rawReader = try dbFactory.openAndVerify(
            file: fileURL,
            expectedSchemaVersion: binding.schemaVersion
        )
        do {
            let (diskSha, _) = try CacheSHA256.sha256AndSize(of: fileURL)
            guard diskSha == object.contentSha256 else {
                rawReader.close()
                throw AppError.persistence(.dbCorrupted)
            }
            if updateAccessTime {
                try? manifestStore.touchObject(sha256: object.contentSha256, nowNs: nil)
            }
            activeReaderCounts[object.contentSha256, default: 0] += 1
            let leased = LeasedTrainingSetReader(
                underlying: rawReader,
                cacheManager: self,
                contentSha256: object.contentSha256,
                file: file
            )
            return (file, leased)
        } catch {
            rawReader.close()
            throw error
        }
    }

    private enum DiskFileRevalidationResult {
        case healthyMatchingDigest
        case healthyWrongDigest
        case confirmedCorrupt
    }

    private func revalidateDiskFileLocked(
        fileURL: URL,
        expectedSchemaVersion: Int,
        expectedSha256: String,
        dbFactory: any TrainingSetDBFactory
    ) throws -> DiskFileRevalidationResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw AppError.trainingSet(.fileNotFound)
        }
        let diskSha: String
        do {
            (diskSha, _) = try CacheSHA256.sha256AndSize(of: fileURL)
        } catch AppError.persistence(.dbCorrupted) {
            // CacheSHA256.sha256AndSize 仅在文件实盘可读且 totalBytes == 0 时抛 .dbCorrupted；
            // 权限/I-O/缺失错误经 CacheErrorMapping 另行翻译并继续 fail-closed 传播。
            return .confirmedCorrupt
        }
        do {
            let reader = try dbFactory.openAndVerify(
                file: fileURL,
                expectedSchemaVersion: expectedSchemaVersion
            )
            let allCandles: [Period: [KLineCandle]]
            do {
                _ = try reader.loadMeta()
                allCandles = try reader.loadAllCandles()
                reader.close()
            } catch {
                reader.close()
                throw error
            }
            guard let (_, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
                  let last = atomic.last,
                  last.endGlobalIndex >= 0 else {
                return .confirmedCorrupt
            }
            return diskSha == expectedSha256 ? .healthyMatchingDigest : .healthyWrongDigest
        } catch let error as AppError where isVersionMismatchError(error) {
            if diskSha != expectedSha256 {
                throw error
            }
            return .confirmedCorrupt
        } catch let error where isCorruptTrainingSetError(error) {
            return .confirmedCorrupt
        }
    }

    private func evictConfirmedCorruptBoundSlotLocked(
        filename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        dbFactory: any TrainingSetDBFactory
    ) throws -> Bool {
        guard let binding = try manifestStore.fetchBinding(
            logicalFilename: filename,
            schemaVersion: schemaVersion
        ),
        binding.bindingState == .bound,
        let boundSha = binding.boundSha256 else {
            throw AppError.persistence(.ioError("corrupt_revalidation_missing_binding_retry"))
        }
        if let expectedSha256, boundSha != expectedSha256 {
            throw AppError.persistence(.ioError("corrupt_revalidation_rebound_retry"))
        }
        guard activeReaderCounts[boundSha, default: 0] == 0 else {
            throw AppError.persistence(.ioError("corrupt_revalidation_active_reader_retry"))
        }
        guard let object = try manifestStore.fetchObject(sha256: boundSha) else {
            throw AppError.trainingSet(.fileNotFound)
        }
        let fileURL = try CacheSHA256.resolveSafeCacheChild(
            cacheRoot: cacheRoot,
            relPath: object.storageRelPath
        )
        let revalidation = try revalidateDiskFileLocked(
            fileURL: fileURL,
            expectedSchemaVersion: schemaVersion,
            expectedSha256: boundSha,
            dbFactory: dbFactory
        )
        switch revalidation {
        case .healthyMatchingDigest:
            throw AppError.persistence(.ioError("corrupt_revalidation_healthy_retry"))
        case .healthyWrongDigest:
            throw AppError.persistence(.ioError("corrupt_revalidation_rebound_retry"))
        case .confirmedCorrupt:
            let unrefRelPaths = try manifestStore.evictCorruptBoundSlot(
                logicalFilename: filename,
                schemaVersion: schemaVersion,
                expectedSha256: boundSha,
                activeReaderSha256s: activeReaderShaSetLocked()
            )
            unlinkRelPathsLocked(unrefRelPaths, logContext: "corrupt-evict")
            try convergeInstalledCapacityLocked()
            return true
        }
    }

    private func isVersionMismatchError(_ error: AppError) -> Bool {
        if case .trainingSet(.versionMismatch) = error {
            return true
        }
        return false
    }

    private func isCorruptTrainingSetError(_ error: Error) -> Bool {
        switch error as? AppError {
        case .persistence(.dbCorrupted):
            return true
        case .trainingSet(.emptyData), .trainingSet(.versionMismatch),
             .trainingSet(.crcFailed), .trainingSet(.unzipFailed):
            return true
        default:
            return false
        }
    }
}
