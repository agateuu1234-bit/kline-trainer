import Foundation

extension InMemoryAppLedger {
    private struct PreparedNewSettlement {
        let closingCash: Double?
        let writerVersion: Int?
        let epochRevision: Int64?
        let digest: String?
        let nextBalance: Double
    }

    func decodeStoredRecordLocked(_ raw: TrainingRecord, sanitizeLegacyFees: Bool) throws -> TrainingRecord {
        switch raw.writerVersion {
        case LedgerWriterVersion.v1ExactCash:
            guard raw.feeSnapshot.commissionRate.isFinite,
                  raw.feeSnapshot.commissionRate >= 0,
                  let id = raw.id,
                  digests[id] != nil else {
                throw AppError.persistence(.dbCorrupted)
            }
            _ = try raw.resolvedClosingCash()
            return raw
        case nil:
            guard raw.closingCash == nil,
                  raw.epochRevision == nil,
                  raw.totalCapital.isFinite,
                  raw.profit.isFinite,
                  raw.returnRate.isFinite,
                  raw.maxDrawdown.isFinite else {
                throw AppError.persistence(.dbCorrupted)
            }
            guard sanitizeLegacyFees else { return raw }
            return TrainingRecord(
                id: raw.id, trainingSetFilename: raw.trainingSetFilename,
                trainingSetSchemaVersion: raw.trainingSetSchemaVersion, createdAt: raw.createdAt,
                stockCode: raw.stockCode, stockName: raw.stockName,
                startYear: raw.startYear, startMonth: raw.startMonth,
                totalCapital: raw.totalCapital, profit: raw.profit, returnRate: raw.returnRate,
                maxDrawdown: raw.maxDrawdown, buyCount: raw.buyCount, sellCount: raw.sellCount,
                feeSnapshot: raw.feeSnapshot.sanitizedForLegacyCorruption(),
                finalTick: raw.finalTick, closingCash: nil, writerVersion: nil
            ).withEpoch(id: raw.epochId, revision: nil)
        default:
            throw AppError.persistence(.dbCorrupted)
        }
    }

    func remintedDrawingsLocked(_ drawingsIn: [DrawingObject]) -> [DrawingObject] {
        var existingUuids = Set(drawings.values.joined().map(\.id))
        var seenBatch = Set<String>()
        return drawingsIn.map { dr in
            let needsRemint = dr.id.isEmpty
                || !seenBatch.insert(dr.id).inserted
                || existingUuids.contains(dr.id)
            guard needsRemint else {
                existingUuids.insert(dr.id)
                return dr
            }
            let newId = UUID().uuidString
            seenBatch.insert(newId)
            existingUuids.insert(newId)
            return DrawingObject(
                id: newId, toolType: dr.toolType, anchors: dr.anchors, isExtended: dr.isExtended,
                panelPosition: dr.panelPosition, revealTick: dr.revealTick, period: dr.period,
                lineSubType: dr.lineSubType, lineStyle: dr.lineStyle, thickness: dr.thickness,
                colorToken: dr.colorToken, labelMode: dr.labelMode, locked: dr.locked, text: dr.text,
                fontSize: dr.fontSize, textColorToken: dr.textColorToken, textForm: dr.textForm,
                tailAnchor: dr.tailAnchor
            )
        }
    }

