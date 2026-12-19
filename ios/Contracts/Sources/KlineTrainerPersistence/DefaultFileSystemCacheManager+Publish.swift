import Foundation
import KlineTrainerContracts

extension DefaultFileSystemCacheManager: CachePublicationPort {

    public func publishDownload(
        sqliteURL: URL,
        meta: TrainingSetMetaItem,
        leaseId: String,
        contentSha256: String
    ) throws -> TrainingSetFile {
        guard CacheSHA256.isValidSha256Hex(contentSha256) else {
            throw AppError.internalError(
                module: "P5-cache",
                detail: "invalid contentSha256 for publishDownload"
            )
        }
        return try publishCore(
            src: sqliteURL,
            meta: meta,
            expectedLeaseSchemaVersion: meta.schemaVersion,
            expectedContentSha256: contentSha256,
            isDownload: true,
            leaseId: leaseId
        )
    }

    public func retractRejectedLease(
        trainingSetId: Int,
        leaseId: String,
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        lastError: String
    ) throws {
        try queue.sync {
            try invokeCrashHookLocked(.afterConfirmPendingBeforeRetract)
            let unrefRelPaths = try manifestStore.retractRejectedLease(
                trainingSetId: trainingSetId,
                leaseId: leaseId,
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion,
                expectedSha256: expectedSha256,
                lastError: lastError,
                activeReaderSha256s: activeReaderShaSetLocked()
            )
            if !unrefRelPaths.isEmpty {
                try invokeCrashHookLocked(.afterManifestDeleteBeforeUnlink)
                for relPath in unrefRelPaths {
                    let url = try CacheSHA256.resolveSafeCacheChild(cacheRoot: cacheRoot, relPath: relPath)
                    do {
                        _ = try CacheSHA256.unlinkIfExists(at: url)
                    } catch {
                        log.error("retract unlink failed for \(relPath, privacy: .public): \(String(describing: error), privacy: .public)")
                    }
                }
            }
        }
    }

    // MARK: - Unified Publication Flow

    private struct PreparedPublication {
        let logicalFilename: String
        let schemaVersion: Int
        let sha256: String
        let byteSize: Int64
        let fileMeta: TrainingSetMeta
        let hasValidCandles: Bool
        let stagingURL: URL
    }

    private struct VerifiedStagedSQLite {
        let schemaVersion: Int
        let meta: TrainingSetMeta
        let hasValidCandles: Bool
    }

    private struct StagedPhysicalResolution {
        let relPath: String
        let resolvedURL: URL
        let movedNewCanonicalFile: Bool
        let usedProtectedRepair: Bool
        let staleCorruptRelPath: String?
    }

