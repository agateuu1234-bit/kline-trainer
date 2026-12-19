import Foundation
import KlineTrainerContracts
import os.log

/// P5 不可变训练组缓存管理生产实现。
/// Spec: docs/superpowers/specs/2026-12-18-wp-a10-immutable-cache-design.md
///
/// 架构约束：
/// - `queue`（`kline.cache.serial`）作为唯一局部缓存协调边界（严格锁序 `cacheQueue -> DefaultAppDB.dbQueue`）。
/// - 物理对象按已校验 SQLite 字节 SHA-256 寻址（新写 `objects/<sha256>.sqlite`，原地收编保留真实 `storage_rel_path`）。
/// - 所有可用清单、随机选读、touch、发布与删除均经 `manifestStore` 单写事务协调。
public final class DefaultFileSystemCacheManager: CacheManager, @unchecked Sendable {

    public static let maxCachedSets = 20

    enum CrashPoint: Sendable {
        case afterStagingBeforeObjectMove
        case afterObjectMoveBeforeCommit
        case afterCommitBeforeConfirm
        case afterConfirmPendingBeforeRetract
        case afterManifestDeleteBeforeUnlink
    }

    struct SimulatedCrashError: Error, Equatable {}

    let cacheRoot: URL
    let manifestStore: any CacheManifestDAO
    let dbFactory: any TrainingSetDBFactory
    let queue = DispatchQueue(label: "kline.cache.serial")
    let log = Logger(subsystem: "kline.trainer", category: "cache")

    var activeReaderCounts: [String: Int] = [:]
    var crashHook: (@Sendable (CrashPoint) throws -> Void)?

    /// `cacheRoot` 应为 Application Support 子目录（生产）或 temp 子目录（测试）。
    public init(
        cacheRoot: URL,
        manifestStore: any CacheManifestDAO,
        dbFactory: any TrainingSetDBFactory = DefaultTrainingSetDBFactory()
    ) throws {
        self.cacheRoot = cacheRoot
        self.manifestStore = manifestStore
        self.dbFactory = dbFactory
        try queue.sync {
            try ensureCacheRootExistsLocked()
            cleanStaleStagingLocked()
            try adoptLegacyCachesAndRunGCLocked()
        }
    }

    // MARK: - CacheManager

    public func listAvailable() -> [TrainingSetFile] {
        queue.sync {
            guard let entries = try? manifestStore.listInstalledBindings() else { return [] }
            return entries.compactMap { entry in
                makeTrainingSetFileLocked(binding: entry.binding, object: entry.object)
            }
        }
    }

    public func pickRandom() -> TrainingSetFile? {
        queue.sync {
            guard let eligible = try? manifestStore.listFreshEligibleBindings(),
                  !eligible.isEmpty else {
                return nil
            }
            for entry in eligible.shuffled() {
                guard let url = try? CacheSHA256.resolveSafeCacheChild(
                    cacheRoot: cacheRoot,
                    relPath: entry.object.storageRelPath
                ) else {
                    continue
                }
                guard verifyObjectOnDiskLocked(
                    fileURL: url,
                    expectedSchemaVersion: entry.binding.schemaVersion,
                    expectedSha256: entry.object.contentSha256
                ) else {
                    continue
                }
                if let file = makeTrainingSetFileLocked(binding: entry.binding, object: entry.object) {
                    return file
                }
            }
            return nil
        }
    }

    public func store(downloadedZip src: URL, meta: TrainingSetMetaItem) throws -> TrainingSetFile {
        try publishCore(
            src: src,
            meta: meta,
            expectedLeaseSchemaVersion: nil,
            expectedContentSha256: nil,
            isDownload: false,
            leaseId: nil
        )
    }

    public func touch(_ file: TrainingSetFile) {
        queue.sync {
            guard (try? CacheSHA256.validateFilenameSafety(file.filename)) != nil,
                  let binding = try? manifestStore.fetchBinding(
                      logicalFilename: file.filename,
                      schemaVersion: file.schemaVersion
                  ),
                  binding.isInstalled,
                  binding.bindingState == .bound,
                  let sha = binding.boundSha256 else {
                return
            }
            if let expectedSha = file.contentSha256, expectedSha != sha {
                return
            }
            try? manifestStore.touchObject(sha256: sha, nowNs: nil)
        }
    }

    public func delete(_ file: TrainingSetFile) throws {
        try queue.sync {
            try CacheSHA256.validateFilenameSafety(file.filename)
            let outcome = try deleteCachedBindingLocked(
                logicalFilename: file.filename,
                schemaVersion: file.schemaVersion,
                expectedSha256: file.contentSha256,
                protectionFallback: .unknown
            )
            switch outcome {
            case .deleted:
                return
            case .notFound:
                throw AppError.trainingSet(.fileNotFound)
            case .blockedByPending:
                throw AppError.internalError(
                    module: "P5-cache",
                    detail: "delete blocked: blockedByPending"
                )
            case .blockedByProtectionUnknown:
                throw AppError.internalError(
                    module: "P5-cache",
                    detail: "delete blocked: blockedByProtectionUnknown"
                )
            case .failed(let error):
                throw CacheErrorMapping.translate(error)
            }
        }
    }

    // MARK: - Internal & Testing Helpers

    func _setCrashHookForTesting(_ hook: (@Sendable (CrashPoint) throws -> Void)?) {
        queue.sync {
            crashHook = hook
        }
    }

