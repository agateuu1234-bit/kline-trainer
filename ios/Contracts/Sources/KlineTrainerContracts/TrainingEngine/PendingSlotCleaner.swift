import Foundation

struct LoadedTrainingSet {
    let reader: any TrainingSetReader
    let file: TrainingSetFile
    let allCandles: [Period: [KLineCandle]]
    let meta: TrainingSetMeta
    let maxTick: Int
}

struct LoadedResumeTrainingSet {
    let reader: any TrainingSetReader
    let file: TrainingSetFile
    let meta: TrainingSetMeta
    let allCandles: [Period: [KLineCandle]]
    let maxTick: Int
}

struct LoadedReviewTrainingSet {
    let allCandles: [Period: [KLineCandle]]
    let meta: TrainingSetMeta
}

struct PendingSlotCleaner {
    let pendingRepo: PendingTrainingRepository
    let pendingReplayRepo: PendingReplayRepository
    let cache: CacheManager
    let dbFactory: any TrainingSetDBFactory

    /// 10b-D7（§4.7f）：训练组文件可弃损坏判据（dbFactory.openAndVerify 对坏文件抛的可恢复错误）。
    /// 仅在 openReader 调用栈内用 → 保证 app.sqlite source 永不命中（安全红线，§4.7f）。
    func isCorruptTrainingSet(_ error: Error) -> Bool {
        switch error as? AppError {
        case .persistence(.dbCorrupted):
            return true
        case .trainingSet(.emptyData), .trainingSet(.versionMismatch),
             .trainingSet(.crcFailed), .trainingSet(.unzipFailed):
            return true
        default:
            return false
        }
    }

    /// 原子清掉 `pending_training` 与 `pending_replay` 中指向指定坏训练组文件名与代际的槽位。
    /// 若双方共处同一实现且遵守 `PendingSlotAtomicEvicting`（生产 `DefaultAppDB`），走单事务 SQLite DELETE；
    /// 若为分离仓储（无跨表事务），先只读读取两者：双槽同时命中时 fail-closed 拒清（零副作用）。
    func clearMatchingSlots(forFilename filename: String, schemaVersion: Int) throws {
        if let atomic = pendingRepo as? any PendingSlotAtomicEvicting,
           (pendingRepo as AnyObject) === (pendingReplayRepo as AnyObject) {
            try atomic.clearPendingSlots(matchingFilename: filename, schemaVersion: schemaVersion)
            return
        }
        let pendingSnapshot = try pendingRepo.loadPending()
        let replayInfo = try pendingReplayRepo.loadReplaySlotInfo()
        let matchesPending = pendingSnapshot?.trainingSetFilename == filename
            && pendingSnapshot?.trainingSetSchemaVersion == schemaVersion
        let matchesReplay = replayInfo?.trainingSetFilename == filename
            && replayInfo?.trainingSetSchemaVersion == schemaVersion
        if matchesPending && matchesReplay {
            throw AppError.internalError(module: "E6", detail: "non-atomic dual pending slot eviction")
        }
        if matchesPending {
            try pendingRepo.clearPending()
        } else if matchesReplay {
            try pendingReplayRepo.clearReplay()
        }
    }

    /// 队列内实盘重验并淘汰确认损坏的绑定与待续槽：真坏清槽返 `true` 并触发容量收敛；
    /// 若文件已健康或已换绑则保旧槽并抛出可重试错误。
    @discardableResult
    func evictCorruptSlot(file: TrainingSetFile, reasonError: Error) throws -> Bool {
        guard isCorruptTrainingSet(reasonError) else {
            throw reasonError
        }
        if file.schemaVersion == 3 {
            // Task 4: .m1 (schemaVersion == 3) 绝不清 pending_training / pending_replay / sidecar，仅降级安装态。
            if let leaseCache = cache as? any CacheLeaseProviding {
                return try leaseCache.evictCorruptBoundSlot(
                    filename: file.filename,
                    schemaVersion: file.schemaVersion,
                    expectedSha256: file.contentSha256,
                    dbFactory: dbFactory
                )
            }
            return false
        }
        if let leaseCache = cache as? any CacheLeaseProviding {
            if pendingRepo is any PendingSlotAtomicEvicting,
               (pendingRepo as AnyObject) === (pendingReplayRepo as AnyObject) {
                return try leaseCache.evictCorruptBoundSlot(
                    filename: file.filename,
                    schemaVersion: file.schemaVersion,
                    expectedSha256: file.contentSha256,
                    dbFactory: dbFactory
                )
            }
            #if DEBUG
            if let inMemoryCache = leaseCache as? InMemoryCacheManager {
                try inMemoryCache.confirmCorruptBeforeSplitSlotClear(
                    filename: file.filename,
                    schemaVersion: file.schemaVersion,
                    expectedSha256: file.contentSha256,
                    dbFactory: dbFactory
                )
            }
            #endif
            try clearMatchingSlots(forFilename: file.filename, schemaVersion: file.schemaVersion)
            return try leaseCache.evictCorruptBoundSlot(
                filename: file.filename,
                schemaVersion: file.schemaVersion,
                expectedSha256: file.contentSha256,
                dbFactory: dbFactory
            )
        }
        try clearMatchingSlots(forFilename: file.filename, schemaVersion: file.schemaVersion)
        try? cache.delete(file)
        return true
    }

