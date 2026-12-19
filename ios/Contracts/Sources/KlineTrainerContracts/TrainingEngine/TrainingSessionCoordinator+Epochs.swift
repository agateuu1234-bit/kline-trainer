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

    func loadNextValidNormalTrainingSet() throws -> LoadedTrainingSet {
        var attempts = cache.listAvailable().count + 1
        if let leaseCache = cache as? any CacheLeaseProviding {
            while attempts > 0 {
                attempts -= 1
                let (file, reader) = try leaseCache.acquireRandomPublishedReader(dbFactory: dbFactory)
                do {
                    return try readNormalTrainingSet(reader: reader, file: file)
                } catch where slotCleaner.isCorruptTrainingSet(error) {
                    reader.close()
                    slotCleaner.evictCorruptFileClearingMatchingSlots(file, reasonError: error)
                } catch {
                    reader.close()
                    throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
                }
            }
            throw AppError.trainingSet(.fileNotFound)
        }
        while attempts > 0 {
            attempts -= 1
            guard let file = cache.pickRandom() else { throw AppError.trainingSet(.fileNotFound) }
            if let loaded = try tryLoadNormalTrainingSet(file: file) { return loaded }
        }
        throw AppError.trainingSet(.fileNotFound)
    }

    private func tryLoadNormalTrainingSet(file: TrainingSetFile) throws -> LoadedTrainingSet? {
        var openedReader: (any TrainingSetReader)?
        do {
            let reader = try openReader(for: file)
            openedReader = reader
            return try readNormalTrainingSet(reader: reader, file: file)
        } catch where slotCleaner.isCorruptTrainingSet(error) {
            openedReader?.close()
            slotCleaner.evictCorruptFileClearingMatchingSlots(file)
            return nil
        } catch {
            openedReader?.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    private func readNormalTrainingSet(
        reader: any TrainingSetReader,
        file: TrainingSetFile
    ) throws -> LoadedTrainingSet {
        let allCandles = try reader.loadAllCandles()
        let meta = try reader.loadMeta()
        let mt = try maxTick(from: allCandles)
        return LoadedTrainingSet(reader: reader, file: file, allCandles: allCandles, meta: meta, maxTick: mt)
    }

    func makeAndActivateNormalEngine(inputs: NormalSessionInputs) throws -> TrainingEngine {
        do {
            let loaded = inputs.loaded
            let startTick = TrainingEngine.startTick(
                forStartDatetime: loaded.meta.startDatetime, in: loaded.allCandles
            )
            let ledgerMode: LedgerSemanticMode = (loaded.file.schemaVersion == 3) ? .v3Versioned : .v2Legacy
            let playableStartTick: Int? = (loaded.file.schemaVersion == 3) ? startTick : nil
            if ledgerMode == .v3Versioned {
                guard startTick >= 0, startTick <= loaded.maxTick else {
                    throw AppError.persistence(.dbCorrupted)
                }
            }
            let periodInit = resolvePeriodPaneInit(allCandles: loaded.allCandles)
            let engine = try TrainingEngine.make(
                .normal(fees: inputs.fees, maxTick: loaded.maxTick),
                allCandles: loaded.allCandles,
                initialTick: startTick,
                initialCapital: inputs.start,
                initialCashBalance: inputs.start,
                initialUpperPeriod: periodInit.upper,
                initialLowerPeriod: periodInit.lower,
                initialSessionPeriodOrder: periodInit.state.periodOrder,
                initialPaneMode: periodInit.state.paneMode,
                initialActivePanel: periodInit.state.activePanel,
                initialSinglePaneReturnSide: periodInit.state.singlePaneReturnSide,
                initialMultiGridConfig: periodInit.state.multiGridConfig,
                initialMultiGridWindowStartIndex: periodInit.state.multiGridWindowStartIndex,
                initialGlobalPeriodOrderBaseline: periodInit.state.globalPeriodOrderBaseline,
                initialGlobalMultiGridConfigBaseline: periodInit.state.globalMultiGridConfigBaseline,
                ledgerMode: ledgerMode,
                playableStartTick: playableStartTick
            )
            seedDrawingGlobalDefaults(on: engine)
            seedChartIndicatorConfig(on: engine)
            setActiveSessionCore(reader: loaded.reader, engine: engine, file: loaded.file)
            activeStartedAt = now()
            setActiveSessionKey(makeSessionKey())
            activeEpochId = inputs.epoch?.id
            activeEpochRevision = inputs.epoch?.revision
            activeNormalLedgerMode = ledgerMode
            activeReplaySessionKey = nil
            activeReplayEffectiveFee = nil
            activeReplayLedgerMode = .v2Legacy
            activeReplaySourceRecord = nil
            lastPendingTrainingDiagnostic = nil
            setActiveRecord(nil)
            resetAutosaveState()
            return engine
        } catch {
            inputs.loaded.reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    func resumeSchema3NormalSession(
        pending: PendingTraining,
        preDiagnostic: PendingTrainingDiagnostic?
    ) throws -> TrainingEngine {
        let (expectedEpoch, expectedOpening, position) = try validateSchema3NormalPrerequisites(
            pending: pending,
            preDiagnostic: preDiagnostic
        )
        let loaded = try loadSchema3NormalTrainingSet(pending: pending, preDiagnostic: preDiagnostic)
        do {
            let resolved = try resolveSchema3NormalResume(
                pending: pending,
                position: position,
                loaded: loaded,
                expectedEpoch: expectedEpoch,
                expectedOpening: expectedOpening,
                diagnostic: preDiagnostic
            )
            let engine = try makeResumedNormalEngine(
                pending: resolved.pending,
                loaded: loaded,
                decodedPosition: position,
                ledgerMode: resolved.mode,
                playableStartTick: resolved.startTick
            )
            activateResumedNormalSession(
                engine: engine,
                pending: resolved.pending,
                loaded: loaded,
                resumedEpoch: expectedEpoch,
                ledgerMode: resolved.mode
            )
            return engine
        } catch {
            loaded.reader.close()
            lastPendingTrainingDiagnostic = preDiagnostic
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    private func validateSchema3NormalPrerequisites(
        pending: PendingTraining,
        preDiagnostic: PendingTrainingDiagnostic?
    ) throws -> (TrainingEpoch?, Double?, PositionManager) {
        let expectedEpoch: TrainingEpoch?
        var expectedOpening: Double?
        do {
            expectedEpoch = try validatePendingForResume(pending)
            if let repo = epochRepo {
                expectedOpening = try repo.activeBalance()
            }
        } catch {
            lastPendingTrainingDiagnostic = preDiagnostic
            throw error
        }
        do {
            return (expectedEpoch, expectedOpening, try decodePosition(pending.positionData))
        } catch {
            lastPendingTrainingDiagnostic = preDiagnostic
            throw (error as? AppError) ?? .persistence(.dbCorrupted)
        }
    }

    private func loadSchema3NormalTrainingSet(
        pending: PendingTraining,
        preDiagnostic: PendingTrainingDiagnostic?
    ) throws -> LoadedResumeTrainingSet {
        let loadedOpt: LoadedResumeTrainingSet?
        do {
            loadedOpt = try loadTrainingSetForResume(
                filename: pending.trainingSetFilename,
                expectedSchemaVersion: 3,
                purpose: .pendingResume(.normal(sessionKey: pending.sessionKey)),
                errorModule: "E6a"
            )
        } catch {
            lastPendingTrainingDiagnostic = preDiagnostic
            throw error
        }
        guard let loaded = loadedOpt else {
            lastPendingTrainingDiagnostic = preDiagnostic
            throw AppError.persistence(.dbCorrupted)
        }
        return loaded
    }

    func activateResumedNormalSession(
        engine: TrainingEngine,
        pending: PendingTraining,
        loaded: LoadedResumeTrainingSet,
        resumedEpoch: TrainingEpoch?,
        ledgerMode: LedgerSemanticMode
    ) {
        seedDrawingGlobalDefaults(on: engine)
        seedChartIndicatorConfig(on: engine)
        setActiveSessionCore(reader: loaded.reader, engine: engine, file: loaded.file)
        activeStartedAt = pending.startedAt
        setActiveSessionKey(pending.sessionKey)
        activeEpochId = resumedEpoch?.id ?? pending.epochId
        activeEpochRevision = resumedEpoch?.revision ?? pending.epochRevision
        activeNormalLedgerMode = ledgerMode
        activeReplaySessionKey = nil
        activeReplayEffectiveFee = nil
        activeReplayLedgerMode = .v2Legacy
        activeReplaySourceRecord = nil
        lastPendingTrainingDiagnostic = nil
        setActiveRecord(nil)
        resetAutosaveState()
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

    /// 注入局内图表外观配置（技术指标配置 + 主图 K 线形态 + 副图形态 + 图表主题皮肤 + 术语风格）。
    func seedChartIndicatorConfig(on engine: TrainingEngine) {
        engine.chartIndicatorConfig = settings.settings.chartIndicatorConfig.normalized()
        engine.candleGlyphStyle = settings.settings.candleGlyphStyle
        engine.subChartBarStyle = settings.settings.subChartBarStyle
        engine.chartSkin = settings.settings.chartSkin
        engine.copySanitizationMode = settings.settings.copySanitizationMode
        engine.padSubChartCapacityConfig = settings.settings.padSubChartCapacityConfig
    }

    func resolvePeriodPaneInit(
        allCandles: [Period: [KLineCandle]],
        savedPending: SessionPeriodPaneState? = nil,
        isResume: Bool = false,
        fallbackUpper: Period = .m60,
        fallbackLower: Period = .daily
    ) -> (state: SessionPeriodPaneState, upper: Period, lower: Period) {
        SessionPeriodPlanner.resolveInitialSessionState(
            config: settings.settings.periodPaneConfig,
            multiGridConfig: settings.settings.multiGridLayoutConfig,
            allCandles: allCandles,
            savedPending: savedPending,
            isResume: isResume,
            deviceFamily: deviceFamily,
            fallbackUpper: fallbackUpper,
            fallbackLower: fallbackLower
        )
    }

    func makeResumedNormalEngine(
        pending: PendingTraining,
        loaded: LoadedResumeTrainingSet,
        decodedPosition: PositionManager? = nil,
        ledgerMode: LedgerSemanticMode = .v2Legacy,
        playableStartTick: Int? = nil
    ) throws -> TrainingEngine {
        let position = try decodedPosition ?? decodePosition(pending.positionData)
        let normalizedLossy = try pending.lossy.normalizedUniqueIds()
        let periodInit = resolvePeriodPaneInit(
            allCandles: loaded.allCandles,
            savedPending: pending.periodPaneState,
            isResume: true,
            fallbackUpper: pending.upperPeriod,
            fallbackLower: pending.lowerPeriod
        )
        return try TrainingEngine.make(
            .normal(fees: pending.feeSnapshot, maxTick: loaded.maxTick),
            allCandles: loaded.allCandles,
            initialTick: pending.globalTickIndex,
            initialCapital: pending.accumulatedCapital,
            initialCashBalance: pending.cashBalance,
            initialPosition: position,
            initialMarkers: markers(from: pending.tradeOperations),
            initialDrawings: normalizedLossy.drawings,
            initialDrawingsLossy: normalizedLossy,
            initialTradeOperations: pending.tradeOperations,
            initialDrawdown: pending.drawdown,
            initialUpperPeriod: periodInit.upper,
            initialLowerPeriod: periodInit.lower,
            initialSessionPeriodOrder: periodInit.state.periodOrder,
            initialPaneMode: periodInit.state.paneMode,
            initialActivePanel: periodInit.state.activePanel,
            initialSinglePaneReturnSide: periodInit.state.singlePaneReturnSide,
            initialMultiGridConfig: periodInit.state.multiGridConfig,
            initialMultiGridWindowStartIndex: periodInit.state.multiGridWindowStartIndex,
            initialGlobalPeriodOrderBaseline: periodInit.state.globalPeriodOrderBaseline,
            initialGlobalMultiGridConfigBaseline: periodInit.state.globalMultiGridConfigBaseline,
            ledgerMode: ledgerMode,
            playableStartTick: playableStartTick
        )
    }
}
