import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

enum RawSQLiteStorageValue: Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(Data)
    case blob(Data)
}

struct RawSQLiteRowSnapshot {
    let columns: [String]
    let values: [String: RawSQLiteStorageValue]
    let sidecarKey: String
    let sidecarValue: RawSQLiteStorageValue?

    func encodeCASHash(kind: PendingSlotKind) throws -> PendingSlotCASToken {
        var encoder = PendingCASFrameEncoder()
        try encoder.appendLengthPrefixedUTF8("kline.pending.cas.v1")
        try encoder.appendLengthPrefixedUTF8(kind.rawValue)
        guard let count = UInt32(exactly: columns.count) else {
            throw AppError.persistence(.dbCorrupted)
        }
        encoder.appendUInt32(count)
        for column in columns {
            try encoder.appendLengthPrefixedUTF8(column)
            try encode(values[column] ?? .null, into: &encoder)
        }
        try encoder.appendLengthPrefixedUTF8(sidecarKey)
        if let sidecarValue {
            encoder.appendByte(0x01)
            try encode(sidecarValue, into: &encoder)
        } else {
            encoder.appendByte(0x00)
        }
        return PendingSlotCASToken(kind: kind, sha256: encoder.finalizedSHA256Hex())
    }

    private func encode(_ value: RawSQLiteStorageValue, into encoder: inout PendingCASFrameEncoder) throws {
        switch value {
        case .null:
            encoder.appendSQLiteNull()
        case .integer(let integer):
            encoder.appendSQLiteInteger(integer)
        case .real(let double):
            encoder.appendSQLiteReal(double)
        case .text(let bytes):
            try encoder.appendSQLiteTextBytes(bytes)
        case .blob(let bytes):
            try encoder.appendSQLiteBlobBytes(bytes)
        }
    }

    func textString(_ column: String) -> String? {
        guard case .text(let bytes) = values[column] else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    func int64Value(_ column: String) -> Int64? {
        guard case .integer(let integer) = values[column] else { return nil }
        return integer
    }

    func intValue(_ column: String) -> Int? {
        int64Value(column).flatMap(Int.init(exactly:))
    }

    func doubleValue(_ column: String) -> Double? {
        switch values[column] {
        case .real(let double):
            return double
        case .integer(let integer):
            return Double(integer)
        default:
            return nil
        }
    }

    func rawFeeSnapshot(column: String = "fee_snapshot") -> FeeSnapshot? {
        guard case .text(let bytes) = values[column] else { return nil }
        return try? JSONDecoder().decode(FeeSnapshot.self, from: bytes)
    }
}

enum RawSQLiteRowEncoder {
    static let pendingTrainingColumns: [String] = [
        "id",
        "training_set_filename",
        "global_tick_index",
        "upper_period",
        "lower_period",
        "position_data",
        "fee_snapshot",
        "trade_operations",
        "drawings",
        "started_at",
        "accumulated_capital",
        "cash_balance",
        "drawdown",
        "session_key",
        "drawing_default_style",
        "epoch_id",
        "epoch_revision",
        "training_set_schema_version",
        "writer_version"
    ]

    static let pendingReplayColumns: [String] = [
        "id",
        "record_id",
        "training_set_filename",
        "global_tick_index",
        "upper_period",
        "lower_period",
        "position_data",
        "fee_snapshot",
        "trade_operations",
        "drawings",
        "started_at",
        "accumulated_capital",
        "cash_balance",
        "drawdown",
        "drawing_default_style",
        "training_set_schema_version",
        "writer_version",
        "replay_session_key"
    ]

    static func pendingTrainingToken(_ db: Database) throws -> PendingSlotCASToken? {
        guard let snapshot = try fetchPendingTrainingSnapshot(db) else { return nil }
        return try snapshot.encodeCASHash(kind: .normal)
    }

    static func pendingReplayToken(_ db: Database) throws -> PendingSlotCASToken? {
        guard let snapshot = try fetchPendingReplaySnapshot(db) else { return nil }
        return try snapshot.encodeCASHash(kind: .replay)
    }

    static func fetchPendingTrainingSnapshot(_ db: Database) throws -> RawSQLiteRowSnapshot? {
        try fetchSnapshot(
            db,
            table: "pending_training",
            columns: pendingTrainingColumns,
            sidecarKey: PendingPeriodStateSidecar.keyTrainingState
        )
    }

    static func fetchPendingReplaySnapshot(_ db: Database) throws -> RawSQLiteRowSnapshot? {
        try fetchSnapshot(
            db,
            table: "pending_replay",
            columns: pendingReplayColumns,
            sidecarKey: PendingPeriodStateSidecar.keyReplayState
        )
    }

