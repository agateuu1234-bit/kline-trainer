import XCTest
@preconcurrency import GRDB
import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class DefaultTrainingSetDBFactoryTests: XCTestCase {
    private var cleanups: [() -> Void] = []

    override func tearDown() {
        cleanups.forEach { $0() }
        cleanups.removeAll()
        super.tearDown()
    }

    // MARK: - versionMismatch

    func test_openAndVerify_userVersionMismatch_throwsVersionMismatch() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = 1
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        let factory = DefaultTrainingSetDBFactory()

        XCTAssertThrowsError(try factory.openAndVerify(file: url, expectedSchemaVersion: 2)) { err in
            guard case AppError.trainingSet(.versionMismatch(expected: 2, got: 1)) = err else {
                return XCTFail("Expected .trainingSet(.versionMismatch(2, 1)), got \(err)")
            }
        }
    }

    // MARK: - fileNotFound

    func test_openAndVerify_missingFile_throwsFileNotFound() {
        let nonexistent = FileManager.default.temporaryDirectory
            .appendingPathComponent("does-not-exist-\(UUID().uuidString).sqlite")

        let factory = DefaultTrainingSetDBFactory()

        XCTAssertThrowsError(try factory.openAndVerify(file: nonexistent, expectedSchemaVersion: 2)) { err in
            guard case AppError.trainingSet(.fileNotFound) = err else {
                return XCTFail("Expected .trainingSet(.fileNotFound), got \(err)")
            }
        }
    }

    // MARK: - emptyData

    func test_openAndVerify_emptyMetaTable_throwsEmptyData() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.meta = nil  // meta 表存在但 0 行
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        let factory = DefaultTrainingSetDBFactory()

        XCTAssertThrowsError(try factory.openAndVerify(file: url, expectedSchemaVersion: 2)) { err in
            guard case AppError.trainingSet(.emptyData) = err else {
                return XCTFail("Expected .trainingSet(.emptyData), got \(err)")
            }
        }
    }

    // MARK: - happy path

    func test_openAndVerify_validFile_returnsReaderWithMeta() throws {
        let (url, cleanup) = try TrainingSetSQLiteFixture.make()
        cleanups.append(cleanup)
        let factory = DefaultTrainingSetDBFactory()

        let reader = try factory.openAndVerify(file: url, expectedSchemaVersion: 2)
        let meta = try reader.loadMeta()

        XCTAssertEqual(meta.stockCode, "600001")
        XCTAssertEqual(meta.stockName, "测试股票")
        XCTAssertEqual(meta.startDatetime, 1_700_000_000)
        XCTAssertEqual(meta.endDatetime, 1_700_086_400)

        reader.close()
    }

    // MARK: - corrupt (missing meta table)

    func test_openAndVerify_missingMetaTable_throwsIoError() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipMetaTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        let factory = DefaultTrainingSetDBFactory()

        XCTAssertThrowsError(try factory.openAndVerify(file: url, expectedSchemaVersion: 2)) { err in
            // SQLite "no such table: meta" → DatabaseError.SQLITE_ERROR → .persistence(.ioError("sqlite_error_<code>"))
            // 精确 assert（不松绑 case AppError.persistence | .trainingSet）
            guard case AppError.persistence(.ioError(let token)) = err else {
                return XCTFail("Expected .persistence(.ioError), got \(err)")
            }
            XCTAssertTrue(token.hasPrefix("sqlite_error_"),
                          "Expected sanitized token sqlite_error_<code>, got \(token)")
        }
    }

    func test_openAndVerify_notSqliteFile_throwsDbCorrupted() throws {
        let perCallDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kline_trainer_persistence_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: perCallDir, withIntermediateDirectories: true)
        let url = perCallDir.appendingPathComponent("not_sqlite.sqlite")
        try "this is not sqlite".data(using: .utf8)!.write(to: url)
        cleanups.append { try? FileManager.default.removeItem(at: perCallDir) }

        let factory = DefaultTrainingSetDBFactory()

        XCTAssertThrowsError(try factory.openAndVerify(file: url, expectedSchemaVersion: 2)) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
    }

    // MARK: - meta corrupt rows（codex round 2 HIGH-1）

    /// meta INTEGER affinity 列存 TEXT 字串 → SQL typeof() 校验拦截 → .dbCorrupted
    /// （codex round 3 HIGH-2，绕过 GRDB Decodable silent coerce-to-0）
    func test_openAndVerify_metaWrongTypeInColumn_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipMetaTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                try db.execute(sql: """
                CREATE TABLE meta (
                    stock_code TEXT, stock_name TEXT,
                    start_datetime INTEGER, end_datetime INTEGER
                )
                """)
                // start_datetime 列存 TEXT 字串（typeof returns 'text'，非 'integer'/'null'）
                try db.execute(sql: """
                    INSERT INTO meta (stock_code, stock_name, start_datetime, end_datetime)
                    VALUES ('600001', '测试', 'not_a_timestamp', 2000)
                    """)
            }
        }

        let factory = DefaultTrainingSetDBFactory()
        XCTAssertThrowsError(try factory.openAndVerify(file: url, expectedSchemaVersion: 2)) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
    }

    /// meta sanity range 校验：stockCode 空 / startDatetime ≤ 0 / endDatetime < startDatetime → .dbCorrupted
    /// （codex round 3 HIGH-2，边界语义 sanity check）
    func test_openAndVerify_metaSanityRangeFailure_throwsDbCorrupted() throws {
        // 三个 sub-case 分别注入：合并到一个 test 减少样板代码
        let cases: [(stockCode: String, stockName: String, start: Int64, end: Int64)] = [
            ("", "测试", 1_700_000_000, 1_700_086_400),       // empty stockCode
            ("600001", "测试", 0, 1_700_086_400),              // startDatetime <= 0
            ("600001", "测试", 1_700_086_400, 1_700_000_000),  // endDatetime < startDatetime
        ]

        for c in cases {
            var opts = TrainingSetSQLiteFixture.ConfigOptions()
            opts.meta = TrainingSetMeta(
                stockCode: c.stockCode, stockName: c.stockName,
                startDatetime: c.start, endDatetime: c.end
            )
            let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
            cleanups.append(cleanup)

            let factory = DefaultTrainingSetDBFactory()
            XCTAssertThrowsError(
                try factory.openAndVerify(file: url, expectedSchemaVersion: 2),
                "Expected throw for case stockCode='\(c.stockCode)' start=\(c.start) end=\(c.end)"
            ) { err in
                guard case AppError.persistence(.dbCorrupted) = err else {
                    return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
                }
            }
        }
    }

    /// meta NOT NULL 列存 NULL → MetaRow throwing decode → .dbCorrupted（不再 fatalError）
    func test_openAndVerify_metaNullInRequiredColumn_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipMetaTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        // 注入 weakened-schema meta + NULL stock_code
        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                try db.execute(sql: """
                CREATE TABLE meta (
                    stock_code TEXT, stock_name TEXT,
                    start_datetime INTEGER, end_datetime INTEGER
                )
                """)
                try db.execute(sql: """
                    INSERT INTO meta (stock_code, stock_name, start_datetime, end_datetime)
                    VALUES (NULL, '测试', 1000, 2000)
                    """)
            }
        }

        let factory = DefaultTrainingSetDBFactory()
        XCTAssertThrowsError(try factory.openAndVerify(file: url, expectedSchemaVersion: 2)) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
    }

    // MARK: - version check ordering（codex round 5 HIGH-1）

    /// user_version mismatch + meta 表 missing（schema renamed/dropped）→ .versionMismatch
    /// 而非 .ioError —— 不能把版本不兼容文件误判为 IO 错误（破坏 spec §M0.1 版本恢复路径）
    func test_openAndVerify_versionMismatchWithMetaMissing_throwsVersionMismatchNotIoError() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = 999            // 期望 1，实际 999
        opts.skipMetaTable = true         // meta 表缺失
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        let factory = DefaultTrainingSetDBFactory()

        XCTAssertThrowsError(try factory.openAndVerify(file: url, expectedSchemaVersion: 2)) { err in
            // 必须先抛 versionMismatch，不能 fallthrough 到 .ioError("sqlite_error_*")
            guard case AppError.trainingSet(.versionMismatch(expected: 2, got: 999)) = err else {
                return XCTFail("Expected .trainingSet(.versionMismatch(2, 999)), got \(err)")
            }
        }
    }

    // MARK: - Slice 2 RED: Multi-version [2, 3], meta 1-row, klines schema & legacy forwarding

    func test_openAndVerify_supportedSchemaVersions2And3_succeedsAndBindsReaderSchemaVersion() throws {
        let factory = DefaultTrainingSetDBFactory()
        for ver in [2, 3] {
            var opts = TrainingSetSQLiteFixture.ConfigOptions()
            opts.userVersion = ver
            let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
            cleanups.append(cleanup)

            let reader = try factory.openAndVerify(
                file: url,
                supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS
            )
            XCTAssertEqual(reader.schemaVersion, ver)
            reader.close()
        }
    }

    func test_openAndVerify_emptyAllowedIntersection_rejectsBeforeOpeningSQLite() {
        let factory = DefaultTrainingSetDBFactory()
        let nonexistent = URL(fileURLWithPath: "/nonexistent/path/missing.sqlite")
        XCTAssertThrowsError(
            try factory.openAndVerify(file: nonexistent, supportedSchemaVersions: [4])
        ) { err in
            guard case AppError.trainingSet(.versionMismatch) = err else {
                return XCTFail("Expected .versionMismatch before opening SQLite, got \(err)")
            }
        }
        XCTAssertThrowsError(
            try factory.openAndVerify(file: nonexistent, supportedSchemaVersions: [])
        ) { err in
            guard case AppError.trainingSet(.versionMismatch) = err else {
                return XCTFail("Expected .versionMismatch for empty supportedSchemaVersions, got \(err)")
            }
        }
    }

    func test_openAndVerify_multipleMetaRows_throwsDbCorrupted() throws {
        let (url, cleanup) = try TrainingSetSQLiteFixture.make()
        cleanups.append(cleanup)
        do {
            let q = try GRDB.DatabaseQueue(path: url.path)
            try q.write { db in
                try db.execute(sql: """
                    INSERT INTO meta (stock_code, stock_name, start_datetime, end_datetime)
                    VALUES ('600002', '多余行', 1700000000, 1700086400)
                    """)
            }
        }
        XCTAssertThrowsError(
            try DefaultTrainingSetDBFactory().openAndVerify(
                file: url,
                supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS
            )
        ) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted) for >1 meta row, got \(err)")
            }
        }
    }

    func test_openAndVerify_missingKlinesColumnOrTable_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipKlinesTable = true
        let (missingKlinesURL, cleanup1) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup1)
        XCTAssertThrowsError(
            try DefaultTrainingSetDBFactory().openAndVerify(
                file: missingKlinesURL,
                supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS
            )
        ) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted) for missing klines, got \(err)")
            }
        }

        let (missingColURL, cleanup2) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup2)
        do {
            let q = try GRDB.DatabaseQueue(path: missingColURL.path)
            try q.write { db in
                try db.execute(sql: "CREATE TABLE klines (period TEXT, datetime INTEGER)")
            }
        }
        XCTAssertThrowsError(
            try DefaultTrainingSetDBFactory().openAndVerify(
                file: missingColURL,
                supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS
            )
        ) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted) for incomplete klines columns, got \(err)")
            }
        }
    }

    func test_legacyFactoryDefaultExtension_doesNotForwardUnsupportedV3Only() throws {
        final class LegacyOnlyV2Factory: TrainingSetDBFactory, @unchecked Sendable {
            final class DummyReader: TrainingSetReader, @unchecked Sendable {
                func loadMeta() throws -> TrainingSetMeta {
                    TrainingSetMeta(stockCode: "X", stockName: "Y", startDatetime: 1, endDatetime: 1)
                }
                func loadAllCandles() throws -> [Period: [KLineCandle]] { [:] }
                func close() {}
            }
            var called = false
            func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader {
                called = true
                XCTAssertEqual(expectedSchemaVersion, 2)
                return DummyReader()
            }
        }

        let legacy = LegacyOnlyV2Factory()
        let dummyURL = URL(fileURLWithPath: "/dev/null")
        XCTAssertThrowsError(try legacy.openAndVerify(file: dummyURL, supportedSchemaVersions: [3])) { err in
            guard case AppError.trainingSet(.versionMismatch) = err else {
                return XCTFail("Expected .versionMismatch, got \(err)")
            }
        }
        XCTAssertFalse(legacy.called)

        let reader = try legacy.openAndVerify(file: dummyURL, supportedSchemaVersions: [2, 3])
        XCTAssertTrue(legacy.called)
        XCTAssertEqual(reader.schemaVersion, 2)
    }
}
