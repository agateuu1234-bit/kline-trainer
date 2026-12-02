// ios/Contracts/Tests/KlineTrainerPersistenceTests/CrossEndContractFixtureIntegrationTests.swift
import Testing
import Foundation
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

#if DEBUG
@Suite("切片二 跨端共用 Fixture 闭环 (999002.SZ_1774972800.zip)")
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
            expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION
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
        let cacheRoot = CacheFixture.makeTempCacheRoot()
        defer { CacheFixture.cleanup(cacheRoot) }
        let cache = DefaultFileSystemCacheManager(cacheRoot: cacheRoot)
        let storedFile = try cache.store(
            downloadedZip: extractedDBURL,
            meta: TrainingSetMetaItem(
                id: 999002,
                stockCode: meta.stockCode,
                stockName: meta.stockName,
                filename: "999002.SZ_1774972800.zip",
                schemaVersion: TRAINING_SET_SCHEMA_VERSION,
                contentHash: crcHex
            )
        )
        #expect(storedFile.schemaVersion == TRAINING_SET_SCHEMA_VERSION)

        let appDBURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: appDBURL.deletingLastPathComponent()) }
        let appDB = try DefaultAppDB(dbPath: appDBURL)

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
}
#endif
