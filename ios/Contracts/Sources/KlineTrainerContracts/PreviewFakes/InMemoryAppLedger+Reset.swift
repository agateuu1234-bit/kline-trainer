// Kline Trainer Swift Contracts — InMemoryAppLedger Reset & Repair (Task 3/5)

#if DEBUG

import Foundation

extension InMemoryAppLedger {
    public func setBalanceForTesting(_ balance: Double) {
        lock.lock()
        defer { lock.unlock() }
        authoritativeBalance = balance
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
        let daoRef: (any SettingsDAO)?
        do {
            lock.lock()
            defer { lock.unlock() }
            _ = try activeEpochLocked()
            pendingRef = pendingRepo
            replayRef = replayRepo
            daoRef = settingsDAO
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
        let daoRef: (any SettingsDAO)?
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

extension InMemoryAppLedger: TrainingResetPort {
    public func resetAllTrainingProgress(toCapital: Double) throws {
        try resetProgress(toCapital: toCapital, updateInitialCapital: false)
    }

    public func updateInitialCapitalAndResetTrainingProgress(toCapital: Double) throws {
        try resetProgress(toCapital: toCapital, updateInitialCapital: true)
    }
}

#endif