    func publishCore(
        src: URL,
        meta: TrainingSetMetaItem,
        expectedLeaseSchemaVersion: Int?,
        expectedContentSha256: String?,
        isDownload: Bool,
        leaseId: String?
    ) throws -> TrainingSetFile {
        // 1. 锁外准备：文件名规范化、stage copy、openAndVerify、流式 SHA-256（绝不持 cacheQueue）
        let logicalFilename = try CacheSHA256.normalizedCacheFilename(meta.filename)
        try queue.sync {
            try ensureCacheRootExistsLocked()
        }

        let stagingURL = objectsDirectoryURL()
            .appendingPathComponent(".staging-\(UUID().uuidString).sqlite")
        do {
            try FileManager.default.copyItem(at: src, to: stagingURL)
        } catch {
            try? FileManager.default.removeItem(at: stagingURL)
            throw CacheErrorMapping.translate(error)
        }

        var stagingCleanupNeeded = true
        defer {
            if stagingCleanupNeeded {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }

        let verifiedStage = try verifyStagedSQLite(
            stagingURL: stagingURL,
            expectedLeaseSchemaVersion: expectedLeaseSchemaVersion
        )
        let (sha256, byteSize) = try CacheSHA256.sha256AndSize(of: stagingURL)
        if let expectedContentSha256, sha256 != expectedContentSha256 {
            throw AppError.internalError(
                module: "P5-cache",
                detail: "content sha256 mismatch before publish"
            )
        }

        do {
            try invokeCrashHookOffQueue(.afterStagingBeforeObjectMove)
        } catch let crash as SimulatedCrashError {
            stagingCleanupNeeded = false
            throw crash
        }

        let prepared = PreparedPublication(
            logicalFilename: logicalFilename,
            schemaVersion: verifiedStage.schemaVersion,
            sha256: sha256,
            byteSize: byteSize,
            fileMeta: verifiedStage.meta,
            hasValidCandles: verifiedStage.hasValidCandles,
            stagingURL: stagingURL
        )

        // 2. 队列内原子发布（严格锁序 cacheQueue -> DefaultAppDB.dbQueue）
        return try queue.sync {
            let existingBinding = try manifestStore.fetchBinding(
                logicalFilename: prepared.logicalFilename,
                schemaVersion: prepared.schemaVersion
            )
            let allowLegacyPromotion = try evaluateLegacyPromotionIfNeededLocked(
                existingBinding: existingBinding,
                prepared: prepared,
                trustedLeaseMeta: isDownload ? meta : nil
            )

            if let existingBinding {
                switch existingBinding.bindingState {
                case .bound:
                    guard existingBinding.boundSha256 == prepared.sha256 else {
                        throw AppError.internalError(
                            module: "P5-cache",
                            detail: "bound digest mismatch for \(prepared.logicalFilename) v\(prepared.schemaVersion)"
                        )
                    }
                case .conflicted:
                    throw AppError.internalError(
                        module: "P5-cache",
                        detail: "binding conflicted for \(prepared.logicalFilename) v\(prepared.schemaVersion)"
                    )
                case .legacyUnbound:
                    guard allowLegacyPromotion else {
                        throw AppError.internalError(
                            module: "P5-cache",
                            detail: "legacy_unbound promotion rejected by compatibility check"
                        )
                    }
                }
            }

            let resolved = try resolveAndStagePhysicalObjectLocked(
                prepared: prepared,
                existingBinding: existingBinding,
                stagingCleanupNeeded: &stagingCleanupNeeded
            )

            let source: CacheInstallSource
            if isDownload, let leaseId {
                source = .download(
                    trainingSetId: meta.id,
                    leaseId: leaseId,
                    contentHash: meta.contentHash,
                    sqliteLocalPath: resolved.relPath
                )
            } else {
                source = .localDirect(trainingSetId: meta.id)
            }

            let candidate = CachePublishCandidate(
                logicalFilename: prepared.logicalFilename,
                schemaVersion: prepared.schemaVersion,
                contentSha256: prepared.sha256,
                storageRelPath: resolved.relPath,
                byteSize: prepared.byteSize,
                stockCode: prepared.fileMeta.stockCode,
                stockName: prepared.fileMeta.stockName,
                startDatetime: prepared.fileMeta.startDatetime,
                endDatetime: prepared.fileMeta.endDatetime,
                source: source,
                maxCachedSets: Self.maxCachedSets
            )

            let commitResult: CachePublishCommitResult
            do {
                if resolved.usedProtectedRepair {
                    commitResult = try manifestStore.repairProtectedCorruptPublication(
                        candidate,
                        activeReaderSha256s: activeReaderShaSetLocked(),
                        staleCorruptRelPath: resolved.staleCorruptRelPath
                    )
                } else {
                    commitResult = try manifestStore.commitPublication(
                        candidate,
                        allowLegacyPromotion: allowLegacyPromotion,
                        activeReaderSha256s: activeReaderShaSetLocked()
                    )
                }
            } catch {
                if resolved.movedNewCanonicalFile {
                    _ = try? CacheSHA256.unlinkIfExists(at: resolved.resolvedURL)
                }
                throw error
            }

            if !commitResult.unreferencedRelPaths.isEmpty {
                try invokeCrashHookLocked(.afterManifestDeleteBeforeUnlink)
                for relPath in commitResult.unreferencedRelPaths {
                    let url = try CacheSHA256.resolveSafeCacheChild(cacheRoot: cacheRoot, relPath: relPath)
                    do {
                        _ = try CacheSHA256.unlinkIfExists(at: url)
                    } catch {
                        log.error("eviction unlink failed for \(relPath, privacy: .public): \(String(describing: error), privacy: .public)")
                    }
                }
            }

            guard let file = makeTrainingSetFileLocked(
                binding: commitResult.binding,
                object: commitResult.object
            ) else {
                throw AppError.internalError(
                    module: "P5-cache",
                    detail: "failed to construct published TrainingSetFile"
                )
            }
            return file
        }
    }

    private func invokeCrashHookOffQueue(_ point: CrashPoint) throws {
        let hook = queue.sync { crashHook }
        try hook?(point)
    }

    private func verifyStagedSQLite(
        stagingURL: URL,
        expectedLeaseSchemaVersion: Int?
    ) throws -> VerifiedStagedSQLite {
        let reader = try dbFactory.openAndVerify(
            file: stagingURL,
            supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS
        )
        defer { reader.close() }
        if let expectedLeaseSchemaVersion, reader.schemaVersion != expectedLeaseSchemaVersion {
            throw AppError.trainingSet(.versionMismatch(
                expected: expectedLeaseSchemaVersion,
                got: reader.schemaVersion
            ))
        }
        let meta = try reader.loadMeta()
        let hasValidCandles: Bool
        if let allCandles = try? reader.loadAllCandles(),
           let (_, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
           let last = atomic.last,
           last.endGlobalIndex >= 0 {
            hasValidCandles = true
        } else {
            hasValidCandles = false
        }
        return VerifiedStagedSQLite(
            schemaVersion: reader.schemaVersion,
            meta: meta,
            hasValidCandles: hasValidCandles
        )
    }

    private func evaluateLegacyPromotionIfNeededLocked(
        existingBinding: CacheBindingRecord?,
        prepared: PreparedPublication,
        trustedLeaseMeta: TrainingSetMetaItem?
    ) throws -> Bool {
        guard let existingBinding, existingBinding.bindingState == .legacyUnbound else {
            return false
        }
        let refs = try manifestStore.fetchBindingReferences(
            logicalFilename: prepared.logicalFilename,
            schemaVersion: prepared.schemaVersion
        )
        if refs.records.isEmpty && refs.pendingTraining == nil && refs.pendingReplay == nil {
            if let trusted = trustedLeaseMeta {
                return prepared.fileMeta.stockCode == trusted.stockCode
            }
            return true
        }
        let reader = try dbFactory.openAndVerify(
            file: prepared.stagingURL,
            expectedSchemaVersion: prepared.schemaVersion
        )
        let allCandles: [Period: [KLineCandle]]
        do {
            allCandles = try reader.loadAllCandles()
            reader.close()
        } catch {
            reader.close()
            throw error
        }
        let outcome = CacheCompatibilityValidator.validate(
            fileMeta: prepared.fileMeta,
            allCandles: allCandles,
            logicalFilename: prepared.logicalFilename,
            schemaVersion: prepared.schemaVersion,
            trustedLeaseMeta: trustedLeaseMeta,
            references: refs
        )
        return outcome == .promoteBound
    }

    private func resolveAndStagePhysicalObjectLocked(
        prepared: PreparedPublication,
        existingBinding: CacheBindingRecord?,
        stagingCleanupNeeded: inout Bool
    ) throws -> StagedPhysicalResolution {
        let canonicalRelPath = "objects/\(prepared.sha256).sqlite"
        if let existingObj = try manifestStore.fetchObject(sha256: prepared.sha256) {
            let existingURL = try CacheSHA256.resolveSafeCacheChild(
                cacheRoot: cacheRoot,
                relPath: existingObj.storageRelPath
            )
            let existingState = try revalidateDiskFileLocked(
                fileURL: existingURL,
                expectedSchemaVersion: existingObj.schemaVersion,
                expectedSha256: prepared.sha256,
                dbFactory: dbFactory
            )
            switch existingState {
            case .healthyMatchingDigest:
                return StagedPhysicalResolution(
                    relPath: existingObj.storageRelPath,
                    resolvedURL: existingURL,
                    movedNewCanonicalFile: false,
                    usedProtectedRepair: false,
                    staleCorruptRelPath: nil
                )
            case .healthyWrongDigest:
                throw AppError.internalError(
                    module: "P5-cache",
                    detail: "healthy wrong-digest object cannot be overwritten or retired"
                )
            case .missingFile, .confirmedCorrupt:
                guard activeReaderCounts[prepared.sha256, default: 0] == 0 else {
                    throw AppError.internalError(
                        module: "P5-cache",
                        detail: "existing cache object is missing/corrupt while active readers hold lease"
                    )
                }
                let retired = try manifestStore.retireCorruptOrMissingObject(
                    sha256: prepared.sha256,
                    activeReaderSha256s: activeReaderShaSetLocked()
                )
                if !retired {
                    try validateProtectedRepairPreflightLocked(
                        prepared: prepared,
                        existingBinding: existingBinding,
                        existingObj: existingObj
                    )
                    let staleCorrupt = (existingObj.storageRelPath != canonicalRelPath && existingState == .confirmedCorrupt)
                        ? existingObj.storageRelPath
                        : nil
                    return try stageCanonicalPhysicalObjectLocked(
                        prepared: prepared,
                        useProtectedRepair: true,
                        staleCorruptRelPath: staleCorrupt,
                        stagingCleanupNeeded: &stagingCleanupNeeded
                    )
                }
            }
        } else if let existingBinding,
                  existingBinding.schemaVersion == 3,
                  existingBinding.bindingState == .bound,
                  !existingBinding.isInstalled {
            guard prepared.hasValidCandles else {
                throw AppError.persistence(.dbCorrupted)
            }
        }

        return try stageCanonicalPhysicalObjectLocked(
            prepared: prepared,
            useProtectedRepair: false,
            staleCorruptRelPath: nil,
            stagingCleanupNeeded: &stagingCleanupNeeded
        )
    }

    private func validateProtectedRepairPreflightLocked(
        prepared: PreparedPublication,
        existingBinding: CacheBindingRecord?,
        existingObj: CacheObjectRecord
    ) throws {
        guard let existingBinding,
              existingBinding.bindingState == .bound,
              existingBinding.boundSha256 == prepared.sha256,
              existingBinding.schemaVersion == 3,
              existingObj.schemaVersion == 3,
              prepared.schemaVersion == 3,
              prepared.hasValidCandles,
              prepared.fileMeta.stockCode == existingObj.stockCode,
              try manifestStore.isProtectedBoundRepairEligible(
                  logicalFilename: prepared.logicalFilename,
                  schemaVersion: prepared.schemaVersion,
                  expectedSha256: prepared.sha256,
                  activeReaderSha256s: activeReaderShaSetLocked()
              ) else {
            throw AppError.internalError(
                module: "P5-cache",
                detail: "existing cache object is missing/corrupt and protected"
            )
        }
    }

    private func stageCanonicalPhysicalObjectLocked(
        prepared: PreparedPublication,
        useProtectedRepair: Bool,
        staleCorruptRelPath: String?,
        stagingCleanupNeeded: inout Bool
    ) throws -> StagedPhysicalResolution {
        let canonicalRelPath = "objects/\(prepared.sha256).sqlite"
        let canonicalURL = try CacheSHA256.resolveSafeCacheChild(
            cacheRoot: cacheRoot,
            relPath: canonicalRelPath
        )
        let canonicalState = try revalidateDiskFileLocked(
            fileURL: canonicalURL,
            expectedSchemaVersion: prepared.schemaVersion,
            expectedSha256: prepared.sha256,
            dbFactory: dbFactory
        )
        switch canonicalState {
        case .healthyMatchingDigest:
            try invokeCrashHookLocked(.afterObjectMoveBeforeCommit)
            return StagedPhysicalResolution(
                relPath: canonicalRelPath,
                resolvedURL: canonicalURL,
                movedNewCanonicalFile: false,
                usedProtectedRepair: useProtectedRepair,
                staleCorruptRelPath: staleCorruptRelPath
            )
        case .healthyWrongDigest:
            throw AppError.internalError(
                module: "P5-cache",
                detail: "healthy wrong-digest canonical object cannot be overwritten"
            )
        case .missingFile:
            do {
                try FileManager.default.moveItem(at: prepared.stagingURL, to: canonicalURL)
                stagingCleanupNeeded = false
            } catch {
                throw CacheErrorMapping.translate(error)
            }
        case .confirmedCorrupt:
            if activeReaderCounts[prepared.sha256, default: 0] > 0 {
                throw AppError.internalError(
                    module: "P5-cache",
                    detail: "corrupt canonical orphan blocked by active reader"
                )
            }
            do {
                _ = try FileManager.default.replaceItemAt(canonicalURL, withItemAt: prepared.stagingURL)
                stagingCleanupNeeded = false
            } catch {
                throw CacheErrorMapping.translate(error)
            }
        }
        try invokeCrashHookLocked(.afterObjectMoveBeforeCommit)
        return StagedPhysicalResolution(
            relPath: canonicalRelPath,
            resolvedURL: canonicalURL,
            movedNewCanonicalFile: true,
            usedProtectedRepair: useProtectedRepair,
            staleCorruptRelPath: staleCorruptRelPath
        )
    }
}
