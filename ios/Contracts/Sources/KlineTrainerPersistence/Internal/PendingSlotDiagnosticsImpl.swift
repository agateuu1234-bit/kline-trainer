import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

enum PendingSlotDiagnosticsImpl {

    static func inspectPendingTrainingDiagnostic(_ db: Database) throws -> PendingTrainingDiagnostic? {
        guard let snapshot = try RawSQLiteRowEncoder.fetchPendingTrainingSnapshot(db) else {
            return nil
        }
        let casToken = try snapshot.encodeCASHash(kind: .normal)
        let decodedPending = try? PendingTrainingRepositoryImpl.loadPending(db)
        return PendingTrainingDiagnostic(
            trainingSetFilename: snapshot.textString("training_set_filename"),
            trainingSetSchemaVersion: snapshot.intValue("training_set_schema_version"),
            globalTickIndex: snapshot.intValue("global_tick_index"),
            startedAt: snapshot.int64Value("started_at"),
            accumulatedCapital: snapshot.doubleValue("accumulated_capital"),
            cashBalance: snapshot.doubleValue("cash_balance"),
            sessionKey: snapshot.textString("session_key"),
            epochId: snapshot.int64Value("epoch_id"),
            epochRevision: snapshot.int64Value("epoch_revision"),
            writerVersion: snapshot.intValue("writer_version"),
            casToken: casToken,
            decodedPending: decodedPending,
            rawFeeSnapshot: snapshot.rawFeeSnapshot(),
            rawCheckpoint: buildRawLegacyCheckpoint(from: snapshot)
        )
    }

    static func inspectPendingReplayDiagnostic(_ db: Database) throws -> PendingReplayDiagnostic? {
        guard let snapshot = try RawSQLiteRowEncoder.fetchPendingReplaySnapshot(db) else {
            return nil
        }
        let casToken = try snapshot.encodeCASHash(kind: .replay)
        let decodedReplay = try? PendingReplayRepositoryImpl.loadReplay(db)
        return PendingReplayDiagnostic(
            recordId: snapshot.int64Value("record_id"),
            startedAt: snapshot.int64Value("started_at"),
            replaySessionKey: snapshot.textString("replay_session_key"),
            writerVersion: snapshot.intValue("writer_version"),
            trainingSetFilename: snapshot.textString("training_set_filename"),
            trainingSetSchemaVersion: snapshot.intValue("training_set_schema_version"),
            casToken: casToken,
            decodedReplay: decodedReplay,
            rawFeeSnapshot: snapshot.rawFeeSnapshot()
        )
    }

