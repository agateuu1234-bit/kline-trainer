// ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift
import Testing
import Foundation
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

#if DEBUG
private final class PilotLocalAPIClient: APIClient, @unchecked Sendable {
    private let downloadURL: URL
    init(downloadURL: URL) { self.downloadURL = downloadURL }
    func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
        throw AppError.internalError(module: "test", detail: "unused")
    }
    func downloadTrainingSet(id: Int) async throws -> URL { downloadURL }
    func confirmTrainingSet(id: Int, leaseId: String) async throws {}
}

@Suite("切片五 跨端共用 Fixture 闭环 (v2 999002.SZ + v3 999003.SZ + Pilot 35k E2E)")
struct CrossEndContractFixtureIntegrationTests {

    private static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // KlineTrainerPersistenceTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ios/Contracts
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // repo root
    }

    @MainActor
    @Test("真实解压 -> 校验 -> 打开 -> 读取 -> 缓存 -> 引擎开局 -> 预览读取器 全链路闭环")
    func sharedContractFixtureEndToEndThroughCoordinatorAndPreviewReader() async throws {
        let zipURL = Self.repoRoot()
            .appendingPathComponent("tests/contract-fixtures/training-set/999002.SZ_1774972800.zip")
        #expect(FileManager.default.fileExists(atPath: zipURL.path))

        // Dynamic IEEE CRC32 (never hardcode bytes/hash per README.md).
        let crcHex = try ZipFixture.crc32Hex(of: zipURL)
        try DefaultZipIntegrityVerifier().verify(zipURL: zipURL, expectedCRC32Hex: crcHex)

        let extractedDBURL = try DefaultZipExtractor().extract(zipURL: zipURL)
        defer { try? FileManager.default.removeItem(at: extractedDBURL.deletingLastPathComponent()) }
        #expect(extractedDBURL.lastPathComponent == "999002.SZ_1774972800.db")

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: extractedDBURL,
            expectedSchemaVersion: 2
        )
        let meta = try reader.loadMeta()
        #expect(meta == TrainingSetMeta(
            stockCode: "999002.SZ",
            stockName: "跨端契约样例",
            startDatetime: 1_774_972_800,
            endDatetime: 1_775_059_199
        ))

        let candles: [Period: [KLineCandle]] = try reader.loadAllCandles()
        reader.close()

        #expect((candles[.m3] ?? []).map(\.endGlobalIndex) == Array(0...23))
        #expect((candles[.m15] ?? []).map(\.endGlobalIndex) == [3, 5, 9, 11, 15, 17, 21, 23])
        #expect((candles[.m60] ?? []).map(\.endGlobalIndex) == [5, 11, 17, 23])
        #expect((candles[.daily] ?? []).map(\.endGlobalIndex) == [0, 5, 11, 17, 23])
        #expect((candles[.weekly] ?? []).map(\.endGlobalIndex) == [0, 5])
        let monthlyEnds = (candles[.monthly] ?? []).map(\.endGlobalIndex)
        #expect(monthlyEnds == [0, 0, 17, 23])
        #expect(monthlyEnds.filter { $0 == 0 }.count >= 2)

        // Store extracted .db into real disk cache, open with real DefaultAppDB + Coordinator, start session.
        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let appDB = try DefaultAppDB(dbPath: appDBURL)

        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let storedFile = try cache.store(
            downloadedZip: extractedDBURL,
            meta: TrainingSetMetaItem(
                id: 999002,
                stockCode: meta.stockCode,
                stockName: meta.stockName,
                filename: "999002.SZ_1774972800.zip",
                schemaVersion: 2,
                contentHash: crcHex
            )
        )
        #expect(storedFile.schemaVersion == 2)
        #expect(storedFile.localURL.path.contains("/objects/"))

        let coord = TrainingSessionCoordinator(
            dbFactory: DefaultTrainingSetDBFactory(),
            recordRepo: appDB,
            pendingRepo: appDB,
            pendingReplayRepo: appDB,
            reviewArchiveRepo: appDB,
            finalization: appDB,
            settingsDAO: appDB,
            cache: cache,
            settings: SettingsStore(settingsDAO: appDB)
        )
        let engine = try await coord.startNewNormalSession()
        #expect(engine.tick.maxTick == 23)
        #expect(engine.tick.globalTickIndex == 18)
        let monthlyState = RenderStateBuilder.make(
            engine: engine,
            panel: .upper,
            bounds: CGRect(x: 0, y: 0, width: 400, height: 300)
        )
        #expect(!monthlyState.visibleCandles.isEmpty)
        await coord.endSession()

        // Cross-check PreviewTrainingSetReader accepts identical candles/meta without divergence.
        let previewReader = PreviewTrainingSetReader(meta: meta, candles: candles)
        let previewCandles = try previewReader.loadAllCandles()
        #expect(previewCandles.mapValues(\.count) == candles.mapValues(\.count))
    }

    @MainActor
    @Test("v3 999003.SZ_1774972800.zip：9 周期 99 行 / 1m 原子轴 / 双端一致性与实时推进闭环")
    func sharedContractFixtureV3EndToEndThroughCoordinatorAndPreviewReader() async throws {
        let zipURL = Self.repoRoot()
            .appendingPathComponent("tests/contract-fixtures/training-set/999003.SZ_1774972800.zip")
        #expect(FileManager.default.fileExists(atPath: zipURL.path))

        let crcHex = try ZipFixture.crc32Hex(of: zipURL)
        try DefaultZipIntegrityVerifier().verify(zipURL: zipURL, expectedCRC32Hex: crcHex)

        let extractedDBURL = try DefaultZipExtractor().extract(zipURL: zipURL)
        defer { try? FileManager.default.removeItem(at: extractedDBURL.deletingLastPathComponent()) }
        #expect(extractedDBURL.lastPathComponent == "999003.SZ_1774972800.db")

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: extractedDBURL,
            expectedSchemaVersion: 3
        )
        defer { reader.close() }

        let meta = try reader.loadMeta()
        #expect(meta == TrainingSetMeta(
            stockCode: "999003.SZ",
            stockName: "跨端契约样例v3",
            startDatetime: 1_774_972_800,
            endDatetime: 1_775_059_199
        ))

        let candles: [Period: [KLineCandle]] = try reader.loadAllCandles()
        let totalRows = candles.values.reduce(0) { $0 + $1.count }
        #expect(totalRows == 99)

        #expect((candles[.m1] ?? []).map(\.endGlobalIndex) == Array(0...31))
        #expect((candles[.m1] ?? []).allSatisfy { $0.globalIndex == $0.endGlobalIndex })
        for p in Period.allCases where p != .m1 {
            #expect((candles[p] ?? []).allSatisfy { $0.globalIndex == nil })
        }
        #expect((candles[.m3] ?? []).map(\.endGlobalIndex) == [1, 3, 4, 6, 7, 9, 11, 12, 14, 15, 17, 19, 20, 22, 23, 25, 27, 28, 30, 31])
        #expect((candles[.m5] ?? []).map(\.endGlobalIndex) == [2, 4, 5, 7, 10, 12, 13, 15, 18, 20, 21, 23, 26, 28, 29, 31])
        #expect((candles[.m15] ?? []).map(\.endGlobalIndex) == [4, 7, 12, 15, 20, 23, 28, 31])
        #expect((candles[.m30] ?? []).map(\.endGlobalIndex) == [4, 7, 12, 15, 20, 23, 28, 31])
        #expect((candles[.m60] ?? []).map(\.endGlobalIndex) == [7, 15, 23, 31])
        #expect((candles[.daily] ?? []).map(\.endGlobalIndex) == [0, 7, 15, 23, 31])
        #expect((candles[.weekly] ?? []).map(\.endGlobalIndex) == [0, 7])
        #expect((candles[.monthly] ?? []).map(\.endGlobalIndex) == [0, 0, 23, 31])

        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let appDB = try DefaultAppDB(dbPath: appDBURL)

        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)
        let storedFile = try cache.store(
            downloadedZip: extractedDBURL,
            meta: TrainingSetMetaItem(
                id: 999003,
                stockCode: meta.stockCode,
                stockName: meta.stockName,
                filename: "999003.SZ_1774972800.zip",
                schemaVersion: 3,
                contentHash: crcHex
            )
        )
        #expect(storedFile.schemaVersion == 3)
        #expect(storedFile.localURL.path.contains("/objects/"))

        let coord = TrainingSessionCoordinator(
            dbFactory: DefaultTrainingSetDBFactory(),
            recordRepo: appDB,
            pendingRepo: appDB,
            pendingReplayRepo: appDB,
            reviewArchiveRepo: appDB,
            finalization: appDB,
            settingsDAO: appDB,
            cache: cache,
            settings: SettingsStore(settingsDAO: appDB)
        )
        let engine = try await coord.startNewNormalSession()
        #expect(engine.tick.maxTick == 31)
        #expect(engine.tick.globalTickIndex == 24) // 2026-04-01 09:31 是第 25 根 1m (idx 24)
        #expect(engine.upperPanel.period == .m60 && engine.lowerPanel.period == .daily)
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        #expect(!RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds).visibleCandles.isEmpty)
        #expect(!RenderStateBuilder.make(engine: engine, panel: .lower, bounds: bounds).visibleCandles.isEmpty)
        await coord.endSession()

        let previewReader = PreviewTrainingSetReader(meta: meta, candles: candles, schemaVersion: 3)
        let previewCandles = try previewReader.loadAllCandles()
        #expect(previewCandles.mapValues(\.count) == candles.mapValues(\.count))
    }

    @MainActor
    @Test("Pilot 规模 (>=35,000 根 1m tick) ZIP -> DownloadAcceptanceRunner -> Cache -> Coordinator Reopen -> Render E2E")
    func pilotScaleV3ThirtyFiveThousandOneMinuteTicksEndToEnd() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        // 40 个月（前 31 个月作 warmup，后 9 个月含训练起始月与 ≥8 个完整月）：每月取首个完整周一~周四 4 个交易日 × 240 分钟 = 38,400 根 1m 原子 K 线
        var tradingDays: [Date] = []
        var trainingStartDT: Int64 = 0
        for monthOffset in 0..<40 {
            let monthStart = cal.date(byAdding: .month, value: monthOffset,
                                      to: cal.date(from: DateComponents(timeZone: cal.timeZone, year: 2023, month: 1, day: 1))!)!
            var monday = monthStart
            while cal.component(.weekday, from: monday) != 2 {
                monday = cal.date(byAdding: .day, value: 1, to: monday)!
            }
            for dayInWeek in 0..<4 {
                let d = cal.date(byAdding: .day, value: dayInWeek, to: monday)!
                if monthOffset == 31 && dayInWeek == 0 {
                    trainingStartDT = Int64(d.timeIntervalSince1970)
                }
                tradingDays.append(d)
            }
        }

        var m1Rows: [(datetime: Int64, gIdx: Int?, endGIdx: Int)] = []
        var m3Rows: [(datetime: Int64, gIdx: Int?, endGIdx: Int)] = []
        var m5Rows: [(datetime: Int64, gIdx: Int?, endGIdx: Int)] = []
        var m15Rows: [(datetime: Int64, gIdx: Int?, endGIdx: Int)] = []
        var m30Rows: [(datetime: Int64, gIdx: Int?, endGIdx: Int)] = []
        var m60Rows: [(datetime: Int64, gIdx: Int?, endGIdx: Int)] = []
        var dailyRows: [(datetime: Int64, gIdx: Int?, endGIdx: Int)] = []
        m1Rows.reserveCapacity(36_000)

        var globalIdx = 0
        for day in tradingDays {
            let dayComps = cal.dateComponents([.year, .month, .day], from: day)
            let dayMidnight = Int64(day.timeIntervalSince1970)
            let morningStart = cal.date(from: DateComponents(timeZone: cal.timeZone, year: dayComps.year, month: dayComps.month, day: dayComps.day, hour: 9, minute: 31))!
            let afternoonStart = cal.date(from: DateComponents(timeZone: cal.timeZone, year: dayComps.year, month: dayComps.month, day: dayComps.day, hour: 13, minute: 1))!

            var dayEnd = globalIdx
            for sessionIdx in 0..<2 {
                let base = sessionIdx == 0 ? morningStart : afternoonStart
                for offset in 0..<120 {
                    let dt = Int64(base.addingTimeInterval(TimeInterval(offset * 60)).timeIntervalSince1970)
                    m1Rows.append((dt, globalIdx, globalIdx))
                    let minuteInSession = offset + 1
                    if minuteInSession % 3 == 0 { m3Rows.append((dt, nil, globalIdx)) }
                    if minuteInSession % 5 == 0 { m5Rows.append((dt, nil, globalIdx)) }
                    if minuteInSession % 15 == 0 { m15Rows.append((dt, nil, globalIdx)) }
                    if minuteInSession % 30 == 0 { m30Rows.append((dt, nil, globalIdx)) }
                    if minuteInSession % 60 == 0 { m60Rows.append((dt, nil, globalIdx)) }
                    dayEnd = globalIdx
                    globalIdx += 1
                }
            }
            dailyRows.append((dayMidnight, nil, dayEnd))
        }
        #expect(m1Rows.count == 38_400)

        var weeklyRows: [(datetime: Int64, gIdx: Int?, endGIdx: Int)] = []
        var monthlyRows: [(datetime: Int64, gIdx: Int?, endGIdx: Int)] = []
        for (idx, day) in tradingDays.enumerated() {
            let weekStart = cal.dateInterval(of: .weekOfYear, for: day)!.start
            let monday = cal.component(.weekday, from: weekStart) == 1
                ? cal.date(byAdding: .day, value: 1, to: weekStart)!
                : weekStart
            let wDT = Int64(cal.startOfDay(for: monday).timeIntervalSince1970)
            let dayEnd = dailyRows[idx].endGIdx
            if weeklyRows.last?.datetime == wDT {
                weeklyRows[weeklyRows.count - 1].endGIdx = dayEnd
            } else {
                weeklyRows.append((wDT, nil, dayEnd))
            }
            let mComps = cal.dateComponents([.year, .month], from: day)
            let mDT = Int64(cal.date(from: DateComponents(timeZone: cal.timeZone, year: mComps.year, month: mComps.month, day: 1))!.timeIntervalSince1970)
            if monthlyRows.last?.datetime == mDT {
                monthlyRows[monthlyRows.count - 1].endGIdx = dayEnd
            } else {
                monthlyRows.append((mDT, nil, dayEnd))
            }
        }

        let (dbURL, cleanup) = try TrainingSetSQLiteFixture.make(.init(
            userVersion: 3,
            meta: TrainingSetMeta(
                stockCode: "999999.SZ",
                stockName: "Pilot规模v3",
                startDatetime: trainingStartDT,
                endDatetime: m1Rows.last!.datetime
            ),
            candles: [
                (.m1, m1Rows),
                (.m3, m3Rows),
                (.m5, m5Rows),
                (.m15, m15Rows),
                (.m30, m30Rows),
                (.m60, m60Rows),
                (.daily, dailyRows),
                (.weekly, weeklyRows),
                (.monthly, monthlyRows),
            ]
        ))
        defer { cleanup() }

        let sqliteBytes = try Data(contentsOf: dbURL)
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PilotV3Zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let (zipURL, crcHex) = try ZipFixture.makeMinimalSqliteZip(
            in: workDir,
            zipFileName: "999999.SZ_pilot.zip",
            sqliteFileName: "999999.SZ_pilot.sqlite",
            sqlitePayload: sqliteBytes
        )

        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let appDB = try DefaultAppDB(dbPath: appDBURL)

        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let cache = try DefaultFileSystemCacheManager(cacheRoot: cacheRoot, manifestStore: appDB)

        let runner = DownloadAcceptanceRunner(
            api: PilotLocalAPIClient(downloadURL: zipURL),
            cache: cache,
            dbFactory: DefaultTrainingSetDBFactory(),
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: DefaultTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let metaItem = TrainingSetMetaItem(
            id: 999_999,
            stockCode: "999999.SZ",
            stockName: "Pilot规模v3",
            filename: "999999.SZ_pilot.zip",
            schemaVersion: 3,
            contentHash: crcHex
        )
        let outcome = await runner.run(meta: metaItem, leaseId: "pilot-v3-lease-1")
        guard case .confirmed(let cachedFile) = outcome else {
            Issue.record("expected .confirmed for pilot v3 zip, got \(outcome)")
            return
        }
        #expect(cachedFile.schemaVersion == 3)
        #expect(cachedFile.localURL.path.contains("/objects/"))
        #expect(try appDB.listByState(.confirmed).count == 1)

        let coord = TrainingSessionCoordinator(
            dbFactory: DefaultTrainingSetDBFactory(),
            recordRepo: appDB,
            pendingRepo: appDB,
            pendingReplayRepo: appDB,
            reviewArchiveRepo: appDB,
            finalization: appDB,
            settingsDAO: appDB,
            cache: cache,
            settings: SettingsStore(settingsDAO: appDB)
        )
        let engine = try await coord.startNewNormalSession()
        #expect(engine.tick.maxTick == 38_399)
        #expect(engine.allCandles[.m1]?.count == 38_400)
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        #expect(!RenderStateBuilder.make(engine: engine, panel: .upper, bounds: bounds).visibleCandles.isEmpty)
        let beforeTick = engine.tick.globalTickIndex
        engine.holdOrObserve(panel: .upper)
        #expect(engine.tick.globalTickIndex > beforeTick)
        await coord.endSession()
    }

    @Test("负向契约：lease/schemaVersion 错配拒绝，以及 v3 缺 .m5 周期被判 .dbCorrupted")
    func crossGenerationSchemaMismatchAndCorruptMissingPeriodRejected() throws {
        let root = Self.repoRoot().appendingPathComponent("tests/contract-fixtures/training-set")
        let v2Zip = root.appendingPathComponent("999002.SZ_1774972800.zip")
        let v3Zip = root.appendingPathComponent("999003.SZ_1774972800.zip")

        let v2DB = try DefaultZipExtractor().extract(zipURL: v2Zip)
        defer { try? FileManager.default.removeItem(at: v2DB.deletingLastPathComponent()) }
        let v3DB = try DefaultZipExtractor().extract(zipURL: v3Zip)
        defer { try? FileManager.default.removeItem(at: v3DB.deletingLastPathComponent()) }

        // 1) Cross-generation schema mismatch rejected
        #expect(throws: (any Error).self) {
            _ = try DefaultTrainingSetDBFactory().openAndVerify(file: v3DB, expectedSchemaVersion: 2)
        }
        #expect(throws: (any Error).self) {
            _ = try DefaultTrainingSetDBFactory().openAndVerify(file: v2DB, expectedSchemaVersion: 3)
        }

        // 2) Corrupt v3 missing .m5 fails closed
        let dt: Int64 = 1_774_972_800
        let (corruptURL, cleanupCorrupt) = try TrainingSetSQLiteFixture.make(.init(
            userVersion: 3,
            meta: TrainingSetMeta(stockCode: "999003.SZ", stockName: "残缺v3", startDatetime: dt, endDatetime: dt + 60),
            candles: [
                (.m1, [(dt, 0, 0)]),
                (.m3, [(dt, nil, 0)]),
                // .m5 intentionally omitted
                (.m15, [(dt, nil, 0)]),
                (.m30, [(dt, nil, 0)]),
                (.m60, [(dt, nil, 0)]),
                (.daily, [(dt - 34_260, nil, 0)]),
                (.weekly, [(1_774_800_000, nil, 0)]),
                (.monthly, [(1_772_294_400, nil, 0)]),
            ]
        ))
        defer { cleanupCorrupt() }

        let badReader = try DefaultTrainingSetDBFactory().openAndVerify(file: corruptURL, expectedSchemaVersion: 3)
        defer { badReader.close() }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            try DefaultTrainingSetDataVerifier().verifyNonEmpty(reader: badReader)
        }
        #expect(throws: AppError.persistence(.dbCorrupted)) {
            _ = try badReader.loadAllCandles()
        }
    }
}
#endif
