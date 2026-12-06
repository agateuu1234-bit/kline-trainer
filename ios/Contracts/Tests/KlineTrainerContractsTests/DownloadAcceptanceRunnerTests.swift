import Testing
import Foundation
@testable import KlineTrainerContracts

// MARK: - 测试本地 helper（仅本套件用，不进 Sources 公共 fake 面）

/// 可配置 APIClient 替身：download 返回固定 URL 或抛错；confirm 按序列 / 默认值决定成功/抛错。
private final class FakeAPIClient: APIClient, @unchecked Sendable {
    private let lock = NSLock()
    private let _download: Result<URL, AppError>
    private var _confirmSeq: [AppError?]          // 按调用顺序消费；nil = 成功
    private let _confirmDefault: AppError?         // 序列耗尽后的默认
    private var _downloadCalls: [Int] = []
    private var _confirmCalls: [(id: Int, leaseId: String)] = []

    init(download: Result<URL, AppError> = .success(URL(fileURLWithPath: "/tmp/ZipExtract-test/dl.zip")),
         confirmError: AppError? = nil,
         confirmSequence: [AppError?] = []) {
        _download = download
        _confirmDefault = confirmError
        _confirmSeq = confirmSequence
    }

    func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
        throw AppError.internalError(module: "test", detail: "reserve_unused")
    }
    func downloadTrainingSet(id: Int) async throws -> URL {
        let r = lock.withLock { () -> Result<URL, AppError> in
            _downloadCalls.append(id)
            return _download
        }
        switch r { case .success(let u): return u; case .failure(let e): throw e }
    }
    func confirmTrainingSet(id: Int, leaseId: String) async throws {
        let err = lock.withLock { () -> AppError? in
            _confirmCalls.append((id, leaseId))
            return _confirmSeq.isEmpty ? _confirmDefault : _confirmSeq.removeFirst()
        }
        if let err { throw err }
    }
    var confirmCallCount: Int { lock.withLock { _confirmCalls.count } }
    var downloadCallCount: Int { lock.withLock { _downloadCalls.count } }
}

/// 包装 InMemory，仅对指定 state 的 listByState 抛错——测 ownership-guard 的 fail-safe 分支
/// （重试列表建立读 .stored/.confirmPending 仍走 inner，故能跑到删除决策；helper 查 throwState 时抛）。
private final class ThrowOnStateJournal: AcceptanceJournalDAO, @unchecked Sendable {
    let inner = InMemoryAcceptanceJournalDAO()
    private let throwState: P2JournalState
    init(throwOn: P2JournalState) { throwState = throwOn }
    func upsert(trainingSetId: Int, leaseId: String, state: P2JournalState,
                sqliteLocalPath: String?, contentHash: String?, lastError: String?) throws {
        try inner.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: state,
                         sqliteLocalPath: sqliteLocalPath, contentHash: contentHash, lastError: lastError)
    }
    func listByState(_ state: P2JournalState) throws -> [AcceptanceJournalRow] {
        if state == throwState { throw AppError.persistence(.dbCorrupted) }
        return try inner.listByState(state)
    }
    func deleteByIdLease(trainingSetId: Int, leaseId: String) throws {
        try inner.deleteByIdLease(trainingSetId: trainingSetId, leaseId: leaseId)
    }
}

/// 模拟遗留或异常无 sqliteLocalPath 的 .confirmPending 行：验证拒收时保守跳过删除而不误伤同 tid 缓存。
private final class NilPathStubJournalDAO: AcceptanceJournalDAO, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [AcceptanceJournalRow]
    init(initial: [AcceptanceJournalRow]) { self.rows = initial }
    func upsert(trainingSetId: Int, leaseId: String, state: P2JournalState,
                sqliteLocalPath: String?, contentHash: String?, lastError: String?) throws {
        lock.withLock {
            if let idx = rows.firstIndex(where: { $0.trainingSetId == trainingSetId && $0.leaseId == leaseId }) {
                let old = rows[idx]
                rows[idx] = AcceptanceJournalRow(
                    id: old.id, trainingSetId: trainingSetId, leaseId: leaseId,
                    state: state, stateEnteredAt: old.stateEnteredAt,
                    lastError: lastError ?? old.lastError,
                    sqliteLocalPath: sqliteLocalPath ?? old.sqliteLocalPath,
                    contentHash: contentHash ?? old.contentHash)
            }
        }
    }
    func listByState(_ state: P2JournalState) throws -> [AcceptanceJournalRow] {
        lock.withLock { rows.filter { $0.state == state } }
    }
    func deleteByIdLease(trainingSetId: Int, leaseId: String) throws {
        lock.withLock { rows.removeAll { $0.trainingSetId == trainingSetId && $0.leaseId == leaseId } }
    }
}

/// 极简 reader：dataVerifier 是 fake 会忽略它；唯一观测点是 close() 是否被调用。
private final class StubReader: TrainingSetReader, @unchecked Sendable {
    let schemaVersion: Int
    private let lock = NSLock()
    private var _closed = false
    init(schemaVersion: Int = TRAINING_SET_SCHEMA_VERSION) {
        self.schemaVersion = schemaVersion
    }
    func loadMeta() throws -> TrainingSetMeta {
        TrainingSetMeta(stockCode: "T", stockName: "T", startDatetime: 1, endDatetime: 1)
    }
    func loadAllCandles() throws -> [Period: [KLineCandle]] { [:] }
    func close() { lock.withLock { _closed = true } }
    var closed: Bool { lock.withLock { _closed } }
}

/// 可配置 factory：成功返回可观测 StubReader；或抛注入错误（测 .versionMismatch 分支）。
private final class StubDBFactory: TrainingSetDBFactory, @unchecked Sendable {
    private let error: AppError?
    private let lock = NSLock()
    private var _lastReader: StubReader?
    private var _lastExpectedVersion: Int?
    init(error: AppError? = nil) { self.error = error }
    func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader {
        lock.withLock { _lastExpectedVersion = expectedSchemaVersion }
        if let error { throw error }
        let r = StubReader(schemaVersion: expectedSchemaVersion)
        lock.withLock { _lastReader = r }
        return r
    }
    var lastReader: StubReader? { lock.withLock { _lastReader } }
    var lastExpectedVersion: Int? { lock.withLock { _lastExpectedVersion } }
}

/// 包装 InMemoryAcceptanceJournalDAO，额外记录所有「未抛错的 upsert 意图」状态序列，
/// 用于断言 runner 的状态推进顺序（含 stored→confirmPending→confirmed 的中间态）。
private final class RecordingJournalDAO: AcceptanceJournalDAO, @unchecked Sendable {
    let inner = InMemoryAcceptanceJournalDAO()
    private let lock = NSLock()
    private var _seq: [P2JournalState] = []
    func upsert(trainingSetId: Int, leaseId: String, state: P2JournalState,
                sqliteLocalPath: String?, contentHash: String?, lastError: String?) throws {
        try inner.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: state,
                         sqliteLocalPath: sqliteLocalPath, contentHash: contentHash, lastError: lastError)
        lock.withLock { _seq.append(state) }
    }
    func listByState(_ state: P2JournalState) throws -> [AcceptanceJournalRow] { try inner.listByState(state) }
    func deleteByIdLease(trainingSetId: Int, leaseId: String) throws {
        try inner.deleteByIdLease(trainingSetId: trainingSetId, leaseId: leaseId)
    }
    var sequence: [P2JournalState] { lock.withLock { _seq } }
}

