// Kline Trainer Swift Contracts — Unified In-Memory Ledger Fake (Task 3 / Spec §3.5)

import Foundation

/// 单一权威内存账本状态：供 InMemoryRecordRepository 与 InMemorySessionFinalizationPort 共享，
/// 镜像生产 DefaultAppDB T1–T4 轮次、余额、序列号与级联清理语义（@unchecked Sendable + 单一 NSLock）。
public final class InMemoryAppLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var epochs: [Int64: TrainingEpoch]
    private var nextEpochId: Int64 = 2
    private var nextEpochNumber: Int = 2
    private var records: [Int64: TrainingRecord] = [:]
    private var ops: [Int64: [TradeOperation]] = [:]
    private var drawings: [Int64: [DrawingObject]] = [:]
    private var nextRecordId: Int64 = 1
    private var keyed: [String: Int64] = [:]
    private var authoritativeBalance: Double
    private var _corruptActiveEpochForTesting = false

    private weak var pendingRepo: InMemoryPendingTrainingRepository?
    private weak var replayRepo: InMemoryPendingReplayRepository?
    private weak var reviewRepo: InMemoryReviewArchiveRepository?
    private weak var settingsDAO: InMemorySettingsDAO?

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
        settingsDAO: InMemorySettingsDAO? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        self.pendingRepo = pending
        self.replayRepo = replay
        self.reviewRepo = review
        self.settingsDAO = settingsDAO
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

    public func setBalanceForTesting(_ balance: Double) {
        lock.lock()
        defer { lock.unlock() }
        authoritativeBalance = balance
    }

    // MARK: - Locked Helpers

    private func activeEpochLocked() throws -> TrainingEpoch {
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

    private func sortedRecordsLocked(epochId: Int64? = nil) -> [TrainingRecord] {
        let filtered = epochId.map { eid in records.values.filter { $0.epochId == eid } }
            ?? Array(records.values)
        return filtered.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return (a.id ?? 0) > (b.id ?? 0)
        }
    }

    private func statisticsLocked(for epoch: TrainingEpoch) throws -> EpochStatistics {
        let recs = records.values.filter { $0.epochId == epoch.id }.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
        let wins = recs.filter { $0.profit > 0 }.count
        let capital: Double
        if epoch.isActive {
            guard authoritativeBalance.isFinite, authoritativeBalance >= 0 else {
                throw AppError.persistence(.dbCorrupted)
            }
            capital = authoritativeBalance
        } else if let last = recs.last,
                  last.totalCapital.isFinite, last.totalCapital >= 0,
                  last.profit.isFinite, (last.totalCapital + last.profit).isFinite {
            capital = max(0, last.totalCapital + last.profit)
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
            id: id, trainingSetFilename: rec.trainingSetFilename, createdAt: rec.createdAt,
            stockCode: rec.stockCode, stockName: rec.stockName,
            startYear: rec.startYear, startMonth: rec.startMonth,
            totalCapital: rec.totalCapital, profit: rec.profit, returnRate: rec.returnRate,
            maxDrawdown: rec.maxDrawdown, buyCount: rec.buyCount, sellCount: rec.sellCount,
            feeSnapshot: rec.feeSnapshot, finalTick: rec.finalTick
        ).withEpoch(id: resolvedEpochId, revision: rec.epochRevision)
        records[id] = stored
        ops[id] = opsIn
        drawings[id] = drawingsIn
        return id
    }

    func listRecords(limit: Int?) -> [TrainingRecord] {
        lock.lock()
        defer { lock.unlock() }
        let sorted = sortedRecordsLocked()
        if let limit, limit >= 0 { return Array(sorted.prefix(limit)) }
        return sorted
    }

    func loadRecordBundle(id: Int64) throws -> (TrainingRecord, [TradeOperation], [DrawingObject]) {
        lock.lock()
        defer { lock.unlock() }
        guard let r = records[id] else { throw AppError.persistence(.dbCorrupted) }
        return (r, ops[id] ?? [], drawings[id] ?? [])
    }

    func statistics() -> (totalCount: Int, winCount: Int, currentCapital: Double) {
        lock.lock()
        defer { lock.unlock() }
        let sorted = sortedRecordsLocked()
        let wins = sorted.filter { $0.profit > 0 }.count
        let cap = sorted.first.map { $0.totalCapital + $0.profit } ?? 0
        return (sorted.count, wins, cap)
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

    // MARK: - Finalization (T1)

    func finalizeSession(
        record: TrainingRecord,
        ops opsIn: [TradeOperation],
        drawings drawingsIn: [DrawingObject],
        sessionKey: String,
        pending: InMemoryPendingTrainingRepository
    ) throws -> (id: Int64, totalCapital: Double) {
        let pendingKey = try pending.loadPending()?.sessionKey
        var result: (id: Int64, totalCapital: Double)!
        try {
            lock.lock()
            defer { lock.unlock() }
            if let existing = keyed[sessionKey] {
                guard authoritativeBalance.isFinite, authoritativeBalance >= 0 else {
                    throw AppError.persistence(.dbCorrupted)
                }
                result = (existing, authoritativeBalance)
                return
            }
            let active = try activeEpochLocked()
            guard record.epochId == active.id, record.epochRevision == active.revision else {
                throw AppError.internalError(module: "P4-Epoch", detail: "stale or unbound epoch settlement")
            }
            guard authoritativeBalance.isFinite, authoritativeBalance >= 0 else {
                throw AppError.persistence(.dbCorrupted)
            }
            guard authoritativeBalance > 0 else {
                throw AppError.trade(.insufficientCash)
            }
            guard LedgerNumericBounds.openingCapitalMatches(record.totalCapital, expected: authoritativeBalance),
                  record.profit.isFinite,
                  (authoritativeBalance + record.profit).isFinite else {
                throw AppError.internalError(
                    module: "P4-Epoch",
                    detail: "opening capital drift (\(record.totalCapital) != \(authoritativeBalance))"
                )
            }
            let id = nextRecordId
            nextRecordId += 1
            let stored = TrainingRecord(
                id: id, trainingSetFilename: record.trainingSetFilename, createdAt: record.createdAt,
                stockCode: record.stockCode, stockName: record.stockName,
                startYear: record.startYear, startMonth: record.startMonth,
                totalCapital: record.totalCapital, profit: record.profit, returnRate: record.returnRate,
                maxDrawdown: record.maxDrawdown, buyCount: record.buyCount, sellCount: record.sellCount,
                feeSnapshot: record.feeSnapshot, finalTick: record.finalTick
            ).withEpoch(id: active.id, revision: active.revision)
            records[id] = stored
            ops[id] = opsIn
            drawings[id] = drawingsIn
            let nextCap = max(0, authoritativeBalance + record.profit)
            authoritativeBalance = nextCap
            keyed[sessionKey] = id
            result = (id, nextCap)
        }()
        if pendingKey == sessionKey {
            try pending.clearPending()
        }
        return result
    }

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
        let sorted = sortedRecordsLocked(epochId: epochId)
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
        let activeRecs = sortedRecordsLocked(epochId: active.id)
        let activeStats = try statisticsLocked(for: active)
        let allRecs = sortedRecordsLocked()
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
            for rid in ids {
                records.removeValue(forKey: rid)
                ops.removeValue(forKey: rid)
                drawings.removeValue(forKey: rid)
            }
            epochs.removeValue(forKey: id)
            removedIds = ids
            replayRef = replayRepo
            reviewRef = reviewRepo
        }
        for rid in removedIds {
            try? replayRef?.clearReplay(ifRecordId: rid)
            try? reviewRef?.clearWorking(recordId: rid)
            try? reviewRef?.clearSaved(recordId: rid)
        }
    }

    public func resetProgress(toCapital: Double, updateInitialCapital: Bool) throws {
        guard toCapital.isFinite, toCapital > 0 else {
            throw AppError.internalError(module: "P4-Reset", detail: "invalid capital \(toCapital)")
        }
        if updateInitialCapital {
            guard AppSettings.initialCapitalRange.contains(toCapital) else {
                throw AppError.internalError(module: "P4-Reset", detail: "initialCapital out of range \(toCapital)")
            }
        }
        let pendingRef: InMemoryPendingTrainingRepository?
        let replayRef: InMemoryPendingReplayRepository?
        let daoRef: InMemorySettingsDAO?
        do {
            lock.lock()
            pendingRef = pendingRepo
            replayRef = replayRepo
            daoRef = settingsDAO
            lock.unlock()
        }
        try pendingRef?.clearPending()
        try replayRef?.clearReplay()

        if updateInitialCapital, let daoRef {
            var current = try daoRef.loadSettings()
            current.initialCapital = toCapital
            try daoRef.saveSettings(current)
        }

        lock.lock()
        defer { lock.unlock() }
        let now = Int64(Date().timeIntervalSince1970)
        let active = try activeEpochLocked()
        let activeRecCount = records.values.filter { $0.epochId == active.id }.count
        if activeRecCount == 0 {
            epochs[active.id] = TrainingEpoch(
                id: active.id,
                epochNumber: active.epochNumber,
                initialCapital: toCapital,
                startedAt: now,
                status: .active,
                details: TrainingEpochDetails(
                    customName: active.customName,
                    note: active.note,
                    endedAt: nil,
                    revision: active.revision + 1
                )
            )
        } else {
            let endedAt = max(now, active.startedAt)
            epochs[active.id] = TrainingEpoch(
                id: active.id,
                epochNumber: active.epochNumber,
                initialCapital: active.initialCapital,
                startedAt: active.startedAt,
                status: .archived,
                details: TrainingEpochDetails(
                    customName: active.customName,
                    note: active.note,
                    endedAt: endedAt,
                    revision: active.revision
                )
            )
            let newId = nextEpochId; nextEpochId += 1
            let newNum = nextEpochNumber; nextEpochNumber += 1
            epochs[newId] = TrainingEpoch(
                id: newId,
                epochNumber: newNum,
                initialCapital: toCapital,
                startedAt: max(now, endedAt),
                status: .active,
                details: TrainingEpochDetails(revision: 1)
            )
        }
        authoritativeBalance = toCapital
    }

    public func repairActiveEpochPreservingSettings(defaultCapital: Double? = nil) throws {
        let pendingRef: InMemoryPendingTrainingRepository?
        let replayRef: InMemoryPendingReplayRepository?
        let daoRef: InMemorySettingsDAO?
        lock.lock()
        pendingRef = pendingRepo
        replayRef = replayRepo
        daoRef = settingsDAO
        let needsRepair: Bool
        if _corruptActiveEpochForTesting {
            needsRepair = true
        } else {
            needsRepair = (epochs.values.filter { $0.isActive }.count != 1)
        }
        lock.unlock()
        guard needsRepair else { return }

        try pendingRef?.clearPending()
        try replayRef?.clearReplay()
        let resolvedDefault = defaultCapital
            ?? ((try? daoRef?.loadSettings().initialCapital) ?? AppSettings.defaultTotalCapital)
        let target = (resolvedDefault.isFinite && resolvedDefault > 0)
            ? resolvedDefault : AppSettings.defaultTotalCapital

        lock.lock()
        defer { lock.unlock() }
        _corruptActiveEpochForTesting = false
        let now = Int64(Date().timeIntervalSince1970)
        for ep in epochs.values where ep.isActive {
            let count = records.values.filter { $0.epochId == ep.id }.count
            if count == 0 {
                epochs.removeValue(forKey: ep.id)
            } else {
                epochs[ep.id] = TrainingEpoch(
                    id: ep.id, epochNumber: ep.epochNumber, initialCapital: ep.initialCapital,
                    startedAt: ep.startedAt, status: .archived,
                    details: TrainingEpochDetails(
                        customName: ep.customName, note: ep.note,
                        endedAt: max(now, ep.startedAt), revision: ep.revision
                    )
                )
            }
        }
        let newId = nextEpochId; nextEpochId += 1
        let newNum = max(nextEpochNumber, (epochs.values.map(\.epochNumber).max() ?? 0) + 1)
        nextEpochNumber = newNum + 1
        epochs[newId] = TrainingEpoch(
            id: newId, epochNumber: newNum, initialCapital: target,
            startedAt: now, status: .active,
            details: TrainingEpochDetails(revision: 1)
        )
        authoritativeBalance = target
    }
}
