import CryptoKit
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class StubCacheDeletionAPIClient: APIClient, @unchecked Sendable {
    private let lock = NSLock()
    private var sourceZipURL: URL
    private var confirmError: AppError?

    init(downloadURL: URL, confirmError: AppError? = nil) {
        self.sourceZipURL = downloadURL
        self.confirmError = confirmError
    }

    func setConfirmError(_ error: AppError?) {
        lock.withLock { confirmError = error }
    }

    func reserveTrainingSets(count: Int) async throws -> LeaseResponse {
        throw AppError.internalError(module: "test", detail: "unused")
    }

    func downloadTrainingSet(id: Int) async throws -> URL {
        let src = lock.withLock { sourceZipURL }
        let copyURL = src.deletingLastPathComponent()
            .appendingPathComponent("dl-\(UUID().uuidString)-\(src.lastPathComponent)")
        try FileManager.default.copyItem(at: src, to: copyURL)
        return copyURL
    }

    func confirmTrainingSet(id: Int, leaseId: String) async throws {
        let err = lock.withLock { confirmError }
        if let err { throw err }
    }
}

struct CacheDeletionTestEnv {
    let dir: URL
    let dbURL: URL
    let cacheRoot: URL
    let appDB: DefaultAppDB

    func cleanup() {
        try? FileManager.default.removeItem(at: dir)
    }
}

struct CacheDeletionRouterStack {
    let router: AppRouter
    let coordinator: TrainingSessionCoordinator
    let acceptance: DownloadAcceptanceRunner
    let settings: SettingsStore
}

enum CacheDeletionTestSupport {
    static func makeEnv(prefix: String = "CacheDeleteAlias") throws -> CacheDeletionTestEnv {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("app.sqlite")
        let cacheRoot = dir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let appDB = try DefaultAppDB(dbPath: dbURL)
        try appDB.resetAllTrainingProgress(toCapital: 100_000)
        return CacheDeletionTestEnv(dir: dir, dbURL: dbURL, cacheRoot: cacheRoot, appDB: appDB)
    }

    static func makeHealthySqlite(
        stockCode: String = "600519",
        stockName: String? = nil,
        schemaVersion: Int = 2,
        startDatetime: Int64 = 1_700_000_000
    ) throws -> (url: URL, cleanup: () -> Void) {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = schemaVersion
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        let baseDate = Date(timeIntervalSince1970: TimeInterval(startDatetime))
        let dayStart0 = cal.startOfDay(for: baseDate)
        var comps = cal.dateComponents([.year, .month, .day], from: dayStart0)
        comps.hour = 9
        comps.minute = 33
        guard let startDate = cal.date(from: comps) else {
            throw AppError.internalError(module: "test", detail: "failed to construct fixture startDate")
        }
        let atomicStart = Int64(startDate.timeIntervalSince1970)
        let step: Int64 = schemaVersion == 3 ? 60 : 180
        let lastDT = atomicStart + 7 * step
        let bounds = try calendarBounds(for: lastDT, calendar: cal)
        opts.meta = TrainingSetMeta(
            stockCode: stockCode,
            stockName: stockName ?? "测试\(stockCode)",
            startDatetime: startDatetime,
            endDatetime: lastDT
        )
        opts.candles = makeFixtureCandles(
            schemaVersion: schemaVersion,
            atomicStart: atomicStart,
            lastDT: lastDT,
            bounds: bounds
        )
        return try TrainingSetSQLiteFixture.make(opts)
    }

