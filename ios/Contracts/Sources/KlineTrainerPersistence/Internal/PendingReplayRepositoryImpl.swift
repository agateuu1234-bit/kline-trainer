import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// PendingReplayRepository 静态方法实现。pending_replay 表 CHECK(id = 1)：永远 0 或 1 行。
/// 镜像 PendingTrainingRepositoryImpl（去 session_key，加 record_id）。
enum PendingReplayRepositoryImpl {

    static func saveReplay(_ db: Database, replay p: PendingReplay,
                           requireExistingRecord: Bool = false) throws {
        if requireExistingRecord {
            let exists = try Int.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM training_records WHERE id = ?)",
                arguments: [p.recordId]) ?? 0
            guard exists == 1 else {
                throw AppError.internalError(
                    module: "P4-Epoch",
                    detail: "orphan pending replay record \(p.recordId)")
            }
        }
        let positionB64 = p.positionData.base64EncodedString()
        let feeJSON = try RecordRepositoryImpl.jsonEncode(p.feeSnapshot)
        let opsJSON = try RecordRepositoryImpl.jsonEncode(p.tradeOperations)
        // 保真+保序：直接重发 p.lossy（有序 known+unknown）——**不重排、不把 unknown append 到 known 后面**
        // （codex R5-high）。load 得到的 p.lossy 已含原有序未识别条；未编辑的 load→save 逐字节+保序无损。
        let drawingsJSON = String(decoding: try p.lossy.encoded(), as: UTF8.self)
        let drawdownJSON = try RecordRepositoryImpl.jsonEncode(p.drawdown)

        try db.execute(sql: """
            INSERT OR REPLACE INTO pending_replay
              (id, record_id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
               position_data, fee_snapshot, trade_operations, drawings,
               started_at, accumulated_capital, cash_balance, drawdown,
               drawing_default_style)
            VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                p.recordId, p.trainingSetFilename, p.trainingSetSchemaVersion, p.globalTickIndex,
                p.upperPeriod.rawValue, p.lowerPeriod.rawValue,
                positionB64, feeJSON, opsJSON, drawingsJSON,
                p.startedAt, p.accumulatedCapital, p.cashBalance, drawdownJSON,
                DrawingDefaultStyleColumn.encode(p.drawingDefaultStyle)
            ])
        try PendingPeriodStateSidecar.saveReplayState(
            db,
            recordId: p.recordId,
            startedAt: p.startedAt,
            state: p.periodPaneState
        )
    }

    static func loadReplay(_ db: Database) throws -> PendingReplay? {
        guard let row = try Row.fetchOne(db, sql:
            "SELECT * FROM pending_replay WHERE id = 1") else { return nil }
        let positionB64: String = row["position_data"]
        guard let positionData = Data(base64Encoded: positionB64) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let upperRaw: String = row["upper_period"]
        let lowerRaw: String = row["lower_period"]
        guard let upper = Period(rawValue: upperRaw),
              let lower = Period(rawValue: lowerRaw) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let feeJSON: String = row["fee_snapshot"]
        let opsJSON: String = row["trade_operations"]
        let drawingsJSON: String = row["drawings"]
        let drawdownJSON: String = row["drawdown"]
        // codex plan-R11-F1：所有 payload JSON 解码失败统一映射 .dbCorrupted——
        // 确保 resumePendingReplay 能用"是否 .dbCorrupted"确定区分"已验证损坏槽"vs"瞬态错误"。
        let fee: FeeSnapshot
        let ops: [TradeOperation]
        let lossy: LossyDrawingArray
        let drawdown: DrawdownAccumulator
        do {
            fee = try RecordRepositoryImpl.jsonDecode(feeJSON, as: FeeSnapshot.self)
                .sanitizedForLegacyCorruption()  // WB-1：清除 legacy 负/非有限 commissionRate
            ops = try RecordRepositoryImpl.jsonDecode(opsJSON, as: [TradeOperation].self)
            // 有损解码（P1a Task 11）：单条未知/未来 toolType 只跳过、不整组失败；整体数组结构性损坏
            // （非法 JSON/非顶层数组）仍 → .dbCorrupted（LossyDrawingArray.decode 内部保持该语义）。
            lossy = try LossyDrawingArray.decode(Data(drawingsJSON.utf8))
            drawdown = try RecordRepositoryImpl.jsonDecode(drawdownJSON, as: DrawdownAccumulator.self)
        } catch {
            throw (error as? AppError) ?? AppError.persistence(.dbCorrupted)
        }
        let schemaVersion: Int = row["training_set_schema_version"] ?? 2
        let recordId: Int64 = row["record_id"]
        let startedAt: Int64 = row["started_at"]
        let periodPaneState = try PendingPeriodStateSidecar.loadReplayState(
            db,
            recordId: recordId,
            startedAt: startedAt
        )
        return PendingReplay(
            recordId: recordId,
            trainingSetFilename: row["training_set_filename"],
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: row["global_tick_index"],
            upperPeriod: upper, lowerPeriod: lower,
            positionData: positionData,
            cashBalance: row["cash_balance"],
            feeSnapshot: fee,
            tradeOperations: ops, lossy: lossy,
            startedAt: startedAt,
            accumulatedCapital: row["accumulated_capital"],
            drawdown: drawdown,
            drawingDefaultStyle: DrawingDefaultStyleColumn.decode(row["drawing_default_style"]),
            periodPaneState: periodPaneState
        )
    }

    static func clearReplay(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM pending_replay WHERE id = 1")
        try PendingPeriodStateSidecar.clearReplayState(db)
    }

    // codex plan-R3-F1：条件清——仅当单槽属于该记录（终局/discard，防删别的记录的槽）。原子，无读写竞态。
    static func clearReplay(_ db: Database, ifRecordId recordId: Int64) throws {
        try db.execute(sql: "DELETE FROM pending_replay WHERE id = 1 AND record_id = ?",
                       arguments: [recordId])
        if db.changesCount > 0 {
            try PendingPeriodStateSidecar.clearReplayState(db)
        }
    }

    // codex plan-R11-F1：轻量元数据——只读 record_id/training_set_filename（简单列，不解码 payload），
    // 故损坏 payload 不会让本方法抛。resume-first 用它先判槽归属，避免一条损坏槽阻塞所有记录的 replay。
    static func loadReplaySlotInfo(_ db: Database) throws -> ReplaySlotInfo? {
        guard let row = try Row.fetchOne(db, sql:
            "SELECT record_id, training_set_filename, training_set_schema_version FROM pending_replay WHERE id = 1") else { return nil }
        let schemaVersion: Int = row["training_set_schema_version"] ?? 2
        return ReplaySlotInfo(
            recordId: row["record_id"],
            trainingSetFilename: row["training_set_filename"],
            trainingSetSchemaVersion: schemaVersion
        )
    }
}
