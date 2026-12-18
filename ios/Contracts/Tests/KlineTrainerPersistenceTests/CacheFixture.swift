// ios/Contracts/Tests/KlineTrainerPersistenceTests/CacheFixture.swift
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
import KlineTrainerContracts

enum CacheFixture {
    /// 创建唯一 cache root in temp，调用方负责 teardown
    static func makeTempCacheRoot() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func makeTempAppDB() throws -> (db: DefaultAppDB, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CacheDB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        let cleanup: () -> Void = { try? FileManager.default.removeItem(at: dir) }
        return (db, cleanup)
    }

    /// 写一个含合法 meta + klines 的真实 v2/v3 sqlite 到 temp，返回 URL
    static func makeValidSqlite(schemaVersion: Int = 2, stockCode: String = "600001") throws -> URL {
        var opts = TrainingSetSQLiteFixture.ConfigOptions()
        opts.userVersion = schemaVersion
        opts.meta = TrainingSetMeta(
            stockCode: stockCode,
            stockName: "测试\(stockCode)",
            startDatetime: 1_700_000_000,
            endDatetime: 1_700_086_400
        )
        if schemaVersion == 3 {
            let base: Int64 = 1_700_000_000
            let m1 = (0..<8).map { i in (base + Int64(i) * 60, Optional(i), i) }
            let last = base + 7 * 60
            opts.candles = [
                (.m1, m1),
                (.m3, [(base + 2 * 60, nil, 2), (last, nil, 7)]),
                (.m5, [(base + 4 * 60, nil, 4), (last, nil, 7)]),
                (.m15, [(last, nil, 7)]),
                (.m30, [(last, nil, 7)]),
                (.m60, [(last, nil, 7)]),
                (.daily, [(1_699_977_600, nil, 7)]),
                (.weekly, [(1_699_804_800, nil, 7)]),
                (.monthly, [(1_698_768_000, nil, 7)]),
            ]
        }
        let (url, _) = try TrainingSetSQLiteFixture.make(opts)
        return url
    }

    static func meta(id: Int, filename: String, schemaVersion: Int = 2) -> TrainingSetMetaItem {
        TrainingSetMetaItem(
            id: id, stockCode: "600001", stockName: "测试600001",
            filename: filename, schemaVersion: schemaVersion,
            contentHash: "deadbeef")
    }

    static func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