    func reconcileFinalizationReceipt(
        record: TrainingRecord,
        ops opsIn: [TradeOperation],
        drawings drawingsIn: [DrawingObject],
        sessionKey: String
    ) throws -> FinalizationReceiptStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let existingId = keyed[sessionKey] else { return .absent }
        guard let rawExisting = records[existingId] else {
            throw AppError.persistence(.dbCorrupted)
        }
        let decodedExisting = try decodeStoredRecordLocked(rawExisting, sanitizeLegacyFees: false)
        let match = try LedgerKernel.verifyIdempotentRecordMatch(
            existing: PersistedSettlementSnapshot(
                record: decodedExisting,
                ops: ops[existingId] ?? [],
                drawings: drawings[existingId] ?? [],
                digest: digests[existingId]
            ),
            candidate: CandidateSettlementRequest(
                record: record, ops: opsIn, drawings: drawingsIn, sessionKey: sessionKey
            )
        )
        guard match == .matched else { return .mismatched }
        let closingCash = try decodedExisting.resolvedClosingCash()
        let activeCap = try activeEpochBalanceLocked()
        return .matched(
            recordId: existingId,
            closingCash: closingCash,
            authoritativeTotalCapital: activeCap
        )
    }

    func finalizeSession(
        record: TrainingRecord,
        ops opsIn: [TradeOperation],
        drawings drawingsIn: [DrawingObject],
        sessionKey: String,
        pending: InMemoryPendingTrainingRepository
    ) throws -> (id: Int64, totalCapital: Double) {
        let pendingSnapshot = pending.peekPersistedOwnerSnapshot()
        let candidate = CandidateSettlementRequest(
            record: record, ops: opsIn, drawings: drawingsIn, sessionKey: sessionKey
        )
        let outcome = try finalizeLocked(candidate: candidate, pendingSnapshot: pendingSnapshot)
        if outcome.shouldClearPending {
            try pending.clearPending()
        }
        return (outcome.id, outcome.totalCapital)
    }

    private func finalizeLocked(
        candidate: CandidateSettlementRequest,
        pendingSnapshot: PendingTraining?
    ) throws -> (id: Int64, totalCapital: Double, shouldClearPending: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if let existingId = keyed[candidate.sessionKey] {
            guard let rawExisting = records[existingId] else {
                throw AppError.persistence(.dbCorrupted)
            }
            let decoded = try decodeStoredRecordLocked(rawExisting, sanitizeLegacyFees: false)
            let match = try LedgerKernel.verifyIdempotentRecordMatch(
                existing: PersistedSettlementSnapshot(
                    record: decoded,
                    ops: ops[existingId] ?? [],
                    drawings: drawings[existingId] ?? [],
                    digest: digests[existingId]
                ),
                candidate: candidate
            )
            guard match == .matched else {
                throw AppError.internalError(module: "P4-Epoch", detail: "idempotent sessionKey mismatch")
            }
            let activeCap = try activeEpochBalanceLocked()
            return (existingId, activeCap, pendingSnapshot?.sessionKey == candidate.sessionKey)
        }
        let active = try activeEpochLocked()
        guard candidate.record.epochId == active.id, candidate.record.epochRevision == active.revision else {
            throw AppError.internalError(module: "P4-Epoch", detail: "stale or unbound epoch settlement")
        }
        let opening = try activeEpochBalanceLocked()
        guard opening > 0 else {
            throw AppError.trade(.insufficientCash)
        }
        let prepared = try prepareNewSettlement(
            candidate: candidate,
            opening: opening,
            active: active,
            pendingSnapshot: pendingSnapshot
        )
        let id = nextRecordId
        nextRecordId += 1
        let rec = candidate.record
        records[id] = TrainingRecord(
            id: id, trainingSetFilename: rec.trainingSetFilename,
            trainingSetSchemaVersion: rec.trainingSetSchemaVersion, createdAt: rec.createdAt,
            stockCode: rec.stockCode, stockName: rec.stockName,
            startYear: rec.startYear, startMonth: rec.startMonth,
            totalCapital: rec.totalCapital, profit: rec.profit, returnRate: rec.returnRate,
            maxDrawdown: rec.maxDrawdown, buyCount: rec.buyCount, sellCount: rec.sellCount,
            feeSnapshot: rec.feeSnapshot, finalTick: rec.finalTick,
            closingCash: prepared.closingCash, writerVersion: prepared.writerVersion
        ).withEpoch(id: active.id, revision: prepared.epochRevision)
        ops[id] = candidate.ops
        drawings[id] = remintedDrawingsLocked(candidate.drawings)
        if let digest = prepared.digest {
            digests[id] = digest
        }
        authoritativeBalance = prepared.nextBalance
        keyed[candidate.sessionKey] = id
        return (id, prepared.nextBalance, pendingSnapshot?.sessionKey == candidate.sessionKey)
    }

    private func prepareNewSettlement(
        candidate: CandidateSettlementRequest,
        opening: Double,
        active: TrainingEpoch,
        pendingSnapshot: PendingTraining?
    ) throws -> PreparedNewSettlement {
        switch (candidate.record.writerVersion, candidate.record.trainingSetSchemaVersion) {
        case (LedgerWriterVersion.v1ExactCash, 3):
            return try prepareV1Settlement(candidate: candidate, opening: opening, active: active)
        case (nil, 2):
            return try prepareLegacyV2Settlement(record: candidate.record, opening: opening)
        case (nil, 3):
            return try preparePre0014M1Settlement(
                record: candidate.record, ops: candidate.ops, sessionKey: candidate.sessionKey, opening: opening,
                active: active, pendingSnapshot: pendingSnapshot
            )
        default:
            throw AppError.internalError(module: "P4-Epoch", detail: "unsupported schema or writerVersion for settlement")
        }
    }

    private func prepareV1Settlement(
        candidate: CandidateSettlementRequest,
        opening: Double,
        active: TrainingEpoch
    ) throws -> PreparedNewSettlement {
        let verified = try LedgerKernel.verifyV1SettlementRequest(
            record: candidate.record,
            ops: candidate.ops,
            drawings: candidate.drawings,
            sessionKey: candidate.sessionKey,
            openingCapital: opening
        )
        return PreparedNewSettlement(
            closingCash: verified.closingCash,
            writerVersion: LedgerWriterVersion.v1ExactCash,
            epochRevision: active.revision,
            digest: verified.digest,
            nextBalance: verified.closingCash
        )
    }

    private func prepareLegacyV2Settlement(record: TrainingRecord, opening: Double) throws -> PreparedNewSettlement {
        guard record.closingCash == nil,
              LedgerNumericBounds.openingCapitalMatches(record.totalCapital, expected: opening),
              record.profit.isFinite,
              (opening + record.profit).isFinite else {
            throw AppError.internalError(module: "P4-Epoch", detail: "legacy v2 settlement validation failed")
        }
        return PreparedNewSettlement(
            closingCash: nil,
            writerVersion: nil,
            epochRevision: nil,
            digest: nil,
            nextBalance: max(0, opening + record.profit)
        )
    }

    private func preparePre0014M1Settlement(
        record: TrainingRecord,
        ops opsIn: [TradeOperation],
        sessionKey: String,
        opening: Double,
        active: TrainingEpoch,
        pendingSnapshot: PendingTraining?
    ) throws -> PreparedNewSettlement {
        let checkpoint = try buildRawCheckpoint(from: pendingSnapshot)
        try LedgerKernel.verifyPre0014LegacyM1Settlement(
            record: record,
            ops: opsIn,
            sessionKey: sessionKey,
            canonicalOpening: opening,
            activeEpoch: active,
            pending: checkpoint
        )
        return PreparedNewSettlement(
            closingCash: nil,
            writerVersion: nil,
            epochRevision: nil,
            digest: nil,
            nextBalance: max(0, opening + record.profit)
        )
    }

    private func buildRawCheckpoint(from pending: PendingTraining?) throws -> RawLegacyPendingCheckpoint? {
        guard let pending else { return nil }
        let position: PositionManager
        do {
            position = try JSONDecoder().decode(PositionManager.self, from: pending.positionData)
        } catch {
            throw AppError.internalError(module: "P4-Epoch", detail: "corrupt pending positionData")
        }
        return RawLegacyPendingCheckpoint(
            trainingSetFilename: pending.trainingSetFilename,
            trainingSetSchemaVersion: pending.trainingSetSchemaVersion,
            globalTickIndex: pending.globalTickIndex,
            upperPeriod: pending.upperPeriod,
            lowerPeriod: pending.lowerPeriod,
            position: position,
            rawFeeSnapshot: pending.feeSnapshot,
            ops: pending.tradeOperations,
            drawings: pending.drawings,
            cashBalance: pending.cashBalance,
            accumulatedCapital: pending.accumulatedCapital,
            drawdown: pending.drawdown,
            sessionKey: pending.sessionKey,
            epochId: pending.epochId,
            epochRevision: pending.epochRevision,
            writerVersion: pending.writerVersion
        )
    }

    #if DEBUG
    public func injectCorruptRecordFeeForTesting(id: Int64, commissionRate: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard let existing = records[id] else { return }
        records[id] = TrainingRecord(
            id: existing.id, trainingSetFilename: existing.trainingSetFilename,
            trainingSetSchemaVersion: existing.trainingSetSchemaVersion, createdAt: existing.createdAt,
            stockCode: existing.stockCode, stockName: existing.stockName,
            startYear: existing.startYear, startMonth: existing.startMonth,
            totalCapital: existing.totalCapital, profit: existing.profit, returnRate: existing.returnRate,
            maxDrawdown: existing.maxDrawdown, buyCount: existing.buyCount, sellCount: existing.sellCount,
            feeSnapshot: FeeSnapshot(commissionRate: commissionRate, minCommissionEnabled: existing.feeSnapshot.minCommissionEnabled),
            finalTick: existing.finalTick, closingCash: existing.closingCash, writerVersion: existing.writerVersion
        ).withEpoch(id: existing.epochId, revision: existing.epochRevision)
    }
    #endif
}