    private static func fetchSnapshot(
        _ db: Database,
        table: String,
        columns: [String],
        sidecarKey: String
    ) throws -> RawSQLiteRowSnapshot? {
        let existingColumns = Set(try db.columns(in: table).map(\.name))
        let activeColumns = columns.filter { existingColumns.contains($0) }
        guard !activeColumns.isEmpty else { return nil }
        let projections: String = activeColumns.enumerated().map { idx, col -> String in
            let quoted = "\"\(col)\""
            return "typeof(\(quoted)) AS t_\(idx), "
                + "CASE WHEN typeof(\(quoted)) = 'text' THEN CAST(\(quoted) AS BLOB) ELSE \(quoted) END AS v_\(idx)"
        }.joined(separator: ", ")
        let sql: String = "SELECT \(projections) FROM \"\(table)\" WHERE id = 1"
        guard let row = try Row.fetchOne(db, sql: sql, arguments: StatementArguments()) else { return nil }

        var values: [String: RawSQLiteStorageValue] = [:]
        values.reserveCapacity(activeColumns.count)
        for (idx, col) in activeColumns.enumerated() {
            values[col] = try extractValue(
                typeValue: row["t_\(idx)"] as DatabaseValue,
                payloadValue: row["v_\(idx)"] as DatabaseValue
            )
        }
        let sidecarValue = try fetchSidecarValue(db, key: sidecarKey)
        return RawSQLiteRowSnapshot(
            columns: activeColumns,
            values: values,
            sidecarKey: sidecarKey,
            sidecarValue: sidecarValue
        )
    }

    private static func fetchSidecarValue(_ db: Database, key: String) throws -> RawSQLiteStorageValue? {
        let sql: String = """
            SELECT typeof(value) AS t_val,
                   CASE WHEN typeof(value) = 'text' THEN CAST(value AS BLOB) ELSE value END AS v_val
            FROM settings WHERE key = ?
            """
        guard let row = try Row.fetchOne(db, sql: sql, arguments: [key]) else { return nil }
        return try extractValue(
            typeValue: row["t_val"] as DatabaseValue,
            payloadValue: row["v_val"] as DatabaseValue
        )
    }

    private static func extractValue(
        typeValue: DatabaseValue,
        payloadValue: DatabaseValue
    ) throws -> RawSQLiteStorageValue {
        guard case .string(let typeName) = typeValue.storage else {
            throw AppError.persistence(.dbCorrupted)
        }
        switch typeName {
        case "null":
            return .null
        case "integer":
            guard case .int64(let integer) = payloadValue.storage else {
                throw AppError.persistence(.dbCorrupted)
            }
            return .integer(integer)
        case "real":
            guard case .double(let double) = payloadValue.storage else {
                throw AppError.persistence(.dbCorrupted)
            }
            return .real(double)
        case "text":
            return .text(try extractBlobBytes(from: payloadValue))
        case "blob":
            return .blob(try extractBlobBytes(from: payloadValue))
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    private static func extractBlobBytes(from value: DatabaseValue) throws -> Data {
        switch value.storage {
        case .blob(let data):
            return data
        case .string(let string):
            return Data(string.utf8)
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }
}

enum StrictRowStorage {
    static func strictText(_ row: Row, _ column: String) throws -> String {
        guard row.hasColumn(column) else { throw AppError.persistence(.dbCorrupted) }
        let dbValue: DatabaseValue = row[column]
        guard case .string(let value) = dbValue.storage else {
            throw AppError.persistence(.dbCorrupted)
        }
        return value
    }

    static func optionalText(_ row: Row, _ column: String) throws -> String? {
        guard row.hasColumn(column) else { return nil }
        let dbValue: DatabaseValue = row[column]
        switch dbValue.storage {
        case .null:
            return nil
        case .string(let value):
            return value
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    static func strictInt64(_ row: Row, _ column: String) throws -> Int64 {
        guard row.hasColumn(column) else { throw AppError.persistence(.dbCorrupted) }
        let dbValue: DatabaseValue = row[column]
        guard case .int64(let value) = dbValue.storage else {
            throw AppError.persistence(.dbCorrupted)
        }
        return value
    }

    static func optionalInt64(_ row: Row, _ column: String) throws -> Int64? {
        guard row.hasColumn(column) else { return nil }
        let dbValue: DatabaseValue = row[column]
        switch dbValue.storage {
        case .null:
            return nil
        case .int64(let value):
            return value
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    static func strictInt(_ row: Row, _ column: String) throws -> Int {
        guard let value = Int(exactly: try strictInt64(row, column)) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return value
    }

    static func optionalInt(_ row: Row, _ column: String) throws -> Int? {
        guard let int64Value = try optionalInt64(row, column) else { return nil }
        guard let value = Int(exactly: int64Value) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return value
    }

    static func strictDouble(_ row: Row, _ column: String) throws -> Double {
        guard row.hasColumn(column) else { throw AppError.persistence(.dbCorrupted) }
        let dbValue: DatabaseValue = row[column]
        switch dbValue.storage {
        case .double(let value):
            return value
        case .int64(let value):
            return Double(value)
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    static func decodeRawFee(_ feeJSON: String, schemaVersion: Int) throws -> FeeSnapshot {
        let decoded = try RecordRepositoryImpl.jsonDecode(feeJSON, as: FeeSnapshot.self)
        switch schemaVersion {
        case 2:
            return decoded.sanitizedForLegacyCorruption()
        case 3:
            guard decoded.commissionRate.isFinite, decoded.commissionRate >= 0.0 else {
                throw AppError.persistence(.dbCorrupted)
            }
            return decoded
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }
}
