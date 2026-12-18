// Kline Trainer Swift Contracts — P2 DownloadAcceptanceRunner（Wave 2 顺位 6）
// Spec: kline_trainer_modules_v1.4.md §P2 (line 1761-1836) + M0.1 journal (230-300)
//
// 纯编排：注入 8 个依赖 = 4 内部端口（ZipIntegrityVerifying/ZipExtracting/TrainingSetDataVerifying/DownloadAcceptanceCleaning）
//         + P1 APIClient + P5 CacheManager + P3a TrainingSetDBFactory + P4 AcceptanceJournalDAO，
//         按 7 步 journal 状态机驱动；
// 提供 run / runBatch / retryPendingConfirmations（启动孤儿确认恢复）。
// 错误边界（M0.4 L659）：不接触私有错误，只消费 AppError。

import CryptoKit
import Foundation

/// 客户端首选训练组 sqlite schema 版本（M0.1 共享常量，spec §11.3 L2202）。
/// 本文件是常量唯一定义点；P3a / 其它模块 import 复用，勿重复定义。
public let TRAINING_SET_SCHEMA_VERSION = 3

/// 本版 iOS 客户端可读取与验收的训练组 schema 版本集合（v2 为历史 6 周期包，v3 为 1m 9 周期包）。
public let SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS: Set<Int> = [2, 3]

/// 下载验收的同步结果（spec §P2 L1764-1767）。
/// 注：`.rejected` 同时覆盖「服务端明确拒收(409/404)」与「网络不确定」两种结局——
/// 区别在 journal 状态 + 是否删本地文件，不在 return type（详见 plan 关键决策 5）。
public enum AcceptanceResult: Equatable, Sendable {
    case confirmed(TrainingSetFile)
    case rejected(AppError)
}

/// `NSLock` 轻量封装：每次加锁单调递增 `acquisitionCount`，供单测确定性断言
/// 多步操作处于同一次未释放的持锁周期内（零 sleep、零调度竞态）。
final class OwnershipLock: @unchecked Sendable {
    private let raw = NSLock()
    private let countLock = NSLock()
    private var _acquisitionCount: UInt64 = 0

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        raw.lock()
        countLock.withLock { _acquisitionCount &+= 1 }
        defer { raw.unlock() }
        return try body()
    }

    func inspectForTesting() -> (isHeld: Bool, acquisitionCount: UInt64) {
        if raw.try() {
            let count = countLock.withLock { _acquisitionCount }
            raw.unlock()
            return (false, count)
        }
        let count = countLock.withLock { _acquisitionCount }
        return (true, count)
    }
}

public final class DownloadAcceptanceRunner: Sendable {
    private let api: any APIClient
    private let cache: any CacheManager
    private let dbFactory: any TrainingSetDBFactory
    private let journal: any AcceptanceJournalDAO
    private let integrity: any ZipIntegrityVerifying
    private let extractor: any ZipExtracting
    private let dataVerifier: any TrainingSetDataVerifying
    private let cleaner: any DownloadAcceptanceCleaning
    let cacheOwnershipLock = OwnershipLock()

    public init(api: any APIClient,
                cache: any CacheManager,
                dbFactory: any TrainingSetDBFactory,
                journal: any AcceptanceJournalDAO,
                integrity: any ZipIntegrityVerifying,
                extractor: any ZipExtracting,
                dataVerifier: any TrainingSetDataVerifying,
                cleaner: any DownloadAcceptanceCleaning) {
        self.api = api
        self.cache = cache
        self.dbFactory = dbFactory
        self.journal = journal
        self.integrity = integrity
        self.extractor = extractor
        self.dataVerifier = dataVerifier
        self.cleaner = cleaner
    }

    public func run(meta: TrainingSetMetaItem, leaseId: String) async -> AcceptanceResult {
        // Step 1：下载 zip（download 完成前不写 journal 行——spec L1820 step 0/1）
        let zipURL: URL
        do {
            zipURL = try await api.downloadTrainingSet(id: meta.id)
        } catch {
            return .rejected(Self.asAppError(error))   // 网络失败，无 journal 行
        }

        var tempURLs: [URL] = [zipURL]
        do {
            // 首条 journal 行 .downloaded
            try journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .downloaded,
                               sqliteLocalPath: nil, contentHash: nil, lastError: nil)

            // Step 2：CRC32
            try integrity.verify(zipURL: zipURL, expectedCRC32Hex: meta.contentHash)
            try journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .crcOK,
                               sqliteLocalPath: nil, contentHash: nil, lastError: nil)

