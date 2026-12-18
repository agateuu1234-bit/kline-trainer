import Testing
import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts
@testable import KlineTrainerPersistence

/// 本地 APIClient 替身（Persistence 测试目标用；与 Contracts 测试里的同名 helper 各自独立）。
private final class FakeAPIClient: APIClient, @unchecked Sendable {
    private let _download: Result<URL, AppError>
    private let _confirmError: AppError?
    init(download: Result<URL, AppError>, confirmError: AppError? = nil) {
        _download = download; _confirmError = confirmError
    }
    func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
        throw AppError.internalError(module: "test", detail: "unused")
    }
    func downloadTrainingSet(id: Int) async throws -> URL {
        switch _download { case .success(let u): return u; case .failure(let e): throw e }
    }
    func confirmTrainingSet(id: Int, leaseId: String) async throws {
        if let e = _confirmError { throw e }
    }
}

@Suite("P2 DownloadAcceptanceRunner 真实管道集成")
struct DownloadAcceptanceRunnerIntegrationTests {

    @Test func run_realPipeline_happyPath_storesAndConfirms() async throws {
        // 1) 造真训练组 sqlite（user_version=1 + meta + klines），读出字节
        let (sqliteFixtureURL, cleanupSqlite) = try TrainingSetSQLiteFixture.make()
        defer { cleanupSqlite() }
        let sqliteBytes = try Data(contentsOf: sqliteFixtureURL)

        // 2) 把字节打进真 zip + 算真 CRC（meta.contentHash 必须 = 此 CRC，否则真 integrity 抛 crcFailed）
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P2Integ-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let (zipURL, crcHex) = try ZipFixture.makeMinimalSqliteZip(
            in: workDir, sqliteFileName: "training.sqlite", sqlitePayload: sqliteBytes)

        // 3) 真 cache root + 全真组件（dataVerifier 用 fake 放行——其规则由 DefaultTrainingSetDataVerifierTests 专测）
        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let (appDB, cleanupDB) = try CacheFixture.makeTempAppDB()
        defer { cleanupDB() }
        let runner = DownloadAcceptanceRunner(
            api: FakeAPIClient(download: .success(zipURL), confirmError: nil),
            cache: try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB),
            dbFactory: DefaultTrainingSetDBFactory(),
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner())

        let meta = TrainingSetMetaItem(
            id: 42, stockCode: "600001", stockName: "测试股票",
            filename: "training.zip", schemaVersion: 2, contentHash: crcHex)

        let result = await runner.run(meta: meta, leaseId: "11111111-1111-1111-1111-111111111111")

        // confirmed + cache 真落盘一个可打开的 sqlite（schemaVersion 由真 store 的 PRAGMA 读出）
        guard case .confirmed(let file) = result else {
            Issue.record("expected .confirmed via real pipeline, got \(result)"); return
        }
        #expect(file.id == 42)
        #expect(FileManager.default.fileExists(atPath: file.localURL.path))
        #expect(file.schemaVersion == 2)
        #expect(try appDB.listByState(.confirmed).count == 1)

