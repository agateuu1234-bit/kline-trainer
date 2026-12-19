import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// PendingReplayRepository 静态方法实现。pending_replay 表 CHECK(id = 1)：永远 0 或 1 行。
/// 镜像 PendingTrainingRepositoryImpl（去 session_key，加 record_id）。
enum PendingReplayRepositoryImpl {

    static func saveReplay(_ db: Database, replay p: PendingReplay,
                           requireExistingRecord: Bool = false) throws {
        try validateReplayOwner(
            schemaVersion: p.trainingSetSchemaVersion,
            writerVersion: p.writerVersion,
            replaySessionKey: p.replaySessionKey
        )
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
        let encodedStyle = DrawingDefaultStyleColumn.encode(p.drawingDefaultStyle)
        let tableCols = Set(try db.columns(in: "pending_replay").map(\.name))

        var columnNames = [
            "id", "record_id", "training_set_filename", "training_set_schema_version",
            "global_tick_index", "upper_period", "lower_period", "position_data",
            "fee_snapshot", "trade_operations", "drawings", "started_at",
            "accumulated_capital", "cash_balance", "drawdown", "drawing_default_style"
        ]
        var values: [(any DatabaseValueConvertible)?] = [
            1, p.recordId, p.trainingSetFilename, p.trainingSetSchemaVersion, p.globalTickIndex,
            p.upperPeriod.rawValue, p.lowerPeriod.rawValue, positionB64, feeJSON, opsJSON,
            drawingsJSON, p.startedAt, p.accumulatedCapital, p.cashBalance, drawdownJSON, encodedStyle
        ]
        if tableCols.contains("writer_version") {
            columnNames.append("writer_version")
            values.append(p.writerVersion)
        } else if p.writerVersion != nil {
            throw AppError.persistence(.dbCorrupted)
        }
        if tableCols.contains("replay_session_key") {
            columnNames.append("replay_session_key")
            values.append(p.replaySessionKey)
        } else if p.replaySessionKey != nil {
            throw AppError.persistence(.dbCorrupted)
        }
        let placeholders = Array(repeating: "?", count: columnNames.count).joined(separator: ", ")
        let sql: String = """
            INSERT OR REPLACE INTO pending_replay
              (\(columnNames.joined(separator: ", ")))
            VALUES (\(placeholders))
            """
        try db.execute(sql: sql, arguments: StatementArguments(values))
        try PendingPeriodStateSidecar.saveReplayState(
            db,
            recordId: p.recordId,
            startedAt: p.startedAt,
            replaySessionKey: p.replaySessionKey,
            state: p.periodPaneState
        )
    }

    static func loadReplay(_ db: Database) throws -> PendingReplay? {
        guard let row = try Row.fetchOne(db, sql:
            "SELECT * FROM pending_replay WHERE id = 1") else { return nil }
        guard let positionData = Data(base64Encoded: try StrictRowStorage.strictText(row, "position_data")) else {
            throw AppError.persistence(.dbCorrupted)
        }
        guard let upper = Period(rawValue: try StrictRowStorage.strictText(row, "upper_period")),
              let lower = Period(rawValue: try StrictRowStorage.strictText(row, "lower_period")) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let schemaVersion = try StrictRowStorage.optionalInt(row, "training_set_schema_version") ?? 2
        let writerVersion = try StrictRowStorage.optionalInt(row, "writer_version")
        let replaySessionKey = try StrictRowStorage.optionalText(row, "replay_session_key")
        try validateReplayOwner(
            schemaVersion: schemaVersion,
            writerVersion: writerVersion,
            replaySessionKey: replaySessionKey
        )
        let (fee, ops, lossy, drawdown) = try decodeReplayJSONPayloads(row, schemaVersion: schemaVersion)
        let recordId = try StrictRowStorage.strictInt64(row, "record_id")
        let startedAt = try StrictRowStorage.strictInt64(row, "started_at")
        let periodPaneState = try PendingPeriodStateSidecar.loadReplayState(
            db,
            recordId: recordId,
            startedAt: startedAt,
            replaySessionKey: replaySessionKey
        )
        return PendingReplay(
            recordId: recordId,
            trainingSetFilename: try StrictRowStorage.strictText(row, "training_set_filename"),
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: try StrictRowStorage.strictInt(row, "global_tick_index"),
            upperPeriod: upper, lowerPeriod: lower,
            positionData: positionData,
            cashBalance: try StrictRowStorage.strictDouble(row, "cash_balance"),
            feeSnapshot: fee,
            tradeOperations: ops, lossy: lossy,
            startedAt: startedAt,
            accumulatedCapital: try StrictRowStorage.strictDouble(row, "accumulated_capital"),
            drawdown: drawdown,
            drawingDefaultStyle: DrawingDefaultStyleColumn.decode(try StrictRowStorage.optionalText(row, "drawing_default_style")),
            periodPaneState: periodPaneState,
            writerVersion: writerVersion,
            replaySessionKey: replaySessionKey
        )
    }

    static func clearReplay(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM pending_replay WHERE id = 1")
        try PendingPeriodStateSidecar.clearReplayState(db)
    }

