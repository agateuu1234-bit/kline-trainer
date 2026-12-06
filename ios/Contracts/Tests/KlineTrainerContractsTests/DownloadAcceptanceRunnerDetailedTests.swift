import Testing
import Foundation
@testable import KlineTrainerContracts

// MARK: - Task 4 测试专用替身（自包含，支持异步挂起与协作取消）

private final class FakeDownloadAPIClient: APIClient, @unchecked Sendable {
    typealias DownloadHandler = @Sendable (Int) async throws -> URL
    typealias ConfirmHandler = @Sendable (Int, String) async throws -> Void

    private let lock = NSLock()
    private let downloadHandler: DownloadHandler
    private let confirmHandler: ConfirmHandler
    private var _downloadCalls: [Int] = []
    private var _confirmCalls: [(id: Int, leaseId: String)] = []

    init(
        downloadHandler: @escaping DownloadHandler = { id in
            URL(fileURLWithPath: "/tmp/ZipExtract-detailed/dl-\(id).zip")
        },
        confirmHandler: @escaping ConfirmHandler = { _, _ in }
    ) {
        self.downloadHandler = downloadHandler
        self.confirmHandler = confirmHandler
    }

    func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
        throw AppError.internalError(module: "test", detail: "reserve_unused")
    }

    func downloadTrainingSet(id: Int) async throws -> URL {
        lock.withLock { _downloadCalls.append(id) }
        return try await downloadHandler(id)
    }

    func confirmTrainingSet(id: Int, leaseId: String) async throws {
        lock.withLock { _confirmCalls.append((id, leaseId)) }
        try await confirmHandler(id, leaseId)
    }

    var downloadCalls: [Int] { lock.withLock { _downloadCalls } }
    var confirmCalls: [(id: Int, leaseId: String)] { lock.withLock { _confirmCalls } }
}

private final class StubDetailedReader: TrainingSetReader, @unchecked Sendable {
    let schemaVersion: Int
    private let lock = NSLock()
    private var _closed = false

    init(schemaVersion: Int = TRAINING_SET_SCHEMA_VERSION) {
        self.schemaVersion = schemaVersion
    }

    func loadMeta() throws -> TrainingSetMeta {
        TrainingSetMeta(stockCode: "000001", stockName: "平安银行", startDatetime: 1, endDatetime: 1)
    }

    func loadAllCandles() throws -> [Period: [KLineCandle]] { [:] }

    func close() { lock.withLock { _closed = true } }
    var closed: Bool { lock.withLock { _closed } }
}

private final class StubDetailedDBFactory: TrainingSetDBFactory, @unchecked Sendable {
    private let error: AppError?

    init(error: AppError? = nil) { self.error = error }

    func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader {
        if let error { throw error }
        return StubDetailedReader(schemaVersion: expectedSchemaVersion)
    }
}

private final class HookedZipIntegrityVerifier: ZipIntegrityVerifying, @unchecked Sendable {
    private let onVerify: @Sendable (URL, String) throws -> Void

    init(_ onVerify: @escaping @Sendable (URL, String) throws -> Void) {
        self.onVerify = onVerify
    }

    func verify(zipURL: URL, expectedCRC32Hex: String) throws {
        try onVerify(zipURL, expectedCRC32Hex)
    }
}

private final class TaskCancelHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var _task: Task<[DetailedAcceptanceOutcome], Never>?

    func set(_ task: Task<[DetailedAcceptanceOutcome], Never>) {
        lock.withLock { _task = task }
    }

    func cancel() {
        lock.withLock { _task }?.cancel()
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _updates: [DownloadBatchProgressUpdate] = []

    func record(_ update: DownloadBatchProgressUpdate) {
        lock.withLock { _updates.append(update) }
    }

    var updates: [DownloadBatchProgressUpdate] { lock.withLock { _updates } }
}

// MARK: - Suite

@Suite("P2 DownloadAcceptanceRunner.runBatchDetailed")
struct DownloadAcceptanceRunnerDetailedTests {

    private func makeMeta(id: Int, contentHash: String = "deadbeef") -> TrainingSetMetaItem {
        TrainingSetMetaItem(
            id: id,
            stockCode: "000001",
            stockName: "平安银行",
            filename: "set\(id).zip",
            schemaVersion: TRAINING_SET_SCHEMA_VERSION,
            contentHash: contentHash
        )
    }