        // 真 cleaner 已清掉下载 zip（位于系统临时目录子树内）
        #expect(FileManager.default.fileExists(atPath: zipURL.path) == false)
    }

    @Test func run_realPipeline_storedSetIsDownstreamConsumable() async throws {
        let (sqliteFixtureURL, cleanupSqlite) = try TrainingSetSQLiteFixture.make()
        defer { cleanupSqlite() }
        let sqliteBytes = try Data(contentsOf: sqliteFixtureURL)

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P2Smoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let (zipURL, crcHex) = try ZipFixture.makeMinimalSqliteZip(
            in: workDir, sqliteFileName: "training.sqlite", sqlitePayload: sqliteBytes)

        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let (appDB, cleanupDB) = try CacheFixture.makeTempAppDB()
        defer { cleanupDB() }
        let runner = DownloadAcceptanceRunner(
            api: FakeAPIClient(download: .success(zipURL), confirmError: nil),
            cache: try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB),
            dbFactory: DefaultTrainingSetDBFactory(),
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner())
        let meta = TrainingSetMetaItem(
            id: 77, stockCode: "600001", stockName: "测试股票",
            filename: "training.zip", schemaVersion: 2, contentHash: crcHex)

        let result = await runner.run(meta: meta, leaseId: "22222222-2222-2222-2222-222222222222")
        guard case .confirmed(let file) = result else {
            Issue.record("expected .confirmed via real pipeline, got \(result)"); return
        }

        // §D 核心：stored 组下游可消费——真 factory open + 读 meta + 读全蜡烛
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: file.localURL, expectedSchemaVersion: 2)
        defer { reader.close() }
        let loadedMeta = try reader.loadMeta()
        #expect(loadedMeta.stockCode == "600001")
        let candles = try reader.loadAllCandles()
        #expect((candles[.m3]?.isEmpty == false), "下载组真能被会话读取消费（m3 蜡烛非空）")
        #expect(candles[.m3]?.first?.globalIndex == 0)
    }

    private static func ts(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0) -> Int64 {
        var comps = DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: 0)
        comps.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        return Int64(TrainingSetPeriodSemantics.shanghaiCalendar.date(from: comps)!.timeIntervalSince1970)
    }

    private static let calendarStartDT = ts(2026, 4, 1, 0, 0)

    /// 生成合法 v2 日历 candles：6 周期全部满足 `before >= 30` 且 `monthly after >= 8`。
    private static func verifierValidCandles(
        dailyBeforeTrim: Int = 0
    ) -> [(Period, [(datetime: Int64, gIdx: Int?, endGIdx: Int)])] {
        // 30 根 m3 在 startDT 前（2026-03-31 09:33 起），8 根在 startDT 后各月首个工作日
        var m3Dts: [Int64] = (0..<30).map { i in ts(2026, 3, 31, 9, 33) + Int64(i) * 180 }
        let afterDays = [(2026, 4, 6), (2026, 5, 4), (2026, 6, 1), (2026, 7, 6),
                         (2026, 8, 3), (2026, 9, 7), (2026, 10, 5), (2026, 11, 2)]
        for (y, m, d) in afterDays { m3Dts.append(ts(y, m, d, 9, 33)) }
        let m3Rows = m3Dts.enumerated().map { (i, dt) in (dt, Optional(i), i) }

        func derived(_ p: Period, _ dt: Int64) -> Int {
            TrainingSetPeriodSemantics.derivedEndGlobalIndex(datetime: dt, period: p, m3Datetimes: m3Dts)
        }
        let m15Dts: [Int64] = (0..<30).map { i in ts(2026, 3, 27, 9, 45) + Int64(i) * 900 }
            + afterDays.map { ts($0.0, $0.1, $0.2, 9, 33) }
        let m60Dts: [Int64] = (0..<30).map { i in ts(2026, 3, 20, 10, 0) + Int64(i) * 3600 }
            + afterDays.map { ts($0.0, $0.1, $0.2, 9, 33) }

        let preDailyStart = ts(2026, 2, 20)
        var dailyBeforeDts = (0..<29).map { i in preDailyStart + Int64(i) * 86_400 } + [ts(2026, 3, 31)]
        if dailyBeforeTrim > 0 { dailyBeforeDts.removeFirst(dailyBeforeTrim) }
        let dailyDts = dailyBeforeDts + afterDays.map { ts($0.0, $0.1, $0.2) }

        let weeklyStart = ts(2025, 8, 4) // Monday
        let weeklyPre = (0..<33).map { i in weeklyStart + Int64(i) * 7 * 86_400 } + [ts(2026, 3, 30)]
        let weeklyAfter = [(2026, 4, 6), (2026, 5, 4), (2026, 6, 1), (2026, 7, 6),
                           (2026, 8, 3), (2026, 9, 7), (2026, 10, 5), (2026, 11, 2)].map { ts($0.0, $0.1, $0.2) }
        let weeklyDts = weeklyPre + weeklyAfter

        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        let monthlyDts = (-30...7).map { offset -> Int64 in
            let d = cal.date(byAdding: .month, value: offset, to: Date(timeIntervalSince1970: TimeInterval(ts(2026, 4, 1))))!
            return Int64(d.timeIntervalSince1970)
        }

        return [
            (.m3, m3Rows),
            (.m15, m15Dts.map { ($0, nil, derived(.m15, $0)) }),
            (.m60, m60Dts.map { ($0, nil, derived(.m60, $0)) }),
            (.daily, dailyDts.map { ($0, nil, derived(.daily, $0)) }),
            (.weekly, weeklyDts.map { ($0, nil, derived(.weekly, $0)) }),
            (.monthly, monthlyDts.map { ($0, nil, derived(.monthly, $0)) }),
        ]
    }

    @MainActor
    @Test func run_realPipeline_withRealVerifier_confirmsAndDownstreamConsumable() async throws {
        let startDT = Self.calendarStartDT
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.meta = TrainingSetMeta(stockCode: "600001", stockName: "测试股票",
                                    startDatetime: startDT, endDatetime: Self.ts(2026, 11, 2, 15, 0))
        opts.candles = Self.verifierValidCandles()
        let (sqliteFixtureURL, cleanupSqlite) = try TrainingSetSQLiteFixture.make(opts)
        defer { cleanupSqlite() }
        let sqliteBytes = try Data(contentsOf: sqliteFixtureURL)

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P2RealV-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let (zipURL, crcHex) = try ZipFixture.makeMinimalSqliteZip(
            in: workDir, sqliteFileName: "training.db", sqlitePayload: sqliteBytes)

        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let appDBURL = workDir.appendingPathComponent("app.sqlite")
        let appDB = try DefaultAppDB(dbPath: appDBURL)
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let runner = DownloadAcceptanceRunner(
            api: FakeAPIClient(download: .success(zipURL), confirmError: nil),
            cache: cache,
            dbFactory: DefaultTrainingSetDBFactory(),
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: DefaultTrainingSetDataVerifier(),   // 真 verifier（非 fake）
            cleaner: DefaultDownloadAcceptanceCleaner())
        let meta = TrainingSetMetaItem(
            id: 88, stockCode: "600001", stockName: "测试股票",
            filename: "training.zip", schemaVersion: 2, contentHash: crcHex)

        let result = await runner.run(meta: meta, leaseId: "33333333-3333-3333-3333-333333333333")
        guard case .confirmed(let file) = result else {
            Issue.record("expected .confirmed via real verifier pipeline, got \(result)"); return
        }
        #expect(file.id == 88)
        #expect(file.schemaVersion == 2)
        #expect(try appDB.listByState(.confirmed).count == 1)

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: file.localURL, expectedSchemaVersion: 2)
        defer { reader.close() }
        let loaded = try reader.loadAllCandles()
        for period in TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: 2)! {
            let arr = try #require(loaded[period], "周期 \(period) 应非空")
            let before = arr.filter { $0.datetime < startDT }.count
            let after = arr.filter { $0.datetime >= startDT }.count
            #expect(before >= 30, "\(period) before=\(before) 应 ≥30")
            #expect(after >= (period == .monthly ? 8 : 1), "\(period) after=\(after) 不足")
        }
        #expect(loaded[.m3]?.first?.globalIndex == 0)

        // Full 6-stage pipeline -> TrainingSessionCoordinator.startNewNormalSession()
        let coord = TrainingSessionCoordinator(
            dbFactory: DefaultTrainingSetDBFactory(),
            recordRepo: appDB, pendingRepo: appDB, pendingReplayRepo: appDB,
            reviewArchiveRepo: appDB, finalization: appDB, settingsDAO: appDB,
            cache: cache, settings: SettingsStore(settingsDAO: appDB))
        let engine = try await coord.startNewNormalSession()
        #expect(engine.tick.globalTickIndex == 30)
    }

    @Test func run_realPipeline_withRealVerifier_rejectsWhenPeriodUnderThirtyBefore() async throws {
        let startDT = Self.calendarStartDT
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.meta = TrainingSetMeta(stockCode: "600001", stockName: "测试股票",
                                    startDatetime: startDT, endDatetime: Self.ts(2026, 11, 2, 15, 0))
        opts.candles = Self.verifierValidCandles(dailyBeforeTrim: 1)
        let (sqliteFixtureURL, cleanupSqlite) = try TrainingSetSQLiteFixture.make(opts)
        defer { cleanupSqlite() }
        let sqliteBytes = try Data(contentsOf: sqliteFixtureURL)

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P2RealVNeg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let (zipURL, crcHex) = try ZipFixture.makeMinimalSqliteZip(
            in: workDir, sqliteFileName: "training.sqlite", sqlitePayload: sqliteBytes)

        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let (appDB, cleanupDB) = try CacheFixture.makeTempAppDB()
        defer { cleanupDB() }
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let runner = DownloadAcceptanceRunner(
            api: FakeAPIClient(download: .success(zipURL), confirmError: nil),
            cache: cache,
            dbFactory: DefaultTrainingSetDBFactory(),
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: DefaultTrainingSetDataVerifier(),   // 真 verifier
            cleaner: DefaultDownloadAcceptanceCleaner())
        let meta = TrainingSetMetaItem(
            id: 99, stockCode: "600001", stockName: "测试股票",
            filename: "training.zip", schemaVersion: 2, contentHash: crcHex)

        let result = await runner.run(meta: meta, leaseId: "44444444-4444-4444-4444-444444444444")
        guard case .rejected(let err) = result else {
            Issue.record("expected .rejected via real verifier (daily 29-before), got \(result)"); return
        }
        // 拒绝码精确 = verifier 的 trainingSet(.emptyData)（区分 reader 的 .persistence(.dbCorrupted) / confirm 的 .network*）
        #expect(err == .trainingSet(.emptyData), "真 verifier 拒绝码应为 trainingSet(.emptyData)，实得 \(err)")
        // verifier 在 cache.store 前抛错 → cache 无该组 + 无 confirmed journal
        #expect(cache.listAvailable().contains(where: { $0.id == 99 }) == false)
        #expect(try appDB.listByState(.confirmed).isEmpty)
    }

    @Test func run_realPipeline_rejectsV2StaleFormulaPackage_acrossFactoryReaderAndRunner() async throws {
        // Reject Set B: PRAGMA user_version = 2 but 15m uses stale opening index instead of close label
        let startDT = Self.calendarStartDT
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = 2
        opts.meta = TrainingSetMeta(stockCode: "600001", stockName: "测试股票",
                                    startDatetime: startDT, endDatetime: Self.ts(2026, 4, 1, 10, 0))
        opts.candles = [
            (.m3, [(Self.ts(2026, 4, 1, 9, 33), 0, 0), (Self.ts(2026, 4, 1, 9, 45), 1, 1)]),
            (.m15, [(Self.ts(2026, 4, 1, 9, 33), nil, 1)]),
            (.m60, [(Self.ts(2026, 4, 1, 10, 30), nil, 1)]),
            (.daily, [(Self.ts(2026, 4, 1), nil, 1)]),
            (.weekly, [(Self.ts(2026, 3, 30), nil, 1)]),
            (.monthly, [(Self.ts(2026, 4, 1), nil, 1)]),
        ]
        let (sqliteFixtureURL, cleanupSqlite) = try TrainingSetSQLiteFixture.make(opts)
        defer { cleanupSqlite() }

        // Layer 1: real factory accepts user_version == 2
        let factory = DefaultTrainingSetDBFactory()
        let reader = try factory.openAndVerify(file: sqliteFixtureURL, expectedSchemaVersion: 2)
        // Layer 2: real reader rejects stale formula with .dbCorrupted
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try reader.loadAllCandles()
        }
        reader.close()

        // Layer 3: real DownloadAcceptanceRunner + DefaultTrainingSetDataVerifier rejects without caching
        let sqliteBytes = try Data(contentsOf: sqliteFixtureURL)
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P2RejectB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let (zipURL, crcHex) = try ZipFixture.makeMinimalSqliteZip(
            in: workDir, sqliteFileName: "rejectb.db", sqlitePayload: sqliteBytes)

        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let (appDB, cleanupDB) = try CacheFixture.makeTempAppDB()
        defer { cleanupDB() }
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let runner = DownloadAcceptanceRunner(
            api: FakeAPIClient(download: .success(zipURL), confirmError: nil),
            cache: cache,
            dbFactory: factory,
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: DefaultTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner())
        let meta = TrainingSetMetaItem(
            id: 102, stockCode: "600001", stockName: "测试股票",
            filename: "rejectb.zip", schemaVersion: 2, contentHash: crcHex)
        let result = await runner.run(meta: meta, leaseId: "66666666-6666-6666-6666-666666666666")
        guard case .rejected(let err) = result else {
            Issue.record("expected .rejected(.persistence(.dbCorrupted)), got \(result)"); return
        }
        #expect(err == .persistence(.dbCorrupted))
        #expect(cache.listAvailable().contains(where: { $0.id == 102 }) == false)
    }

    @Test func run_realPipeline_rejectsV1PackageAsVersionMismatch() async throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = 1
        let (sqliteFixtureURL, cleanupSqlite) = try TrainingSetSQLiteFixture.make(opts)
        defer { cleanupSqlite() }
        let sqliteBytes = try Data(contentsOf: sqliteFixtureURL)

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P2RejectV1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let (zipURL, crcHex) = try ZipFixture.makeMinimalSqliteZip(
            in: workDir, sqliteFileName: "training.db", sqlitePayload: sqliteBytes)

        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let (appDB, cleanupDB) = try CacheFixture.makeTempAppDB()
        defer { cleanupDB() }
        let runner = DownloadAcceptanceRunner(
            api: FakeAPIClient(download: .success(zipURL), confirmError: nil),
            cache: try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB),
            dbFactory: DefaultTrainingSetDBFactory(),
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner())
        let meta = TrainingSetMetaItem(
            id: 101, stockCode: "600001", stockName: "测试股票",
            filename: "training.zip", schemaVersion: 2, contentHash: crcHex)

        let result = await runner.run(meta: meta, leaseId: "55555555-5555-5555-5555-555555555555")
        guard case .rejected(let err) = result else {
            Issue.record("expected .rejected(.trainingSet(.versionMismatch)), got \(result)"); return
        }
        #expect(err == .trainingSet(.versionMismatch(expected: 2, got: 1)))
    }

    // MARK: - Slice 2 RED: Lease version mismatch between meta.schemaVersion and SQLite user_version

    @Test func run_realPipeline_rejectsLeaseSchemaVersionMismatch() async throws {
        for (leaseVer, sqliteVer) in [(3, 2), (2, 3)] {
            var opts = TrainingSetSQLiteFixture.ConfigOptions()
            opts.userVersion = sqliteVer
            let (sqliteFixtureURL, cleanupSqlite) = try TrainingSetSQLiteFixture.make(opts)
            defer { cleanupSqlite() }
            let sqliteBytes = try Data(contentsOf: sqliteFixtureURL)

            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("P2LeaseMismatch-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: workDir) }
            let (zipURL, crcHex) = try ZipFixture.makeMinimalSqliteZip(
                in: workDir, sqliteFileName: "training.sqlite", sqlitePayload: sqliteBytes
            )

            let cacheRoot = CacheFixture.makeTempCacheRoot()
            defer { CacheFixture.cleanup(cacheRoot) }
            let (appDB, cleanupDB) = try CacheFixture.makeTempAppDB()
            defer { cleanupDB() }
            let runner = DownloadAcceptanceRunner(
                api: FakeAPIClient(download: .success(zipURL), confirmError: nil),
                cache: try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB),
                dbFactory: DefaultTrainingSetDBFactory(),
                journal: appDB,
                integrity: DefaultZipIntegrityVerifier(),
                extractor: DefaultZipExtractor(),
                dataVerifier: FakeTrainingSetDataVerifier(),
                cleaner: DefaultDownloadAcceptanceCleaner()
            )
            let meta = TrainingSetMetaItem(
                id: 200 + leaseVer, stockCode: "600001", stockName: "测试股票",
                filename: "training.zip", schemaVersion: leaseVer, contentHash: crcHex
            )
            let result = await runner.run(meta: meta, leaseId: "77777777-7777-7777-7777-77777777777\(leaseVer)")
            #expect(result == .rejected(.trainingSet(.versionMismatch(expected: leaseVer, got: sqliteVer))))
        }
    }
}