/// integrity 抛 CancellationError 的替身（测 asAppError 取消映射分支）。
private struct CancellingIntegrity: ZipIntegrityVerifying {
    func verify(zipURL: URL, expectedCRC32Hex: String) throws { throw CancellationError() }
}

/// 让 id 越小睡越久（越晚完成）——用于验证 runBatch 按输入序而非完成序返回。
private final class DelayedDownloadAPIClient: APIClient, @unchecked Sendable {
    private let downloadURL: URL
    private let unitNanos: UInt64
    init(downloadURL: URL = URL(fileURLWithPath: "/tmp/ZipExtract-d/x.sqlite"),
         unitNanos: UInt64 = 20_000_000) {  // 20ms
        self.downloadURL = downloadURL; self.unitNanos = unitNanos
    }
    func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
        throw AppError.internalError(module: "test", detail: "unused")
    }
    func downloadTrainingSet(id: Int) async throws -> URL {
        // 低 id 睡更久：id=1 睡 3*unit，id=2 睡 2*unit，id=3 睡 1*unit（假设 ids 1...N）
        try? await Task.sleep(nanoseconds: unitNanos * UInt64(max(1, 5 - id)))
        return downloadURL
    }
    func confirmTrainingSet(id: Int, leaseId: String) async throws {}  // 成功
}

/// store 固定抛错的 cache 替身（测 step 6 失败）。其它方法 no-op。
private final class ThrowingStoreCache: CacheManager, @unchecked Sendable {
    private let error: AppError
    init(error: AppError) { self.error = error }
    func listAvailable() -> [TrainingSetFile] { [] }
    func pickRandom() -> TrainingSetFile? { nil }
    func store(downloadedZip: URL, meta: TrainingSetMetaItem) throws -> TrainingSetFile { throw error }
    func touch(_: TrainingSetFile) {}
    func delete(_: TrainingSetFile) throws {}
}

/// 线程安全的锁持有探测器：记录临界区回调时的持锁状态与单调加锁代数，
/// 确定性证明多步操作发生在同一次未释放的 `OwnershipLock.withLock` 周期内。
private final class OwnershipLockProbe: @unchecked Sendable {
    struct Snapshot: Equatable {
        let isHeld: Bool
        let acquisitionCount: UInt64
    }

    private let lock = NSLock()
    private var targetLock: OwnershipLock?
    private var armedOwnershipScan = false

    private(set) var storeSnapshots: [Snapshot] = []
    private(set) var storedUpsertSnapshots: [Snapshot] = []
    private(set) var confirmSnapshots: [Snapshot] = []
    private(set) var scanStoredSnapshots: [Snapshot] = []
    private(set) var scanConfirmPendingSnapshots: [Snapshot] = []
    private(set) var scanConfirmedSnapshots: [Snapshot] = []
    private(set) var scanListAvailableSnapshots: [Snapshot] = []
    private(set) var deleteSnapshots: [Snapshot] = []

    func attach(_ lock: OwnershipLock) {
        self.lock.withLock { targetLock = lock }
    }

    func detach() {
        lock.withLock {
            targetLock = nil
            armedOwnershipScan = false
        }
    }

    func armOwnershipScan() {
        lock.withLock { armedOwnershipScan = true }
    }

    private func capture() -> Snapshot? {
        let target = lock.withLock { targetLock }
        guard let target else { return nil }
        let inspected = target.inspectForTesting()
        return Snapshot(isHeld: inspected.isHeld, acquisitionCount: inspected.acquisitionCount)
    }

    func recordStore() {
        guard let snap = capture() else { return }
        lock.withLock { storeSnapshots.append(snap) }
    }

    func recordUpsert(state: P2JournalState, leaseId: String) {
        guard let snap = capture() else { return }
        lock.withLock {
            if state == .stored {
                storedUpsertSnapshots.append(snap)
            }
            // `.rejected` 写入紧接在 attemptConfirm 失败之后、deleteCachedFileIfUnowned 进入锁之前
            if state == .rejected, leaseId == "leaseOld" {
                armedOwnershipScan = true
            }
        }
    }

    func recordConfirm() {
        guard let snap = capture() else { return }
        lock.withLock { confirmSnapshots.append(snap) }
    }

    func recordListByState(_ state: P2JournalState) {
        guard let snap = capture() else { return }
        lock.withLock {
            guard armedOwnershipScan else { return }
            switch state {
            case .stored: scanStoredSnapshots.append(snap)
            case .confirmPending: scanConfirmPendingSnapshots.append(snap)
            case .confirmed: scanConfirmedSnapshots.append(snap)
            default: break
            }
        }
    }

    func recordListAvailable() {
        guard let snap = capture() else { return }
        lock.withLock {
            guard armedOwnershipScan else { return }
            scanListAvailableSnapshots.append(snap)
        }
    }

    func recordDelete() {
        guard let snap = capture() else { return }
        lock.withLock { deleteSnapshots.append(snap) }
    }
}

/// 按 `(id, schemaVersion)` 映射同一确定路径，并记录 store / delete 顺序，用于并发交错测试。
private final class SamePathRecordingCacheManager: CacheManager, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: TrainingSetFile] = [:]
    private var ops: [String] = []
    private var onStore: (@Sendable () -> Void)?
    var probe: OwnershipLockProbe?

    func setOnStore(_ handler: (@Sendable () -> Void)?) {
        lock.withLock { onStore = handler }
    }

    func deterministicPath(id: Int, schemaVersion: Int) -> String {
        "/tmp/cache-race-\(id)/generations/v\(schemaVersion)/\(id)__v\(schemaVersion)__set\(id).sqlite"
    }

    func listAvailable() -> [TrainingSetFile] {
        probe?.recordListAvailable()
        return lock.withLock { Array(files.values) }
    }

    func pickRandom() -> TrainingSetFile? {
        lock.withLock { files.values.first }
    }

    func store(downloadedZip: URL, meta: TrainingSetMetaItem) throws -> TrainingSetFile {
        probe?.recordStore()
        let path = deterministicPath(id: meta.id, schemaVersion: meta.schemaVersion)
        let file = TrainingSetFile(
            id: meta.id,
            filename: "set\(meta.id).sqlite",
            localURL: URL(fileURLWithPath: path),
            schemaVersion: meta.schemaVersion,
            lastAccessedAt: 100,
            downloadedAt: 100
        )
        let callback: (@Sendable () -> Void)? = lock.withLock {
            files[path] = file
            ops.append("store:\(meta.id):v\(meta.schemaVersion)")
            return onStore
        }
        callback?()
        return file
    }

    func touch(_: TrainingSetFile) {}

    func delete(_ file: TrainingSetFile) throws {
        probe?.recordDelete()
        lock.withLock {
            let path = URL(fileURLWithPath: file.localURL.path).standardizedFileURL.resolvingSymlinksInPath().path
            files.removeValue(forKey: path)
            ops.append("delete:\(file.id):v\(file.schemaVersion)")
        }
    }

    var operations: [String] { lock.withLock { ops } }
}

