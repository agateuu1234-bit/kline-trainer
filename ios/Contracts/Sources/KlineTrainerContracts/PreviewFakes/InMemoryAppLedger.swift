// Kline Trainer Swift Contracts — Unified In-Memory Ledger Fake (Task 3 / Spec §3.5)

#if DEBUG

import Foundation

/// 单一权威内存账本状态：供 InMemoryRecordRepository 与 InMemorySessionFinalizationPort 共享，
/// 镜像生产 DefaultAppDB T1–T4 轮次、余额、序列号与级联清理语义（@unchecked Sendable + 单一 NSLock）。
public final class InMemoryAppLedger: @unchecked Sendable {
    let lock = NSLock()
    var epochs: [Int64: TrainingEpoch]
    var nextEpochId: Int64 = 2
    var nextEpochNumber: Int = 2
    var records: [Int64: TrainingRecord] = [:]
    var ops: [Int64: [TradeOperation]] = [:]
    var drawings: [Int64: [DrawingObject]] = [:]
    var nextRecordId: Int64 = 1
    var keyed: [String: Int64] = [:]
    var digests: [Int64: String] = [:]
    var authoritativeBalance: Double
    var _corruptActiveEpochForTesting = false

    weak var pendingRepo: InMemoryPendingTrainingRepository?
    weak var replayRepo: InMemoryPendingReplayRepository?
    private weak var reviewRepo: InMemoryReviewArchiveRepository?
    var settingsDAO: (any SettingsDAO)?

    public init(
        initialCapital: Double = AppSettings.defaultTotalCapital,
        startedAt: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        let ep1 = TrainingEpoch(
            id: 1,
            epochNumber: 1,
            initialCapital: initialCapital,
            startedAt: startedAt,
            status: .active,
            details: TrainingEpochDetails(revision: 1)
        )
        self.epochs = [1: ep1]
        self.authoritativeBalance = initialCapital
    }

    public func attach(
        pending: InMemoryPendingTrainingRepository? = nil,
        replay: InMemoryPendingReplayRepository? = nil,
        review: InMemoryReviewArchiveRepository? = nil,
        settingsDAO: (any SettingsDAO)? = nil
    ) {
        lock.lock()
        self.pendingRepo = pending
        self.replayRepo = replay
        self.reviewRepo = review
        self.settingsDAO = settingsDAO
        lock.unlock()
        pending?.attachLedger(self)
        replay?.attachLedger(self)
    }

    public func activeEpoch() -> TrainingEpoch {
        lock.lock()
        defer { lock.unlock() }
        return epochs.values.first(where: { $0.isActive })
            ?? TrainingEpoch(
                id: 0, epochNumber: 1, initialCapital: AppSettings.defaultTotalCapital,
                startedAt: 0, status: .active
            )
    }

    public func setCorruptActiveEpochForTesting(_ flag: Bool) {
        lock.lock()
        defer { lock.unlock() }
        _corruptActiveEpochForTesting = flag
    }

    // MARK: - Locked Helpers

    func activeEpochLocked() throws -> TrainingEpoch {
        if _corruptActiveEpochForTesting {
            throw AppError.persistence(.dbCorrupted)
        }
        let active = epochs.values.filter { $0.isActive }
        guard active.count == 1, let ep = active.first else {
            throw AppError.persistence(.dbCorrupted)
        }
        return ep
    }

    private func sortedEpochsLocked() -> [TrainingEpoch] {
        epochs.values.sorted { a, b in
            if a.isActive != b.isActive { return a.isActive }
            return a.epochNumber > b.epochNumber
        }
    }

    func activeEpochBalanceLocked() throws -> Double {
        _ = try activeEpochLocked()
        guard authoritativeBalance.isFinite, authoritativeBalance >= 0 else {
            throw AppError.persistence(.dbCorrupted)
        }
        return authoritativeBalance
    }

