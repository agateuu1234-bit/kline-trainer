import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// P3a Factory 默认实现。每次 openAndVerify 创建独立 read-only DatabaseQueue。
/// 校验顺序（fail-fast）：
/// 1. 文件存在性（GRDB SQLITE_CANTOPEN 翻译）
/// 2. PRAGMA user_version 与 expectedSchemaVersion 一致
/// 3. meta 表至少 1 行（取首行；通过 MetaRow throwing decode 抗 corrupt rows）
/// 通过则返回 DefaultTrainingSetReader，已加载并 cache meta。
///
/// 设计：read closure 内只做 IO 取值（不抛 AppError）；校验逻辑全部在闭包外。
/// meta 取值用 FetchableRecord + Decodable（per codex round 2 HIGH-1）：
/// 列类型 mismatch / NULL 出现在 NOT NULL 语义列 → 抛 RowDecodingError，
/// 外层 catch 翻译为 AppError.persistence(.dbCorrupted)，不再 fatalError。
public struct DefaultTrainingSetDBFactory: TrainingSetDBFactory {
    public init() {}

    public func openAndVerify(file: URL, expectedSchemaVersion: Int) throws -> TrainingSetReader {
        try openAndVerify(file: file, supportedSchemaVersions: [expectedSchemaVersion])
    }

    public func openAndVerify(file: URL, supportedSchemaVersions: Set<Int>) throws -> TrainingSetReader {
        let allowed = supportedSchemaVersions.intersection(SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS)
        guard let fallbackExpected = allowed.sorted().last else {
            throw AppError.trainingSet(.versionMismatch(
                expected: TRAINING_SET_SCHEMA_VERSION,
                got: supportedSchemaVersions.sorted().last ?? 0
            ))
        }

        do {
            var config = Configuration()
            config.readonly = true
            let queue = try DatabaseQueue(path: file.path, configuration: config)

            // Phase 1：先校验 user_version，meta SELECT 之前不接触任何 schema-dependent 表
            let userVersion: Int = try queue.read { db in
                guard let v = try Int.fetchOne(db, sql: "PRAGMA user_version") else {
                    throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: "pragma user_version returned nil")
                }
                return v
            }
            guard SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS.contains(userVersion),
                  supportedSchemaVersions.contains(userVersion) else {
                throw AppError.trainingSet(.versionMismatch(expected: fallbackExpected, got: userVersion))
            }

            // Phase 2：版本对齐后才读 meta（exact 1 row + 类型与边界 sanity check）
            let (metaCount, badTypeCount, metaRow) = try queue.read { db -> (Int, Int, MetaRow?) in
                let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM meta") ?? 0
                let badCount = try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM meta
                    WHERE typeof(stock_code) NOT IN ('text','null')
                       OR typeof(stock_name) NOT IN ('text','null')
                       OR typeof(start_datetime) NOT IN ('integer','null')
                       OR typeof(end_datetime) NOT IN ('integer','null')
                    """) ?? 0
                let m = try MetaRow.fetchOne(db, sql: """
                    SELECT stock_code, stock_name, start_datetime, end_datetime
                    FROM meta LIMIT 1
                    """)
                return (count, badCount, m)
            }

            if badTypeCount > 0 {
                throw AppError.persistence(.dbCorrupted)
            }
            if metaCount == 0 {
                throw AppError.trainingSet(.emptyData)
            }
            guard metaCount == 1, let m = metaRow else {
                throw AppError.persistence(.dbCorrupted)
            }
            if m.stockCode.isEmpty || m.stockName.isEmpty ||
               m.startDatetime <= 0 || m.endDatetime < m.startDatetime {
                throw AppError.persistence(.dbCorrupted)
            }

            // Phase 3：校验 klines 表及必备列完整性
            let klinesColumns: Set<String> = try queue.read { db in
                let names = try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info('klines')")
                return Set(names)
            }
            let requiredColumns: Set<String> = [
                "period", "datetime", "open", "high", "low", "close", "volume",
                "amount", "ma66", "boll_upper", "boll_mid", "boll_lower",
                "macd_diff", "macd_dea", "macd_bar", "global_index", "end_global_index"
            ]
            guard requiredColumns.isSubset(of: klinesColumns) else {
                throw AppError.persistence(.dbCorrupted)
            }

            let cachedMeta = TrainingSetMeta(
                stockCode: m.stockCode,
                stockName: m.stockName,
                startDatetime: m.startDatetime,
                endDatetime: m.endDatetime
            )
            return DefaultTrainingSetReader(queue: queue, cachedMeta: cachedMeta, schemaVersion: userVersion)
        } catch {
            throw PersistenceErrorMapping.translate(error, fileURL: file)
        }
    }
}