    static func upgradePre0014V3PendingAtomically(
        _ db: Database,
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator
    ) throws -> PendingTraining {
        guard expectedCasToken.kind == .normal else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas kind mismatch on normal pending upgrade")
        }
        guard let currentToken = try RawSQLiteRowEncoder.pendingTrainingToken(db),
              currentToken == expectedCasToken,
              let row = try Row.fetchOne(db, sql: "SELECT * FROM pending_training WHERE id = 1") else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas mismatch on normal pending upgrade")
        }
        let activeEpoch = try EpochRepositoryImpl.activeEpoch(db)
        let expectedOpening = try EpochRepositoryImpl.authoritativeActiveCapital(db, activeEpoch: activeEpoch)
        let input = try buildNormalUpgradeInput(
            row: row,
            activeEpoch: activeEpoch,
            expectedOpening: expectedOpening,
            upgradedDrawdown: upgradedDrawdown
        )
        try LedgerKernel.verifyPre0014NormalPendingUpgrade(input)

        let upgradedDrawdownJSON = try RecordRepositoryImpl.jsonEncode(upgradedDrawdown)
        try db.execute(
            sql: "UPDATE pending_training SET writer_version = ?, drawdown = ? WHERE id = 1",
            arguments: [LedgerWriterVersion.v1ExactCash, upgradedDrawdownJSON]
        )
        guard let upgraded = try PendingTrainingRepositoryImpl.loadPending(db) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return upgraded
    }

    static func upgradePre0014V3ReplayAtomically(
        _ db: Database,
        expectedCasToken: PendingSlotCASToken,
        upgradedDrawdown: DrawdownAccumulator,
        newReplaySessionKey: String
    ) throws -> PendingReplay {
        guard expectedCasToken.kind == .replay else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas kind mismatch on replay pending upgrade")
        }
        guard let currentToken = try RawSQLiteRowEncoder.pendingReplayToken(db),
              currentToken == expectedCasToken,
              let row = try Row.fetchOne(db, sql: "SELECT * FROM pending_replay WHERE id = 1") else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "cas mismatch on replay pending upgrade")
        }
        let recordId = try StrictRowStorage.strictInt64(row, "record_id")
        let startedAt = try StrictRowStorage.strictInt64(row, "started_at")
        guard let sourceRow = try Row.fetchOne(db, sql: "SELECT * FROM training_records WHERE id = ?", arguments: [recordId]) else {
            throw AppError.internalError(module: "P4-PendingCAS", detail: "missing replay source record \(recordId)")
        }
        let sourceRecord = try RecordRepositoryImpl.recordFromRow(sourceRow, sanitizeLegacyFees: false)
        let input = try buildReplayUpgradeInput(
            row: row,
            newReplaySessionKey: newReplaySessionKey,
            upgradedDrawdown: upgradedDrawdown,
            sourceRecord: sourceRecord
        )
        try LedgerKernel.verifyPre0014ReplayPendingUpgrade(input)

        let legacySidecarState = try PendingPeriodStateSidecar.loadReplayState(
            db,
            recordId: recordId,
            startedAt: startedAt,
            replaySessionKey: nil
        )
        let upgradedDrawdownJSON = try RecordRepositoryImpl.jsonEncode(upgradedDrawdown)
        try db.execute(
            sql: """
                UPDATE pending_replay
                SET writer_version = ?, replay_session_key = ?, drawdown = ?
                WHERE id = 1
                """,
            arguments: [LedgerWriterVersion.v1ExactCash, newReplaySessionKey, upgradedDrawdownJSON]
        )
        try PendingPeriodStateSidecar.saveReplayState(
            db,
            recordId: recordId,
            startedAt: startedAt,
            replaySessionKey: newReplaySessionKey,
            state: legacySidecarState
        )
        guard let upgraded = try PendingReplayRepositoryImpl.loadReplay(db) else {
            throw AppError.persistence(.dbCorrupted)
        }
        return upgraded
    }

    private static func buildNormalUpgradeInput(
        row: Row,
        activeEpoch: TrainingEpoch,
        expectedOpening: Double,
        upgradedDrawdown: DrawdownAccumulator
    ) throws -> RawPre0014NormalUpgradeInput {
        let payload = try decodeRawUpgradePayload(row)
        guard let sessionKey = try StrictRowStorage.optionalText(row, "session_key") else {
            throw AppError.persistence(.dbCorrupted)
        }
        return RawPre0014NormalUpgradeInput(
            schemaVersion: try StrictRowStorage.optionalInt(row, "training_set_schema_version") ?? 2,
            writerVersion: try StrictRowStorage.optionalInt(row, "writer_version"),
            sessionKey: sessionKey,
            epochId: try StrictRowStorage.optionalInt64(row, "epoch_id"),
            epochRevision: try StrictRowStorage.optionalInt64(row, "epoch_revision"),
            expectedEpoch: activeEpoch,
            expectedOpeningCapital: expectedOpening,
            globalTickIndex: try StrictRowStorage.strictInt(row, "global_tick_index"),
            accumulatedCapital: try StrictRowStorage.strictDouble(row, "accumulated_capital"),
            cashBalance: try StrictRowStorage.strictDouble(row, "cash_balance"),
            rawFeeSnapshot: payload.fee,
            position: payload.position,
            ops: payload.ops,
            oldDrawdown: payload.drawdown,
            upgradedDrawdown: upgradedDrawdown
        )
    }

    private static func buildReplayUpgradeInput(
        row: Row,
        newReplaySessionKey: String,
        upgradedDrawdown: DrawdownAccumulator,
        sourceRecord: TrainingRecord
    ) throws -> RawPre0014ReplayUpgradeInput {
        let payload = try decodeRawUpgradePayload(row)
        return RawPre0014ReplayUpgradeInput(
            schemaVersion: try StrictRowStorage.optionalInt(row, "training_set_schema_version") ?? 2,
            writerVersion: try StrictRowStorage.optionalInt(row, "writer_version"),
            existingReplaySessionKey: try StrictRowStorage.optionalText(row, "replay_session_key"),
            newReplaySessionKey: newReplaySessionKey,
            filename: try StrictRowStorage.strictText(row, "training_set_filename"),
            globalTickIndex: try StrictRowStorage.strictInt(row, "global_tick_index"),
            accumulatedCapital: try StrictRowStorage.strictDouble(row, "accumulated_capital"),
            cashBalance: try StrictRowStorage.strictDouble(row, "cash_balance"),
            rawFeeSnapshot: payload.fee,
            position: payload.position,
            ops: payload.ops,
            oldDrawdown: payload.drawdown,
            upgradedDrawdown: upgradedDrawdown,
            sourceRecord: sourceRecord
        )
    }

    private static func decodeRawUpgradePayload(
        _ row: Row
    ) throws -> (fee: FeeSnapshot, position: PositionManager, ops: [TradeOperation], drawdown: DrawdownAccumulator) {
        let positionText = try StrictRowStorage.strictText(row, "position_data")
        guard let positionData = Data(base64Encoded: positionText),
              let upper = Period(rawValue: try StrictRowStorage.strictText(row, "upper_period")),
              let lower = Period(rawValue: try StrictRowStorage.strictText(row, "lower_period")) else {
            throw AppError.persistence(.dbCorrupted)
        }
        _ = (upper, lower)
        do {
            let position = try JSONDecoder().decode(PositionManager.self, from: positionData)
            let fee = try RecordRepositoryImpl.jsonDecode(
                try StrictRowStorage.strictText(row, "fee_snapshot"),
                as: FeeSnapshot.self
            )
            let ops = try RecordRepositoryImpl.jsonDecode(
                try StrictRowStorage.strictText(row, "trade_operations"),
                as: [TradeOperation].self
            )
            _ = try LossyDrawingArray.decode(Data((try StrictRowStorage.strictText(row, "drawings")).utf8))
            let drawdown = try RecordRepositoryImpl.jsonDecode(
                try StrictRowStorage.strictText(row, "drawdown"),
                as: DrawdownAccumulator.self
            )
            return (fee, position, ops, drawdown)
        } catch {
            throw (error as? AppError) ?? AppError.persistence(.dbCorrupted)
        }
    }

    private static func buildRawLegacyCheckpoint(from snapshot: RawSQLiteRowSnapshot) -> RawLegacyPendingCheckpoint? {
        guard let filename = snapshot.textString("training_set_filename"),
              let globalTickIndex = snapshot.intValue("global_tick_index"),
              let upperRaw = snapshot.textString("upper_period"),
              let lowerRaw = snapshot.textString("lower_period"),
              let upper = Period(rawValue: upperRaw),
              let lower = Period(rawValue: lowerRaw),
              let posB64 = snapshot.textString("position_data"),
              let posData = Data(base64Encoded: posB64),
              let position = try? JSONDecoder().decode(PositionManager.self, from: posData),
              let rawFee = snapshot.rawFeeSnapshot(),
              let opsText = snapshot.textString("trade_operations"),
              let ops = try? RecordRepositoryImpl.jsonDecode(opsText, as: [TradeOperation].self),
              let drawingsText = snapshot.textString("drawings"),
              let lossy = try? LossyDrawingArray.decode(Data(drawingsText.utf8)),
              let cashBalance = snapshot.doubleValue("cash_balance"),
              let accumulatedCapital = snapshot.doubleValue("accumulated_capital"),
              let drawdownText = snapshot.textString("drawdown"),
              let drawdown = try? RecordRepositoryImpl.jsonDecode(drawdownText, as: DrawdownAccumulator.self),
              let sessionKey = snapshot.textString("session_key") else {
            return nil
        }
        return RawLegacyPendingCheckpoint(
            trainingSetFilename: filename,
            trainingSetSchemaVersion: snapshot.intValue("training_set_schema_version"),
            globalTickIndex: globalTickIndex,
            upperPeriod: upper,
            lowerPeriod: lower,
            position: position,
            rawFeeSnapshot: rawFee,
            ops: ops,
            drawings: lossy.drawings,
            cashBalance: cashBalance,
            accumulatedCapital: accumulatedCapital,
            drawdown: drawdown,
            sessionKey: sessionKey,
            epochId: snapshot.int64Value("epoch_id"),
            epochRevision: snapshot.int64Value("epoch_revision"),
            writerVersion: snapshot.intValue("writer_version")
        )
    }
}