    func demoteMissingV3SlotIfApplicable(
        filename: String,
        schemaVersion: Int,
        expectedSha256: String?
    ) {
        guard schemaVersion == 3,
              let leaseCache = cache as? any CacheLeaseProviding else {
            return
        }
        _ = try? leaseCache.evictCorruptBoundSlot(
            filename: filename,
            schemaVersion: 3,
            expectedSha256: expectedSha256,
            dbFactory: dbFactory
        )
    }

    /// 淘汰已验证损坏的训练组文件；瞬态 DB 失败或槽损坏时保留文件与槽位不删（可重试恢复）。
    func evictCorruptFileClearingMatchingSlots(
        _ file: TrainingSetFile,
        reasonError: Error = AppError.persistence(.dbCorrupted)
    ) {
        _ = try? evictCorruptSlot(file: file, reasonError: reasonError)
    }

    /// 先耐久清除同文件同代 pending/replay 槽位，再尽力删除损坏训练组；清槽失败时向上抛错且不删文件。
    func clearMatchingSlotsAndDeleteCorruptFile(
        _ file: TrainingSetFile,
        reasonError: Error = AppError.persistence(.dbCorrupted)
    ) throws {
        _ = try evictCorruptSlot(file: file, reasonError: reasonError)
    }
}

extension TrainingSessionCoordinator {
    func placeholderTrainingSetFile(filename: String, schemaVersion: Int) -> TrainingSetFile {
        TrainingSetFile(
            id: 0,
            filename: filename,
            localURL: URL(fileURLWithPath: "/dev/null"),
            schemaVersion: schemaVersion,
            lastAccessedAt: 0,
            downloadedAt: 0,
            contentSha256: nil
        )
    }

    func openAndReadForRecord<T>(
        filename: String,
        expectedSchemaVersion: Int,
        purpose: CacheReadPurpose,
        read: (any TrainingSetReader) throws -> T
    ) throws -> (reader: any TrainingSetReader, file: TrainingSetFile, payload: T) {
        if let leaseCache = cache as? any CacheLeaseProviding {
            let acquired: (file: TrainingSetFile, reader: any TrainingSetReader)
            do {
                acquired = try leaseCache.acquirePublishedReader(
                    filename: filename,
                    expectedSchemaVersion: expectedSchemaVersion,
                    purpose: purpose,
                    dbFactory: dbFactory
                )
            } catch where slotCleaner.isCorruptTrainingSet(error) {
                let placeholder = placeholderTrainingSetFile(filename: filename, schemaVersion: expectedSchemaVersion)
                slotCleaner.evictCorruptFileClearingMatchingSlots(placeholder, reasonError: error)
                throw AppError.persistence(.dbCorrupted)
            } catch let error as AppError where error == .trainingSet(.fileNotFound) {
                slotCleaner.demoteMissingV3SlotIfApplicable(
                    filename: filename,
                    schemaVersion: expectedSchemaVersion,
                    expectedSha256: nil
                )
                throw error
            }
            do {
                let payload = try read(acquired.reader)
                return (acquired.reader, acquired.file, payload)
            } catch where slotCleaner.isCorruptTrainingSet(error) {
                acquired.reader.close()
                slotCleaner.evictCorruptFileClearingMatchingSlots(acquired.file, reasonError: error)
                throw AppError.persistence(.dbCorrupted)
            } catch {
                acquired.reader.close()
                throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
            }
        }
        let file = try cachedFile(filename: filename, expectedSchemaVersion: expectedSchemaVersion)
        let (reader, payload) = try openAndReadForRecord(
            file: file,
            expectedSchemaVersion: expectedSchemaVersion,
            read: read
        )
        return (reader, file, payload)
    }

