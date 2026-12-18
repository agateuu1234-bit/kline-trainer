import Foundation
import KlineTrainerContracts

/// 选读一体缓存租约 Reader（仅在 `KlineTrainerPersistence` 模块内部实现）。
/// 对外经 `CacheLeaseProviding` 以 `any TrainingSetReader` 暴露，在 `close()` 或 `deinit` 时
/// 释放 `DefaultFileSystemCacheManager` 的活跃租约计数并触发延迟清理/容量收敛。
internal final class LeasedTrainingSetReader: TrainingSetReader, @unchecked Sendable {
    private let underlying: any TrainingSetReader
    private let cacheManager: DefaultFileSystemCacheManager
    let contentSha256: String
    let file: TrainingSetFile
    private let lock = NSLock()
    private var released = false

    init(
        underlying: any TrainingSetReader,
        cacheManager: DefaultFileSystemCacheManager,
        contentSha256: String,
        file: TrainingSetFile
    ) {
        self.underlying = underlying
        self.cacheManager = cacheManager
        self.contentSha256 = contentSha256
        self.file = file
    }

    var schemaVersion: Int { underlying.schemaVersion }

    func loadMeta() throws -> TrainingSetMeta {
        try underlying.loadMeta()
    }

    func loadAllCandles() throws -> [Period: [KLineCandle]] {
        try underlying.loadAllCandles()
    }

    func close() {
        let shouldRelease: Bool
        lock.lock()
        if released {
            shouldRelease = false
        } else {
            released = true
            shouldRelease = true
        }
        lock.unlock()
        guard shouldRelease else { return }
        underlying.close()
        cacheManager.releaseReaderLease(sha256: contentSha256, synchronous: true)
    }

    deinit {
        let shouldRelease: Bool
        lock.lock()
        if released {
            shouldRelease = false
        } else {
            released = true
            shouldRelease = true
        }
        lock.unlock()
        guard shouldRelease else { return }
        underlying.close()
        cacheManager.releaseReaderLease(sha256: contentSha256, synchronous: false)
    }
}
