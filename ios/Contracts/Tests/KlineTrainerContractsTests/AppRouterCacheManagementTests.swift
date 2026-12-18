import Foundation
import Testing
@testable import KlineTrainerContracts

@MainActor
@Suite("AppRouter Cache Management & Inspection")
struct AppRouterCacheManagementTests {

    private final class TrackingReader: TrainingSetReader, @unchecked Sendable {
        private let metaResult: Result<TrainingSetMeta, AppError>
        private let onClose: @Sendable () -> Void

        init(metaResult: Result<TrainingSetMeta, AppError>, onClose: @escaping @Sendable () -> Void) {
            self.metaResult = metaResult
            self.onClose = onClose
        }

        func loadMeta() throws -> TrainingSetMeta {
            try metaResult.get()
        }

        func loadAllCandles() throws -> [Period: [KLineCandle]] {
            [:]
        }

        func close() {
            onClose()
        }
    }

    private final class InspectTestDBFactory: TrainingSetDBFactory, @unchecked Sendable {
        private let lock = NSLock()
        private let openFailures: Set<String>
        private let metaFailures: Set<String>
        private let meta: TrainingSetMeta
        private var _closeCount = 0

        var closeCount: Int {
            lock.lock(); defer { lock.unlock() }
            return _closeCount
        }

        init(meta: TrainingSetMeta, openFailures: Set<String> = [], metaFailures: Set<String> = []) {
            self.meta = meta
            self.openFailures = openFailures
            self.metaFailures = metaFailures
        }