    // codex plan-R3-F1：条件清——仅当单槽属于该记录（终局/discard，防删别的记录的槽）。原子，无读写竞态。
    // Task 3b：旧接口仅允许清理 legacy 无 key 槽（replay_session_key IS NULL），避免同秒替换误清带新 key 的槽。
    static func clearReplay(_ db: Database, ifRecordId recordId: Int64) throws {
        let hasKeyColumn = try db.columns(in: "pending_replay").contains { $0.name == "replay_session_key" }
        let sql: String = hasKeyColumn
            ? "DELETE FROM pending_replay WHERE id = 1 AND record_id = ? AND replay_session_key IS NULL"
            : "DELETE FROM pending_replay WHERE id = 1 AND record_id = ?"
        try db.execute(sql: sql, arguments: [recordId])
        if db.changesCount > 0 {
            try PendingPeriodStateSidecar.clearReplayState(db)
        }
    }

    static func clearReplay(_ db: Database, ifReplaySessionKey replaySessionKey: String) throws -> Bool {
        guard LedgerKernel.isNonEmptyTrimmedKey(replaySessionKey) else { return false }
        let hasKeyColumn = try db.columns(in: "pending_replay").contains { $0.name == "replay_session_key" }
        guard hasKeyColumn else { return false }
        try db.execute(
            sql: """
                DELETE FROM pending_replay
                WHERE id = 1
                  AND typeof(replay_session_key) = 'text'
                  AND replay_session_key = ?
                """,
            arguments: [replaySessionKey]
        )
        guard db.changesCount > 0 else { return false }
        try PendingPeriodStateSidecar.clearReplayState(db)
        return true
    }

    static func clearReplay(_ db: Database, ifCASToken token: PendingSlotCASToken) throws -> Bool {
        guard token.kind == .replay,
              let currentToken = try RawSQLiteRowEncoder.pendingReplayToken(db),
              currentToken == token else {
            return false
        }
        try clearReplay(db)
        return true
    }

    // codex plan-R11-F1：轻量元数据——只读元数据列（不解码 payload），
    // 故损坏 payload 不会让本方法抛。resume-first 用它先判槽归属，避免一条损坏槽阻塞所有记录的 replay。
    static func loadReplaySlotInfo(_ db: Database) throws -> ReplaySlotInfo? {
        let tableCols = Set(try db.columns(in: "pending_replay").map(\.name))
        let optionalCols = [
            "training_set_schema_version",
            "writer_version",
            "replay_session_key"
        ].filter { tableCols.contains($0) }
        let selectList = (["record_id", "training_set_filename", "started_at"] + optionalCols).joined(separator: ", ")
        let sql: String = "SELECT \(selectList) FROM pending_replay WHERE id = 1"
        guard let row = try Row.fetchOne(db, sql: sql, arguments: StatementArguments()) else { return nil }
        let schemaVersion = try StrictRowStorage.optionalInt(row, "training_set_schema_version") ?? 2
        return ReplaySlotInfo(
            recordId: try StrictRowStorage.strictInt64(row, "record_id"),
            trainingSetFilename: try StrictRowStorage.strictText(row, "training_set_filename"),
            trainingSetSchemaVersion: schemaVersion,
            writerVersion: try StrictRowStorage.optionalInt(row, "writer_version"),
            startedAt: try StrictRowStorage.strictInt64(row, "started_at"),
            replaySessionKey: try StrictRowStorage.optionalText(row, "replay_session_key")
        )
    }

    private static func validateReplayOwner(
        schemaVersion: Int,
        writerVersion: Int?,
        replaySessionKey: String?
    ) throws {
        guard schemaVersion == 2 || schemaVersion == 3 else {
            throw AppError.persistence(.dbCorrupted)
        }
        switch writerVersion {
        case nil:
            guard replaySessionKey == nil else {
                throw AppError.persistence(.dbCorrupted)
            }
        case LedgerWriterVersion.v1ExactCash:
            guard schemaVersion == 3, LedgerKernel.isNonEmptyTrimmedKey(replaySessionKey) else {
                throw AppError.persistence(.dbCorrupted)
            }
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private static func decodeReplayJSONPayloads(
        _ row: Row,
        schemaVersion: Int
    ) throws -> (FeeSnapshot, [TradeOperation], LossyDrawingArray, DrawdownAccumulator) {
        let feeJSON = try StrictRowStorage.strictText(row, "fee_snapshot")
        let opsJSON = try StrictRowStorage.strictText(row, "trade_operations")
        let drawingsJSON = try StrictRowStorage.strictText(row, "drawings")
        let drawdownJSON = try StrictRowStorage.strictText(row, "drawdown")
        do {
            // schemaVersion == 2 保留 legacy 清洗；schemaVersion == 3 (含 writerVersion nil 与 1) 原始解码且非法即 fail-closed。
            let fee = try StrictRowStorage.decodeRawFee(feeJSON, schemaVersion: schemaVersion)
            let ops = try RecordRepositoryImpl.jsonDecode(opsJSON, as: [TradeOperation].self)
            // 有损解码（P1a Task 11）：单条未知/未来 toolType 只跳过、不整组失败；整体数组结构性损坏
            // （非法 JSON/非顶层数组）仍 → .dbCorrupted（LossyDrawingArray.decode 内部保持该语义）。
            let lossy = try LossyDrawingArray.decode(Data(drawingsJSON.utf8))
            let drawdown = try RecordRepositoryImpl.jsonDecode(drawdownJSON, as: DrawdownAccumulator.self)
            return (fee, ops, lossy, drawdown)
        } catch {
            throw (error as? AppError) ?? AppError.persistence(.dbCorrupted)
        }
    }
}
