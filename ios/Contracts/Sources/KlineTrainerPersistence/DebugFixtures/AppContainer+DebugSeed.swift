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
    /// 理由（codex-13b-R1）：iOS 可单独清 Caches 目录但保留 app.sqlite，故「cache 空」≠ fresh install；
    /// 全空 guard 防 seed 覆盖/混入开发者真实 settings/history/pending。
    /// partial-failure（codex-13b-R2 缓解）：db 写在前、cache 最后——db 写失败 → cache 仍空 → 下次全空 guard
    /// 重 seed；极端 partial（db 写到一半）→ 删 app 重置（DEBUG-only，记 residual 13b-R1）。
    static func seedDebugFixtures(db: any AppDB, cache: any CacheManager) throws {
        // 全空 guard：cache + history + pending + **settings 全为初始默认（commissionRate=0 / totalCapital=defaultTotalCapital / minCommissionEnabled=false / displayMode=.system）**（= 未被用户自定义）才 seed。
        // codex-13b-R2-F2：settings 单独被自定义（fees/capital/显示模式）而其余空 → 不可视为 pristine，否则覆盖。
        let s = try db.loadSettings()
        // #6 修：totalCapital 缺键默认现为 defaultTotalCapital（非 0），pristine 判据相应更新。
        let pristineSettings = AppSettings(
            commissionRate: 0,
            minCommissionEnabled: false,
            totalCapital: AppSettings.defaultTotalCapital,
            displayMode: .system,
            initialCapital: AppSettings.defaultTotalCapital)
        let settingsPristine = (s == pristineSettings)
        guard cache.listAvailable().isEmpty,
              try db.statistics().totalCount == 0,
              try db.loadPending() == nil,
              settingsPristine
        else { return }

        let seed = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count,
                                         beforeM3Count: DebugFixtureData.fullLoadBeforeM3Count)

        // db 写在前（settings → records → pending）
        try db.saveSettings(seed.settings)
        // review-redesign Task 6：records 须配 seed.recordOps（同下标）而非空 ops——review() 新增的入口
        // 终局等式校验会拒绝 profit/returnRate 与实际交易流水不符的记录。
        for (rec, ops) in zip(seed.records, seed.recordOps) {
            _ = try db.insertRecord(rec, ops: ops, drawings: [])
        }
        if let pending = seed.pending {
            try db.savePending(pending)
        }

        // cache 最后（partial 缓解：db 写若失败则 cache 仍空 → 下次全空 guard 可重 seed）
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DebugSeed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let sqliteURL = tmpDir.appendingPathComponent(seed.trainingSetFilename)
        try DebugTrainingSetWriter.write(seed: seed, to: sqliteURL)
        let meta = TrainingSetMetaItem(
            id: 1, stockCode: seed.meta.stockCode, stockName: seed.meta.stockName,
            filename: seed.trainingSetFilename, schemaVersion: TRAINING_SET_SCHEMA_VERSION,
            contentHash: "00000000")
        _ = try cache.store(downloadedZip: sqliteURL, meta: meta)
    }
}
#endif
