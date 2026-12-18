import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

extension EpochRepositoryImpl {
    private struct PreparedSQLSettlement {
        let closingCash: Double?
        let writerVersion: Int?
        let epochRevision: Int64?
        let digest: String?
        let nextBalance: Double
    }

    private struct DecodedPendingJSONPayloads {
        let position: PositionManager
        let rawFee: FeeSnapshot
        let ops: [TradeOperation]
        let drawings: [DrawingObject]
        let drawdown: DrawdownAccumulator
    }

    static func reconcileFinalizationReceipt(
        _ db: Database,
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String
    ) throws -> FinalizationReceiptStatus {
        guard let row = try Row.fetchOne(
            db,
            sql: "SELECT * FROM training_records WHERE session_key = ?",
            arguments: [sessionKey]
        ),
              let existingId = Int64.fromDatabaseValue(row["id"]) else {
            return .absent
        }
        let existingDigest = row.hasColumn("settlement_request_digest")
            ? try RecordRepositoryImpl.optionalTypedString(row["settlement_request_digest"])
            : nil
        let (existingRecord, existingOps, existingDrawings) = try RecordRepositoryImpl.loadRecordBundle(
            db, id: existingId, sanitizeLegacyFees: false
        )
        let match = try LedgerKernel.verifyIdempotentRecordMatch(
            existing: PersistedSettlementSnapshot(
                record: existingRecord,
                ops: existingOps,
                drawings: existingDrawings,
                digest: existingDigest
            ),
            candidate: CandidateSettlementRequest(
                record: record, ops: ops, drawings: drawings, sessionKey: sessionKey
            )
        )
        guard match == .matched else { return .mismatched }
        let closingCash = try existingRecord.resolvedClosingCash()
        let authoritativeBalance = try activeBalance(db)
        return .matched(
            recordId: existingId,
            closingCash: closingCash,
            authoritativeTotalCapital: authoritativeBalance
        )
    }

    static func finalizeSession(
        _ db: Database,
        record: TrainingRecord,
        ops: [TradeOperation],
        drawings: [DrawingObject],
        sessionKey: String
    ) throws -> (id: Int64, totalCapital: Double) {
        let candidate = CandidateSettlementRequest(
            record: record, ops: ops, drawings: drawings, sessionKey: sessionKey
        )
        let pendingKey = try String.fetchOne(db, sql: "SELECT session_key FROM pending_training WHERE id = 1")
        if let existingResult = try finalizeExistingIdempotentSession(
            db, candidate: candidate, pendingKey: pendingKey
        ) {
            return existingResult
        }

        let active = try activeEpoch(db)
        guard record.epochId == active.id, record.epochRevision == active.revision else {
            throw AppError.internalError(module: "P4-Epoch", detail: "stale or unbound epoch settlement")
        }
        let canonicalOpening = try authoritativeActiveCapital(db, activeEpoch: active)
        guard canonicalOpening > 0 else {
            throw AppError.trade(.insufficientCash)
        }
        let plan = try prepareSQLSettlement(
            db, candidate: candidate, canonicalOpening: canonicalOpening, activeEpoch: active
        )
        let recordToInsert = makeRecordToInsert(from: record, plan: plan, activeEpochId: active.id)
        let id = try RecordRepositoryImpl.insertRecord(
            db,
            record: recordToInsert,
            ops: ops,
            drawings: drawings,
            sessionKey: sessionKey,
            settlementRequestDigest: plan.digest
        )
        if let pendingKey, pendingKey == sessionKey {
            try PendingTrainingRepositoryImpl.clearPending(db)
        }
        try SettingsDAOImpl.setTotalCapital(db, plan.nextBalance)
        try db.execute(sql: "UPDATE training_epoch_sequence SET allows_missing_total_capital = 0 WHERE id = 1")
        return (id, plan.nextBalance)
    }

