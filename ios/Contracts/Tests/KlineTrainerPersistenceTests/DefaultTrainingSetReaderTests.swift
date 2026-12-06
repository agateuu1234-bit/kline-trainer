import XCTest
@preconcurrency import GRDB
import KlineTrainerContracts
@testable import KlineTrainerPersistence

final class DefaultTrainingSetReaderTests: XCTestCase {
    private var cleanups: [() -> Void] = []

    override func tearDown() {
        cleanups.forEach { $0() }
        cleanups.removeAll()
        super.tearDown()
    }

    // MARK: - loadAllCandles

    func test_loadAllCandles_groupsByPeriod() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(1_000, 0, 0), (1_180, 1, 1), (1_360, 2, 2)]),
            (.m15, [(1_360, nil, 2)]),
            (.m60, [(1_360, nil, 2)]),
            (.daily, [(1_000, nil, 2)]),
            (.weekly, [(1_000, nil, 2)]),
            (.monthly, [(1_000, nil, 2)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)

        let candles = try reader.loadAllCandles()

        XCTAssertEqual(candles.keys.count, 6)
        XCTAssertEqual(candles[.m3]?.count, 3)
        XCTAssertEqual(candles[.daily]?.count, 1)
        XCTAssertEqual(candles[.m3]?[0].datetime, 1_000)
        XCTAssertEqual(candles[.m3]?[0].globalIndex, 0)
        XCTAssertEqual(candles[.m3]?[0].endGlobalIndex, 0)
        XCTAssertEqual(candles[.daily]?[0].globalIndex, nil)
        XCTAssertEqual(candles[.daily]?[0].endGlobalIndex, 2)

        reader.close()
    }

    func test_loadAllCandles_unknownPeriodRawValue_throwsDbCorrupted() throws {
        let (url, cleanup) = try TrainingSetSQLiteFixture.make()
        cleanups.append(cleanup)

        // 注入坏 row：用 do-block 强制 ARC 释放 write queue，再 factory open
        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume, end_global_index)
                    VALUES ('not_a_period', 999, 1.0, 2.0, 0.5, 1.5, 100, 99)
                    """)
            }
        }  // writeQueue 出作用域，ARC 释放

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)

        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    func test_close_thenLoadMeta_throwsInternalError() throws {
        let (url, cleanup) = try TrainingSetSQLiteFixture.make()
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        reader.close()

        XCTAssertThrowsError(try reader.loadMeta()) { err in
            guard case AppError.internalError(let module, let detail) = err else {
                return XCTFail("Expected .internalError, got \(err)")
            }
            XCTAssertEqual(module, "P3b")
            XCTAssertEqual(detail, "reader closed")
        }
    }

    func test_close_isIdempotent() throws {
        let (url, cleanup) = try TrainingSetSQLiteFixture.make()
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        reader.close()
        reader.close()  // 再次 close 不抛
        XCTAssertTrue(true, "close() called twice without crash")
    }

    func test_close_thenLoadAllCandles_throwsInternalError() throws {
        let (url, cleanup) = try TrainingSetSQLiteFixture.make()
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        reader.close()

        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.internalError(let module, _) = err else {
                return XCTFail("Expected .internalError, got \(err)")
            }
            XCTAssertEqual(module, "P3b")
        }
    }

    // MARK: - corrupt row data（codex round 1 HIGH-2 加测）

    /// 列类型 mismatch（SQLite manifest typing 允许 INTEGER 列存 TEXT 字串）→ .dbCorrupted
    func test_loadAllCandles_wrongTypeInColumn_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipKlinesTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                // schema 不带 NOT NULL，模拟数据 corruption / 旧 schema
                try db.execute(sql: """
                CREATE TABLE klines (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    period TEXT, datetime INTEGER,
                    open REAL, high REAL, low REAL, close REAL,
                    volume INTEGER,
                    amount REAL, ma66 REAL,
                    boll_upper REAL, boll_mid REAL, boll_lower REAL,
                    macd_diff REAL, macd_dea REAL, macd_bar REAL,
                    global_index INTEGER, end_global_index INTEGER
                )
                """)
                // datetime 列存 TEXT 字串（SQLite manifest typing 允许）
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume, end_global_index)
                    VALUES ('m3', 'not_a_timestamp', 1.0, 2.0, 0.5, 1.5, 100, 0)
                    """)
            }
        }

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// NULL 出现在 NOT NULL 语义列（KLineCandle.datetime 是 Int64）→ .dbCorrupted
    func test_loadAllCandles_nullInRequiredColumn_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipKlinesTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                try db.execute(sql: """
                CREATE TABLE klines (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    period TEXT, datetime INTEGER,
                    open REAL, high REAL, low REAL, close REAL,
                    volume INTEGER,
                    amount REAL, ma66 REAL,
                    boll_upper REAL, boll_mid REAL, boll_lower REAL,
                    macd_diff REAL, macd_dea REAL, macd_bar REAL,
                    global_index INTEGER, end_global_index INTEGER
                )
                """)
                // volume 列 NULL（KLineCandle.volume: Int64 是 NOT NULL 语义）
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume, end_global_index)
                    VALUES ('m3', 1000, 1.0, 2.0, 0.5, 1.5, NULL, 0)
                    """)
            }
        }

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    // MARK: - endGlobalIndex 单调性校验（codex round 2 HIGH-2）

    /// duplicate end_global_index（同 period 内重复值）→ .dbCorrupted
    func test_loadAllCandles_duplicateEndGlobalIndexInPeriod_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(1_000, 0, 0), (1_180, 1, 1), (1_360, 2, 1)]),  // endGIdx 1 重复
            (.m15, [(1_360, nil, 2)]),
            (.m60, [(1_360, nil, 2)]),
            (.daily, [(1_000, nil, 2)]),
            (.weekly, [(1_000, nil, 2)]),
            (.monthly, [(1_000, nil, 2)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)

        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// non-increasing end_global_index（同 period 内倒序）→ .dbCorrupted
    /// SQL ORDER BY 已按 end_global_index 升序，要构造 non-increasing 必须有重复或 NULL；
    /// 这里用 NULL 末位+先递增后 NULL 的边界（NULL 在 SQLite ORDER BY ASC 排首位）。
    /// 实际测试同 period 内出现两个值 ASC 后，第二个 SELECT 顺位反而 ≤ 前者只有 duplicate；
    /// 这个 test 用跨 period 边界（不同 period 间不校验）+ 同 period duplicate 双重覆盖。
    func test_loadAllCandles_nonStrictlyIncreasingAcrossSamePeriod_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(1_000, 0, 5), (1_180, 1, 5)]),  // 两条 endGIdx 都是 5（duplicate）
            (.m15, [(1_180, nil, 1)]),
            (.m60, [(1_180, nil, 1)]),
            (.daily, [(1_000, nil, 1)]),
            (.weekly, [(1_000, nil, 1)]),
            (.monthly, [(1_000, nil, 1)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)

        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    // MARK: - .m3 globalIndex contract（codex round 3 HIGH-1）

    /// .m3 行 globalIndex 为 nil → .dbCorrupted
    /// (spec: smallest-period global_index 是全局 tick 轴，必须非 nil)
    func test_loadAllCandles_m3GlobalIndexNil_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(1_000, nil, 0), (1_180, nil, 1)]),
            (.m15, [(1_180, nil, 1)]),
            (.m60, [(1_180, nil, 1)]),
            (.daily, [(1_000, nil, 1)]),
            (.weekly, [(1_000, nil, 1)]),
            (.monthly, [(1_000, nil, 1)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)

        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// .m3 globalIndex != endGlobalIndex（同一根 K 线起止索引应相等）→ .dbCorrupted
    func test_loadAllCandles_m3GlobalIndexMismatchEndGlobalIndex_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(1_000, 0, 0), (1_180, 7, 1)]),  // 第二根 globalIndex=7 ≠ endGlobalIndex=1
            (.m15, [(1_180, nil, 1)]),
            (.m60, [(1_180, nil, 1)]),
            (.daily, [(1_000, nil, 1)]),
            (.weekly, [(1_000, nil, 1)]),
            (.monthly, [(1_000, nil, 1)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)

        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// 高周期 endGlobalIndex 超出 m3 范围（不存在对应 m3 tick）→ .dbCorrupted
    func test_loadAllCandles_higherPeriodEndGlobalIndexOutOfRange_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(1_000, 0, 0), (1_180, 1, 1)]),  // m3Max = 1
            (.m15, [(1_180, nil, 1)]),
            (.m60, [(1_180, nil, 1)]),
            (.daily, [(1_000, nil, 99)]),           // 99 > 1
            (.weekly, [(1_000, nil, 1)]),
            (.monthly, [(1_000, nil, 1)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)

        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    // MARK: - klines numeric typeof + m3 missing fallthrough（codex round 4 HIGH-1 + MEDIUM）

    /// klines numeric 列存 TEXT 字串 → SQL typeof() 校验拦截 → .dbCorrupted
    /// （绕过 GRDB Decodable silent coerce-to-0/0.0；测试用非 m3 行确保不被 m3 contract 短路覆盖）
    func test_loadAllCandles_klinesWrongTypeInNumericColumn_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipKlinesTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                try db.execute(sql: """
                CREATE TABLE klines (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    period TEXT NOT NULL, datetime INTEGER NOT NULL,
                    open REAL NOT NULL, high REAL NOT NULL, low REAL NOT NULL, close REAL NOT NULL,
                    volume INTEGER NOT NULL,
                    amount REAL, ma66 REAL,
                    boll_upper REAL, boll_mid REAL, boll_lower REAL,
                    macd_diff REAL, macd_dea REAL, macd_bar REAL,
                    global_index INTEGER, end_global_index INTEGER NOT NULL
                )
                """)
                // 先插一条合法 m3 锚点（保证 m3 contract pass，不被短路）
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume, global_index, end_global_index)
                    VALUES ('3m', 1000, 1.0, 2.0, 0.5, 1.5, 100, 0, 0)
                    """)
                // daily 行 datetime 列存 TEXT 字串 → typeof = 'text' ≠ 'integer'/'null'
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume, end_global_index)
                    VALUES ('daily', 'not_a_timestamp', 1.0, 2.0, 0.5, 1.5, 100, 0)
                    """)
            }
        }

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// m3 missing 但高周期数据存在 → 缺 global tick 轴锚点 → .dbCorrupted
    func test_loadAllCandles_m3MissingButHigherPeriodPresent_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.daily, [(1_000, nil, 0)]),  // 仅 daily，无 m3
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)

        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// klines 表为空 → 返回空字典（plan §4 设计决策：caller 处理）
    func test_loadAllCandles_emptyKlinesTable_returnsEmptyDict() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = []  // 完全无数据
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)

        let candles = try reader.loadAllCandles()
        XCTAssertTrue(candles.isEmpty, "Expected empty dict for empty klines table")
        reader.close()
    }

    // MARK: - OHLC 语义校验（codex round 6 HIGH）

    /// All-zero OHLC（违反 positive 假设）→ .dbCorrupted
    /// （Geometry.PriceRange.calculate 假定正价，0 会让坐标映射 division-by-zero）
    func test_loadAllCandles_ohlcAllZero_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipKlinesTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                try db.execute(sql: """
                CREATE TABLE klines (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    period TEXT NOT NULL, datetime INTEGER NOT NULL,
                    open REAL NOT NULL, high REAL NOT NULL, low REAL NOT NULL, close REAL NOT NULL,
                    volume INTEGER NOT NULL,
                    amount REAL, ma66 REAL,
                    boll_upper REAL, boll_mid REAL, boll_lower REAL,
                    macd_diff REAL, macd_dea REAL, macd_bar REAL,
                    global_index INTEGER, end_global_index INTEGER NOT NULL
                )
                """)
                // 全 0 OHLC
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume, global_index, end_global_index)
                    VALUES ('3m', 1000, 0.0, 0.0, 0.0, 0.0, 100, 0, 0)
                    """)
            }
        }

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// low > high（违反 OHLC 序关系）→ .dbCorrupted
    func test_loadAllCandles_ohlcLowGreaterThanHigh_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipKlinesTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                try db.execute(sql: """
                CREATE TABLE klines (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    period TEXT NOT NULL, datetime INTEGER NOT NULL,
                    open REAL NOT NULL, high REAL NOT NULL, low REAL NOT NULL, close REAL NOT NULL,
                    volume INTEGER NOT NULL,
                    amount REAL, ma66 REAL,
                    boll_upper REAL, boll_mid REAL, boll_lower REAL,
                    macd_diff REAL, macd_dea REAL, macd_bar REAL,
                    global_index INTEGER, end_global_index INTEGER NOT NULL
                )
                """)
                // low=2.0 > high=1.0
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume, global_index, end_global_index)
                    VALUES ('3m', 1000, 1.5, 1.0, 2.0, 1.2, 100, 0, 0)
                    """)
            }
        }

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// Negative volume → .dbCorrupted
    func test_loadAllCandles_negativeVolume_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipKlinesTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                try db.execute(sql: """
                CREATE TABLE klines (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    period TEXT NOT NULL, datetime INTEGER NOT NULL,
                    open REAL NOT NULL, high REAL NOT NULL, low REAL NOT NULL, close REAL NOT NULL,
                    volume INTEGER NOT NULL,
                    amount REAL, ma66 REAL,
                    boll_upper REAL, boll_mid REAL, boll_lower REAL,
                    macd_diff REAL, macd_dea REAL, macd_bar REAL,
                    global_index INTEGER, end_global_index INTEGER NOT NULL
                )
                """)
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume, global_index, end_global_index)
                    VALUES ('3m', 1000, 1.0, 2.0, 0.5, 1.5, -1, 0, 0)
                    """)
            }
        }

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    // MARK: - .m3 datetime 严格递增（persistence-scope RFC 校验 1）

    /// v2 .m3 datetime 随 endGlobalIndex 递增而下降（endGlobalIndex 仍严格递增，隔离校验 1，不触 L90）→ .dbCorrupted
    func test_loadAllCandles_m3DatetimeDescending_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(200, 0, 0), (100, 1, 1)]),   // datetime 200 → 100 下降；endGIdx 0,1 严格递增
            (.m15, [(200, nil, 1)]),
            (.m60, [(200, nil, 1)]),
            (.daily, [(100, nil, 1)]),
            (.weekly, [(100, nil, 1)]),
            (.monthly, [(100, nil, 1)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// v2 .m3 datetime 重复（500,500），endGlobalIndex 严格递增 0,1 → 隔离校验 1（非 L90）→ .dbCorrupted
    func test_loadAllCandles_m3DatetimeDuplicate_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(500, 0, 0), (500, 1, 1)]),
            (.m15, [(500, nil, 1)]),
            (.m60, [(500, nil, 1)]),
            (.daily, [(500, nil, 1)]),
            (.weekly, [(500, nil, 1)]),
            (.monthly, [(500, nil, 1)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    // MARK: - 聚合 open 落 endGlobalIndex 窗口（persistence-scope RFC 校验 2）

    /// 聚合 open datetime 解析到 s > endGlobalIndex（open 越窗末）→ .dbCorrupted
    /// 强 fixture：m3 5 根，daily datetime=1360 → s=2，但 endGlobalIndex=1（s 在 m3 范围内但 > 窗末）。
    func test_loadAllCandles_aggregateOpenPastWindowEnd_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(1000, 0, 0), (1180, 1, 1), (1360, 2, 2), (1540, 3, 3), (1720, 4, 4)]),
            (.m15, [(1720, nil, 4)]),
            (.m60, [(1720, nil, 4)]),
            (.daily, [(1360, nil, 1)]),   // s=partitioningIndex{>=1360}=2 > endGlobalIndex=1
            (.weekly, [(1000, nil, 4)]),
            (.monthly, [(1000, nil, 4)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// 聚合 datetime 大于所有 m3（future-overflow）→ s=m3.count > endGlobalIndex → .dbCorrupted
    func test_loadAllCandles_aggregateFutureOverflow_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(1000, 0, 0), (1180, 1, 1), (1360, 2, 2), (1540, 3, 3), (1720, 4, 4)]),
            (.m15, [(1720, nil, 4)]),
            (.m60, [(1720, nil, 4)]),
            (.daily, [(9999, nil, 4)]),   // s=5 (=m3.count) > endGlobalIndex=4
            (.weekly, [(1000, nil, 4)]),
            (.monthly, [(1000, nil, 4)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    /// pre-window 聚合（datetime < m3[0]、endGlobalIndex=0 后端 clamp）→ s=0 ≤ 0 → 通过（R1-H1 不回归 killer）
    /// pre-window 聚合（早于 m3[0] 所属日历日、end_global_index=0）→ s=0 ≤ 0 → 通过（R1-H1 不回归）
    func test_loadAllCandles_preWindowAggregate_loadsSuccessfully() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func ts(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0) -> Int64 {
            var comps = DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: 0)
            comps.timeZone = cal.timeZone
            return Int64(cal.date(from: comps)!.timeIntervalSince1970)
        }
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.candles = [
            (.m3, [(ts(2026, 3, 27, 9, 33), 0, 0), (ts(2026, 3, 27, 9, 36), 1, 1), (ts(2026, 3, 27, 9, 39), 2, 2)]),
            (.m15, [(ts(2026, 3, 27, 9, 45), nil, 2)]),
            (.m60, [(ts(2026, 3, 27, 10, 30), nil, 2)]),
            (.daily, [(ts(2026, 3, 26), nil, 0)]),
            (.weekly, [(ts(2026, 3, 23), nil, 2)]),
            (.monthly, [(ts(2026, 3, 1), nil, 2)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        let candles = try reader.loadAllCandles()
        XCTAssertEqual(candles[.m3]?.count, 3)
        XCTAssertEqual(candles[.daily]?.count, 1)
        reader.close()
    }

    /// klines optional REAL 列（amount/ma66/boll_*/macd_*）存 TEXT → typeof 校验拦截 → .dbCorrupted
    /// （codex round 5 MEDIUM；round 4 narrowing scope 时漏掉的 optional REAL 列补完）
    func test_loadAllCandles_klinesWrongTypeInOptionalRealColumn_throwsDbCorrupted() throws {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.skipKlinesTable = true
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)

        do {
            let writeQueue = try GRDB.DatabaseQueue(path: url.path)
            try writeQueue.write { db in
                try db.execute(sql: """
                CREATE TABLE klines (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    period TEXT NOT NULL, datetime INTEGER NOT NULL,
                    open REAL NOT NULL, high REAL NOT NULL, low REAL NOT NULL, close REAL NOT NULL,
                    volume INTEGER NOT NULL,
                    amount REAL, ma66 REAL,
                    boll_upper REAL, boll_mid REAL, boll_lower REAL,
                    macd_diff REAL, macd_dea REAL, macd_bar REAL,
                    global_index INTEGER, end_global_index INTEGER NOT NULL
                )
                """)
                // m3 锚点合法
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume, global_index, end_global_index)
                    VALUES ('3m', 1000, 1.0, 2.0, 0.5, 1.5, 100, 0, 0)
                    """)
                // ma66 列存 TEXT 字串（optional REAL，会被 GRDB silent coerce 为 0.0）
                try db.execute(sql: """
                    INSERT INTO klines (period, datetime, open, high, low, close, volume,
                                        ma66, global_index, end_global_index)
                    VALUES ('3m', 1180, 1.0, 2.0, 0.5, 1.5, 100, 'not_a_number', 1, 1)
                    """)
            }
        }

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        XCTAssertThrowsError(try reader.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
            }
        }
        reader.close()
    }

    // MARK: - 切片二 V1–V4：非 .m3 零桶并列、SQL datetime 次序键与精确反算

    func test_loadAllCandles_v2_preAxisZeroTies_reverseInsertOrder_returnsSortedByDatetime() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func ts(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0) -> Int64 {
            var comps = DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: 0)
            comps.timeZone = cal.timeZone
            return Int64(cal.date(from: comps)!.timeIntervalSince1970)
        }
        let jan = ts(2026, 1, 1), feb = ts(2026, 2, 1), mar = ts(2026, 3, 1)
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        // Intentionally insert Feb before Jan with tied end_global_index == 0;
        // without SQL `ORDER BY period, end_global_index, datetime`, Feb arrives first and fails.
        opts.candles = [
            (.m3, [(ts(2026, 3, 27, 9, 33), 0, 0), (ts(2026, 3, 27, 9, 45), 1, 1)]),
            (.m15, [(ts(2026, 3, 26, 15, 0), nil, 0), (ts(2026, 3, 27, 9, 45), nil, 1)]),
            (.m60, [(ts(2026, 3, 27, 10, 30), nil, 1)]),
            (.daily, [(ts(2026, 3, 27), nil, 1)]),
            (.weekly, [(ts(2026, 3, 23), nil, 1)]),
            (.monthly, [(feb, nil, 0), (jan, nil, 0), (mar, nil, 1)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
        let loaded = try reader.loadAllCandles()
        XCTAssertEqual(loaded[.monthly]?.map(\.datetime), [jan, feb, mar])
        XCTAssertEqual(loaded[.monthly]?.map(\.endGlobalIndex), [0, 0, 1])
        reader.close()
    }

    func test_loadAllCandles_v2_rejectsNonM3GlobalIndex_staleFormula_andDuplicateMonthlyBucket() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func ts(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0) -> Int64 {
            var comps = DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: 0)
            comps.timeZone = cal.timeZone
            return Int64(cal.date(from: comps)!.timeIntervalSince1970)
        }
        let m3Rows: [(Int64, Int?, Int)] = [
            (ts(2026, 3, 27, 9, 33), 0, 0),
            (ts(2026, 3, 27, 9, 45), 1, 1),
        ]
        let invalidCases: [[(Period, [(datetime: Int64, gIdx: Int?, endGIdx: Int)])]] = [
            // V1: non-.m3 with non-nil global_index
            [
                (.m3, m3Rows),
                (.m15, [(ts(2026, 3, 27, 9, 45), 1, 1)]),
                (.m60, [(ts(2026, 3, 27, 10, 30), nil, 1)]),
                (.daily, [(ts(2026, 3, 27), nil, 1)]),
                (.weekly, [(ts(2026, 3, 23), nil, 1)]),
                (.monthly, [(ts(2026, 3, 1), nil, 1)]),
            ],
            // V2 Reject B: stale opening-labelled 15m index (09:33 claimed to have endGIdx = 1)
            [
                (.m3, m3Rows),
                (.m15, [(ts(2026, 3, 27, 9, 33), nil, 1)]),
                (.m60, [(ts(2026, 3, 27, 10, 30), nil, 1)]),
                (.daily, [(ts(2026, 3, 27), nil, 1)]),
                (.weekly, [(ts(2026, 3, 23), nil, 1)]),
                (.monthly, [(ts(2026, 3, 1), nil, 1)]),
            ],
            // V2: duplicate calendar bucket in positive monthly index
            [
                (.m3, m3Rows),
                (.m15, [(ts(2026, 3, 27, 9, 45), nil, 1)]),
                (.m60, [(ts(2026, 3, 27, 10, 30), nil, 1)]),
                (.daily, [(ts(2026, 3, 27), nil, 1)]),
                (.weekly, [(ts(2026, 3, 23), nil, 1)]),
                (.monthly, [(ts(2026, 3, 1), nil, 1), (ts(2026, 3, 2), nil, 1)]),
            ],
        ]
        for caseCandles in invalidCases {
            var opts = TrainingSetSQLiteFixture.ConfigOptions()
            opts.candles = caseCandles
            let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
            cleanups.append(cleanup)
            let reader = try DefaultTrainingSetDBFactory().openAndVerify(file: url, expectedSchemaVersion: 2)
            XCTAssertThrowsError(try reader.loadAllCandles()) { err in
                guard case AppError.persistence(.dbCorrupted) = err else {
                    return XCTFail("Expected .persistence(.dbCorrupted), got \(err)")
                }
            }
            reader.close()
        }
    }

    // MARK: - Slice 2 RED: Complete v3 & v3 invariants

    func test_loadAllCandles_validV3_allNinePeriods_succeedsAndExposesSchemaVersion3() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        func ts(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0) -> Int64 {
            var c = DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: 0)
            c.timeZone = cal.timeZone
            return Int64(cal.date(from: c)!.timeIntervalSince1970)
        }
        let dt0 = ts(2026, 3, 27, 9, 31)
        let dt1 = ts(2026, 3, 27, 9, 32)
        let dt2 = ts(2026, 3, 27, 9, 33)
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = 3
        opts.candles = [
            (.m1, [(dt0, 0, 0), (dt1, 1, 1), (dt2, 2, 2)]),
            (.m3, [(dt2, nil, 2)]),
            (.m5, [(ts(2026, 3, 27, 9, 35), nil, 2)]),
            (.m15, [(ts(2026, 3, 27, 9, 45), nil, 2)]),
            (.m30, [(ts(2026, 3, 27, 10, 0), nil, 2)]),
            (.m60, [(ts(2026, 3, 27, 10, 30), nil, 2)]),
            (.daily, [(ts(2026, 3, 27), nil, 2)]),
            (.weekly, [(ts(2026, 3, 23), nil, 2)]),
            (.monthly, [(ts(2026, 3, 1), nil, 2)]),
        ]
        let (url, cleanup) = try TrainingSetSQLiteFixture.make(opts)
        cleanups.append(cleanup)
        let reader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: url, supportedSchemaVersions: SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS
        )
        XCTAssertEqual(reader.schemaVersion, 3)
        let candles = try reader.loadAllCandles()
        XCTAssertEqual(Set(candles.keys), Set(Period.allCases))
        XCTAssertNil(candles[.m3]?.first?.globalIndex)
        XCTAssertEqual(candles[.m1]?.map(\.globalIndex), [0, 1, 2])
        reader.close()
    }

    func test_loadAllCandles_v3MissingM5OrNonNilM3GlobalIndex_throwsDbCorrupted() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TrainingSetPeriodSemantics.shanghaiTimeZone
        func ts(_ y: Int, _ m: Int, _ d: Int, _ hh: Int = 0, _ mm: Int = 0) -> Int64 {
            var c = DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: 0)
            c.timeZone = cal.timeZone
            return Int64(cal.date(from: c)!.timeIntervalSince1970)
        }
        let dt0 = ts(2026, 3, 27, 9, 31)
        let baseV3: [(Period, [(datetime: Int64, gIdx: Int?, endGIdx: Int)])] = [
            (.m1, [(dt0, 0, 0)]),
            (.m3, [(ts(2026, 3, 27, 9, 33), nil, 0)]),
            (.m5, [(ts(2026, 3, 27, 9, 35), nil, 0)]),
            (.m15, [(ts(2026, 3, 27, 9, 45), nil, 0)]),
            (.m30, [(ts(2026, 3, 27, 10, 0), nil, 0)]),
            (.m60, [(ts(2026, 3, 27, 10, 30), nil, 0)]),
            (.daily, [(ts(2026, 3, 27), nil, 0)]),
            (.weekly, [(ts(2026, 3, 23), nil, 0)]),
            (.monthly, [(ts(2026, 3, 1), nil, 0)]),
        ]

        // Missing .m5
        var missingOpts = TrainingSetSQLiteFixture.ConfigOptions()
        missingOpts.userVersion = 3
        missingOpts.candles = baseV3.filter { $0.0 != .m5 }
        let (u1, c1) = try TrainingSetSQLiteFixture.make(missingOpts)
        cleanups.append(c1)
        let r1 = try DefaultTrainingSetDBFactory().openAndVerify(file: u1, expectedSchemaVersion: 3)
        XCTAssertThrowsError(try r1.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .dbCorrupted for missing .m5 in v3, got \(err)")
            }
        }
        r1.close()

        // Non-nil .m3 global_index in v3
        var badM3Opts = TrainingSetSQLiteFixture.ConfigOptions()
        badM3Opts.userVersion = 3
        badM3Opts.candles = baseV3.map { $0.0 == .m3 ? (.m3, [(ts(2026, 3, 27, 9, 33), 0, 0)]) : $0 }
        let (u2, c2) = try TrainingSetSQLiteFixture.make(badM3Opts)
        cleanups.append(c2)
        let r2 = try DefaultTrainingSetDBFactory().openAndVerify(file: u2, expectedSchemaVersion: 3)
        XCTAssertThrowsError(try r2.loadAllCandles()) { err in
            guard case AppError.persistence(.dbCorrupted) = err else {
                return XCTFail("Expected .dbCorrupted for non-nil .m3 globalIndex in v3, got \(err)")
            }
        }
        r2.close()
    }
}