    private func makeLease(ids: [Int], leaseId: String = "lease-detailed") -> LeaseResponse {
        LeaseResponse(
            leaseId: leaseId,
            expiresAt: "2026-12-31T00:00:00Z",
            sets: ids.map { makeMeta(id: $0) }
        )
    }

    private func makeRunner(
        api: any APIClient = FakeDownloadAPIClient(),
        cache: CacheManager = InMemoryCacheManager(),
        journal: AcceptanceJournalDAO = InMemoryAcceptanceJournalDAO(),
        dbFactory: TrainingSetDBFactory = StubDetailedDBFactory(),
        integrity: ZipIntegrityVerifying = FakeZipIntegrityVerifier(),
        extractor: ZipExtracting = FakeZipExtractor(returnURL: URL(fileURLWithPath: "/tmp/ZipExtract-detailed/item.sqlite")),
        dataVerifier: TrainingSetDataVerifying = FakeTrainingSetDataVerifier(),
        cleaner: DownloadAcceptanceCleaning = FakeDownloadAcceptanceCleaner()
    ) -> DownloadAcceptanceRunner {
        DownloadAcceptanceRunner(
            api: api,
            cache: cache,
            dbFactory: dbFactory,
            journal: journal,
            integrity: integrity,
            extractor: extractor,
            dataVerifier: dataVerifier,
            cleaner: cleaner
        )
    }