    private static func finalizeExistingIdempotentSession(
        _ db: Database,
        candidate: CandidateSettlementRequest,
        pendingKey: String?
    ) throws -> (id: Int64, totalCapital: Double)? {
        guard let existingRow = try Row.fetchOne(
            db,
            sql: "SELECT * FROM training_records WHERE session_key = ?",
            arguments: [candidate.sessionKey]
        ),
              let existingId = Int64.fromDatabaseValue(existingRow["id"]) else {
            return nil
        }
        let existingDigest = existingRow.hasColumn("settlement_request_digest")
            ? try RecordRepositoryImpl.optionalTypedString(existingRow["settlement_request_digest"])
            : nil
        let (existingRecord, existingOps, existingDrawings) = try RecordRepositoryImpl.loadRecordBundle(
            db, id: existingId, sanitizeLegacyFees: false
        )
        let match = try LedgerKernel.verifyIdempotentRecordMatch(
            existing: PersistedSettlementSnapshot(
                record: existingRecord,
                ops: existingOps,
                drawings: existingDrawings,
                digest: existingDigest
            ),
            candidate: candidate
        )
        guard match == .matched else {
            throw AppError.internalError(module: "P4-Epoch", detail: "idempotent sessionKey mismatch")
        }
        if let pendingKey, pendingKey == candidate.sessionKey {
            try PendingTrainingRepositoryImpl.clearPending(db)
        }
        return (existingId, try activeBalance(db))
    }

    private static func makeRecordToInsert(
        from record: TrainingRecord,
        plan: PreparedSQLSettlement,
        activeEpochId: Int64
    ) -> TrainingRecord {
        TrainingRecord(
            id: record.id,
            trainingSetFilename: record.trainingSetFilename,
            trainingSetSchemaVersion: record.trainingSetSchemaVersion,
            createdAt: record.createdAt,
            stockCode: record.stockCode,
            stockName: record.stockName,
            startYear: record.startYear,
            startMonth: record.startMonth,
            totalCapital: record.totalCapital,
            profit: record.profit,
            returnRate: record.returnRate,
            maxDrawdown: record.maxDrawdown,
            buyCount: record.buyCount,
            sellCount: record.sellCount,
            feeSnapshot: record.feeSnapshot,
            finalTick: record.finalTick,
            closingCash: plan.closingCash,
            writerVersion: plan.writerVersion
        ).withEpoch(id: activeEpochId, revision: plan.epochRevision)
    }

    private static func prepareSQLSettlement(
        _ db: Database,
        candidate: CandidateSettlementRequest,
        canonicalOpening: Double,
        activeEpoch: TrainingEpoch
    ) throws -> PreparedSQLSettlement {
        let record = candidate.record
        switch (record.writerVersion, record.trainingSetSchemaVersion) {
        case (LedgerWriterVersion.v1ExactCash, 3):
            let verified = try LedgerKernel.verifyV1SettlementRequest(
                record: record,
                ops: candidate.ops,
                drawings: candidate.drawings,
                sessionKey: candidate.sessionKey,
                openingCapital: canonicalOpening
            )
            return PreparedSQLSettlement(
                closingCash: verified.closingCash,
                writerVersion: LedgerWriterVersion.v1ExactCash,
                epochRevision: activeEpoch.revision,
                digest: verified.digest,
                nextBalance: verified.closingCash
            )
        case (nil, 2):
            guard record.closingCash == nil,
                  LedgerNumericBounds.openingCapitalMatches(record.totalCapital, expected: canonicalOpening),
                  record.profit.isFinite,
                  (canonicalOpening + record.profit).isFinite else {
                throw AppError.internalError(module: "P4-Epoch", detail: "legacy v2 settlement validation failed")
            }
            return PreparedSQLSettlement(
                closingCash: nil,
                writerVersion: nil,
                epochRevision: nil,
                digest: nil,
                nextBalance: max(0, canonicalOpening + record.profit)
            )
        case (nil, 3):
            let rawPending = try fetchRawLegacyPendingCheckpoint(db)
            try LedgerKernel.verifyPre0014LegacyM1Settlement(
                record: record,
                ops: candidate.ops,
                sessionKey: candidate.sessionKey,
                canonicalOpening: canonicalOpening,
                activeEpoch: activeEpoch,
                pending: rawPending
            )
            return PreparedSQLSettlement(
                closingCash: nil,
                writerVersion: nil,
                epochRevision: nil,
                digest: nil,
                nextBalance: max(0, canonicalOpening + record.profit)
            )
        default:
            throw AppError.internalError(module: "P4-Epoch", detail: "unsupported schema or writerVersion")
        }
    }