    func _setActiveReaderCountForTesting(sha256: String, count: Int) {
        queue.sync {
            if count <= 0 {
                activeReaderCounts.removeValue(forKey: sha256)
            } else {
                activeReaderCounts[sha256] = count
            }
        }
    }

    func invokeCrashHookLocked(_ point: CrashPoint) throws {
        try crashHook?(point)
    }

    func activeReaderShaSetLocked() -> Set<String> {
        Set(activeReaderCounts.compactMap { $0.value > 0 ? $0.key : nil })
    }

    func unlinkRelPathsLocked(_ relPaths: [String], logContext: String) {
        for relPath in relPaths {
            do {
                let url = try CacheSHA256.resolveSafeCacheChild(cacheRoot: cacheRoot, relPath: relPath)
                _ = try CacheSHA256.unlinkIfExists(at: url)
            } catch {
                log.error("\(logContext, privacy: .public) unlink failed for \(relPath, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
    }

    func convergeInstalledCapacityLocked() throws {
        let unrefRelPaths = try manifestStore.convergeInstalledCapacity(
            maxCachedSets: Self.maxCachedSets,
            activeReaderSha256s: activeReaderShaSetLocked()
        )
        unlinkRelPathsLocked(unrefRelPaths, logContext: "converge")
    }

    func makeTrainingSetFileLocked(
        binding: CacheBindingRecord,
        object: CacheObjectRecord
    ) -> TrainingSetFile? {
        guard let url = try? CacheSHA256.resolveSafeCacheChild(
            cacheRoot: cacheRoot,
            relPath: object.storageRelPath
        ) else {
            return nil
        }
        return TrainingSetFile(
            id: binding.trainingSetId ?? 0,
            filename: binding.logicalFilename,
            localURL: url,
            schemaVersion: binding.schemaVersion,
            lastAccessedAt: object.lastAccessedAtNs / 1_000_000_000,
            downloadedAt: object.createdAt,
            contentSha256: object.contentSha256
        )
    }

    enum DiskFileRevalidationResult {
        case healthyMatchingDigest
        case healthyWrongDigest
        case confirmedCorrupt
        case missingFile
    }

    func verifyObjectOnDiskLocked(
        fileURL: URL,
        expectedSchemaVersion: Int,
        expectedSha256: String
    ) -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return false
        }
        do {
            let reader = try dbFactory.openAndVerify(
                file: fileURL,
                expectedSchemaVersion: expectedSchemaVersion
            )
            reader.close()
            let (sha, _) = try CacheSHA256.sha256AndSize(of: fileURL)
            return sha == expectedSha256
        } catch {
            return false
        }
    }

    func revalidateDiskFileLocked(
        fileURL: URL,
        expectedSchemaVersion: Int,
        expectedSha256: String,
        dbFactory: any TrainingSetDBFactory
    ) throws -> DiskFileRevalidationResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .missingFile
        }
        let diskSha: String
        do {
            (diskSha, _) = try CacheSHA256.sha256AndSize(of: fileURL)
        } catch AppError.trainingSet(.fileNotFound) {
            return .missingFile
        } catch AppError.persistence(.dbCorrupted) {
            // CacheSHA256.sha256AndSize 仅在文件实盘可读且 totalBytes == 0 时抛 .dbCorrupted；
            // 权限/I-O 错误经 CacheErrorMapping 另行翻译并继续 fail-closed 传播。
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
        } catch AppError.trainingSet(.fileNotFound) {
            return .missingFile
        }
    }

    func isVersionMismatchError(_ error: AppError) -> Bool {
        if case .trainingSet(.versionMismatch) = error {
            return true
        }
        return false
    }

    func isCorruptTrainingSetError(_ error: Error) -> Bool {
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

    func objectsDirectoryURL() -> URL {
        cacheRoot.appendingPathComponent("objects", isDirectory: true)
    }

    func ensureCacheRootExistsLocked() throws {
        try ensureDirectoryExists(cacheRoot)
        try ensureDirectoryExists(objectsDirectoryURL())
    }

    func ensureDirectoryExists(_ directory: URL) throws {
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
            } catch {
                throw CacheErrorMapping.translate(error)
            }
        }
    }

    func cleanStaleStagingLocked(excludingFilename: String? = nil) {
        cleanStaleStaging(in: cacheRoot, excludingFilename: excludingFilename)
        cleanStaleStaging(in: objectsDirectoryURL(), excludingFilename: excludingFilename)
        let generationsRoot = cacheRoot.appendingPathComponent("generations", isDirectory: true)
        let genDirs = (try? FileManager.default.contentsOfDirectory(
            at: generationsRoot,
            includingPropertiesForKeys: nil,
            options: []
        )) ?? []
        for genDir in genDirs {
            cleanStaleStaging(in: genDir, excludingFilename: excludingFilename)
        }
    }

    private func cleanStaleStaging(in directory: URL, excludingFilename: String?) {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        )) ?? []
        for entry in entries where entry.lastPathComponent.hasPrefix(".staging-") {
            if let excludingFilename, entry.lastPathComponent == excludingFilename {
                continue
            }
            do {
                _ = try CacheSHA256.unlinkIfExists(at: entry)
            } catch {
                log.error("failed to remove stale staging \(entry.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
    }
}