/// 协调旧租约清理与新租约入库的确定性交错窗口（全 rendezvous semaphore，零 timed sleep）。
private final class InterleavingOwnershipJournalDAO: AcceptanceJournalDAO, @unchecked Sendable {
    let inner = InMemoryAcceptanceJournalDAO()
    private let lock = NSLock()
    private var armedScanPause = false
    private var _enteredBeforeStore = false
    private let scanReachedConfirmed = DispatchSemaphore(value: 0)
    private let replacementEnteredBeforeStore = DispatchSemaphore(value: 0)
    private let rejectedRecorded = DispatchSemaphore(value: 0)
    var probe: OwnershipLockProbe?

    func armScanPause() {
        lock.withLock {
            armedScanPause = true
            _enteredBeforeStore = false
        }
    }

    func waitForConfirmedScan() -> Bool {
        scanReachedConfirmed.wait(timeout: .now() + .seconds(5)) == .success
    }

    func signalReplacementAboutToStore() {
        replacementEnteredBeforeStore.signal()
    }

    func waitForRejectedRecorded() -> Bool {
        rejectedRecorded.wait(timeout: .now() + .seconds(5)) == .success
    }

    var enteredBeforeStore: Bool { lock.withLock { _enteredBeforeStore } }

    func upsert(trainingSetId: Int, leaseId: String, state: P2JournalState,
                sqliteLocalPath: String?, contentHash: String?, lastError: String?) throws {
        probe?.recordUpsert(state: state, leaseId: leaseId)
        try inner.upsert(trainingSetId: trainingSetId, leaseId: leaseId, state: state,
                         sqliteLocalPath: sqliteLocalPath, contentHash: contentHash, lastError: lastError)
        if state == .rejected, leaseId == "leaseOld" {
            rejectedRecorded.signal()
        }
    }

    func listByState(_ state: P2JournalState) throws -> [AcceptanceJournalRow] {
        probe?.recordListByState(state)
        if state == .confirmed {
            let shouldPause: Bool = lock.withLock {
                let flag = armedScanPause
                armedScanPause = false
                return flag
            }
            if shouldPause {
                scanReachedConfirmed.signal()
                let entered = replacementEnteredBeforeStore.wait(timeout: .now() + .seconds(5)) == .success
                lock.withLock { _enteredBeforeStore = entered }
            }
        }
        return try inner.listByState(state)
    }

    func deleteByIdLease(trainingSetId: Int, leaseId: String) throws {
        try inner.deleteByIdLease(trainingSetId: trainingSetId, leaseId: leaseId)
    }
}

/// verifyNonEmpty 进入后等待信号，确保 replacement 恰好在旧租约进入 ownership scan 后才尝试提交。
private final class GatedDataVerifier: TrainingSetDataVerifying, @unchecked Sendable {
    private let onEnterAndWait: @Sendable () -> Void
    init(onEnterAndWait: @escaping @Sendable () -> Void) {
        self.onEnterAndWait = onEnterAndWait
    }
    func verifyNonEmpty(reader: TrainingSetReader) throws {
        onEnterAndWait()
    }
}

/// 按 leaseId 分派 confirm 结果，并支持并发钩子与锁状态探针。
private final class LeaseRoutingAPIClient: APIClient, @unchecked Sendable {
    private let downloadURL: URL
    private let confirmByLease: @Sendable (String) -> AppError?
    private let beforeConfirm: (@Sendable (String) -> Void)?
    var probe: OwnershipLockProbe?

    init(downloadURL: URL = URL(fileURLWithPath: "/tmp/ZipExtract-route/dl.zip"),
         beforeConfirm: (@Sendable (String) -> Void)? = nil,
         confirmByLease: @escaping @Sendable (String) -> AppError?) {
        self.downloadURL = downloadURL
        self.beforeConfirm = beforeConfirm
        self.confirmByLease = confirmByLease
    }
    func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
        throw AppError.internalError(module: "test", detail: "unused")
    }
    func downloadTrainingSet(id: Int) async throws -> URL { downloadURL }
    func confirmTrainingSet(id: Int, leaseId: String) async throws {
        beforeConfirm?(leaseId)
        probe?.recordConfirm()
        if let err = confirmByLease(leaseId) { throw err }
    }
}

// MARK: - 共享构造 helper

private func makeMeta(id: Int = 1, schemaVersion: Int = TRAINING_SET_SCHEMA_VERSION, contentHash: String = "deadbeef") -> TrainingSetMetaItem {
    TrainingSetMetaItem(id: id, stockCode: "000001", stockName: "平安银行",
                        filename: "set\(id).zip", schemaVersion: schemaVersion, contentHash: contentHash)
}

@Suite("P2 DownloadAcceptanceRunner")
struct DownloadAcceptanceRunnerTests {

    @Test func constructs_withAllFakes_compilesAsSendable() {
        let runner = DownloadAcceptanceRunner(
            api: FakeAPIClient(),
            cache: InMemoryCacheManager(),
            dbFactory: StubDBFactory(),
            journal: InMemoryAcceptanceJournalDAO(),
            integrity: FakeZipIntegrityVerifier(),
            extractor: FakeZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: FakeDownloadAcceptanceCleaner())
        let _: any Sendable = runner   // 编译期断言 Sendable
    }

    /// 构造一个除指定失败点外全成功的 runner。
    private func makeRunner(
        api: any APIClient = FakeAPIClient(),
        cache: CacheManager = InMemoryCacheManager(),
        journal: AcceptanceJournalDAO = InMemoryAcceptanceJournalDAO(),
        factory: TrainingSetDBFactory = StubDBFactory(),
        integrity: ZipIntegrityVerifying = FakeZipIntegrityVerifier(),
        extractor: ZipExtracting = FakeZipExtractor(returnURL: URL(fileURLWithPath: "/tmp/ZipExtract-y/x.sqlite")),
        dataVerifier: TrainingSetDataVerifying = FakeTrainingSetDataVerifier(),
        cleaner: DownloadAcceptanceCleaning = FakeDownloadAcceptanceCleaner()
    ) -> DownloadAcceptanceRunner {
        DownloadAcceptanceRunner(api: api, cache: cache, dbFactory: factory, journal: journal,
                                 integrity: integrity, extractor: extractor,
                                 dataVerifier: dataVerifier, cleaner: cleaner)
    }

    @Test func run_happyPath_returnsConfirmed_walksFullStateMachine() async throws {
        let meta = makeMeta(id: 7, contentHash: "0badf00d")
        let api = FakeAPIClient(confirmError: nil)               // confirm 成功
        let cache = InMemoryCacheManager()
        let journal = RecordingJournalDAO()
        let cleaner = FakeDownloadAcceptanceCleaner()
        let factory = StubDBFactory()
        let runner = DownloadAcceptanceRunner(
            api: api, cache: cache, dbFactory: factory, journal: journal,
            integrity: FakeZipIntegrityVerifier(),
            extractor: FakeZipExtractor(returnURL: URL(fileURLWithPath: "/tmp/ZipExtract-x/set7.sqlite")),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: cleaner)

        let result = await runner.run(meta: meta, leaseId: "11111111-1111-1111-1111-111111111111")

        // 1) 返回 confirmed + file 落在 cache
        guard case .confirmed(let file) = result else {
            Issue.record("expected .confirmed, got \(result)"); return
        }
        #expect(file.id == 7)
        #expect(cache.listAvailable().contains(where: { $0.id == 7 }))

        // 2) 状态推进顺序（含中间态；stored→confirmed 必经 confirmPending）
        #expect(journal.sequence == [.downloaded, .crcOK, .unzipped, .dbVerified, .stored, .confirmPending, .confirmed])

        // 3) 最终 applied 状态 = confirmed（1 行）
        #expect(try journal.listByState(.confirmed).count == 1)
        #expect(try journal.listByState(.stored).isEmpty)

        // 4) reader 已关闭；expectedSchemaVersion 传共享常量
        #expect(factory.lastReader?.closed == true)
        #expect(factory.lastExpectedVersion == TRAINING_SET_SCHEMA_VERSION)

        // 5) temp 已清理（下载 zip + 解压临时目录），cache 副本不在清理列表
        let cleaned = cleaner.cleanedURLs().map(\.path)
        #expect(cleaned.contains("/tmp/ZipExtract-test/dl.zip"))
        #expect(cleaned.contains("/tmp/ZipExtract-x"))   // = sqlite.deletingLastPathComponent()
    }