    private static func fetchRawLegacyPendingCheckpoint(_ db: Database) throws -> RawLegacyPendingCheckpoint? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM pending_training WHERE id = 1") else {
            return nil
        }
        guard let filename = String.fromDatabaseValue(row["training_set_filename"]),
              let globalTickIndex = Int.fromDatabaseValue(row["global_tick_index"]),
              let upperRaw = String.fromDatabaseValue(row["upper_period"]),
              let lowerRaw = String.fromDatabaseValue(row["lower_period"]),
              let upperPeriod = Period(rawValue: upperRaw),
              let lowerPeriod = Period(rawValue: lowerRaw),
              let accumulatedCapital = Double.fromDatabaseValue(row["accumulated_capital"]),
              let cashBalance = Double.fromDatabaseValue(row["cash_balance"]) else {
            throw AppError.persistence(.dbCorrupted)
        }
        let payloads = try decodePendingJSONPayloads(from: row)
        let writerVersion = row.hasColumn("writer_version")
            ? try RecordRepositoryImpl.optionalTypedInt(row["writer_version"]) : nil
        let schemaVersion = row.hasColumn("training_set_schema_version")
            ? try RecordRepositoryImpl.optionalTypedInt(row["training_set_schema_version"]) : nil
        let epochId = row.hasColumn("epoch_id")
            ? try RecordRepositoryImpl.optionalTypedInt64(row["epoch_id"]) : nil
        let epochRevision = row.hasColumn("epoch_revision")
            ? try RecordRepositoryImpl.optionalTypedInt64(row["epoch_revision"]) : nil
        let sessionKey = (row.hasColumn("session_key")
            ? try RecordRepositoryImpl.optionalTypedString(row["session_key"]) : nil) ?? ""

        return RawLegacyPendingCheckpoint(
            trainingSetFilename: filename,
            trainingSetSchemaVersion: schemaVersion,
            globalTickIndex: globalTickIndex,
            upperPeriod: upperPeriod,
            lowerPeriod: lowerPeriod,
            position: payloads.position,
            rawFeeSnapshot: payloads.rawFee,
            ops: payloads.ops,
            drawings: payloads.drawings,
            cashBalance: cashBalance,
            accumulatedCapital: accumulatedCapital,
            drawdown: payloads.drawdown,
            sessionKey: sessionKey,
            epochId: epochId,
            epochRevision: epochRevision,
            writerVersion: writerVersion
        )
    }

    private static func decodePendingJSONPayloads(from row: Row) throws -> DecodedPendingJSONPayloads {
        guard let positionB64 = String.fromDatabaseValue(row["position_data"]),
              let positionData = Data(base64Encoded: positionB64),
              let feeJSON = String.fromDatabaseValue(row["fee_snapshot"]),
              let opsJSON = String.fromDatabaseValue(row["trade_operations"]),
              let drawingsJSON = String.fromDatabaseValue(row["drawings"]),
              let drawdownJSON = String.fromDatabaseValue(row["drawdown"]) else {
            throw AppError.persistence(.dbCorrupted)
        }
        do {
            let position = try JSONDecoder().decode(PositionManager.self, from: positionData)
            let rawFee = try RecordRepositoryImpl.jsonDecode(feeJSON, as: FeeSnapshot.self)
            let ops = try RecordRepositoryImpl.jsonDecode(opsJSON, as: [TradeOperation].self)
            let lossy = try LossyDrawingArray.decode(Data(drawingsJSON.utf8))
            let drawdown = try RecordRepositoryImpl.jsonDecode(drawdownJSON, as: DrawdownAccumulator.self)
            return DecodedPendingJSONPayloads(
                position: position, rawFee: rawFee, ops: ops, drawings: lossy.drawings, drawdown: drawdown
            )
        } catch {
            throw (error as? AppError) ?? AppError.persistence(.dbCorrupted)
        }
    }
}
