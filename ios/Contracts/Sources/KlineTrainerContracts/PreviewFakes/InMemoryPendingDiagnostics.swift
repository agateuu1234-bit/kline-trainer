#if DEBUG

import Foundation

struct InMemoryReplaySidecarEnvelope: Equatable, Sendable {
    let recordId: Int64
    let startedAt: Int64
    let replaySessionKey: String?
    let state: SessionPeriodPaneState
}

enum InMemoryPendingValidation {
    private static let sortedEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static func validateNormalOwner(schemaVersion: Int, writerVersion: Int?) throws {
        guard schemaVersion == 2 || schemaVersion == 3 else {
            throw AppError.persistence(.dbCorrupted)
        }
        if let writerVersion {
            guard writerVersion == LedgerWriterVersion.v1ExactCash, schemaVersion == 3 else {
                throw AppError.persistence(.dbCorrupted)
            }
        }
    }

    static func validateReplayOwner(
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

    static func resolvedFee(_ raw: FeeSnapshot, schemaVersion: Int) throws -> FeeSnapshot {
        switch schemaVersion {
        case 2:
            return raw.sanitizedForLegacyCorruption()
        case 3:
            guard raw.commissionRate.isFinite, raw.commissionRate >= 0.0 else {
                throw AppError.persistence(.dbCorrupted)
            }
            return raw
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    static func decodeNormalPending(_ p: PendingTraining) throws -> PendingTraining {
        try validateNormalOwner(schemaVersion: p.trainingSetSchemaVersion, writerVersion: p.writerVersion)
        let fee = try resolvedFee(p.feeSnapshot, schemaVersion: p.trainingSetSchemaVersion)
        return copyPending(p, feeSnapshot: fee)
    }

    static func decodeReplayPending(
        _ p: PendingReplay,
        sidecar: InMemoryReplaySidecarEnvelope?
    ) throws -> PendingReplay {
        try validateReplayOwner(
            schemaVersion: p.trainingSetSchemaVersion,
            writerVersion: p.writerVersion,
            replaySessionKey: p.replaySessionKey
        )
        let fee = try resolvedFee(p.feeSnapshot, schemaVersion: p.trainingSetSchemaVersion)
        let matchedState = resolvedReplaySidecar(for: p, sidecar: sidecar)
        return copyReplay(p, feeSnapshot: fee, periodPaneState: matchedState)
    }

    static func resolvedReplaySidecar(
        for p: PendingReplay,
        sidecar: InMemoryReplaySidecarEnvelope?
    ) -> SessionPeriodPaneState? {
        guard let sidecar,
              sidecar.recordId == p.recordId,
              sidecar.startedAt == p.startedAt,
              sidecar.replaySessionKey == p.replaySessionKey else {
            return nil
        }
        if let key = p.replaySessionKey, !LedgerKernel.isNonEmptyTrimmedKey(key) {
            return nil
        }
        return sidecar.state
    }

    static func copyPending(
        _ p: PendingTraining,
        feeSnapshot: FeeSnapshot? = nil,
        drawdown: DrawdownAccumulator? = nil,
        writerVersion: Int?? = nil
    ) -> PendingTraining {
        PendingTraining(
            trainingSetFilename: p.trainingSetFilename,
            trainingSetSchemaVersion: p.trainingSetSchemaVersion,
            globalTickIndex: p.globalTickIndex,
            upperPeriod: p.upperPeriod,
            lowerPeriod: p.lowerPeriod,
            positionData: p.positionData,
            cashBalance: p.cashBalance,
            feeSnapshot: feeSnapshot ?? p.feeSnapshot,
            tradeOperations: p.tradeOperations,
            lossy: p.lossy,
            startedAt: p.startedAt,
            accumulatedCapital: p.accumulatedCapital,
            drawdown: drawdown ?? p.drawdown,
            sessionKey: p.sessionKey,
            drawingDefaultStyle: p.drawingDefaultStyle,
            periodPaneState: p.periodPaneState,
            writerVersion: writerVersion ?? p.writerVersion
        ).withEpoch(id: p.epochId, revision: p.epochRevision)
    }

    static func copyReplay(
        _ p: PendingReplay,
        feeSnapshot: FeeSnapshot? = nil,
        drawdown: DrawdownAccumulator? = nil,
        periodPaneState: SessionPeriodPaneState?? = nil,
        writerVersion: Int?? = nil,
        replaySessionKey: String?? = nil
    ) -> PendingReplay {
        PendingReplay(
            recordId: p.recordId,
            trainingSetFilename: p.trainingSetFilename,
            trainingSetSchemaVersion: p.trainingSetSchemaVersion,
            globalTickIndex: p.globalTickIndex,
            upperPeriod: p.upperPeriod,
            lowerPeriod: p.lowerPeriod,
            positionData: p.positionData,
            cashBalance: p.cashBalance,
            feeSnapshot: feeSnapshot ?? p.feeSnapshot,
            tradeOperations: p.tradeOperations,
            lossy: p.lossy,
            startedAt: p.startedAt,
            accumulatedCapital: p.accumulatedCapital,
            drawdown: drawdown ?? p.drawdown,
            drawingDefaultStyle: p.drawingDefaultStyle,
            periodPaneState: periodPaneState ?? p.periodPaneState,
            writerVersion: writerVersion ?? p.writerVersion,
            replaySessionKey: replaySessionKey ?? p.replaySessionKey
        )
    }

    static func normalCASToken(for p: PendingTraining) throws -> PendingSlotCASToken {
        var encoder = PendingCASFrameEncoder()
        try encoder.appendLengthPrefixedUTF8("kline.pending.inmemory.cas.v1")
        try encoder.appendLengthPrefixedUTF8(PendingSlotKind.normal.rawValue)
        try encodeNormalFields(p, into: &encoder)
        try encoder.appendLengthPrefixedUTF8("pending_training_period_state")
        if let state = p.periodPaneState {
            encoder.appendByte(0x01)
            try encoder.appendLengthPrefixedUTF8(p.sessionKey)
            try encoder.appendSQLiteTextBytes(try sortedEncoder.encode(state))
        } else {
            encoder.appendByte(0x00)
        }
        return PendingSlotCASToken(kind: .normal, sha256: encoder.finalizedSHA256Hex())
    }

    static func replayCASToken(
        for p: PendingReplay,
        sidecar: InMemoryReplaySidecarEnvelope?
    ) throws -> PendingSlotCASToken {
        var encoder = PendingCASFrameEncoder()
        try encoder.appendLengthPrefixedUTF8("kline.pending.inmemory.cas.v1")
        try encoder.appendLengthPrefixedUTF8(PendingSlotKind.replay.rawValue)
        try encodeReplayFields(p, into: &encoder)
        try encoder.appendLengthPrefixedUTF8("pending_replay_period_state")
        if let sidecar {
            encoder.appendByte(0x01)
            encoder.appendSQLiteInteger(sidecar.recordId)
            encoder.appendSQLiteInteger(sidecar.startedAt)
            try encodeOptString(sidecar.replaySessionKey, into: &encoder)
            try encoder.appendSQLiteTextBytes(try sortedEncoder.encode(sidecar.state))
        } else {
            encoder.appendByte(0x00)
        }
        return PendingSlotCASToken(kind: .replay, sha256: encoder.finalizedSHA256Hex())
    }

    static func buildRawCheckpoint(from p: PendingTraining) -> RawLegacyPendingCheckpoint? {
        guard let position = try? JSONDecoder().decode(PositionManager.self, from: p.positionData) else {
            return nil
        }
        return RawLegacyPendingCheckpoint(
            trainingSetFilename: p.trainingSetFilename,
            trainingSetSchemaVersion: p.trainingSetSchemaVersion,
            globalTickIndex: p.globalTickIndex,
            upperPeriod: p.upperPeriod,
            lowerPeriod: p.lowerPeriod,
            position: position,
            rawFeeSnapshot: p.feeSnapshot,
            ops: p.tradeOperations,
            drawings: p.drawings,
            cashBalance: p.cashBalance,
            accumulatedCapital: p.accumulatedCapital,
            drawdown: p.drawdown,
            sessionKey: p.sessionKey,
            epochId: p.epochId,
            epochRevision: p.epochRevision,
            writerVersion: p.writerVersion
        )
    }

    static func buildNormalUpgradeInput(
        current: PendingTraining,
        position: PositionManager,
        epochInfo: (epoch: TrainingEpoch, openingCapital: Double)?,
        upgradedDrawdown: DrawdownAccumulator
    ) -> RawPre0014NormalUpgradeInput {
        RawPre0014NormalUpgradeInput(
            schemaVersion: current.trainingSetSchemaVersion,
            writerVersion: current.writerVersion,
            sessionKey: current.sessionKey,
            epochId: current.epochId,
            epochRevision: current.epochRevision,
            expectedEpoch: epochInfo?.epoch,
            expectedOpeningCapital: epochInfo?.openingCapital,
            globalTickIndex: current.globalTickIndex,
            accumulatedCapital: current.accumulatedCapital,
            cashBalance: current.cashBalance,
            rawFeeSnapshot: current.feeSnapshot,
            position: position,
            ops: current.tradeOperations,
            oldDrawdown: current.drawdown,
            upgradedDrawdown: upgradedDrawdown
        )
    }

    static func buildReplayUpgradeInput(
        current: PendingReplay,
        position: PositionManager,
        newReplaySessionKey: String,
        upgradedDrawdown: DrawdownAccumulator,
        sourceRecord: TrainingRecord
    ) -> RawPre0014ReplayUpgradeInput {
        RawPre0014ReplayUpgradeInput(
            schemaVersion: current.trainingSetSchemaVersion,
            writerVersion: current.writerVersion,
            existingReplaySessionKey: current.replaySessionKey,
            newReplaySessionKey: newReplaySessionKey,
            filename: current.trainingSetFilename,
            globalTickIndex: current.globalTickIndex,
            accumulatedCapital: current.accumulatedCapital,
            cashBalance: current.cashBalance,
            rawFeeSnapshot: current.feeSnapshot,
            position: position,
            ops: current.tradeOperations,
            oldDrawdown: current.drawdown,
            upgradedDrawdown: upgradedDrawdown,
            sourceRecord: sourceRecord
        )
    }

    private struct CommonCASFields {
        let filename: String
        let schemaVersion: Int
        let globalTickIndex: Int
        let upperPeriod: Period
        let lowerPeriod: Period
        let positionData: Data
        let feeSnapshot: FeeSnapshot
        let tradeOperations: [TradeOperation]
        let lossy: LossyDrawingArray
        let startedAt: Int64
        let accumulatedCapital: Double
        let cashBalance: Double
        let drawdown: DrawdownAccumulator
        let drawingDefaultStyle: DrawingDefaultStyle?
        let writerVersion: Int?
    }

    private static func encodeCommonFields(
        _ fields: CommonCASFields,
        into encoder: inout PendingCASFrameEncoder
    ) throws {
        try encoder.appendSQLiteTextBytes(Data(fields.filename.utf8))
        encoder.appendSQLiteInteger(Int64(fields.schemaVersion))
        encoder.appendSQLiteInteger(Int64(fields.globalTickIndex))
        try encoder.appendSQLiteTextBytes(Data(fields.upperPeriod.rawValue.utf8))
        try encoder.appendSQLiteTextBytes(Data(fields.lowerPeriod.rawValue.utf8))
        try encoder.appendSQLiteBlobBytes(fields.positionData)
        try encoder.appendSQLiteTextBytes(try sortedEncoder.encode(fields.feeSnapshot))
        try encoder.appendSQLiteTextBytes(try sortedEncoder.encode(fields.tradeOperations))
        try encoder.appendSQLiteTextBytes(try fields.lossy.encoded())
        encoder.appendSQLiteInteger(fields.startedAt)
        encoder.appendSQLiteReal(fields.accumulatedCapital)
        encoder.appendSQLiteReal(fields.cashBalance)
        try encoder.appendSQLiteTextBytes(try sortedEncoder.encode(fields.drawdown))
        try encodeOptStyle(fields.drawingDefaultStyle, into: &encoder)
        encodeOptInt(fields.writerVersion, into: &encoder)
    }

    private static func encodeNormalFields(
        _ p: PendingTraining,
        into encoder: inout PendingCASFrameEncoder
    ) throws {
        try encodeCommonFields(
            CommonCASFields(
                filename: p.trainingSetFilename,
                schemaVersion: p.trainingSetSchemaVersion,
                globalTickIndex: p.globalTickIndex,
                upperPeriod: p.upperPeriod,
                lowerPeriod: p.lowerPeriod,
                positionData: p.positionData,
                feeSnapshot: p.feeSnapshot,
                tradeOperations: p.tradeOperations,
                lossy: p.lossy,
                startedAt: p.startedAt,
                accumulatedCapital: p.accumulatedCapital,
                cashBalance: p.cashBalance,
                drawdown: p.drawdown,
                drawingDefaultStyle: p.drawingDefaultStyle,
                writerVersion: p.writerVersion
            ),
            into: &encoder
        )
        try encoder.appendSQLiteTextBytes(Data(p.sessionKey.utf8))
        encodeOptInt64(p.epochId, into: &encoder)
        encodeOptInt64(p.epochRevision, into: &encoder)
    }

    private static func encodeReplayFields(
        _ p: PendingReplay,
        into encoder: inout PendingCASFrameEncoder
    ) throws {
        encoder.appendSQLiteInteger(p.recordId)
        try encodeCommonFields(
            CommonCASFields(
                filename: p.trainingSetFilename,
                schemaVersion: p.trainingSetSchemaVersion,
                globalTickIndex: p.globalTickIndex,
                upperPeriod: p.upperPeriod,
                lowerPeriod: p.lowerPeriod,
                positionData: p.positionData,
                feeSnapshot: p.feeSnapshot,
                tradeOperations: p.tradeOperations,
                lossy: p.lossy,
                startedAt: p.startedAt,
                accumulatedCapital: p.accumulatedCapital,
                cashBalance: p.cashBalance,
                drawdown: p.drawdown,
                drawingDefaultStyle: p.drawingDefaultStyle,
                writerVersion: p.writerVersion
            ),
            into: &encoder
        )
        try encodeOptString(p.replaySessionKey, into: &encoder)
    }

    private static func encodeOptInt64(_ value: Int64?, into encoder: inout PendingCASFrameEncoder) {
        if let value { encoder.appendSQLiteInteger(value) } else { encoder.appendSQLiteNull() }
    }

    private static func encodeOptInt(_ value: Int?, into encoder: inout PendingCASFrameEncoder) {
        if let value { encoder.appendSQLiteInteger(Int64(value)) } else { encoder.appendSQLiteNull() }
    }

    private static func encodeOptString(_ value: String?, into encoder: inout PendingCASFrameEncoder) throws {
        if let value { try encoder.appendSQLiteTextBytes(Data(value.utf8)) } else { encoder.appendSQLiteNull() }
    }

    private static func encodeOptStyle(_ value: DrawingDefaultStyle?, into encoder: inout PendingCASFrameEncoder) throws {
        if let value {
            try encoder.appendSQLiteTextBytes(try sortedEncoder.encode(value))
        } else {
            encoder.appendSQLiteNull()
        }
    }
}

#endif