    // 1. 正常全批回调顺序
    @Test func runBatchDetailed_happyPath_emitsOrderedPreAndPostProgress_returnsAllConfirmed() async throws {
        let api = FakeDownloadAPIClient()
        let cache = InMemoryCacheManager()
        let journal = InMemoryAcceptanceJournalDAO()
        let recorder = ProgressRecorder()
        let runner = makeRunner(api: api, cache: cache, journal: journal)

        let outcomes = await runner.runBatchDetailed(lease: makeLease(ids: [1, 2, 3])) { update in
            recorder.record(update)
        }

        #expect(outcomes.count == 3)
        let confirmedIds: [Int?] = outcomes.map { outcome in
            if case .confirmed(let file) = outcome { return file.id }
            return nil
        }
        #expect(confirmedIds == [1, 2, 3])
        #expect(cache.listAvailable().map(\.id).sorted() == [1, 2, 3])
        #expect(api.downloadCalls == [1, 2, 3])
        #expect(api.confirmCalls.map(\.id) == [1, 2, 3])

        let updates = recorder.updates
        #expect(updates.count == 6)

        #expect(updates[0] == DownloadBatchProgressUpdate(
            completedCount: 0, totalCount: 3, currentItemLabel: "set1.zip", latestOutcome: nil
        ))
        #expect(updates[1].completedCount == 1)
        #expect(updates[1].totalCount == 3)
        #expect(updates[1].currentItemLabel == "set1.zip")
        if case .confirmed(let f1) = updates[1].latestOutcome {
            #expect(f1.id == 1)
        } else {
            Issue.record("expected .confirmed for item 1, got \(String(describing: updates[1].latestOutcome))")
        }

        #expect(updates[2] == DownloadBatchProgressUpdate(
            completedCount: 1, totalCount: 3, currentItemLabel: "set2.zip", latestOutcome: nil
        ))
        #expect(updates[3].completedCount == 2)
        #expect(updates[3].currentItemLabel == "set2.zip")
        if case .confirmed(let f2) = updates[3].latestOutcome {
            #expect(f2.id == 2)
        } else {
            Issue.record("expected .confirmed for item 2, got \(String(describing: updates[3].latestOutcome))")
        }

        #expect(updates[4] == DownloadBatchProgressUpdate(
            completedCount: 2, totalCount: 3, currentItemLabel: "set3.zip", latestOutcome: nil
        ))
        #expect(updates[5].completedCount == 3)
        #expect(updates[5].currentItemLabel == "set3.zip")
        if case .confirmed(let f3) = updates[5].latestOutcome {
            #expect(f3.id == 3)
        } else {
            Issue.record("expected .confirmed for item 3, got \(String(describing: updates[5].latestOutcome))")
        }
    }

    // 2. 协作取消点 1（项间取消）
    @Test func runBatchDetailed_cancelBetweenItems_skipsRemainingDownloads_preservesConfirmedFile() async throws {
        let cancelHandle = TaskCancelHandle()
        let api = FakeDownloadAPIClient()
        let cache = InMemoryCacheManager()
        let journal = InMemoryAcceptanceJournalDAO()
        let recorder = ProgressRecorder()
        let runner = makeRunner(api: api, cache: cache, journal: journal)

        let task = Task {
            await runner.runBatchDetailed(lease: makeLease(ids: [1, 2, 3])) { update in
                recorder.record(update)
                if update.completedCount == 1, update.latestOutcome != nil {
                    cancelHandle.cancel()
                }
            }
        }
        cancelHandle.set(task)
        let outcomes = await task.value

        #expect(outcomes.count == 3)
        if case .confirmed(let file1) = outcomes[0] {
            #expect(file1.id == 1)
        } else {
            Issue.record("expected outcomes[0] == .confirmed(1), got \(outcomes[0])")
        }
        #expect(outcomes[1] == .cancelled)
        #expect(outcomes[2] == .cancelled)

        #expect(api.downloadCalls == [1])
        #expect(api.confirmCalls.map(\.id) == [1])
        #expect(cache.listAvailable().map(\.id) == [1])
        #expect(recorder.updates.count == 2)
    }

    // 3a. 协作取消点 2（Step 1 下载抛出 CancellationError）
    @Test func runBatchDetailed_cancelDuringStep1Download_returnsCancelledWithoutFailedOrCacheWrite() async throws {
        let cancelHandle = TaskCancelHandle()
        let api = FakeDownloadAPIClient(
            downloadHandler: { id in
                if id == 2 {
                    cancelHandle.cancel()
                    try await Task.sleep(nanoseconds: 50_000_000)
                    throw CancellationError()
                }
                return URL(fileURLWithPath: "/tmp/ZipExtract-detailed/dl-\(id).zip")
            }
        )
        let cache = InMemoryCacheManager()
        let journal = InMemoryAcceptanceJournalDAO()
        let cleaner = FakeDownloadAcceptanceCleaner()
        let runner = makeRunner(api: api, cache: cache, journal: journal, cleaner: cleaner)

        let task = Task {
            await runner.runBatchDetailed(lease: makeLease(ids: [1, 2, 3])) { _ in }
        }
        cancelHandle.set(task)
        let outcomes = await task.value

        #expect(outcomes.count == 3)
        if case .confirmed(let file1) = outcomes[0] {
            #expect(file1.id == 1)
        } else {
            Issue.record("expected outcomes[0] == .confirmed(1), got \(outcomes[0])")
        }
        #expect(outcomes[1] == .cancelled)
        #expect(outcomes[2] == .cancelled)

        #expect(api.downloadCalls == [1, 2])
        #expect(cache.listAvailable().map(\.id) == [1])
        #expect(try journal.listByState(.confirmed).map(\.trainingSetId) == [1])
        #expect(try journal.listByState(.rejected).isEmpty)
    }

    // 3b. 协作取消点 2（Step 2 CRC 前后检测到取消 → 清理 tempURLs，journal 标记 .rejected(lastError: "cancelled")，不写入 cache）
    @Test func runBatchDetailed_cancelBeforeStep2CRC_cleansTemp_marksJournalRejectedCancelled_keepsItem1() async throws {
        let cancelHandle = TaskCancelHandle()
        let api = FakeDownloadAPIClient()
        let cache = InMemoryCacheManager()
        let journal = InMemoryAcceptanceJournalDAO()
        let cleaner = FakeDownloadAcceptanceCleaner()
        let integrity = HookedZipIntegrityVerifier { zipURL, _ in
            if zipURL.lastPathComponent == "dl-2.zip" {
                cancelHandle.cancel()
            }
        }
        let runner = makeRunner(
            api: api,
            cache: cache,
            journal: journal,
            integrity: integrity,
            cleaner: cleaner
        )

        let task = Task {
            await runner.runBatchDetailed(lease: makeLease(ids: [1, 2])) { _ in }
        }
        cancelHandle.set(task)
        let outcomes = await task.value

        #expect(outcomes.count == 2)
        if case .confirmed(let file1) = outcomes[0] {
            #expect(file1.id == 1)
        } else {
            Issue.record("expected outcomes[0] == .confirmed(1), got \(outcomes[0])")
        }
        #expect(outcomes[1] == .cancelled)

        #expect(cache.listAvailable().map(\.id) == [1])
        #expect(cleaner.cleanedURLs().map(\.path).contains("/tmp/ZipExtract-detailed/dl-2.zip"))
        let rejected = try journal.listByState(.rejected)
        #expect(rejected.count == 1)
        #expect(rejected[0].trainingSetId == 2)
        #expect(rejected[0].lastError == "cancelled")
    }

    // 4. Review Focus #3（Step 6 不可逆提交点后取消）
    @Test func runBatchDetailed_cancelAfterStep6CacheStore_keepsCachedFile_staysConfirmPending_neverDeletes() async throws {
        let cancelHandle = TaskCancelHandle()
        let api = FakeDownloadAPIClient(
            confirmHandler: { id, _ in
                if id == 1 {
                    cancelHandle.cancel()
                    throw CancellationError()
                }
            }
        )
        let cache = InMemoryCacheManager()
        let journal = InMemoryAcceptanceJournalDAO()
        let cleaner = FakeDownloadAcceptanceCleaner()
        let runner = makeRunner(api: api, cache: cache, journal: journal, cleaner: cleaner)

        let task = Task {
            await runner.runBatchDetailed(lease: makeLease(ids: [1, 2])) { _ in }
        }
        cancelHandle.set(task)
        let outcomes = await task.value

        #expect(outcomes.count == 2)
        if case .pendingConfirmation(let file1, let err) = outcomes[0] {
            #expect(file1.id == 1)
            #expect(err == .internalError(module: "P2", detail: "cancelled"))
        } else {
            Issue.record("expected outcomes[0] == .pendingConfirmation, got \(outcomes[0])")
        }
        #expect(outcomes[1] == .cancelled)

        #expect(cache.listAvailable().contains(where: { $0.id == 1 }))
        #expect(cache.deletedFilenames.isEmpty)
        #expect(try journal.listByState(.confirmPending).map(\.trainingSetId) == [1])
        #expect(try journal.listByState(.rejected).isEmpty)
        #expect(api.downloadCalls == [1])
    }

    // 补充边界：空 lease 返回空数组且无回调
    @Test func runBatchDetailed_emptyLease_returnsEmpty_noProgressUpdates() async {
        let recorder = ProgressRecorder()
        let runner = makeRunner()

        let outcomes = await runner.runBatchDetailed(lease: makeLease(ids: [])) { update in
            recorder.record(update)
        }

        #expect(outcomes.isEmpty)
        #expect(recorder.updates.isEmpty)
    }

    // 补充边界：Step 7 confirm 返回 409/404 走 .failed 且清掉本地 cache 文件；非取消错误按 .failed 返回
    @Test func runBatchDetailed_confirm409_returnsFailedAndDeletesCachedFile() async throws {
        let api = FakeDownloadAPIClient(
            confirmHandler: { _, _ in throw AppError.network(.leaseExpired) }
        )
        let cache = InMemoryCacheManager()
        let journal = InMemoryAcceptanceJournalDAO()
        let runner = makeRunner(api: api, cache: cache, journal: journal)

        let outcomes = await runner.runBatchDetailed(lease: makeLease(ids: [7])) { _ in }

        #expect(outcomes == [.failed(.network(.leaseExpired))])
        #expect(cache.listAvailable().isEmpty)
        #expect(try journal.listByState(.rejected).count == 1)
    }

    // 补充边界：单项非取消失败（如 CRC 失败）返回 .failed 并继续处理后续项
    @Test func runBatchDetailed_nonCancelFailureOnItem1_returnsFailedAndContinuesBatch() async throws {
        let integrity = HookedZipIntegrityVerifier { zipURL, _ in
            if zipURL.lastPathComponent == "dl-1.zip" {
                throw AppError.trainingSet(.crcFailed)
            }
        }
        let cache = InMemoryCacheManager()
        let journal = InMemoryAcceptanceJournalDAO()
        let runner = makeRunner(cache: cache, journal: journal, integrity: integrity)

        let outcomes = await runner.runBatchDetailed(lease: makeLease(ids: [1, 2])) { _ in }

        #expect(outcomes.count == 2)
        #expect(outcomes[0] == .failed(.trainingSet(.crcFailed)))
        if case .confirmed(let file2) = outcomes[1] {
            #expect(file2.id == 2)
        } else {
            Issue.record("expected outcomes[1] == .confirmed(2), got \(outcomes[1])")
        }
        #expect(cache.listAvailable().map(\.id) == [2])
        #expect(try journal.listByState(.rejected).map(\.trainingSetId) == [1])
        #expect(try journal.listByState(.confirmed).map(\.trainingSetId) == [2])
    }
}