            // Step 3：解压（解压临时目录 = sqlite 的父目录，纳入清理）
            let sqliteURL = try extractor.extract(zipURL: zipURL)
            tempURLs.append(sqliteURL.deletingLastPathComponent())
            try journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .unzipped,
                               sqliteLocalPath: nil, contentHash: nil, lastError: nil)

            // Step 4+5：openAndVerify + verifyNonEmpty（reader 在 cache.store/cleanup 前关闭）
            do {
                let reader = try openAndVerifyForLease(sqliteURL: sqliteURL, meta: meta)
                defer { reader.close() }
                try journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .dbVerified,
                                   sqliteLocalPath: nil, contentHash: nil, lastError: nil)
                try dataVerifier.verifyNonEmpty(reader: reader)   // 保持 dbVerified
            }

            // Step 6：把**解压后的 sqlite** 存入 cache（与 journal .stored 原语在同一锁内提交，防止并发清理误删同路径新副本）。
            let file = try storeAndRecordStored(sqliteURL: sqliteURL, meta: meta, leaseId: leaseId)

            // Step 7：confirm（stored → confirmPending → confirmed/rejected/停留）
            let outcome = await attemptConfirm(trainingSetId: meta.id, leaseId: leaseId,
                                               sqliteLocalPath: file.localURL.path)
            cleaner.cleanup(tempURLs: tempURLs)   // 清 temp zip + 解压目录（非 cache 副本）
            switch outcome {
            case .confirmed:
                return .confirmed(file)
            case .rejected(let e):                // 409/404 → 清本 lease cache 副本（lease-aware，13a-R2 defense-in-depth）
                retractOrDeleteRejected(
                    trainingSetId: meta.id,
                    leaseId: leaseId,
                    logicalFilename: file.filename,
                    schemaVersion: file.schemaVersion,
                    expectedSha256: file.contentSha256,
                    sqliteLocalPath: file.localURL.path,
                    lastError: e.userMessage
                )
                return .rejected(e)
            case .pending(let e):                 // 网络不确定 → 保留 cache 副本待重试
                return .rejected(e)
            }
        } catch {
            let appErr = Self.asAppError(error)
            try? journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .rejected,
                                sqliteLocalPath: nil, contentHash: nil, lastError: appErr.userMessage)
            cleaner.cleanup(tempURLs: tempURLs)
            return .rejected(appErr)
        }
    }

    public func runBatch(lease: LeaseResponse, concurrency: Int = 1) async -> [AcceptanceResult] {
        let sets = lease.sets
        guard !sets.isEmpty else { return [] }
        let limit = min(max(1, concurrency), sets.count)
        let leaseId = lease.leaseId
        var results = [AcceptanceResult?](repeating: nil, count: sets.count)

        await withTaskGroup(of: (Int, AcceptanceResult).self) { group in
            var next = 0
            // 初始注入至多 limit 个任务
            while next < limit {
                let i = next
                group.addTask { (i, await self.run(meta: sets[i], leaseId: leaseId)) }
                next += 1
            }
            // 完成一个补一个，维持在飞 ≤ limit
            while let (idx, res) = await group.next() {
                results[idx] = res
                if next < sets.count {
                    let i = next
                    group.addTask { (i, await self.run(meta: sets[i], leaseId: leaseId)) }
                    next += 1
                }
            }
        }
        // 每个 index 恰好被一个任务填充一次 → 全非 nil（force-unwrap 安全）。
        return results.map { $0! }
    }

    public func runBatchDetailed(
        lease: LeaseResponse,
        onProgress: @escaping @Sendable (DownloadBatchProgressUpdate) async -> Void
    ) async -> [DetailedAcceptanceOutcome] {
        let sets = lease.sets
        guard !sets.isEmpty else { return [] }
        let total = sets.count
        var outcomes: [DetailedAcceptanceOutcome] = []
        outcomes.reserveCapacity(total)

        for (index, meta) in sets.enumerated() {
            if Task.isCancelled {
                outcomes.append(contentsOf: repeatElement(.cancelled, count: total - index))
                break
            }
            await onProgress(DownloadBatchProgressUpdate(
                completedCount: index,
                totalCount: total,
                currentItemLabel: meta.filename,
                latestOutcome: nil
            ))
            let outcome = await runDetailed(meta: meta, leaseId: lease.leaseId)
            outcomes.append(outcome)
            await onProgress(DownloadBatchProgressUpdate(
                completedCount: index + 1,
                totalCount: total,
                currentItemLabel: meta.filename,
                latestOutcome: outcome
            ))
        }
        return outcomes
    }

    public func retryPendingConfirmations() async {
        let stored = (try? journal.listByState(.stored)) ?? []
        let pending = (try? journal.listByState(.confirmPending)) ?? []
        for row in stored + pending {
            let outcome = await attemptConfirm(trainingSetId: row.trainingSetId,
                                               leaseId: row.leaseId,
                                               sqliteLocalPath: row.sqliteLocalPath)
            if case .rejected(let e) = outcome {        // 409/404 → 清孤儿 cache 副本（lease-aware，13a-R2）
                let resolved = Self.resolveTargetForRetract(row: row)
                retractOrDeleteRejected(
                    trainingSetId: row.trainingSetId,
                    leaseId: row.leaseId,
                    logicalFilename: resolved.filename,
                    schemaVersion: resolved.schemaVersion,
                    expectedSha256: row.contentSha256,
                    sqliteLocalPath: row.sqliteLocalPath,
                    lastError: e.userMessage
                )
            }
            // confirmed / pending：journal 已更新；pending 保留文件
        }
    }

    // MARK: - 13a-R2：lease-aware 删除（run + retry 共用单一删除决策点）

    private static func normalizedLocalPath(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// 原子提交 cache.store + journal(.stored)，与 deleteCachedFileIfUnowned 共用 cacheOwnershipLock，
    /// 避免旧租约拒收清理在「扫描无主后、删除前」或「落盘后、记账前」误删同路径新副本。
    private func storeAndRecordStored(
        sqliteURL: URL,
        meta: TrainingSetMetaItem,
        leaseId: String
    ) throws -> TrainingSetFile {
        if let publicationPort = cache as? any CachePublicationPort {
            let sha256 = try Self.computeStreamingSha256(of: sqliteURL)
            return try publicationPort.publishDownload(
                sqliteURL: sqliteURL,
                meta: meta,
                leaseId: leaseId,
                contentSha256: sha256
            )
        }
        return try cacheOwnershipLock.withLock {
            let file = try cache.store(downloadedZip: sqliteURL, meta: meta)
            try journal.upsert(
                trainingSetId: meta.id,
                leaseId: leaseId,
                state: .stored,
                sqliteLocalPath: file.localURL.path,
                contentHash: meta.contentHash,
                lastError: nil
            )
            return file
        }
    }

    private func retractOrDeleteRejected(
        trainingSetId: Int,
        leaseId: String,
        logicalFilename: String,
        schemaVersion: Int,
        expectedSha256: String?,
        sqliteLocalPath: String?,
        lastError: String
    ) {
        if let publicationPort = cache as? any CachePublicationPort {
            try? publicationPort.retractRejectedLease(
                trainingSetId: trainingSetId,
                leaseId: leaseId,
                logicalFilename: logicalFilename,
                schemaVersion: schemaVersion,
                expectedSha256: expectedSha256,
                lastError: lastError
            )
            return
        }
        deleteCachedFileIfUnowned(trainingSetId: trainingSetId, sqliteLocalPath: sqliteLocalPath)
    }

    private static func computeStreamingSha256(of fileURL: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw AppError.trainingSet(.fileNotFound)
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        var totalBytes: Int64 = 0
        do {
            while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 64 * 1024) }),
                  !chunk.isEmpty {
                hasher.update(data: chunk)
                totalBytes += Int64(chunk.count)
            }
        } catch {
            throw AppError.persistence(.ioError("sha256_read_failed"))
        }
        guard totalBytes > 0 else {
            throw AppError.persistence(.dbCorrupted)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func resolveTargetForRetract(row: AcceptanceJournalRow) -> (filename: String, schemaVersion: Int) {
        if let fname = row.logicalFilename, !fname.isEmpty {
            return (fname, row.schemaVersion ?? TRAINING_SET_SCHEMA_VERSION)
        }
        if let path = row.sqliteLocalPath, !path.isEmpty {
            let last = URL(fileURLWithPath: path).lastPathComponent
            let parts = last.components(separatedBy: "__")
            if parts.count >= 3, parts[1].hasPrefix("v"), let ver = Int(parts[1].dropFirst()), ver >= 2 {
                return (parts.dropFirst(2).joined(separator: "__"), ver)
            }
            if parts.count >= 2 {
                return (parts.dropFirst().joined(separator: "__"), row.schemaVersion ?? 2)
            }
        }
        return ("", row.schemaVersion ?? TRAINING_SET_SCHEMA_VERSION)
    }

    /// 仅当目标缓存路径已知且无任何存活 lease 占有同一 `(trainingSetId, sqliteLocalPath)` 时，才删除该副本。
    /// fail-safe：路径缺失或任一 owning-state 读失败 → 不删（宁留有效文件不误删同 tid 其它代次）。
    private func deleteCachedFileIfUnowned(trainingSetId: Int, sqliteLocalPath: String?) {
        guard let normalizedTarget = Self.normalizedLocalPath(sqliteLocalPath) else {
            return   // 路径缺失 → 无法定位精确副本，保守跳过
        }
        cacheOwnershipLock.withLock {
            let owningStates: [P2JournalState] = [.stored, .confirmPending, .confirmed]
            for state in owningStates {
                guard let rows = try? journal.listByState(state) else {
                    return   // journal 读失败 → fail-safe 不删
                }
                if rows.contains(where: {
                    $0.trainingSetId == trainingSetId
                        && Self.normalizedLocalPath($0.sqliteLocalPath) == normalizedTarget
                }) {
                    return   // 该路径仍被某存活 lease 占有 → 跳过删除（跨 lease 保护，13a-R2）
                }
            }
            if let file = cache.listAvailable().first(where: {
                $0.id == trainingSetId && Self.normalizedLocalPath($0.localURL.path) == normalizedTarget
            }) {
                try? cache.delete(file)
            }
        }
    }

    // MARK: - confirm 子状态机（run + retry 共用）

    private enum ConfirmOutcome { case confirmed; case rejected(AppError); case pending(AppError) }

    /// 先标 confirmPending（状态机要求 + 崩溃安全），再调 confirm。
    /// 成功 → confirmed；409/404 → rejected；其余 → 停留 confirmPending。
    private func attemptConfirm(trainingSetId: Int, leaseId: String,
                                sqliteLocalPath: String?) async -> ConfirmOutcome {
        let usesPublicationPort = cache is any CachePublicationPort
        try? journal.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: .confirmPending,
                            sqliteLocalPath: usesPublicationPort ? nil : sqliteLocalPath,
                            contentHash: nil, lastError: nil)
        do {
            try await api.confirmTrainingSet(id: trainingSetId, leaseId: leaseId)
            try? journal.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: .confirmed,
                                sqliteLocalPath: usesPublicationPort ? nil : sqliteLocalPath,
                                contentHash: nil, lastError: nil)
            return .confirmed
        } catch {
            let e = Self.asAppError(error)
            switch e {
            case .network(.leaseExpired), .network(.leaseNotFound):
                if !usesPublicationPort {
                    try? journal.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: .rejected,
                                        sqliteLocalPath: nil, contentHash: nil, lastError: e.userMessage)
                }
                return .rejected(e)
            default:
                return .pending(e)   // 停留 confirmPending；本地文件保留
            }
        }
    }

    /// 边界翻译：上游协议已 throws AppError；DefaultAPIClient 协作取消重抛 CancellationError → 标 P2 内部。
    private static func asAppError(_ error: Error) -> AppError {
        if let e = error as? AppError { return e }
        if error is CancellationError { return .internalError(module: "P2", detail: "cancelled") }
        return .internalError(module: "P2", detail: "unexpected")
    }
}