    private static func calendarBounds(
        for dt: Int64,
        calendar cal: Calendar
    ) throws -> (daily: Int64, weekly: Int64, monthly: Int64) {
        let dayStart = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(dt)))
        let pyWeekday = (cal.component(.weekday, from: dayStart) + 5) % 7
        guard let monday = cal.date(byAdding: .day, value: -pyWeekday, to: dayStart) else {
            throw AppError.internalError(module: "test", detail: "failed to compute week start")
        }
        var mComps = cal.dateComponents([.year, .month], from: dayStart)
        mComps.day = 1
        guard let monthStart = cal.date(from: mComps) else {
            throw AppError.internalError(module: "test", detail: "failed to compute month start")
        }
        return (
            Int64(dayStart.timeIntervalSince1970),
            Int64(monday.timeIntervalSince1970),
            Int64(monthStart.timeIntervalSince1970)
        )
    }

    private static func makeFixtureCandles(
        schemaVersion: Int,
        atomicStart: Int64,
        lastDT: Int64,
        bounds: (daily: Int64, weekly: Int64, monthly: Int64)
    ) -> [(Period, [(Int64, Int?, Int)])] {
        if schemaVersion == 3 {
            let m1 = (0..<8).map { i in (atomicStart + Int64(i) * 60, Optional(i), i) }
            return [
                (.m1, m1),
                (.m3, [(atomicStart + 2 * 60, nil, 2), (lastDT, nil, 7)]),
                (.m5, [(atomicStart + 4 * 60, nil, 4), (lastDT, nil, 7)]),
                (.m15, [(lastDT, nil, 7)]),
                (.m30, [(lastDT, nil, 7)]),
                (.m60, [(lastDT, nil, 7)]),
                (.daily, [(bounds.daily, nil, 7)]),
                (.weekly, [(bounds.weekly, nil, 7)]),
                (.monthly, [(bounds.monthly, nil, 7)])
            ]
        }
        let m3 = (0..<8).map { i in (atomicStart + Int64(i) * 180, Optional(i), i) }
        return [
            (.m3, m3),
            (.m15, [(lastDT, nil, 7)]),
            (.m60, [(atomicStart + 3 * 180, nil, 3), (lastDT, nil, 7)]),
            (.daily, [(bounds.daily, nil, 7)]),
            (.weekly, [(bounds.weekly, nil, 7)]),
            (.monthly, [(bounds.monthly, nil, 7)])
        ]
    }

    static func makeZip(in dir: URL, sqliteURL: URL, name: String) throws -> (zipURL: URL, crcHex: String) {
        let data = try Data(contentsOf: sqliteURL)
        let res = try ZipFixture.makeMinimalSqliteZip(
            in: dir,
            zipFileName: "\(name).zip",
            sqliteFileName: "\(name).sqlite",
            sqlitePayload: data
        )
        return (res.zipURL, res.expectedCRC32Hex)
    }

    static func sha256AndSize(of url: URL) throws -> (sha256: String, byteSize: Int64) {
        let data = try Data(contentsOf: url)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return (sha, Int64(data.count))
    }

    @MainActor
    static func makeRouterStack(
        appDB: DefaultAppDB,
        cache: DefaultFileSystemCacheManager,
        api: (any APIClient)? = nil
    ) -> CacheDeletionRouterStack {
        let settings = SettingsStore(settingsDAO: appDB, resetPort: appDB)
        let resolvedAPI: any APIClient = api ?? StubCacheDeletionAPIClient(downloadURL: URL(fileURLWithPath: "/dev/null"))
        let dbFactory = DefaultTrainingSetDBFactory()
        let acceptance = DownloadAcceptanceRunner(
            api: resolvedAPI,
            cache: cache,
            dbFactory: dbFactory,
            journal: appDB,
            integrity: DefaultZipIntegrityVerifier(),
            extractor: DefaultZipExtractor(),
            dataVerifier: FakeTrainingSetDataVerifier(),
            cleaner: DefaultDownloadAcceptanceCleaner()
        )
        let coordinator = TrainingSessionCoordinator(
            dbFactory: dbFactory,
            recordRepo: appDB,
            pendingRepo: appDB,
            pendingReplayRepo: appDB,
            reviewArchiveRepo: appDB,
            finalization: appDB,
            settingsDAO: appDB,
            cache: cache,
            settings: settings
        )
        let router = AppRouter(
            coordinator: coordinator,
            settings: settings,
            acceptance: acceptance,
            recordRepo: appDB,
            pendingRepo: appDB,
            cache: cache
        )
        return CacheDeletionRouterStack(
            router: router,
            coordinator: coordinator,
            acceptance: acceptance,
            settings: settings
        )
    }

    static func insertRecord(
        appDB: DefaultAppDB,
        filename: String,
        schemaVersion: Int = 2,
        stockCode: String = "600519",
        stockName: String? = nil,
        createdAt: Int64 = 100
    ) throws -> Int64 {
        let activeEpoch = try appDB.activeEpoch()
        return try appDB.insertRecord(
            TrainingRecord(
                id: nil,
                trainingSetFilename: filename,
                trainingSetSchemaVersion: schemaVersion,
                createdAt: createdAt,
                stockCode: stockCode,
                stockName: stockName ?? "测试\(stockCode)",
                startYear: 2023,
                startMonth: 11,
                totalCapital: 100_000,
                profit: 0,
                returnRate: 0,
                maxDrawdown: 0,
                buyCount: 0,
                sellCount: 0,
                feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
                finalTick: 3
            ).withEpoch(id: activeEpoch.id, revision: activeEpoch.revision),
            ops: [],
            drawings: []
        )
    }

    static func makePendingTraining(
        filename: String,
        schemaVersion: Int = 2,
        sessionKey: String = "sk-del",
        epoch: TrainingEpoch
    ) throws -> PendingTraining {
        PendingTraining(
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_000,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0),
            sessionKey: sessionKey
        ).withEpoch(id: epoch.id, revision: epoch.revision)
    }

    static func makePendingReplay(
        recordId: Int64,
        filename: String,
        schemaVersion: Int = 2
    ) throws -> PendingReplay {
        PendingReplay(
            recordId: recordId,
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: 1,
            upperPeriod: .m60,
            lowerPeriod: .daily,
            positionData: try JSONEncoder().encode(PositionManager()),
            cashBalance: 100_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.00025, minCommissionEnabled: true),
            tradeOperations: [],
            lossy: LossyDrawingArray(elements: []),
            startedAt: 1_700_000_050,
            accumulatedCapital: 100_000,
            drawdown: DrawdownAccumulator(peakCapital: 100_000, maxDrawdown: 0)
        )
    }
}