    @Test func run_downloadFails_rejected_noJournalRow() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cleaner = FakeDownloadAcceptanceCleaner()
        let runner = makeRunner(api: FakeAPIClient(download: .failure(.network(.offline))),
                                journal: journal, cleaner: cleaner)
        let result = await runner.run(meta: makeMeta(), leaseId: "lease")
        #expect(result == .rejected(.network(.offline)))
        // 无 journal 行（download 完成前不写）
        for s in P2JournalState.allCases { #expect(try journal.listByState(s).isEmpty) }
        // download 未成功 → 无 temp 可清
        #expect(cleaner.cleanedURLs().isEmpty)
    }

    @Test func run_crcFails_rejected_journalRejected_cleaned() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cleaner = FakeDownloadAcceptanceCleaner()
        let runner = makeRunner(journal: journal,
                                integrity: FakeZipIntegrityVerifier(throwing: .trainingSet(.crcFailed)),
                                cleaner: cleaner)
        let result = await runner.run(meta: makeMeta(), leaseId: "lease")
        #expect(result == .rejected(.trainingSet(.crcFailed)))
        #expect(try journal.listByState(.rejected).count == 1)
        #expect(cleaner.cleanedURLs().map(\.path).contains("/tmp/ZipExtract-test/dl.zip"))
    }

    @Test func run_extractFails_rejected_journalRejected() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cleaner = FakeDownloadAcceptanceCleaner()
        let runner = makeRunner(journal: journal,
                                extractor: FakeZipExtractor(throwing: .trainingSet(.unzipFailed)),
                                cleaner: cleaner)
        let result = await runner.run(meta: makeMeta(), leaseId: "lease")
        #expect(result == .rejected(.trainingSet(.unzipFailed)))
        #expect(try journal.listByState(.rejected).count == 1)
        #expect(cleaner.cleanedURLs().map(\.path).contains("/tmp/ZipExtract-test/dl.zip"))
    }

    @Test func run_openVerifyFails_rejected_versionMismatch() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let runner = makeRunner(journal: journal,
                                factory: StubDBFactory(error: .trainingSet(.versionMismatch(expected: 1, got: 2))))
        let result = await runner.run(meta: makeMeta(), leaseId: "lease")
        #expect(result == .rejected(.trainingSet(.versionMismatch(expected: 1, got: 2))))
        #expect(try journal.listByState(.rejected).count == 1)
    }

    @Test func run_verifyNonEmptyFails_rejected_emptyData_readerClosed() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let factory = StubDBFactory()
        let runner = makeRunner(journal: journal, factory: factory,
                                dataVerifier: FakeTrainingSetDataVerifier(throwing: .trainingSet(.emptyData)))
        let result = await runner.run(meta: makeMeta(), leaseId: "lease")
        #expect(result == .rejected(.trainingSet(.emptyData)))
        #expect(try journal.listByState(.rejected).count == 1)
        #expect(factory.lastReader?.closed == true)   // 失败路径也关闭 reader
    }

    @Test func run_cacheStoreFails_rejected_persistence() async throws {
        // 用抛错 cache：自定义一个只在 store 抛 diskFull 的替身
        let journal = InMemoryAcceptanceJournalDAO()
        let runner = makeRunner(cache: ThrowingStoreCache(error: .persistence(.diskFull)), journal: journal)
        let result = await runner.run(meta: makeMeta(), leaseId: "lease")
        #expect(result == .rejected(.persistence(.diskFull)))
        #expect(try journal.listByState(.rejected).count == 1)
        #expect(try journal.listByState(.stored).isEmpty)
    }

    @Test func run_confirm409_rejected_deletesLocalFile() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseExpired)),
                                cache: cache, journal: journal)
        let result = await runner.run(meta: makeMeta(id: 3), leaseId: "lease")
        #expect(result == .rejected(.network(.leaseExpired)))
        #expect(try journal.listByState(.rejected).count == 1)
        #expect(cache.listAvailable().contains(where: { $0.id == 3 }) == false)  // 本地副本已删
    }

    @Test func run_confirm404_rejected_deletesLocalFile() async throws {
        let cache = InMemoryCacheManager()
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseNotFound)), cache: cache)
        let result = await runner.run(meta: makeMeta(id: 4), leaseId: "lease")
        #expect(result == .rejected(.network(.leaseNotFound)))
        #expect(cache.listAvailable().contains(where: { $0.id == 4 }) == false)
    }

    @Test func run_confirmNetworkUncertain_rejected_butKeepsFileAndPending() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.timeout)),
                                cache: cache, journal: journal)
        let result = await runner.run(meta: makeMeta(id: 5), leaseId: "lease")
        #expect(result == .rejected(.network(.timeout)))
        // 文件保留 + journal 停 confirmPending（待启动重试）
        #expect(cache.listAvailable().contains(where: { $0.id == 5 }))
        #expect(try journal.listByState(.confirmPending).count == 1)
        #expect(try journal.listByState(.rejected).isEmpty)
    }

    @Test func run_confirmServerError5xx_keepsFileAndPending() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.serverError(code: 503))),
                                cache: cache, journal: journal)
        let result = await runner.run(meta: makeMeta(id: 6), leaseId: "lease")
        #expect(result == .rejected(.network(.serverError(code: 503))))
        #expect(cache.listAvailable().contains(where: { $0.id == 6 }))   // 5xx 非 409/404 → 保留
        #expect(try journal.listByState(.confirmPending).count == 1)
    }

    @Test func run_cancellationError_mappedToInternalP2() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let runner = makeRunner(journal: journal, integrity: CancellingIntegrity())
        let result = await runner.run(meta: makeMeta(), leaseId: "lease")
        #expect(result == .rejected(.internalError(module: "P2", detail: "cancelled")))
        #expect(try journal.listByState(.rejected).count == 1)
    }

    // MARK: - Task 5: retryPendingConfirmations

    /// 直接在 journal 灌一条已 stored 的行（绕过 run，模拟「上次运行落盘后崩溃」）。
    private func seedStored(_ journal: AcceptanceJournalDAO, id: Int, leaseId: String,
                           path: String, hash: String = "0badf00d") throws {
        // 状态机要求顺序推进 downloaded→crcOK→unzipped→dbVerified→stored；
        // 少灌任一步，InMemoryAcceptanceJournalDAO 会因非法 transition 抛 AppError.internalError。
        try journal.upsert(trainingSetId: id, leaseId: leaseId, state: .downloaded,
                           sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try journal.upsert(trainingSetId: id, leaseId: leaseId, state: .crcOK,
                           sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try journal.upsert(trainingSetId: id, leaseId: leaseId, state: .unzipped,
                           sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try journal.upsert(trainingSetId: id, leaseId: leaseId, state: .dbVerified,
                           sqliteLocalPath: nil, contentHash: nil, lastError: nil)
        try journal.upsert(trainingSetId: id, leaseId: leaseId, state: .stored,
                           sqliteLocalPath: path, contentHash: hash, lastError: nil)
    }

    @Test func retry_storedRow_confirmSuccess_becomesConfirmed() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        try seedStored(journal, id: 1, leaseId: "L1", path: "/tmp/a.sqlite")
        let runner = makeRunner(api: FakeAPIClient(confirmError: nil), journal: journal)
        await runner.retryPendingConfirmations()
        #expect(try journal.listByState(.confirmed).count == 1)
        #expect(try journal.listByState(.stored).isEmpty)
    }

    @Test func retry_storedRow_confirmSuccess_confirmedAndFileRetained() async throws {
        // spec §P2 L1835 验收 case 1：stored 后 kill → 启动 confirmed + 本地 sqlite 保留
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        // 模拟「上次 store 完成后崩溃」：cache 有文件 + journal = stored
        let file = try cache.store(downloadedZip: URL(fileURLWithPath: "/tmp/s.sqlite"), meta: makeMeta(id: 1))
        try seedStored(journal, id: 1, leaseId: "L1", path: file.localURL.path)
        let runner = makeRunner(api: FakeAPIClient(confirmError: nil), cache: cache, journal: journal)
        await runner.retryPendingConfirmations()
        #expect(try journal.listByState(.confirmed).count == 1)         // 推进到 confirmed
        #expect(cache.listAvailable().contains(where: { $0.id == 1 }))  // sqlite 保留（未被删）
    }

    @Test func retry_confirmPendingRow_confirmSuccess_becomesConfirmed() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        try seedStored(journal, id: 2, leaseId: "L2", path: "/tmp/b.sqlite")
        try journal.upsert(trainingSetId: 2, leaseId: "L2", state: .confirmPending,
                           sqliteLocalPath: "/tmp/b.sqlite", contentHash: nil, lastError: nil)
        let runner = makeRunner(api: FakeAPIClient(confirmError: nil), journal: journal)
        await runner.retryPendingConfirmations()
        #expect(try journal.listByState(.confirmed).count == 1)
    }

    @Test func retry_scansBothStoredAndConfirmPending() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        try seedStored(journal, id: 1, leaseId: "L1", path: "/tmp/1.sqlite")          // stored
        try seedStored(journal, id: 2, leaseId: "L2", path: "/tmp/2.sqlite")
        try journal.upsert(trainingSetId: 2, leaseId: "L2", state: .confirmPending,
                           sqliteLocalPath: "/tmp/2.sqlite", contentHash: nil, lastError: nil)  // confirmPending
        let runner = makeRunner(api: FakeAPIClient(confirmError: nil), journal: journal)
        await runner.retryPendingConfirmations()
        #expect(try journal.listByState(.confirmed).count == 2)   // 两类都被扫到
    }

    @Test func retry_confirm409_rejectsAndDeletesCacheFile() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        // 先把文件灌进 cache（id=9，localURL 与 journal.sqliteLocalPath 同路径）
        _ = try cache.store(downloadedZip: URL(fileURLWithPath: "/tmp/9.sqlite"), meta: makeMeta(id: 9))
        try seedStored(journal, id: 9, leaseId: "L9", path: "/tmp/9.sqlite")
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseNotFound)),
                                cache: cache, journal: journal)
        await runner.retryPendingConfirmations()
        #expect(try journal.listByState(.rejected).count == 1)
        #expect(cache.listAvailable().contains(where: { $0.id == 9 }) == false)  // 本地副本已删
    }

    @Test func retry_confirmNetworkUncertain_staysPending_keepsFile() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        _ = try cache.store(downloadedZip: URL(fileURLWithPath: "/tmp/8.sqlite"), meta: makeMeta(id: 8))
        try seedStored(journal, id: 8, leaseId: "L8", path: "/tmp/8.sqlite")
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.offline)),
                                cache: cache, journal: journal)
        await runner.retryPendingConfirmations()
        #expect(try journal.listByState(.confirmPending).count == 1)
        #expect(try journal.listByState(.rejected).isEmpty)
        #expect(cache.listAvailable().contains(where: { $0.id == 8 }))  // 保留
    }

    @Test func retry_emptyJournal_noCrash() async {
        let runner = makeRunner(journal: InMemoryAcceptanceJournalDAO())
        await runner.retryPendingConfirmations()   // 无行 → 安全 no-op
    }

    @Test func retry_crossLease_doesNotDeleteNewerLeaseFile() async throws {
        // 13a-R2 核心回归：旧 lease 孤儿 confirm 被拒（lease 过期），不得删掉新 lease 占有的同 tid cache 文件。
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        // 当前 cache 中 id=42 的文件 = 新 lease 重下并已确认的有效文件
        _ = try cache.store(downloadedZip: URL(fileURLWithPath: "/tmp/42.sqlite"), meta: makeMeta(id: 42))
        // 新 lease：推进到 confirmed（存活 owner，终态，不被重试扫到）
        try seedStored(journal, id: 42, leaseId: "leaseNew", path: "/tmp/42.sqlite")
        try journal.upsert(trainingSetId: 42, leaseId: "leaseNew", state: .confirmPending,
                           sqliteLocalPath: "/tmp/42.sqlite", contentHash: nil, lastError: nil)
        try journal.upsert(trainingSetId: 42, leaseId: "leaseNew", state: .confirmed,
                           sqliteLocalPath: "/tmp/42.sqlite", contentHash: nil, lastError: nil)
        // 旧 lease：停在 confirmPending（孤儿，会被重试）
        try seedStored(journal, id: 42, leaseId: "leaseOld", path: "/tmp/42.sqlite")
        try journal.upsert(trainingSetId: 42, leaseId: "leaseOld", state: .confirmPending,
                           sqliteLocalPath: "/tmp/42.sqlite", contentHash: nil, lastError: nil)
        // 重试：旧 lease confirm 因 lease 过期被服务端拒收
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseExpired)),
                                cache: cache, journal: journal)
        await runner.retryPendingConfirmations()
        // 旧 lease → rejected；新 lease 仍 confirmed；文件保留、未被删
        #expect(try journal.listByState(.rejected).count == 1)
        #expect(try journal.listByState(.confirmed).count == 1)
        #expect(cache.listAvailable().contains(where: { $0.id == 42 }))
        #expect(cache.deletedFilenames.isEmpty)
    }

    @Test func retry_twoOrphanLeasesSameTid_bothRejected_fileDeleted() async throws {
        // 收敛性：两孤儿 lease 同 tid 都被拒 → 最后一个被拒时已无 owning 行 → 文件应被删（guard 不永久泄漏）。
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        _ = try cache.store(downloadedZip: URL(fileURLWithPath: "/tmp/42.sqlite"), meta: makeMeta(id: 42))
        try seedStored(journal, id: 42, leaseId: "L1", path: "/tmp/42.sqlite")
        try journal.upsert(trainingSetId: 42, leaseId: "L1", state: .confirmPending,
                           sqliteLocalPath: "/tmp/42.sqlite", contentHash: nil, lastError: nil)
        try seedStored(journal, id: 42, leaseId: "L2", path: "/tmp/42.sqlite")
        try journal.upsert(trainingSetId: 42, leaseId: "L2", state: .confirmPending,
                           sqliteLocalPath: "/tmp/42.sqlite", contentHash: nil, lastError: nil)
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseExpired)),
                                cache: cache, journal: journal)
        await runner.retryPendingConfirmations()
        #expect(try journal.listByState(.rejected).count == 2)
        #expect(cache.listAvailable().contains(where: { $0.id == 42 }) == false)
    }

    @Test func retry_competingStoredClaim_blocksDeletion() async throws {
        // 新 lease 的 stored 行（尚未 confirmed）也算存活占有 → 旧 lease 拒收时保护该文件。
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        _ = try cache.store(downloadedZip: URL(fileURLWithPath: "/tmp/42.sqlite"), meta: makeMeta(id: 42))
        // 新 lease：stored（retryPendingConfirmations 按 `stored + pending` 拼接序迭代 → stored 行恒先于
        // confirmPending 行处理，与 listByState 的 id 排序无关；故新 lease 先被 confirm 成功 → confirmed）
        try seedStored(journal, id: 42, leaseId: "leaseNew", path: "/tmp/42.sqlite")
        // 旧 lease：confirmPending（后处理，confirm 拒收）
        try seedStored(journal, id: 42, leaseId: "leaseOld", path: "/tmp/42.sqlite")
        try journal.upsert(trainingSetId: 42, leaseId: "leaseOld", state: .confirmPending,
                           sqliteLocalPath: "/tmp/42.sqlite", contentHash: nil, lastError: nil)
        // confirm 调用序：#1 = 新 lease(stored，先处理) 成功；#2 = 旧 lease(confirmPending) 拒收
        let runner = makeRunner(
            api: FakeAPIClient(confirmSequence: [nil, .network(.leaseExpired)]),
            cache: cache, journal: journal)
        await runner.retryPendingConfirmations()
        #expect(try journal.listByState(.confirmed).count == 1)   // 新 lease confirmed
        #expect(try journal.listByState(.rejected).count == 1)     // 旧 lease rejected
        #expect(cache.listAvailable().contains(where: { $0.id == 42 }))  // 文件保留
    }

    @Test func retry_journalReadFails_failSafe_doesNotDelete() async throws {
        // fail-safe：所有权查询读失败 → 保守不删（对比单孤儿正常会删；若 helper 用 ?? [] 则会误删 → 本测试为 fail-safe killer）。
        let journal = ThrowOnStateJournal(throwOn: .confirmed)   // 重试列表读 .stored/.confirmPending 不抛；helper 查 .confirmed 时抛
        let cache = InMemoryCacheManager()
        _ = try cache.store(downloadedZip: URL(fileURLWithPath: "/tmp/9.sqlite"), meta: makeMeta(id: 9))
        try seedStored(journal, id: 9, leaseId: "L9", path: "/tmp/9.sqlite")
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseNotFound)),
                                cache: cache, journal: journal)
        await runner.retryPendingConfirmations()
        #expect(cache.listAvailable().contains(where: { $0.id == 9 }))   // 读失败 → 未删
        #expect(cache.deletedFilenames.isEmpty)
    }

    @Test func retry_crossGenerationSameTid_rejectedV3DeletesOnlyV3AndPreservesV2() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        let v2File = try cache.store(
            downloadedZip: URL(fileURLWithPath: "/tmp/42_v2.sqlite"),
            meta: makeMeta(id: 42, schemaVersion: 2))
        let v3File = try cache.store(
            downloadedZip: URL(fileURLWithPath: "/tmp/42_v3.sqlite"),
            meta: makeMeta(id: 42, schemaVersion: 3))
        // 存活 v2 lease 停在 confirmed，不能阻断孤儿 v3 的清理；反过来孤儿 v3 拒绝也不得误删 v2
        try seedStored(journal, id: 42, leaseId: "leaseV2", path: v2File.localURL.path)
        try journal.upsert(trainingSetId: 42, leaseId: "leaseV2", state: .confirmPending,
                           sqliteLocalPath: v2File.localURL.path, contentHash: nil, lastError: nil)
        try journal.upsert(trainingSetId: 42, leaseId: "leaseV2", state: .confirmed,
                           sqliteLocalPath: v2File.localURL.path, contentHash: nil, lastError: nil)
        try seedStored(journal, id: 42, leaseId: "leaseV3Old", path: v3File.localURL.path)
        try journal.upsert(trainingSetId: 42, leaseId: "leaseV3Old", state: .confirmPending,
                           sqliteLocalPath: v3File.localURL.path, contentHash: nil, lastError: nil)

        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseExpired)),
                                cache: cache, journal: journal)
        await runner.retryPendingConfirmations()

        let remaining = cache.listAvailable()
        #expect(remaining.count == 1)
        #expect(remaining[0].schemaVersion == 2)
        #expect(remaining[0].localURL.path == v2File.localURL.path)
    }

    @Test func retry_crossGenerationRejectedMissingV3_doesNotDeleteSiblingV2() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let cache = InMemoryCacheManager()
        let v2File = try cache.store(
            downloadedZip: URL(fileURLWithPath: "/tmp/42_v2_keep.sqlite"),
            meta: makeMeta(id: 42, schemaVersion: 2))
        // 孤儿 v3 的磁盘文件已不在 cache 中，但 confirm 被拒时绝不可回退按 tid 删掉 v2
        try seedStored(journal, id: 42, leaseId: "leaseV3Ghost", path: "/tmp/42_v3_gone.sqlite")
        try journal.upsert(trainingSetId: 42, leaseId: "leaseV3Ghost", state: .confirmPending,
                           sqliteLocalPath: "/tmp/42_v3_gone.sqlite", contentHash: nil, lastError: nil)

        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseNotFound)),
                                cache: cache, journal: journal)
        await runner.retryPendingConfirmations()

        #expect(cache.listAvailable().count == 1)
        #expect(cache.listAvailable()[0].localURL.path == v2File.localURL.path)
        #expect(cache.deletedFilenames.isEmpty)
    }

    @Test func retry_nilSqliteLocalPath_skipsDeletionAndPreservesSibling() async throws {
        let journal = NilPathStubJournalDAO(initial: [
            AcceptanceJournalRow(
                id: 1, trainingSetId: 77, leaseId: "leaseNilPath",
                state: .confirmPending, stateEnteredAt: 1,
                lastError: nil, sqliteLocalPath: nil, contentHash: "deadbeef")
        ])
        let cache = InMemoryCacheManager()
        _ = try cache.store(
            downloadedZip: URL(fileURLWithPath: "/tmp/77_v2.sqlite"),
            meta: makeMeta(id: 77, schemaVersion: 2))

        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseExpired)),
                                cache: cache, journal: journal)
        await runner.retryPendingConfirmations()

        #expect(try journal.listByState(.rejected).count == 1)
        #expect(cache.listAvailable().count == 1)
        #expect(cache.deletedFilenames.isEmpty)
    }

    // MARK: - Task 6: runBatch

    private func makeLease(ids: [Int], leaseId: String = "BL") -> LeaseResponse {
        LeaseResponse(leaseId: leaseId, expiresAt: "2026-12-31T00:00:00Z",
                      sets: ids.map { makeMeta(id: $0) })
    }

    @Test func runBatch_empty_returnsEmpty() async {
        let runner = makeRunner()
        let results = await runner.runBatch(lease: makeLease(ids: []))
        #expect(results.isEmpty)
    }

    @Test func runBatch_serial_resultsInInputOrder() async throws {
        let runner = makeRunner(api: FakeAPIClient(confirmError: nil))
        let results = await runner.runBatch(lease: makeLease(ids: [10, 11, 12]), concurrency: 1)
        #expect(results.count == 3)
        for r in results { if case .rejected = r { Issue.record("expected all confirmed") } }
        // 保序：confirmed file.id 与输入顺序一致
        let ids = results.map { r -> Int? in if case .confirmed(let f) = r { return f.id } else { return nil } }
        #expect(ids == [10, 11, 12])
    }

    @Test func runBatch_concurrency2_allProcessed_orderPreserved() async throws {
        let journal = InMemoryAcceptanceJournalDAO()
        let runner = makeRunner(api: FakeAPIClient(confirmError: nil), journal: journal)
        let results = await runner.runBatch(lease: makeLease(ids: [1, 2, 3, 4, 5]), concurrency: 2)
        let ids = results.map { r -> Int? in if case .confirmed(let f) = r { return f.id } else { return nil } }
        #expect(ids == [1, 2, 3, 4, 5])
        // 并发写不互相污染 journal：每个 id 各有独立 confirmed 行（R1 Low-2 修订）
        #expect(try journal.listByState(.confirmed).count == 5)
    }

    @Test func runBatch_resultsOrderedByInputNotCompletion() async throws {
        // concurrency=3 同时起跑；id=3 最先完成、id=1 最后完成。
        // 若 runBatch 按完成序返回会是 [3,2,1]；正确实现按输入序 [1,2,3]。
        let runner = makeRunner(api: DelayedDownloadAPIClient())
        let results = await runner.runBatch(lease: makeLease(ids: [1, 2, 3]), concurrency: 3)
        let ids = results.map { r -> Int? in if case .confirmed(let f) = r { return f.id } else { return nil } }
        #expect(ids == [1, 2, 3])
    }

    @Test func runBatch_zeroConcurrency_treatedAsOne() async throws {
        let runner = makeRunner(api: FakeAPIClient(confirmError: nil))
        let results = await runner.runBatch(lease: makeLease(ids: [1, 2]), concurrency: 0)
        #expect(results.count == 2)
    }

    @Test func runBatch_mixedOutcomes_orderPreserved() async throws {
        // 全部 confirm 用 leaseNotFound → 全 rejected，但仍保序、数量正确
        let runner = makeRunner(api: FakeAPIClient(confirmError: .network(.leaseNotFound)))
        let results = await runner.runBatch(lease: makeLease(ids: [20, 21]), concurrency: 1)
        #expect(results.count == 2)
        #expect(results == [.rejected(.network(.leaseNotFound)), .rejected(.network(.leaseNotFound))])
    }

    private func requireSingle<T>(
        _ items: [T],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> T {
        #expect(items.count == 1, sourceLocation: sourceLocation)
        return try #require(items.first, sourceLocation: sourceLocation)
    }

    @Test func concurrentRejectedCleanupAndReplacementStore_cleanupFirst_serializedUnderLockAndPreservesReplacement() async throws {
        let probe = OwnershipLockProbe()
        let cache = SamePathRecordingCacheManager()
        let journal = InterleavingOwnershipJournalDAO()
        let metaV3 = makeMeta(id: 42, schemaVersion: 3)

        // 先存在一个待确认的旧租约副本（attach 探针前完成种子数据预置）
        let initialFile = try cache.store(
            downloadedZip: URL(fileURLWithPath: "/tmp/42_old.sqlite"),
            meta: metaV3
        )
        try seedStored(journal.inner, id: 42, leaseId: "leaseOld", path: initialFile.localURL.path)
        try journal.upsert(
            trainingSetId: 42, leaseId: "leaseOld", state: .confirmPending,
            sqliteLocalPath: initialFile.localURL.path, contentHash: nil, lastError: nil
        )

        journal.armScanPause()
        let api = LeaseRoutingAPIClient { leaseId in
            leaseId == "leaseOld" ? .network(.leaseExpired) : nil
        }
        let dataVerifier = GatedDataVerifier {
            #expect(journal.waitForConfirmedScan())
            journal.signalReplacementAboutToStore()
        }
        let runner = makeRunner(
            api: api,
            cache: cache,
            journal: journal,
            dataVerifier: dataVerifier
        )
        probe.attach(runner.cacheOwnershipLock)
        cache.probe = probe
        journal.probe = probe
        api.probe = probe

        async let retryTask: Void = runner.retryPendingConfirmations()
        async let replacementResult = runner.run(meta: metaV3, leaseId: "leaseNew")

        await retryTask
        let result = await replacementResult
        probe.detach()

        guard case .confirmed(let confirmedFile) = result else {
            Issue.record("expected replacement lease to confirm, got \(result)")
            return
        }
        #expect(confirmedFile.id == 42)
        #expect(confirmedFile.schemaVersion == 3)
        #expect(journal.enteredBeforeStore)
        // 确定性锁代数证明：cleanup 全流程处于同一次未释放锁内，且 replacement 的 store + upsert(.stored) 处于另一次完整锁周期内
        let storeSnap = try requireSingle(probe.storeSnapshots)
        let storedUpsertSnap = try requireSingle(probe.storedUpsertSnapshots)
        #expect(storeSnap.isHeld)
        #expect(storedUpsertSnap.isHeld)
        let storeAcquisition = storeSnap.acquisitionCount
        #expect(storedUpsertSnap.acquisitionCount == storeAcquisition)

        let scanStoredSnap = try requireSingle(probe.scanStoredSnapshots)
        let scanConfirmPendingSnap = try requireSingle(probe.scanConfirmPendingSnapshots)
        let scanConfirmedSnap = try requireSingle(probe.scanConfirmedSnapshots)
        let scanListAvailableSnap = try requireSingle(probe.scanListAvailableSnapshots)
        let deleteSnap = try requireSingle(probe.deleteSnapshots)
        let cleanupAcquisition = scanStoredSnap.acquisitionCount
        for snap in [
            scanStoredSnap,
            scanConfirmPendingSnap,
            scanConfirmedSnap,
            scanListAvailableSnap,
            deleteSnap,
        ] {
            #expect(snap.isHeld)
            #expect(snap.acquisitionCount == cleanupAcquisition)
        }
        #expect(cleanupAcquisition < storeAcquisition)
        // 旧清理在锁保护下先于新副本入库完成，绝不会在 replacement store 之后误删新副本
        let cachedReplacement = try requireSingle(cache.listAvailable())
        #expect(cachedReplacement.localURL.path == confirmedFile.localURL.path)
        #expect(cache.operations == ["store:42:v3", "delete:42:v3", "store:42:v3"])
    }

    @Test func concurrentRejectedCleanupAndReplacementStore_storeFirst_cleanupSeesNewOwnerAndSkipsDelete() async throws {
        let probe = OwnershipLockProbe()
        let cache = SamePathRecordingCacheManager()
        let journal = InterleavingOwnershipJournalDAO()
        let metaV3 = makeMeta(id: 42, schemaVersion: 3)

        let initialFile = try cache.store(
            downloadedZip: URL(fileURLWithPath: "/tmp/42_old.sqlite"),
            meta: metaV3
        )
        try seedStored(journal.inner, id: 42, leaseId: "leaseOld", path: initialFile.localURL.path)
        try journal.upsert(
            trainingSetId: 42, leaseId: "leaseOld", state: .confirmPending,
            sqliteLocalPath: initialFile.localURL.path, contentHash: nil, lastError: nil
        )

        let replacementEnteredStore = DispatchSemaphore(value: 0)
        // 新租约进入 cache.store（已持 cacheOwnershipLock）后等待旧租约走到 .rejected，
        // 迫使旧租约的 deleteCachedFileIfUnowned 在锁外排队直到新租约在同一次锁内完成 journal.upsert(.stored)。
        cache.setOnStore {
            replacementEnteredStore.signal()
            #expect(journal.waitForRejectedRecorded())
        }

        let api = LeaseRoutingAPIClient(
            beforeConfirm: { leaseId in
                if leaseId == "leaseOld" {
                    #expect(replacementEnteredStore.wait(timeout: .now() + .seconds(5)) == .success)
                }
            },
            confirmByLease: { leaseId in
                leaseId == "leaseOld" ? .network(.leaseExpired) : nil
            }
        )
        let runner = makeRunner(api: api, cache: cache, journal: journal)
        probe.attach(runner.cacheOwnershipLock)
        cache.probe = probe
        journal.probe = probe
        api.probe = probe

        async let replacementResult = runner.run(meta: metaV3, leaseId: "leaseNew")
        async let retryTask: Void = runner.retryPendingConfirmations()

        await retryTask
        let result = await replacementResult
        probe.detach()

        guard case .confirmed(let confirmedFile) = result else {
            Issue.record("expected replacement lease to confirm, got \(result)")
            return
        }
        #expect(confirmedFile.id == 42)
        #expect(confirmedFile.schemaVersion == 3)
        // storeAndRecordStored 在同一次未释放锁周期内原子完成 store + upsert(.stored)；
        // deleteCachedFileIfUnowned 在后续锁周期（acquisitionCount 严格递增）内扫到新 lease 后跳过删除
        let storeSnap = try requireSingle(probe.storeSnapshots)
        let storedUpsertSnap = try requireSingle(probe.storedUpsertSnapshots)
        #expect(storeSnap.isHeld)
        #expect(storedUpsertSnap.isHeld)
        let storeAcquisition = storeSnap.acquisitionCount
        #expect(storedUpsertSnap.acquisitionCount == storeAcquisition)
        let scanStoredSnap = try requireSingle(probe.scanStoredSnapshots)
        #expect(scanStoredSnap.isHeld)
        #expect(scanStoredSnap.acquisitionCount > storeAcquisition)
        #expect(probe.deleteSnapshots.isEmpty)
        let cachedReplacement = try requireSingle(cache.listAvailable())
        #expect(cachedReplacement.localURL.path == confirmedFile.localURL.path)
        #expect(cache.operations == ["store:42:v3", "store:42:v3"])
    }

    @Test func run_singleLeaseRejected_holdsLockForStoreUpsertAndDeleteAndReleasesForConfirm() async throws {
        let probe = OwnershipLockProbe()
        let cache = SamePathRecordingCacheManager()
        let journal = InterleavingOwnershipJournalDAO()
        let api = LeaseRoutingAPIClient(confirmByLease: { _ in .network(.leaseExpired) })
        let runner = makeRunner(api: api, cache: cache, journal: journal)

        probe.attach(runner.cacheOwnershipLock)
        cache.probe = probe
        journal.probe = probe
        api.probe = probe

        // 单任务运行：证明 store+upsert 共享第 1 次锁周期，confirm 在无锁态执行，ownership cleanup 共享第 2 次锁周期
        let result = await runner.run(meta: makeMeta(id: 77, schemaVersion: 3), leaseId: "leaseOld")
        probe.detach()

        #expect(result == .rejected(.network(.leaseExpired)))
        let storeSnap = try requireSingle(probe.storeSnapshots)
        let storedUpsertSnap = try requireSingle(probe.storedUpsertSnapshots)
        #expect(storeSnap.isHeld)
        #expect(storedUpsertSnap.isHeld)
        let storeAcquisition = storeSnap.acquisitionCount
        #expect(storedUpsertSnap.acquisitionCount == storeAcquisition)

        let confirmSnap = try requireSingle(probe.confirmSnapshots)
        #expect(!confirmSnap.isHeld)

        let scanStoredSnap = try requireSingle(probe.scanStoredSnapshots)
        let scanConfirmPendingSnap = try requireSingle(probe.scanConfirmPendingSnapshots)
        let scanConfirmedSnap = try requireSingle(probe.scanConfirmedSnapshots)
        let scanListAvailableSnap = try requireSingle(probe.scanListAvailableSnapshots)
        let deleteSnap = try requireSingle(probe.deleteSnapshots)
        let cleanupAcquisition = scanStoredSnap.acquisitionCount
        #expect(cleanupAcquisition > storeAcquisition)
        for snap in [
            scanStoredSnap,
            scanConfirmPendingSnap,
            scanConfirmedSnap,
            scanListAvailableSnap,
            deleteSnap,
        ] {
            #expect(snap.isHeld)
            #expect(snap.acquisitionCount == cleanupAcquisition)
        }
        #expect(cache.listAvailable().isEmpty)
    }

    @Test func runBatchDetailed_holdsCacheOwnershipLockDuringStoreAndUpsertAndReleasesBeforeConfirm() async throws {
        let probe = OwnershipLockProbe()
        let cache = SamePathRecordingCacheManager()
        let journal = InterleavingOwnershipJournalDAO()
        let api = LeaseRoutingAPIClient(confirmByLease: { _ in nil })
        let runner = makeRunner(api: api, cache: cache, journal: journal)

        probe.attach(runner.cacheOwnershipLock)
        cache.probe = probe
        journal.probe = probe
        api.probe = probe

        let outcomes = await runner.runBatchDetailed(
            lease: LeaseResponse(
                leaseId: "leaseDetailed",
                expiresAt: "2026-12-31T00:00:00Z",
                sets: [makeMeta(id: 88, schemaVersion: 3)]
            ),
            onProgress: { _ in }
        )
        probe.detach()

        let outcome = try requireSingle(outcomes)
        guard case .confirmed(let file) = outcome else {
            Issue.record("expected detailed outcome .confirmed, got \(outcomes)")
            return
        }
        #expect(file.id == 88)
        let storeSnap = try requireSingle(probe.storeSnapshots)
        let storedUpsertSnap = try requireSingle(probe.storedUpsertSnapshots)
        #expect(storeSnap.isHeld)
        #expect(storedUpsertSnap.isHeld)
        #expect(storeSnap.acquisitionCount == storedUpsertSnap.acquisitionCount)
        let confirmSnap = try requireSingle(probe.confirmSnapshots)
        #expect(!confirmSnap.isHeld)
    }
}
