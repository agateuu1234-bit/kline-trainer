import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// P3b Reader 默认实现。
/// - 持有 var queue: DatabaseQueue?；close 设 nil 触发 ARC 释放（per spec L1848 "释放 DatabaseQueue"）
/// - cached meta 在 init 时已加载，loadMeta O(1)
/// - close 后 read 抛 AppError.internalError（caller 误用，不是 IO 故障）
/// - loadAllCandles row 取值用 throwing decode（per codex round 1 HIGH-2）：
///   列类型不匹配 / NULL 出现在 NOT NULL 列 → 抛 AppError.persistence(.dbCorrupted)，
///   不再 fatalError
public final class DefaultTrainingSetReader: TrainingSetReader, @unchecked Sendable {
    private var queue: DatabaseQueue?
    private let cachedMeta: TrainingSetMeta
    public let schemaVersion: Int
    private var isClosed: Bool = false
    private let lock = NSLock()

    init(queue: DatabaseQueue, cachedMeta: TrainingSetMeta, schemaVersion: Int? = nil) {
        self.queue = queue
        self.cachedMeta = cachedMeta
        if let schemaVersion {
            self.schemaVersion = schemaVersion
        } else {
            self.schemaVersion = (try? queue.read { db in try Int.fetchOne(db, sql: "PRAGMA user_version") }) ?? 2
        }
    }

    public func loadMeta() throws -> TrainingSetMeta {
        try ensureOpen()
        return cachedMeta
    }

    public func loadAllCandles() throws -> [Period: [KLineCandle]] {
        let q = try ensureOpen()
        let kRows: [KLineRow]
        do {
            kRows = try q.read { db in
                // SQL 层 typeof() 校验，绕过 GRDB Decodable 在 TEXT-in-INT/REAL 列的 silent
                // coerce-to-0/0.0（per codex round 4 HIGH-1，与 meta 同模式）：
                // klines 关键 NOT NULL 列必须 storage class 严格匹配 schema affinity。
                let badCount = try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM klines
                    WHERE typeof(period) NOT IN ('text','null')
                       OR typeof(datetime) NOT IN ('integer','null')
                       OR typeof(open) NOT IN ('real','integer','null')
                       OR typeof(high) NOT IN ('real','integer','null')
                       OR typeof(low) NOT IN ('real','integer','null')
                       OR typeof(close) NOT IN ('real','integer','null')
                       OR typeof(volume) NOT IN ('integer','null')
                       OR typeof(end_global_index) NOT IN ('integer','null')
                       OR typeof(global_index) NOT IN ('integer','null')
                       OR typeof(amount) NOT IN ('real','integer','null')
                       OR typeof(ma66) NOT IN ('real','integer','null')
                       OR typeof(boll_upper) NOT IN ('real','integer','null')
                       OR typeof(boll_mid) NOT IN ('real','integer','null')
                       OR typeof(boll_lower) NOT IN ('real','integer','null')
                       OR typeof(macd_diff) NOT IN ('real','integer','null')
                       OR typeof(macd_dea) NOT IN ('real','integer','null')
                       OR typeof(macd_bar) NOT IN ('real','integer','null')
                    """) ?? 0
                if badCount > 0 {
                    throw AppError.persistence(.dbCorrupted)
                }
                // FetchableRecord + Decodable 走 GRDB 内部 throwing decode 路径：
                // 列类型 mismatch / NULL 出现在 NOT NULL 列 → 抛 RowDecodingError，
                // 由外层 catch 翻译为 AppError.persistence(.dbCorrupted)
                return try KLineRow.fetchAll(db, sql: """
                SELECT period, datetime, open, high, low, close, volume,
                       amount, ma66, boll_upper, boll_mid, boll_lower,
                       macd_diff, macd_dea, macd_bar, global_index, end_global_index
                FROM klines
                ORDER BY period, end_global_index, datetime
                """)
            }
        } catch let app as AppError {
            throw app
        } catch let dbErr as DatabaseError {
            // SQLite IO 错误（缺表 / 损坏 / 权限）走 PersistenceErrorMapping 翻译
            throw PersistenceErrorMapping.translate(dbErr)
        } catch {
            // RowDecodingError / 其它 row decode 异常 → schema 与 data 不一致 = .dbCorrupted
            throw AppError.persistence(.dbCorrupted)
        }

        if kRows.isEmpty {
            return [:]
        }

        // 解码按 SQL `(period, end_global_index, datetime)` 次序读入并做未知 period 防护；
        // 非原子周期允许在 `end_global_index == 0` 上并列，跨日历/语义校验统一交由 `TrainingSetPeriodSemantics.validateAllCandles`。
        var result: [Period: [KLineCandle]] = [:]
        for r in kRows {
            guard let period = Period(rawValue: r.period) else {
                throw AppError.persistence(.dbCorrupted)
            }
            let candle = KLineCandle(
                period: period,
                datetime: r.datetime,
                open: r.open, high: r.high, low: r.low, close: r.close,
                volume: r.volume,
                amount: r.amount,
                ma66: r.ma66,
                bollUpper: r.bollUpper,
                bollMid: r.bollMid,
                bollLower: r.bollLower,
                macdDiff: r.macdDiff,
                macdDea: r.macdDea,
                macdBar: r.macdBar,
                globalIndex: r.globalIndex,
                endGlobalIndex: r.endGlobalIndex
            )
            result[period, default: []].append(candle)
        }

        try TrainingSetPeriodSemantics.validateAllCandles(
            result,
            schemaVersion: schemaVersion,
            requireCompletePeriods: true
        )
        return result
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        queue = nil  // ARC 释放 GRDB DatabaseQueue
        isClosed = true
    }

    @discardableResult
    private func ensureOpen() throws -> DatabaseQueue {
        lock.lock()
        defer { lock.unlock() }
        guard let q = queue, !isClosed else {
            throw AppError.internalError(module: "P3b", detail: "reader closed")
        }
        return q
    }
}