// MARK: - runBatchDetailed 协作取消与进度编排辅助

private extension DownloadAcceptanceRunner {
    enum Step1DetailedResult {
        case downloaded(URL)
        case failed(AppError)
        case cancelled
    }

    enum StoreDetailedResult {
        case stored(file: TrainingSetFile, tempURLs: [URL])
        case failed(AppError)
        case cancelled
    }

    func runDetailed(meta: TrainingSetMetaItem, leaseId: String) async -> DetailedAcceptanceOutcome {
        let zipURL: URL
        switch await downloadForDetailed(id: meta.id) {
        case .downloaded(let url):
            zipURL = url
        case .failed(let error):
            return .failed(error)
        case .cancelled:
            return .cancelled
        }

        switch prepareAndStoreForDetailed(meta: meta, leaseId: leaseId, zipURL: zipURL) {
        case .stored(let file, let tempURLs):
            return await confirmStoredForDetailed(file: file, meta: meta, leaseId: leaseId, tempURLs: tempURLs)
        case .failed(let error):
            return .failed(error)
        case .cancelled:
            return .cancelled
        }
    }

    func downloadForDetailed(id: Int) async -> Step1DetailedResult {
        if Task.isCancelled { return .cancelled }
        do {
            let zipURL = try await api.downloadTrainingSet(id: id)
            if Task.isCancelled {
                cleaner.cleanup(tempURLs: [zipURL])
                return .cancelled
            }
            return .downloaded(zipURL)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed(Self.asAppError(error))
        }
    }

