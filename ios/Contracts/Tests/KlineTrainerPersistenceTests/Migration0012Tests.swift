import Testing
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@MainActor
@Suite("migration 0012：训练集代际溯源列 + DAO v3 往返 + 清槽代际隔离")
struct Migration0012Tests {

    @Test("upgrade paths from v9 adds training_set_schema_version=2 preserving existing rows and reaches user_version=10")
    func upgradeFromV9_addsColumnAndPreservesRows() throws {
        let queue = try DatabaseQueue()
        let migrator = AppDBMigrations.makeMigrator()
        try migrator.migrate(queue, upTo: "0011_v1.18_training_epochs")
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 9)

        for t in ["training_records", "pending_training", "pending_replay"] {
            let cols = try queue.read { db in
                try Row.fetchAll(db, sql: "PRAGMA table_info(\(t))").map { $0["name"] as String }
            }
            #expect(!cols.contains("training_set_schema_version"), "\(t) 在 0011 阶段不应有新列")
        }

        try queue.write { db in
            let epochId = try Int64.fetchOne(db, sql: "SELECT id FROM training_epochs WHERE status = 'active' LIMIT 1") ?? 1
            try db.execute(sql: """
                INSERT INTO training_records
                  (training_set_filename, created_at, stock_code, stock_name,
                   start_year, start_month, total_capital, profit, return_rate,
                   max_drawdown, buy_count, sell_count, fee_snapshot, final_tick,
                   session_key, epoch_id)
                VALUES ('legacy_v2.sqlite', 1000, '600519', '贵州茅台',
                        2023, 5, 100000.0, 1200.0, 0.012,
                        -0.02, 1, 1, '{"commissionRate":0.0001,"minCommissionEnabled":true}', 40,
                        'sk-legacy-rec', ?)
                """, arguments: [epochId])
            let recId = db.lastInsertedRowID
            try db.execute(sql: """
                INSERT INTO pending_training
                  (id, training_set_filename, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings,
                   started_at, accumulated_capital, cash_balance, drawdown, session_key,
                   epoch_id, epoch_revision)
                VALUES (1, 'legacy_pending.sqlite', 12, '60m', 'daily', 'BwA=',
                        '{"commissionRate":0.0001,"minCommissionEnabled":true}', '[]', '[]',
                        123, 100000.0, 95000.0, '{"peakCapital":100000,"maxDrawdown":0}', 'sk-legacy-p',
                        ?, 1)
                """, arguments: [epochId])
            try db.execute(sql: """
                INSERT INTO pending_replay
                  (id, record_id, training_set_filename, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings,
                   started_at, accumulated_capital, cash_balance, drawdown)
                VALUES (1, ?, 'legacy_v2.sqlite', 8, '60m', 'daily', 'BwA=',
                        '{"commissionRate":0.0001,"minCommissionEnabled":true}', '[]', '[]',
                        456, 100000.0, 96000.0, '{"peakCapital":100000,"maxDrawdown":0}')
                """, arguments: [recId])
        }

        try migrator.migrate(queue, upTo: "0012_v1.19_trainingset_clock")
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 10)

        for t in ["training_records", "pending_training", "pending_replay"] {
            let cols = try queue.read { db in
                try Row.fetchAll(db, sql: "PRAGMA table_info(\(t))").map { $0["name"] as String }
            }
            #expect(cols.contains("training_set_schema_version"), "\(t) 升级 0012 后缺新列")
        }

        let rec = try #require(try queue.read { try RecordRepositoryImpl.listRecords($0, limit: nil).first })
        #expect(rec.trainingSetSchemaVersion == 2)
        let pending = try #require(try queue.read { try PendingTrainingRepositoryImpl.loadPending($0) })
        #expect(pending.trainingSetSchemaVersion == 2)
        let replay = try #require(try queue.read { try PendingReplayRepositoryImpl.loadReplay($0) })
        #expect(replay.trainingSetSchemaVersion == 2)
        let slotInfo = try #require(try queue.read { try PendingReplayRepositoryImpl.loadReplaySlotInfo($0) })
        #expect(slotInfo.trainingSetSchemaVersion == 2)
    }

    @Test("fresh install reaches user_version=10 and all 3 tables contain training_set_schema_version")
    func freshInstall_reachesV10_withColumn() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue)
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 10)
        for t in ["training_records", "pending_training", "pending_replay"] {
            let cols = try queue.read { db in
                try Row.fetchAll(db, sql: "PRAGMA table_info(\(t))").map { $0["name"] as String }
            }
            #expect(cols.contains("training_set_schema_version"), "\(t)")
        }
    }

    @Test("DAO v3 roundtrips and generation-scoped clearPendingSlots isolation")
    func daoV3Roundtrips_andGenerationScopedClearPendingSlots() throws {
        let dbURL = try AppDBFixture.makeFreshDB()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let db = try DefaultAppDB(dbPath: dbURL)

        let recordV3 = TrainingRecord(
            id: nil, trainingSetFilename: "same.sqlite", trainingSetSchemaVersion: 3,
            createdAt: 2000, stockCode: "999003", stockName: "测试V3",
            startYear: 2026, startMonth: 1, totalCapital: AppSettings.defaultTotalCapital,
            profit: 500, returnRate: 0.005, maxDrawdown: -0.01,
            buyCount: 1, sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            finalTick: 240
        )
        let recId = try db.insertRecord(recordV3, ops: [], drawings: [])
        let bundle = try db.loadRecordBundle(id: recId)
        #expect(bundle.0.trainingSetSchemaVersion == 3)
        #expect(try db.listRecords(limit: nil).first?.trainingSetSchemaVersion == 3)

        let pendingV3 = try PendingTraining(
            trainingSetFilename: "same.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 10, upperPeriod: .m60, lowerPeriod: .daily,
            positionData: Data([0x07]), cashBalance: 90_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [], drawings: [], startedAt: 100,
            accumulatedCapital: AppSettings.defaultTotalCapital,
            drawdown: DrawdownAccumulator(peakCapital: AppSettings.defaultTotalCapital, maxDrawdown: 0),
            sessionKey: "sk-v3"
        )
        try db.savePending(pendingV3)
        #expect(try db.loadPending()?.trainingSetSchemaVersion == 3)

        let replayV3 = try PendingReplay(
            recordId: recId, trainingSetFilename: "same.sqlite", trainingSetSchemaVersion: 3,
            globalTickIndex: 20, upperPeriod: .m60, lowerPeriod: .daily,
            positionData: Data([0x07]), cashBalance: 95_000,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            tradeOperations: [], drawings: [], startedAt: 200,
            accumulatedCapital: AppSettings.defaultTotalCapital,
            drawdown: DrawdownAccumulator(peakCapital: AppSettings.defaultTotalCapital, maxDrawdown: 0)
        )
        try db.saveReplay(replayV3)
        #expect(try db.loadReplay()?.trainingSetSchemaVersion == 3)
        #expect(try db.loadReplaySlotInfo()?.trainingSetSchemaVersion == 3)

        // Clearing matching filename at schemaVersion=2 must leave schemaVersion=3 slots untouched
        try db.clearPendingSlots(matchingFilename: "same.sqlite", schemaVersion: 2)
        #expect(try db.loadPending()?.trainingSetSchemaVersion == 3)
        #expect(try db.loadReplay()?.trainingSetSchemaVersion == 3)

        // Clearing matching filename at schemaVersion=3 clears both slots atomically
        try db.clearPendingSlots(matchingFilename: "same.sqlite", schemaVersion: 3)
        #expect(try db.loadPending() == nil)
        #expect(try db.loadReplay() == nil)
    }
}
