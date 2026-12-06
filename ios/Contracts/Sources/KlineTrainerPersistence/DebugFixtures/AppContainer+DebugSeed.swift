// ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/AppContainer+DebugSeed.swift
// Kline Trainer — debug-only 全 app fixture provisioning（Wave 3 PR 13b §C）
//
// #if DEBUG only：经组合根的真 db/cache 落库一份确定性 fixture（缓存训练组 + 历史 + pending + 设置），
// 使运行时矩阵可在真 app 跑。由 AppContainer.init（debugSeedFixtures:true）在 SettingsStore 构造前调，
// 故 SettingsStore eager-load 到 seeded settings（codex-13b-R3 stale 修）。Release 二进制零本代码。

#if DEBUG
import Foundation
import KlineTrainerContracts

extension AppContainer {

    /// 全 app fixture provisioning（static：在 init 中、self 构造完成前、SettingsStore 构造前调用）。
    /// **安全 + 幂等**：仅当 cache + history + pending **全空**（= 全新安装）才 seed。
    static func seedDebugFixtures(
        db: any AppDB & EpochRepository & TrainingResetPort,
        cache: any CacheManager
    ) throws {
        let s = try db.loadSettings()
        let pristineSettings = AppSettings(
            commissionRate: 0,
            minCommissionEnabled: false,
            totalCapital: AppSettings.defaultTotalCapital,
            displayMode: .system,
            initialCapital: AppSettings.defaultTotalCapital
        )
        let settingsPristine = (s == pristineSettings)
        guard cache.listAvailable().isEmpty,
              try db.statistics().totalCount == 0,
              try db.loadPending() == nil,
              settingsPristine
        else { return }

        let seed = DebugFixtureData.make(
            m3Count: DebugFixtureData.fullLoadM3Count,
            beforeM3Count: DebugFixtureData.fullLoadBeforeM3Count
        )

        // db 写在前（settings -> reset 至 100k -> settle records -> pending）
        try db.saveSettings(seed.settings)
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let active = try db.activeEpoch()

        let finalSeededCapital = try settleSeededRecords(db: db, seed: seed, active: active)
        if let pending = seed.pending {
            let alignedPending = makeAlignedSeedPending(
                pending: pending,
                active: active,
                finalSeededCapital: finalSeededCapital,
                offsetSeconds: Int64(seed.records.count)
            )
            try db.savePending(alignedPending)
        }

        // cache 最后（partial 缓解：db 写若失败则 cache 仍空 → 下次全空 guard 可重 seed）
        try writeAndStoreSeedCache(seed: seed, cache: cache)
    }

    private static func settleSeededRecords(
        db: any AppDB,
        seed: DebugFixtureData.Seed,
        active: TrainingEpoch
    ) throws -> Double {
        var finalSeededCapital = active.initialCapital
        for (idx, pair) in zip(seed.records, seed.recordOps).enumerated() {
            let rec = pair.0
            let anchoredCreatedAt = max(rec.createdAt, active.startedAt + Int64(idx))
            let anchoredOps = pair.1.map { op in
                TradeOperation(
                    globalTick: op.globalTick, period: op.period, direction: op.direction,
                    price: op.price, shares: op.shares, positionTier: op.positionTier,
                    commission: op.commission, stampDuty: op.stampDuty,
                    totalCost: op.totalCost, createdAt: max(op.createdAt, anchoredCreatedAt)
                )
            }
            let settled = TrainingRecord(
                id: nil, trainingSetFilename: rec.trainingSetFilename,
                trainingSetSchemaVersion: rec.trainingSetSchemaVersion, createdAt: anchoredCreatedAt,
                stockCode: rec.stockCode, stockName: rec.stockName,
                startYear: rec.startYear, startMonth: rec.startMonth,
                totalCapital: rec.totalCapital, profit: rec.profit, returnRate: rec.returnRate,
                maxDrawdown: rec.maxDrawdown, buyCount: rec.buyCount, sellCount: rec.sellCount,
                feeSnapshot: rec.feeSnapshot, finalTick: rec.finalTick
            ).withEpoch(id: active.id, revision: active.revision)
            let res = try db.finalizeSession(
                record: settled, ops: anchoredOps, drawings: [], sessionKey: "debug-seed-\(idx + 1)"
            )
            finalSeededCapital = res.totalCapital
        }
        return finalSeededCapital
    }

    private static func makeAlignedSeedPending(
        pending: PendingTraining,
        active: TrainingEpoch,
        finalSeededCapital: Double,
        offsetSeconds: Int64
    ) -> PendingTraining {
        let anchoredStartedAt = max(pending.startedAt, active.startedAt + offsetSeconds)
        return PendingTraining(
            trainingSetFilename: pending.trainingSetFilename,
            globalTickIndex: pending.globalTickIndex,
            upperPeriod: pending.upperPeriod,
            lowerPeriod: pending.lowerPeriod,
            positionData: pending.positionData,
            cashBalance: finalSeededCapital,
            feeSnapshot: pending.feeSnapshot,
            tradeOperations: pending.tradeOperations,
            lossy: pending.lossy,
            startedAt: anchoredStartedAt,
            accumulatedCapital: finalSeededCapital,
            drawdown: DrawdownAccumulator(
                peakCapital: finalSeededCapital,
                maxDrawdown: pending.drawdown.maxDrawdown
            ),
            sessionKey: pending.sessionKey,
            drawingDefaultStyle: pending.drawingDefaultStyle
        ).withEpoch(id: active.id, revision: active.revision)
    }

    private static func writeAndStoreSeedCache(seed: DebugFixtureData.Seed, cache: any CacheManager) throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DebugSeed-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        } catch {
            throw (error as? AppError) ?? PersistenceErrorMapping.translate(error)
        }
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let sqliteURL = tmpDir.appendingPathComponent(seed.trainingSetFilename)
        do {
            try DebugTrainingSetWriter.write(seed: seed, to: sqliteURL)
        } catch {
            throw (error as? AppError) ?? PersistenceErrorMapping.translate(error)
        }
        let meta = TrainingSetMetaItem(
            id: 1, stockCode: seed.meta.stockCode, stockName: seed.meta.stockName,
            filename: seed.trainingSetFilename, schemaVersion: seed.schemaVersion,
            contentHash: "00000000"
        )
        _ = try cache.store(downloadedZip: sqliteURL, meta: meta)
    }
}
#endif