        func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader {
            let name = file.lastPathComponent
            if openFailures.contains(name) {
                throw AppError.persistence(.dbCorrupted)
            }
            let result: Result<TrainingSetMeta, AppError> = metaFailures.contains(name)
                ? .failure(.persistence(.dbCorrupted))
                : .success(meta)
            return TrackingReader(metaResult: result) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self._closeCount += 1
                self.lock.unlock()
            }
        }
    }

    private struct ThrowingReplayRepository: PendingReplayRepository {
        func saveReplay(_: PendingReplay) throws {}
        func loadReplay() throws -> PendingReplay? { nil }
        func loadReplaySlotInfo() throws -> ReplaySlotInfo? { throw AppError.persistence(.dbCorrupted) }
        func clearReplay() throws {}
        func clearReplay(ifRecordId: Int64) throws {}
    }

    private struct Fixture {
        let router: AppRouter
        let coordinator: TrainingSessionCoordinator
        let pending: InMemoryPendingTrainingRepository
        let pendingReplay: InMemoryPendingReplayRepository
        let cache: InMemoryCacheManager
        let tempDir: URL
        let files: [TrainingSetFile]
    }

    private static func makeTempFile(in dir: URL, id: Int, filename: String, byteCount: Int) throws -> TrainingSetFile {
        let url = dir.appendingPathComponent(filename)
        try Data(repeating: 0x41, count: byteCount).write(to: url)
        return TrainingSetFile(
            id: id,
            filename: filename,
            localURL: url,
            schemaVersion: 2,
            lastAccessedAt: Int64(100 + id),
            downloadedAt: Int64(100 + id)
        )
    }

    private static func makePendingTraining(filename: String) -> PendingTraining {
        PendingTraining(
            trainingSetFilename: filename,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .m3,
            positionData: Data("{}".utf8),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: .initial,
            sessionKey: "session-1"
        )
    }

    private static func makePendingReplay(recordId: Int64, filename: String) -> PendingReplay {
        PendingReplay(
            recordId: recordId,
            trainingSetFilename: filename,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .m3,
            positionData: Data("{}".utf8),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: .initial
        )
    }

    private static func makeFixture(
        fileSpecs: [(id: Int, name: String, bytes: Int)] = [(1, "set1.sqlite", 2048), (2, "set2.sqlite", 4096)],
        dbFactory: (any TrainingSetDBFactory)? = nil,
        replayRepoOverride: (any PendingReplayRepository)? = nil
    ) throws -> Fixture {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("kline-cache-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let files = try fileSpecs.map { try makeTempFile(in: tempDir, id: $0.id, filename: $0.name, byteCount: $0.bytes) }
        let records = InMemoryRecordRepository()
        let pending = InMemoryPendingTrainingRepository()
        let pendingReplay = InMemoryPendingReplayRepository()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pending,
                pendingReplay: pendingReplay
            )
        )
        cache._seedForTesting(files)
        let settings = SettingsStore(settingsDAO: AppRouterTests.CapitalDAO(capital: 100_000))
        let resolvedFactory = dbFactory ?? PreviewTrainingSetDBFactory(candles: AppRouterTests.validCandles())
        let resolvedReplayRepo: any PendingReplayRepository = replayRepoOverride ?? pendingReplay
        let coordinator = TrainingSessionCoordinator(
            dbFactory: resolvedFactory,
            recordRepo: records,
            pendingRepo: pending,
            pendingReplayRepo: resolvedReplayRepo,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: InMemorySessionFinalizationPort(records: records, pending: pending),
            settingsDAO: InMemorySettingsDAO(),
            cache: cache,
            settings: settings
        )
        let runner = DownloadAcceptanceRunner(
            api: CountingAPIClient(),
            cache: cache,
            dbFactory: resolvedFactory,
            journal: InMemoryAcceptanceJournalDAO(),
            integrity: FakeZipIntegrityVerifier(),
            extractor: FakeZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: FakeDownloadAcceptanceCleaner()
        )
        let router = AppRouter(
            coordinator: coordinator,
            settings: settings,
            acceptance: runner,
            recordRepo: records,
            pendingRepo: pending,
            cache: cache
        )
        return Fixture(
            router: router,
            coordinator: coordinator,
            pending: pending,
            pendingReplay: pendingReplay,
            cache: cache,
            tempDir: tempDir,
            files: files
        )
    }

    @Test("pending_training 占用时单删拦截且清空跳过占用项并清理空闲项")
    func pendingTrainingProtectsOccupiedFile() async throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.tempDir) }
        try f.pending.savePending(Self.makePendingTraining(filename: "set1.sqlite"))
        await f.router.loadHome()
        #expect(f.router.homeContent.availableCacheCount == 2)

        let service: any CacheManagementService = f.router
        let singleOutcome = await service.deleteCachedSet(f.files[0])
        #expect(singleOutcome == .blockedByPending)
        #expect(f.cache.listAvailable().count == 2)

        let clearOutcome = await service.clearDeletableCachedSets()
        #expect(clearOutcome == CacheClearOutcome(deletedCount: 1, skippedProtectedCount: 1, failedCount: 0, freedBytes: 4096))
        #expect(f.cache.listAvailable().map(\.filename) == ["set1.sqlite"])
        #expect(f.router.homeContent.availableCacheCount == 1)
    }

    @Test("pending_replay 占用且 payload 损坏时仍保护对应缓存文件")
    func pendingReplayWithCorruptPayloadProtectsFile() async throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.tempDir) }
        try f.pendingReplay.saveReplay(Self.makePendingReplay(recordId: 42, filename: "set1.sqlite"))
        f.pendingReplay.failNextLoadReplay = .persistence(.dbCorrupted)

        #expect(f.coordinator.inspectCacheProtection() == .known(["set1.sqlite"]))
        #expect(await f.router.deleteCachedSet(f.files[0]) == .blockedByPending)

        let clearOutcome = await f.router.clearDeletableCachedSets()
        #expect(clearOutcome == CacheClearOutcome(deletedCount: 1, skippedProtectedCount: 1, failedCount: 0, freedBytes: 4096))
        #expect(f.cache.listAvailable().map(\.filename) == ["set1.sqlite"])
    }

    @Test("pendingRepo 或 pendingReplayRepo 抛错时 fail-closed 返回 .unknown 并阻止删除与清空")
    func pendingReadErrorIsFailClosed() async throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.tempDir) }

        f.pending.failNextLoadPending = .persistence(.dbCorrupted)
        #expect(f.coordinator.inspectCacheProtection() == .unknown)

        f.pending.failNextLoadPending = .persistence(.dbCorrupted)
        #expect(await f.router.deleteCachedSet(f.files[0]) == .blockedByProtectionUnknown)

        f.pending.failNextLoadPending = .persistence(.dbCorrupted)
        let clearOutcome = await f.router.clearDeletableCachedSets()
        #expect(clearOutcome == CacheClearOutcome(deletedCount: 0, skippedProtectedCount: 2, failedCount: 0, freedBytes: 0))
        #expect(f.cache.listAvailable().count == 2)

        let fReplayErr = try Self.makeFixture(replayRepoOverride: ThrowingReplayRepository())
        defer { try? FileManager.default.removeItem(at: fReplayErr.tempDir) }
        #expect(fReplayErr.coordinator.inspectCacheProtection() == .unknown)
        #expect(await fReplayErr.router.deleteCachedSet(fReplayErr.files[0]) == .blockedByProtectionUnknown)
    }

    @Test("inspectCachedItems 正常读元数据，单文件损坏仅降级该项且必关 reader")
    func inspectCachedItemsDegradesSingleCorruptFileOnly() async throws {
        let meta = TrainingSetMeta(
            stockCode: "600519",
            stockName: "贵州茅台",
            startDatetime: 1_704_124_800,
            endDatetime: 1_710_432_000
        )
        let factory = InspectTestDBFactory(
            meta: meta,
            openFailures: ["bad.sqlite"],
            metaFailures: ["meta_fail.sqlite"]
        )
        let specs = [
            (id: 1, name: "good.sqlite", bytes: 2048),
            (id: 2, name: "bad.sqlite", bytes: 1024),
            (id: 3, name: "meta_fail.sqlite", bytes: 512)
        ]
        let f = try Self.makeFixture(fileSpecs: specs, dbFactory: factory)
        defer { try? FileManager.default.removeItem(at: f.tempDir) }
        try f.pending.savePending(Self.makePendingTraining(filename: "good.sqlite"))

        guard let shanghai = TimeZone(secondsFromGMT: 8 * 3600) else {
            Issue.record("TimeZone initialization failed")
            return
        }
        let result = await f.coordinator.inspectCachedItems(timeZone: shanghai)
        #expect(result.protection == .known(["good.sqlite"]))
        #expect(result.items.count == 3)
        #expect(factory.closeCount == 2)

        let byName = Dictionary(uniqueKeysWithValues: result.items.map { ($0.file.filename, $0) })
        let good = try #require(byName["good.sqlite"])
        #expect(good.isReadable == true)
        #expect(good.stockName == "贵州茅台")
        #expect(good.stockCode == "600519")
        #expect(good.dateRangeText == "2024-01-02 → 2024-03-15")
        #expect(good.sizeBytes == 2048)
        #expect(good.isProtectedByPending == true)

        let bad = try #require(byName["bad.sqlite"])
        #expect(bad.isReadable == false)
        #expect(bad.stockName == "bad.sqlite")
        #expect(bad.dateRangeText == "文件待校验")
        #expect(bad.sizeBytes == 1024)
        #expect(bad.isProtectedByPending == false)

        let metaFail = try #require(byName["meta_fail.sqlite"])
        #expect(metaFail.isReadable == false)
        #expect(metaFail.stockName == "meta_fail.sqlite")
        #expect(metaFail.dateRangeText == "文件待校验")
    }

    @Test("活跃训练态拦截单删与清空全部")
    func activeTrainingBlocksDeleteAndClear() async throws {
        let f = try Self.makeFixture(fileSpecs: [(1, "set1.sqlite", 2048)])
        defer { try? FileManager.default.removeItem(at: f.tempDir) }
        await f.router.startTraining()
        #expect(f.router.activeTraining != nil)

        #expect(await f.router.deleteCachedSet(f.files[0]) == .blockedByActiveTraining)
        let clearOutcome = await f.router.clearDeletableCachedSets()
        #expect(clearOutcome == CacheClearOutcome(
            deletedCount: 0,
            skippedProtectedCount: 0,
            failedCount: 0,
            freedBytes: 0,
            blockedByActiveTraining: true
        ))
        #expect(f.cache.listAvailable().count == 1)
    }

    @Test("空闲缓存删除成功返回释放字节数并刷新 homeContent.availableCacheCount")
    func deleteIdleCachedSetRefreshesHomeCount() async throws {
        let f = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: f.tempDir) }
        await f.router.loadHome()
        #expect(f.router.homeContent.availableCacheCount == 2)

        let outcome = await f.router.deleteCachedSet(f.files[0])
        #expect(outcome == .deleted(freedBytes: 2048))
        #expect(f.router.homeContent.availableCacheCount == 1)
        #expect(f.router.homeContent.cachePillText == "1 组可用")
    }

    @Test("同文件名 v2/v3 共存时，删除保护按 (filename, schemaVersion) 精确隔离")
    func protectionIsScopedByFilenameAndSchemaVersion() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cache-gen-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let v2URL = dir.appendingPathComponent("1__shared.sqlite")
        let v3URL = dir.appendingPathComponent("1__v3__shared.sqlite")
        try Data(repeating: 0x11, count: 1024).write(to: v2URL)
        try Data(repeating: 0x22, count: 2048).write(to: v3URL)

        let fV2 = TrainingSetFile(id: 1, filename: "shared.sqlite", localURL: v2URL, schemaVersion: 2, lastAccessedAt: 10, downloadedAt: 10)
        let fV3 = TrainingSetFile(id: 1, filename: "shared.sqlite", localURL: v3URL, schemaVersion: 3, lastAccessedAt: 20, downloadedAt: 20)

        let pendingRepo = InMemoryPendingTrainingRepository()
        let replayRepo = InMemoryPendingReplayRepository()
        let cache = InMemoryCacheManager(
            pendingOwnerVerifier: RepositoryBackedPendingSlotVerifier(
                pendingTraining: pendingRepo,
                pendingReplay: replayRepo
            )
        )
        cache._seedForTesting([fV2, fV3])
        let recordRepo = InMemoryRecordRepository()
        let port = InMemorySessionFinalizationPort(records: recordRepo, pending: pendingRepo)
        let settings = SettingsStore(settingsDAO: AppRouterTests.CapitalDAO(capital: 100_000))
        let factory = PreviewTrainingSetDBFactory(candles: [:])
        let coord = TrainingSessionCoordinator(
            dbFactory: factory,
            recordRepo: recordRepo,
            pendingRepo: pendingRepo,
            pendingReplayRepo: replayRepo,
            reviewArchiveRepo: InMemoryReviewArchiveRepository(),
            finalization: port,
            settingsDAO: InMemorySettingsDAO(),
            cache: cache,
            settings: settings
        )
        let runner = DownloadAcceptanceRunner(
            api: CountingAPIClient(),
            cache: cache,
            dbFactory: factory,
            journal: InMemoryAcceptanceJournalDAO(),
            integrity: FakeZipIntegrityVerifier(),
            extractor: FakeZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: FakeDownloadAcceptanceCleaner()
        )
        let router = AppRouter(
            coordinator: coord,
            settings: settings,
            acceptance: runner,
            recordRepo: recordRepo,
            pendingRepo: pendingRepo,
            cache: cache
        )

        let pendingV3 = PendingTraining(
            trainingSetFilename: "shared.sqlite",
            trainingSetSchemaVersion: 3,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: Data("{}".utf8),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: .initial,
            sessionKey: "sk-v3"
        )
        try pendingRepo.savePending(pendingV3)

        let (items, protection) = await router.loadCacheInventory()
        #expect(protection == .known(["shared.sqlite"]))
        let v2Item = try #require(items.first(where: { $0.file.schemaVersion == 2 }))
        let v3Item = try #require(items.first(where: { $0.file.schemaVersion == 3 }))
        #expect(v2Item.isProtectedByPending == false)
        #expect(v3Item.isProtectedByPending == true)

        #expect(await router.deleteCachedSet(fV3) == .blockedByPending)
        let clearOutcome = await router.clearDeletableCachedSets()
        #expect(clearOutcome == CacheClearOutcome(deletedCount: 1, skippedProtectedCount: 1, failedCount: 0, freedBytes: 1024))
        #expect(cache.listAvailable().map(\.schemaVersion) == [3])
    }
}
