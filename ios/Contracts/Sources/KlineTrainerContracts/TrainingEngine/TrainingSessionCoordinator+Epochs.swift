// Kline Trainer Swift Contracts — TrainingSessionCoordinator Epoch Helpers (Task 3 / Spec §3.1.2)

import Foundation

extension TrainingSessionCoordinator {
    var epochRepo: (any EpochRepository)? { finalization as? any EpochRepository }

    func resolveActiveEpochContext() throws -> (epoch: TrainingEpoch?, balance: Double) {
        if let repo = epochRepo {
            let epoch = try repo.activeEpoch()
            let balance = try repo.activeBalance()
            guard balance.isFinite, balance > 0 else {
                throw AppError.trade(.insufficientCash)
            }
            return (epoch, balance)
        }
        return (nil, try settingsDAO.loadSettings().totalCapital)
    }

    func validatePendingForResume(_ pending: PendingTraining) throws -> TrainingEpoch? {
        guard let repo = epochRepo else { return nil }
        let epoch = try repo.activeEpoch()
        let balance = try repo.activeBalance()
        guard balance.isFinite, balance > 0 else {
            throw AppError.trade(.insufficientCash)
        }
        guard pending.epochId == epoch.id,
              pending.epochRevision == epoch.revision,
              LedgerNumericBounds.openingCapitalMatches(pending.accumulatedCapital, expected: balance) else {
            throw AppError.internalError(
                module: "P4-Epoch",
                detail: "pending checkpoint belongs to inactive, superseded, or mismatched-capital epoch"
            )
        }
        return epoch
    }

    struct NormalSessionInputs {
        let fees: FeeSnapshot
        let epoch: TrainingEpoch?
        let start: Double
        let loaded: LoadedTrainingSet
    }

    func loadNormalSessionInputs() throws -> NormalSessionInputs {
        let fees = try settings.snapshotFeesIfReady()
        let context = try resolveActiveEpochContext()
        let loaded = try loadNextValidNormalTrainingSet()
        return NormalSessionInputs(fees: fees, epoch: context.epoch, start: context.balance, loaded: loaded)
    }

    func makeAndActivateNormalEngine(inputs: NormalSessionInputs) throws -> TrainingEngine {
        do {
            let loaded = inputs.loaded
            let startTick = TrainingEngine.startTick(
                forStartDatetime: loaded.meta.startDatetime, in: loaded.allCandles
            )
            let engine = try TrainingEngine.make(
                .normal(fees: inputs.fees, maxTick: loaded.maxTick),
                allCandles: loaded.allCandles,
                initialTick: startTick,
                initialCapital: inputs.start,
                initialCashBalance: inputs.start
            )
            seedDrawingGlobalDefaults(on: engine)
            seedChartIndicatorConfig(on: engine)
            setActiveSessionCore(reader: loaded.reader, engine: engine, file: loaded.file)
            activeStartedAt = now()
            setActiveSessionKey(makeSessionKey())
            activeEpochId = inputs.epoch?.id
            activeEpochRevision = inputs.epoch?.revision
            setActiveRecord(nil)
            resetAutosaveState()
            return engine
        } catch {
            inputs.loaded.reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    func stampSettlementEpoch(_ record: TrainingRecord) throws -> TrainingRecord {
        if epochRepo != nil {
            guard let activeEpochId, let activeEpochRevision else {
                throw AppError.internalError(
                    module: "P4-Epoch",
                    detail: "finalize without active epoch context"
                )
            }
            return record.withEpoch(id: activeEpochId, revision: activeEpochRevision)
        }
        return record.withEpoch(id: activeEpochId, revision: activeEpochRevision)
    }

    func seedChartIndicatorConfig(on engine: TrainingEngine) {
        engine.chartIndicatorConfig = settings.settings.chartIndicatorConfig.normalized()
    }
}