    func openAndReadForRecord<T>(
        file: TrainingSetFile,
        expectedSchemaVersion: Int? = nil,
        read: (any TrainingSetReader) throws -> T
    ) throws -> (reader: any TrainingSetReader, payload: T) {
        let reader: any TrainingSetReader
        do {
            reader = try openReader(for: file, expectedSchemaVersion: expectedSchemaVersion)
        } catch where slotCleaner.isCorruptTrainingSet(error) {
            slotCleaner.evictCorruptFileClearingMatchingSlots(file, reasonError: error)
            throw AppError.persistence(.dbCorrupted)
        }
        do {
            let payload = try read(reader)
            return (reader, payload)
        } catch where slotCleaner.isCorruptTrainingSet(error) {
            reader.close()
            slotCleaner.evictCorruptFileClearingMatchingSlots(file, reasonError: error)
            throw AppError.persistence(.dbCorrupted)
        } catch {
            reader.close()
            throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error))
        }
    }

    /// 非破坏性校验待续档在指定代际上的真实可读性（K 线完整 + 原子时钟未越界），供安全退出前判定。
    func validateResumableTrainingSet(file: TrainingSetFile, pending: PendingTraining) throws {
        let reader = try openReader(for: file, expectedSchemaVersion: pending.trainingSetSchemaVersion)
        defer { reader.close() }
        let allCandles = try reader.loadAllCandles()
        let mt = try maxTick(from: allCandles)
        guard pending.globalTickIndex >= 0, pending.globalTickIndex <= mt else {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    func loadTrainingSetForResume(
        filename: String,
        expectedSchemaVersion: Int,
        purpose: CacheReadPurpose,
        errorModule: String
    ) throws -> LoadedResumeTrainingSet? {
        if let leaseCache = cache as? any CacheLeaseProviding {
            let acquired: (file: TrainingSetFile, reader: any TrainingSetReader)
            do {
                acquired = try leaseCache.acquirePublishedReader(
                    filename: filename,
                    expectedSchemaVersion: expectedSchemaVersion,
                    purpose: purpose,
                    dbFactory: dbFactory
                )
            } catch {
                let placeholder = placeholderTrainingSetFile(filename: filename, schemaVersion: expectedSchemaVersion)
                return try handleResumeLoadFailure(
                    file: placeholder,
                    expectedSchemaVersion: expectedSchemaVersion,
                    error: error,
                    errorModule: errorModule
                )
            }
            do {
                let allCandles = try acquired.reader.loadAllCandles()
                let meta = try acquired.reader.loadMeta()
                let mt = try maxTick(from: allCandles)
                return LoadedResumeTrainingSet(
                    reader: acquired.reader,
                    file: acquired.file,
                    meta: meta,
                    allCandles: allCandles,
                    maxTick: mt
                )
            } catch {
                acquired.reader.close()
                return try handleResumeLoadFailure(
                    file: acquired.file,
                    expectedSchemaVersion: expectedSchemaVersion,
                    error: error,
                    errorModule: errorModule
                )
            }
        }
        let file = try cachedFile(filename: filename, expectedSchemaVersion: expectedSchemaVersion)
        return try loadTrainingSetForResume(
            file: file,
            expectedSchemaVersion: expectedSchemaVersion,
            errorModule: errorModule
        )
    }

    func loadTrainingSetForResume(
        file: TrainingSetFile,
        expectedSchemaVersion: Int? = nil,
        errorModule: String
    ) throws -> LoadedResumeTrainingSet? {
        let reader: any TrainingSetReader
        do {
            reader = try openReader(for: file, expectedSchemaVersion: expectedSchemaVersion)
        } catch {
            return try handleResumeLoadFailure(
                file: file,
                expectedSchemaVersion: expectedSchemaVersion,
                error: error,
                errorModule: errorModule
            )
        }
        do {
            let allCandles = try reader.loadAllCandles()
            let meta = try reader.loadMeta()
            let mt = try maxTick(from: allCandles)
            return LoadedResumeTrainingSet(
                reader: reader,
                file: file,
                meta: meta,
                allCandles: allCandles,
                maxTick: mt
            )
        } catch {
            reader.close()
            return try handleResumeLoadFailure(
                file: file,
                expectedSchemaVersion: expectedSchemaVersion,
                error: error,
                errorModule: errorModule
            )
        }
    }

    private func handleResumeLoadFailure(
        file: TrainingSetFile,
        expectedSchemaVersion: Int?,
        error: Error,
        errorModule: String
    ) throws -> LoadedResumeTrainingSet? {
        let resolvedSchema = expectedSchemaVersion ?? file.schemaVersion
        if slotCleaner.isCorruptTrainingSet(error) {
            try slotCleaner.clearMatchingSlotsAndDeleteCorruptFile(file, reasonError: error)
            if resolvedSchema == 3 {
                throw (error as? AppError) ?? .persistence(.dbCorrupted)
            }
            return nil
        }
        if resolvedSchema == 3, let appErr = error as? AppError, appErr == .trainingSet(.fileNotFound) {
            slotCleaner.demoteMissingV3SlotIfApplicable(
                filename: file.filename,
                schemaVersion: 3,
                expectedSha256: file.contentSha256
            )
            throw appErr
        }
        throw (error as? AppError) ?? .internalError(module: errorModule, detail: String(describing: error))
    }

    func buildSettlementRecord(engine: TrainingEngine, file: TrainingSetFile, meta: TrainingSetMeta) -> TrainingRecord {
        let starting = engine.initialCapital
        let (year, month) = Self.startYearMonth(from: meta.startDatetime)
        let buyCount = engine.tradeOperations.filter { $0.direction == .buy }.count
        let sellCount = engine.tradeOperations.filter { $0.direction == .sell }.count
        if engine.ledgerMode == .v3Versioned {
            let closingCash = LedgerNumericBounds.normalizedZero(engine.cashBalance)
            let profit = LedgerNumericBounds.normalizedZero(closingCash - starting)
            let returnRate = starting > 0 ? LedgerNumericBounds.normalizedZero(profit / starting) : 0.0
            let maxDrawdown = LedgerNumericBounds.normalizedZero(
                Self.drawdownRatio(absolute: engine.drawdown.maxDrawdown, peak: engine.drawdown.peakCapital)
            )
            return TrainingRecord(
                id: nil,
                trainingSetFilename: file.filename,
                trainingSetSchemaVersion: file.schemaVersion,
                createdAt: now(),
                stockCode: meta.stockCode,
                stockName: meta.stockName,
                startYear: year,
                startMonth: month,
                totalCapital: starting,
                profit: profit,
                returnRate: returnRate,
                maxDrawdown: maxDrawdown,
                buyCount: buyCount,
                sellCount: sellCount,
                feeSnapshot: engine.fees,
                finalTick: engine.tick.globalTickIndex,
                closingCash: closingCash,
                writerVersion: LedgerWriterVersion.v1ExactCash
            )
        }
        return TrainingRecord(
            id: nil,
            trainingSetFilename: file.filename,
            trainingSetSchemaVersion: file.schemaVersion,
            createdAt: now(),
            stockCode: meta.stockCode,
            stockName: meta.stockName,
            startYear: year,
            startMonth: month,
            totalCapital: starting,
            profit: engine.currentTotalCapital - starting,
            returnRate: engine.returnRate,
            maxDrawdown: Self.drawdownRatio(
                absolute: engine.drawdown.maxDrawdown, peak: engine.drawdown.peakCapital
            ),
            buyCount: buyCount,
            sellCount: sellCount,
            feeSnapshot: engine.fees,
            finalTick: engine.tick.globalTickIndex
        )
    }

    func maxTick(from allCandles: [Period: [KLineCandle]]) throws -> Int {
        guard let (_, atomic) = TrainingSetPeriodSemantics.resolveAtomicCandles(in: allCandles),
              let last = atomic.last else {
            throw AppError.trainingSet(.emptyData)
        }
        return last.endGlobalIndex
    }

    func cachedFile(filename: String, expectedSchemaVersion: Int) throws -> TrainingSetFile {
        guard let file = cache.listAvailable().first(where: {
            $0.filename == filename && $0.schemaVersion == expectedSchemaVersion
        }) else {
            throw AppError.trainingSet(.fileNotFound)
        }
        return file
    }

    func decodePosition(_ data: Data) throws -> PositionManager {
        do { return try JSONDecoder().decode(PositionManager.self, from: data) } catch {
            throw AppError.persistence(.dbCorrupted)
        }
    }

    func encodePosition(_ position: PositionManager) throws -> Data {
        do { return try JSONEncoder().encode(position) } catch {
            throw AppError.internalError(module: "E6b", detail: "position encode failed: \(error)")
        }
    }

    static func drawdownRatio(absolute: Double, peak: Double) -> Double {
        guard peak > 0 else { return 0 }
        return -(absolute / peak)
    }

    static func startYearMonth(from startDatetime: Int64) -> (year: Int, month: Int) {
        TrainingSetPeriodSemantics.startYearMonth(from: startDatetime)
    }

    func markers(from ops: [TradeOperation]) -> [TradeMarker] {
        ops.map { TradeMarker(globalTick: $0.globalTick, price: $0.price, direction: $0.direction) }
    }
}