    func prepareAndStoreForDetailed(
        meta: TrainingSetMetaItem,
        leaseId: String,
        zipURL: URL
    ) -> StoreDetailedResult {
        var tempURLs: [URL] = [zipURL]
        do {
            try journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .downloaded,
                               sqliteLocalPath: nil, contentHash: nil, lastError: nil)
            try Task.checkCancellation()

            try integrity.verify(zipURL: zipURL, expectedCRC32Hex: meta.contentHash)
            try journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .crcOK,
                               sqliteLocalPath: nil, contentHash: nil, lastError: nil)
            try Task.checkCancellation()

            let sqliteURL = try extractor.extract(zipURL: zipURL)
            tempURLs.append(sqliteURL.deletingLastPathComponent())
            try journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .unzipped,
                               sqliteLocalPath: nil, contentHash: nil, lastError: nil)
            try Task.checkCancellation()

            try verifyDatabaseAndData(sqliteURL: sqliteURL, meta: meta, leaseId: leaseId)
            try Task.checkCancellation()

            // Step 6 不可逆提交点：sqlite 原子落盘后绝不因取消删除
            let file = try storeAndRecordStored(sqliteURL: sqliteURL, meta: meta, leaseId: leaseId)
            return .stored(file: file, tempURLs: tempURLs)
        } catch is CancellationError {
            try? journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .rejected,
                                sqliteLocalPath: nil, contentHash: nil, lastError: "cancelled")
            cleaner.cleanup(tempURLs: tempURLs)
            return .cancelled
        } catch {
            let appErr = Self.asAppError(error)
            try? journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .rejected,
                                sqliteLocalPath: nil, contentHash: nil, lastError: appErr.userMessage)
            cleaner.cleanup(tempURLs: tempURLs)
            return .failed(appErr)
        }
    }

    func verifyDatabaseAndData(sqliteURL: URL, meta: TrainingSetMetaItem, leaseId: String) throws {
        let reader = try openAndVerifyForLease(sqliteURL: sqliteURL, meta: meta)
        defer { reader.close() }
        try journal.upsert(trainingSetId: meta.id, leaseId: leaseId, state: .dbVerified,
                           sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try Task.checkCancellation()
        try dataVerifier.verifyNonEmpty(reader: reader)
    }

    private func openAndVerifyForLease(sqliteURL: URL, meta: TrainingSetMetaItem) throws -> TrainingSetReader {
        guard SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(meta.schemaVersion) else {
            throw AppError.trainingSet(.versionMismatch(
                expected: TRAINING_SET_SCHEMA_VERSION,
                got: meta.schemaVersion
            ))
        }
        let reader = try dbFactory.openAndVerify(
            file: sqliteURL,
            expectedSchemaVersion: meta.schemaVersion
        )
        guard reader.schemaVersion == meta.schemaVersion else {
            reader.close()
            throw AppError.trainingSet(.versionMismatch(
                expected: meta.schemaVersion,
                got: reader.schemaVersion
            ))
        }
        return reader
    }

    func confirmStoredForDetailed(
        file: TrainingSetFile,
        meta: TrainingSetMetaItem,
        leaseId: String,
        tempURLs: [URL]
    ) async -> DetailedAcceptanceOutcome {
        let outcome = await attemptConfirm(
            trainingSetId: meta.id,
            leaseId: leaseId,
            sqliteLocalPath: file.localURL.path
        )
        cleaner.cleanup(tempURLs: tempURLs)
        switch outcome {
        case .confirmed:
            return .confirmed(file)
        case .rejected(let error):
            retractOrDeleteRejected(
                trainingSetId: meta.id,
                leaseId: leaseId,
                logicalFilename: file.filename,
                schemaVersion: file.schemaVersion,
                expectedSha256: file.contentSha256,
                sqliteLocalPath: file.localURL.path,
                lastError: error.userMessage
            )
            return .failed(error)
        case .pending(let error):
            return .pendingConfirmation(file, error)
        }
    }
}