    private func sortedRecordsLocked(epochId: Int64? = nil) throws -> [TrainingRecord] {
        let filtered = epochId.map { eid in records.values.filter { $0.epochId == eid } }
            ?? Array(records.values)
        let sorted = filtered.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return (a.id ?? 0) > (b.id ?? 0)
        }
        return try sorted.map { try decodeStoredRecordLocked($0, sanitizeLegacyFees: true) }
    }

    private func statisticsLocked(for epoch: TrainingEpoch) throws -> EpochStatistics {
        let recs = records.values.filter { $0.epochId == epoch.id }.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
        let wins = recs.filter { $0.profit > 0 }.count
        let capital: Double
        if epoch.isActive {
            capital = try activeEpochBalanceLocked()
        } else if let last = recs.last {
            let decoded = try decodeStoredRecordLocked(last, sanitizeLegacyFees: true)
            capital = try decoded.resolvedClosingCash()
        } else {
            capital = epoch.initialCapital
        }
        return EpochStatistics(totalCount: recs.count, winCount: wins, currentCapital: capital)
    }

    // MARK: - RecordRepository Support

    func insertRecord(
        _ rec: TrainingRecord,
        ops opsIn: [TradeOperation],
        drawings drawingsIn: [DrawingObject]
    ) throws -> Int64 {
        guard rec.writerVersion == nil, rec.closingCash == nil else {
            throw AppError.internalError(
                module: "P4-Record",
                detail: "ordinary insertRecord cannot set v1 writerVersion or closingCash"
            )
        }
        lock.lock()
        defer { lock.unlock() }
        let resolvedEpochId: Int64
        if let requested = rec.epochId {
            guard let target = epochs[requested], target.isActive else {
                throw AppError.internalError(module: "P4-Epoch", detail: "epoch \(requested) is not active")
            }
            resolvedEpochId = requested
        } else {
            resolvedEpochId = try activeEpochLocked().id
        }
        let id = nextRecordId
        nextRecordId += 1
        let stored = TrainingRecord(
            id: id, trainingSetFilename: rec.trainingSetFilename,
            trainingSetSchemaVersion: rec.trainingSetSchemaVersion, createdAt: rec.createdAt,
            stockCode: rec.stockCode, stockName: rec.stockName,
            startYear: rec.startYear, startMonth: rec.startMonth,
            totalCapital: rec.totalCapital, profit: rec.profit, returnRate: rec.returnRate,
            maxDrawdown: rec.maxDrawdown, buyCount: rec.buyCount, sellCount: rec.sellCount,
            feeSnapshot: rec.feeSnapshot, finalTick: rec.finalTick,
            closingCash: nil, writerVersion: nil
        ).withEpoch(id: resolvedEpochId, revision: nil)
        records[id] = stored
        ops[id] = opsIn
        drawings[id] = remintedDrawingsLocked(drawingsIn)
        return id
    }

    func listRecords(limit: Int?) throws -> [TrainingRecord] {
        lock.lock()
        defer { lock.unlock() }
        let sorted = try sortedRecordsLocked()
        if let limit, limit >= 0 { return Array(sorted.prefix(limit)) }
        return sorted
    }

    func loadRecordBundle(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        try loadRecordBundle(id: id, sanitizeLegacyFees: true)
    }

    func loadRecordBundleRawFees(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        try loadRecordBundle(id: id, sanitizeLegacyFees: false)
    }

    private func loadRecordBundle(
        id: Int64,
        sanitizeLegacyFees: Bool
    ) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        lock.lock()
        defer { lock.unlock() }
        guard let raw = records[id] else { throw AppError.persistence(.dbCorrupted) }
        let decoded = try decodeStoredRecordLocked(raw, sanitizeLegacyFees: sanitizeLegacyFees)
        return (decoded, ops[id] ?? [], drawings[id] ?? [])
    }

    func statistics() throws -> (totalCount: Int, winCount: Int, currentCapital: Double) {
        lock.lock()
        defer { lock.unlock() }
        let wins = records.values.filter { $0.profit > 0 }.count
        let last = records.values.max { ($0.id ?? 0) < ($1.id ?? 0) }
        let cap = try last.map { try decodeStoredRecordLocked($0, sanitizeLegacyFees: true).resolvedClosingCash() } ?? 0
        return (records.count, wins, cap)
    }

    func loadTradeOperations(recordIds: [Int64]) -> [Int64: [TradeOperation]] {
        lock.lock()
        defer { lock.unlock() }
        var result: [Int64: [TradeOperation]] = [:]
        for id in Set(recordIds) {
            if let list = ops[id], !list.isEmpty { result[id] = list }
        }
        return result
    }

    // MARK: - Finalization (implemented in InMemoryAppLedger+Finalization.swift)

    // MARK: - EpochRepository Support

    public func tryActiveEpoch() throws -> TrainingEpoch {
        lock.lock(); defer { lock.unlock() }
        return try activeEpochLocked()
    }

    public func listEpochs() throws -> [TrainingEpoch] {
        lock.lock(); defer { lock.unlock() }
        return sortedEpochsLocked()
    }

    public func activeBalance() throws -> Double {
        lock.lock(); defer { lock.unlock() }
        _ = try activeEpochLocked()
        guard authoritativeBalance.isFinite, authoritativeBalance >= 0 else {
            throw AppError.persistence(.dbCorrupted)
        }
        return authoritativeBalance
    }

    public func listRecords(epochId: Int64, limit: Int?) throws -> [TrainingRecord] {
        lock.lock(); defer { lock.unlock() }
        let sorted = try sortedRecordsLocked(epochId: epochId)
        if let limit, limit >= 0 { return Array(sorted.prefix(limit)) }
        return sorted
    }

    public func statistics(epochId: Int64) throws -> EpochStatistics {
        lock.lock(); defer { lock.unlock() }
        guard let ep = epochs[epochId] else {
            throw AppError.internalError(module: "P4-Epoch", detail: "epoch id=\(epochId) not found")
        }
        return try statisticsLocked(for: ep)
    }

    public func loadLedgerSnapshot(validatePending: Bool) throws -> EpochLedgerSnapshot {
        let pendingRef: InMemoryPendingTrainingRepository?
        let replayRef: InMemoryPendingReplayRepository?
        let reviewRef: InMemoryReviewArchiveRepository?
        lock.lock()
        pendingRef = pendingRepo
        replayRef = replayRepo
        reviewRef = reviewRepo
        lock.unlock()

        let hasPending: Bool
        if validatePending, let pendingRef {
            hasPending = try pendingRef.loadPending() != nil
        } else {
            hasPending = false
        }
        let replayRecordId = replayRef.flatMap { try? $0.loadReplaySlotInfo()?.recordId }
        let markers = (try? reviewRef?.loadMarkers()) ?? [:]

        lock.lock()
        defer { lock.unlock() }
        let epochList = sortedEpochsLocked()
        let active = try activeEpochLocked()
        let activeRecs = try sortedRecordsLocked(epochId: active.id)
        let activeStats = try statisticsLocked(for: active)
        let allRecs = try sortedRecordsLocked()
        return EpochLedgerSnapshot(
            epochs: epochList,
            activeEpoch: active,
            activeRecords: activeRecs,
            activeStatistics: activeStats,
            allRecords: allRecs,
            auxiliary: EpochAuxiliaryContext(
                hasPending: hasPending,
                reviewMarkers: markers,
                replaySlotRecordId: replayRecordId
            )
        )
    }

    public func updateEpochMetadata(id: Int64, customName: String?, note: String?) throws -> TrainingEpoch {
        let normalizedName = try TrainingEpochMetadataLimits.normalizeName(customName)
        let normalizedNote = try TrainingEpochMetadataLimits.normalizeNote(note)
        lock.lock()
        defer { lock.unlock() }
        guard let existing = epochs[id] else {
            throw AppError.internalError(module: "P4-Epoch", detail: "epoch id=\(id) not found")
        }
        let updated = TrainingEpoch(
            id: existing.id,
            epochNumber: existing.epochNumber,
            initialCapital: existing.initialCapital,
            startedAt: existing.startedAt,
            status: existing.status,
            details: TrainingEpochDetails(
                customName: normalizedName,
                note: normalizedNote,
                endedAt: existing.endedAt,
                revision: existing.revision
            )
        )
        epochs[id] = updated
        return updated
    }

    public func deleteArchivedEpoch(id: Int64) throws {
        let replayRef: InMemoryPendingReplayRepository?
        let reviewRef: InMemoryReviewArchiveRepository?
        let removedIds: [Int64]
        do {
            lock.lock()
            defer { lock.unlock() }
            guard let target = epochs[id] else {
                throw AppError.internalError(module: "P4-Epoch", detail: "epoch id=\(id) not found")
            }
            guard target.status == .archived else {
                throw AppError.internalError(module: "P4-Epoch", detail: "cannot delete active epoch")
            }
            let ids = records.values.filter { $0.epochId == id }.compactMap(\.id)
            let deletedIdSet = Set(ids)
            for rid in ids {
                records.removeValue(forKey: rid)
                ops.removeValue(forKey: rid)
                drawings.removeValue(forKey: rid)
                digests.removeValue(forKey: rid)
            }
            keyed = keyed.filter { !deletedIdSet.contains($0.value) }
            epochs.removeValue(forKey: id)
            removedIds = ids
            replayRef = replayRepo
            reviewRef = reviewRepo
        }
        for rid in removedIds {
            replayRef?.clearReplayForDeletedRecord(recordId: rid)
            try? reviewRef?.clearWorking(recordId: rid)
            try? reviewRef?.clearSaved(recordId: rid)
        }
    }
}

#endif
