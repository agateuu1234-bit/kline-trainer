import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// PendingTrainingRepository 静态方法实现。
/// pending_training 表 schema CHECK(id = 1)：永远 0 或 1 行。
enum PendingTrainingRepositoryImpl {

    static func savePending(_ db: Database, pending p: PendingTraining) throws {
        try validateSchemaAndWriter(schemaVersion: p.trainingSetSchemaVersion, writerVersion: p.writerVersion)
        let positionB64 = p.positionData.base64EncodedString()
        let feeJSON = try RecordRepositoryImpl.jsonEncode(p.feeSnapshot)
        let opsJSON = try RecordRepositoryImpl.jsonEncode(p.tradeOperations)
        // 保真+保序：直接重发 p.lossy（有序 known+unknown）——**不重排、不把 unknown append 到 known 后面**
        // （codex R5-high）。load 得到的 p.lossy 已含原有序未识别条；未编辑的 load→save 逐字节+保序无损。
        let drawingsJSON = String(decoding: try p.lossy.encoded(), as: UTF8.self)
        let drawdownJSON = try RecordRepositoryImpl.jsonEncode(p.drawdown)
        let encodedStyle = DrawingDefaultStyleColumn.encode(p.drawingDefaultStyle)
        let hasWriterVersion = try db.columns(in: "pending_training").contains { $0.name == "writer_version" }

        var columnNames = [
            "id", "training_set_filename", "training_set_schema_version", "global_tick_index",
            "upper_period", "lower_period", "position_data", "fee_snapshot", "trade_operations",
            "drawings", "started_at", "accumulated_capital", "cash_balance", "drawdown",
            "session_key", "drawing_default_style", "epoch_id", "epoch_revision"
        ]
        var values: [(any DatabaseValueConvertible)?] = [
            1, p.trainingSetFilename, p.trainingSetSchemaVersion, p.globalTickIndex,
            p.upperPeriod.rawValue, p.lowerPeriod.rawValue,
            positionB64, feeJSON, opsJSON, drawingsJSON,
            p.startedAt, p.accumulatedCapital, p.cashBalance, drawdownJSON,
            p.sessionKey, encodedStyle, p.epochId, p.epochRevision
        ]
        if hasWriterVersion {
            columnNames.append("writer_version")
            values.append(p.writerVersion)
        } else if p.writerVersion != nil {
            throw AppError.persistence(.dbCorrupted)
        }
        let placeholders = Array(repeating: "?", count: columnNames.count).joined(separator: ", ")
        let sql: String = """
            INSERT OR REPLACE INTO pending_training
              (\(columnNames.joined(separator: ", ")))
            VALUES (\(placeholders))
            """
        try db.execute(sql: sql, arguments: StatementArguments(values))
        try PendingPeriodStateSidecar.saveTrainingState(db, sessionKey: p.sessionKey, state: p.periodPaneState)
    }

    static func loadPending(_ db: Database) throws -> PendingTraining? {
        guard let row = try Row.fetchOne(db, sql:
            "SELECT * FROM pending_training WHERE id = 1") else { return nil }
        guard let positionData = Data(base64Encoded: try StrictRowStorage.strictText(row, "position_data")) else {
            throw AppError.persistence(.dbCorrupted)
        }
        guard let upper = Period(rawValue: try StrictRowStorage.strictText(row, "upper_period")),
              let lower = Period(rawValue: try StrictRowStorage.strictText(row, "lower_period")) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let schemaVersion = try StrictRowStorage.optionalInt(row, "training_set_schema_version") ?? 2
        let writerVersion = try StrictRowStorage.optionalInt(row, "writer_version")
        try validateSchemaAndWriter(schemaVersion: schemaVersion, writerVersion: writerVersion)
        let (fee, ops, lossy, drawdown) = try decodePendingJSONPayloads(row, schemaVersion: schemaVersion)
        guard let key = try StrictRowStorage.optionalText(row, "session_key") else {
            throw AppError.persistence(.dbCorrupted)
        }
        let periodPaneState = try PendingPeriodStateSidecar.loadTrainingState(db, sessionKey: key)
        return PendingTraining(
            trainingSetFilename: try StrictRowStorage.strictText(row, "training_set_filename"),
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: try StrictRowStorage.strictInt(row, "global_tick_index"),
            upperPeriod: upper, lowerPeriod: lower,
            positionData: positionData,
            cashBalance: try StrictRowStorage.strictDouble(row, "cash_balance"),
            feeSnapshot: fee,
            tradeOperations: ops, lossy: lossy,
            startedAt: try StrictRowStorage.strictInt64(row, "started_at"),
            accumulatedCapital: try StrictRowStorage.strictDouble(row, "accumulated_capital"),
            drawdown: drawdown,
            sessionKey: key,
            drawingDefaultStyle: DrawingDefaultStyleColumn.decode(try StrictRowStorage.optionalText(row, "drawing_default_style")),
            periodPaneState: periodPaneState,
            writerVersion: writerVersion
        ).withEpoch(
            id: try StrictRowStorage.optionalInt64(row, "epoch_id"),
            revision: try StrictRowStorage.optionalInt64(row, "epoch_revision")
        )
    }

    static func clearPending(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM pending_training WHERE id = 1")
        try PendingPeriodStateSidecar.clearTrainingState(db)
    }

    static func clearPending(_ db: Database, ifSessionKey sessionKey: String) throws -> Bool {
        guard !sessionKey.isEmpty else { return false }
        try db.execute(
            sql: """
            DELETE FROM pending_training
            WHERE id = 1
              AND typeof(session_key) = 'text'
              AND session_key = ?
            """,
            arguments: [sessionKey]
        )
        guard db.changesCount > 0 else {
            return false
        }
        try PendingPeriodStateSidecar.clearTrainingState(db)
        return true
    }

    static func clearPending(_ db: Database, ifCASToken token: PendingSlotCASToken) throws -> Bool {
        guard token.kind == .normal,
              let currentToken = try RawSQLiteRowEncoder.pendingTrainingToken(db),
              currentToken == token else {
            return false
        }
        try clearPending(db)
        return true
    }

    private static func validateSchemaAndWriter(schemaVersion: Int, writerVersion: Int?) throws {
        guard schemaVersion == 2 || schemaVersion == 3 else {
            throw AppError.persistence(.dbCorrupted)
        }
        if let writerVersion {
            guard writerVersion == LedgerWriterVersion.v1ExactCash, schemaVersion == 3 else {
                throw AppError.persistence(.dbCorrupted)
            }
        }
    }

    private static func decodePendingJSONPayloads(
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
