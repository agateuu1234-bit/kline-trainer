import Foundation
import Testing
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("ClockRollbackLedgerOrderTests (GRDB + InMemory Parity)")
struct ClockRollbackLedgerOrderTests {

    private static let zeroFees = FeeSnapshot(commissionRate: 0.0, minCommissionEnabled: false)

    @Test("时钟倒拨混合记录：id=1(createdAt=2000,1e20) -> id=2(createdAt=1000,99.95)：statistics/activeBalance 按提交序 id 折叠 99.95，listRecords 保持 createdAt DESC")
    func clockRollback_causalIdOrderVsDisplayTimestampOrder() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClockRollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        try db.resetAllTrainingProgress(toCapital: 100_000)
        let ep1 = try db.activeEpoch()

        // 1) id=1: legacy v2 createdAt=2000 结余 1e20
        let r1 = TrainingRecord(
            id: nil, trainingSetFilename: "legacy_v2.sqlite", trainingSetSchemaVersion: 2,
            createdAt: 2_000, stockCode: "600001", stockName: "先提交高时间戳",
            startYear: 2024, startMonth: 1,
            totalCapital: 100_000, profit: 1e20 - 100_000, returnRate: (1e20 - 100_000) / 100_000,
            maxDrawdown: 0.0, buyCount: 0, sellCount: 0,
            feeSnapshot: Self.zeroFees, finalTick: 5
        ).withEpoch(id: ep1.id, revision: ep1.revision)
        let res1 = try db.finalizeSession(record: r1, ops: [], drawings: [], sessionKey: "sk-clock-1")
        #expect(res1.totalCapital == 1e20)

        // 2) id=2: 时钟倒拨 createdAt=1000，v1 1e20 -> 99.95
        let buy = TradeOperation(
            globalTick: 1, period: .m1, direction: .buy, price: 1e14, shares: 1_000_000,
            positionTier: .tier5, commission: 0, stampDuty: 0, totalCost: 1e20, createdAt: 1_000
        )
        let sell = TradeOperation(
            globalTick: 2, period: .m1, direction: .sell, price: 0.0001, shares: 1_000_000,
            positionTier: .tier5, commission: 0, stampDuty: 0.05, totalCost: 99.95, createdAt: 1_000
        )
        let profit2 = LedgerNumericBounds.normalizedZero(99.95 - 1e20)
        let r2 = TrainingRecord(
            id: nil, trainingSetFilename: "v3_m1.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 1_000, stockCode: "999003", stockName: "后提交低时间戳",
            startYear: 2026, startMonth: 1,
            totalCapital: 1e20, profit: profit2,
            returnRate: LedgerNumericBounds.normalizedZero(profit2 / 1e20),
            maxDrawdown: -0.99, buyCount: 1, sellCount: 1,
            feeSnapshot: Self.zeroFees, finalTick: 5,
            closingCash: 99.95, writerVersion: LedgerWriterVersion.v1ExactCash
        ).withEpoch(id: ep1.id, revision: ep1.revision)
        let res2 = try db.finalizeSession(record: r2, ops: [buy, sell], drawings: [], sessionKey: "sk-clock-2")
        #expect(res2.totalCapital == 99.95)
        #expect(try db.activeBalance() == 99.95)

        // RecordRepository.statistics 按提交序 id DESC 取 id=2 的 resolvedClosingCash == 99.95
        let stats = try db.statistics()
        #expect(stats.totalCount == 2)
        #expect(stats.currentCapital == 99.95)

        // UI 展示序 listRecords 维持 createdAt DESC (id=1 createdAt=2000 在前, id=2 createdAt=1000 在后)
        let listedAll = try db.listRecords(limit: nil)
        #expect(listedAll.map(\.id) == [res1.id, res2.id])
        #expect(try db.listRecords(epochId: ep1.id, limit: nil).map(\.id) == [res1.id, res2.id])

        // 归档 ep1 后 EpochRepository.statistics(epochId:) 也按提交序 id DESC 读取 99.95
        try db.resetAllTrainingProgress(toCapital: 50_000)
        let archivedStats = try db.statistics(epochId: ep1.id)
        #expect(archivedStats.totalCount == 2)
        #expect(archivedStats.currentCapital == 99.95)

        // InMemory parity
        let ledger = InMemoryAppLedger(initialCapital: 100_000)
        let memRecs = InMemoryRecordRepository(ledger: ledger)
        let memPending = InMemoryPendingTrainingRepository()
        let memPort = InMemorySessionFinalizationPort(ledger: ledger, records: memRecs, pending: memPending)
        let memEp1 = ledger.activeEpoch()

        let memRes1 = try memPort.finalizeSession(
            record: r1.withEpoch(id: memEp1.id, revision: memEp1.revision), ops: [], drawings: [], sessionKey: "sk-clock-1"
        )
        let memRes2 = try memPort.finalizeSession(
            record: r2.withEpoch(id: memEp1.id, revision: memEp1.revision), ops: [buy, sell], drawings: [], sessionKey: "sk-clock-2"
        )
        #expect(try memRecs.statistics().currentCapital == 99.95)
        #expect(try ledger.activeBalance() == 99.95)
        #expect(try memRecs.listRecords(limit: nil).map(\.id) == [memRes1.id, memRes2.id])

        try ledger.resetProgress(toCapital: 50_000, updateInitialCapital: false)
        #expect(try memRecs.statistics(epochId: memEp1.id).currentCapital == 99.95)
    }
}
