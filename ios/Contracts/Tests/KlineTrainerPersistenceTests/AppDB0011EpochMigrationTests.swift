import Testing
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerContracts
@testable import KlineTrainerPersistence

@Suite("migration 0011：training_epochs 建表、平滑升级回填与触发器守卫")
struct AppDB0011EpochMigrationTests {

    private func insertLegacyRecord(
        _ db: Database,
        createdAt: Int64,
        totalCapital: Double,
        profit: Double,
        sessionKey: String? = nil
    ) throws {
        try db.execute(sql: """
            INSERT INTO training_records
              (training_set_filename, created_at, stock_code, stock_name,
               start_year, start_month, total_capital, profit, return_rate,
               max_drawdown, buy_count, sell_count, fee_snapshot, final_tick, session_key)
            VALUES ('legacy.sqlite', ?, '600519', '贵州茅台', 2020, 1, ?, ?, 0.0, 0.0,
                    1, 1, '{"commissionRate":0.0001,"minCommissionEnabled":false}', 10, ?)
            """, arguments: [createdAt, totalCapital, profit, sessionKey])
    }

    private func insertLegacyPending(
        _ db: Database,
        accumulatedCapital: Double,
        sessionKey: String = "pending-legacy-key"
    ) throws {
        try db.execute(sql: """
            INSERT INTO pending_training
              (id, training_set_filename, global_tick_index, upper_period, lower_period,
               position_data, fee_snapshot, trade_operations, drawings,
               started_at, accumulated_capital, cash_balance, drawdown, session_key)
            VALUES (1, 'legacy.sqlite', 5, '60m', '3m', 'AA==',
                    '{"commissionRate":0.0001,"minCommissionEnabled":false}', '[]', '[]',
                    1000, ?, ?, '{"peakCapital":100000,"maxDrawdown":0}', ?)
            """, arguments: [accumulatedCapital, accumulatedCapital, sessionKey])
    }

    @Test("1. Pristine 全新安装：保持 settings 为空且 allows_missing_total_capital = 1")
    func test_pristineFreshInstall_leavesSettingsEmptyAndAllowsMissingTotalCapital() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue)

        try queue.read { db in
            #expect((try Int.fetchOne(db, sql: "PRAGMA user_version")) == 10)
            #expect((try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings")) == 0)

            let epoch = try #require(try Row.fetchOne(db, sql: "SELECT * FROM training_epochs"))
            #expect((epoch["epoch_number"] as Int) == 1)
            #expect((epoch["initial_capital"] as Double) == AppSettings.defaultTotalCapital)
            #expect((epoch["status"] as String) == "active")
            #expect((epoch["ended_at"] as Int64?) == nil)
            #expect((epoch["revision"] as Int64) == 1)

            let seq = try #require(try Row.fetchOne(db, sql: "SELECT * FROM training_epoch_sequence WHERE id = 1"))
            #expect((seq["next_number"] as Int) == 2)
            #expect((seq["allows_missing_total_capital"] as Int) == 1)
        }
    }

    @Test("2. 未改动 v8 空库升级：allows_missing_total_capital = 0 且落盘 total_capital = 1_000_000")
    func test_untouchedV8EmptyUpgrade_disallowsMissingTotalCapitalAndPersistsCapital() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue, upTo: "0010_v1.13_drawing_default_style")
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 8)
        #expect(try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM settings") } == 0)

        try AppDBMigrations.migrate(queue)

        try queue.read { db in
            #expect((try Int.fetchOne(db, sql: "PRAGMA user_version")) == 10)
            let seq = try #require(try Row.fetchOne(db, sql: "SELECT * FROM training_epoch_sequence WHERE id = 1"))
            #expect((seq["next_number"] as Int) == 2)
            #expect((seq["allows_missing_total_capital"] as Int) == 0)

            let rawTotal = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'total_capital'")
            let rawText = try #require(rawTotal, "v8 升级空库必须持久化写入 total_capital 行")
            #expect(Double(rawText) == AppSettings.defaultTotalCapital)
            #expect(try SettingsDAOImpl.loadSettings(db).totalCapital == AppSettings.defaultTotalCapital)
        }
    }

    @Test("3a. 升级空库仅配置 initial_capital=500k：补写 persisted total_capital=500k")
    func test_emptyUpgradeWithCustomInitialCapital500kOnly_persistsTotalCapital500k() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue, upTo: "0010_v1.13_drawing_default_style")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO settings(key, value) VALUES ('initial_capital', '500000')")
        }

        try AppDBMigrations.migrate(queue)

        try queue.read { db in
            let rawTotal = try #require(
                try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'total_capital'")
            )
            #expect(Double(rawTotal) == 500_000)
            let epoch = try #require(try Row.fetchOne(db, sql: "SELECT * FROM training_epochs WHERE status = 'active'"))
            #expect((epoch["initial_capital"] as Double) == 500_000)
            #expect((epoch["epoch_number"] as Int) == 1)
        }
    }

    @Test("3b. 连续旧账且缺失 total_capital：回填权威结余并保持第 1 期活跃")
    func test_legacyIntactChainMissingTotalCapital_backfillsCanonicalBalanceAndKeepsEpoch1Active() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue, upTo: "0010_v1.13_drawing_default_style")
        try queue.write { db in
            try insertLegacyRecord(db, createdAt: 100, totalCapital: 100_000, profit: 10_000, sessionKey: "s1")
            try insertLegacyRecord(db, createdAt: 200, totalCapital: 110_000, profit: -5_000, sessionKey: "s2")
            try db.execute(sql: "DELETE FROM settings WHERE key = 'total_capital'")
        }

        try AppDBMigrations.migrate(queue)

        try queue.read { db in
            let rawTotal = try #require(
                try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'total_capital'")
            )
            #expect(Double(rawTotal) == 105_000)
            let epochs = try Row.fetchAll(db, sql: "SELECT * FROM training_epochs ORDER BY epoch_number ASC")
            #expect(epochs.count == 1)
            #expect((epochs[0]["status"] as String) == "active")
            #expect((epochs[0]["initial_capital"] as Double) == 100_000)

            let nullCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM training_records WHERE epoch_id IS NULL")
            #expect(nullCount == 0)
        }
    }

    @Test("3c. 合法破产零余额连续旧账：保留 total_capital=0 且第 1 期保持活跃")
    func test_legacyBankruptZeroBalanceChain_preservesZeroBalance() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue, upTo: "0010_v1.13_drawing_default_style")
        try queue.write { db in
            try insertLegacyRecord(db, createdAt: 100, totalCapital: 100_000, profit: -100_000, sessionKey: "s-zero")
            try db.execute(sql: "INSERT OR REPLACE INTO settings(key, value) VALUES ('total_capital', '0')")
        }

        try AppDBMigrations.migrate(queue)

        try queue.read { db in
            let rawTotal = try #require(
                try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'total_capital'")
            )
            #expect(Double(rawTotal) == 0)
            let epoch = try #require(try Row.fetchOne(db, sql: "SELECT * FROM training_epochs"))
            #expect((epoch["status"] as String) == "active")
            #expect((epoch["initial_capital"] as Double) == 100_000)
        }
    }

    @Test("4. 亚分漂移 (0.009) 与账链断层：第 1 期封存、第 2 期活跃，缺 total_capital 取末条真实结余")
    func test_legacyRecordsWithSubcentDriftOrGap_archivesEpoch1AndOpensEpoch2Active() throws {
        // 情况 A: 0.009 亚分漂移（超出 1e-6 阈值）
        let qDrift = try DatabaseQueue()
        try AppDBMigrations.migrate(qDrift, upTo: "0010_v1.13_drawing_default_style")
        try qDrift.write { db in
            try insertLegacyRecord(db, createdAt: 100, totalCapital: 100_000, profit: 1_000, sessionKey: "d1")
            try insertLegacyRecord(db, createdAt: 200, totalCapital: 101_000.009, profit: 500, sessionKey: "d2")
            try db.execute(sql: "INSERT OR REPLACE INTO settings(key, value) VALUES ('total_capital', '101500.009')")
        }
        try AppDBMigrations.migrate(qDrift)
        try qDrift.read { db in
            let epochs = try Row.fetchAll(db, sql: "SELECT * FROM training_epochs ORDER BY epoch_number ASC")
            #expect(epochs.count == 2)
            #expect((epochs[0]["status"] as String) == "archived")
            #expect((epochs[0]["ended_at"] as Int64?) == 200)
            #expect((epochs[1]["status"] as String) == "active")
            #expect((epochs[1]["epoch_number"] as Int) == 2)
            #expect((epochs[1]["initial_capital"] as Double) == 101_500.009)
            let recEpochs = try Int64.fetchAll(db, sql: "SELECT DISTINCT epoch_id FROM training_records")
            #expect(recEpochs == [epochs[0]["id"] as Int64])
        }

        // 情况 B: 断链后停加 canonical（break），且 settings.total_capital 缺失时取末条真实结余
        let qGap = try DatabaseQueue()
        try AppDBMigrations.migrate(qGap, upTo: "0010_v1.13_drawing_default_style")
        try qGap.write { db in
            try insertLegacyRecord(db, createdAt: 100, totalCapital: 100_000, profit: 20_000, sessionKey: "g1")
            // 断层：用户之前旧版重置过，第二笔从 50_000 起并赚 10_000 -> lastRecordEnding = 60_000
            try insertLegacyRecord(db, createdAt: 300, totalCapital: 50_000, profit: 10_000, sessionKey: "g2")
            try db.execute(sql: "DELETE FROM settings WHERE key = 'total_capital'")
        }
        try AppDBMigrations.migrate(qGap)
        try qGap.read { db in
            let rawTotal = try #require(
                try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = 'total_capital'")
            )
            #expect(Double(rawTotal) == 60_000)
            let epochs = try Row.fetchAll(db, sql: "SELECT * FROM training_epochs ORDER BY epoch_number ASC")
            #expect(epochs.count == 2)
            #expect((epochs[0]["status"] as String) == "archived")
            #expect((epochs[1]["status"] as String) == "active")
            #expect((epochs[1]["initial_capital"] as Double) == 60_000)
        }
    }

    @Test("5. pending_training 迁移校验：匹配 100k 保槽，错配 100_000.009 或 默认 1M 清槽")
    func test_pendingTrainingMigration_keepsMatching100kAndClearsMismatched100k009Or1M() throws {
        // 匹配 100_000 -> 保留并回填 epoch_id + epoch_revision
        let qMatch = try DatabaseQueue()
        try AppDBMigrations.migrate(qMatch, upTo: "0010_v1.13_drawing_default_style")
        try qMatch.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO settings(key, value) VALUES ('total_capital', '100000')")
            try insertLegacyPending(db, accumulatedCapital: 100_000)
        }
        try AppDBMigrations.migrate(qMatch)
        try qMatch.read { db in
            let row = try #require(try Row.fetchOne(db, sql: "SELECT epoch_id, epoch_revision FROM pending_training WHERE id = 1"))
            let activeId = try Int64.fetchOne(db, sql: "SELECT id FROM training_epochs WHERE status = 'active'")
            #expect((row["epoch_id"] as Int64?) == activeId)
            #expect((row["epoch_revision"] as Int64?) == 1)
        }

        // 亚分错配 100_000.009 vs 100_000 -> 清除
        let qDrift = try DatabaseQueue()
        try AppDBMigrations.migrate(qDrift, upTo: "0010_v1.13_drawing_default_style")
        try qDrift.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO settings(key, value) VALUES ('total_capital', '100000')")
            try insertLegacyPending(db, accumulatedCapital: 100_000.009)
        }
        try AppDBMigrations.migrate(qDrift)
        #expect(try qDrift.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM pending_training") } == 0)

        // 100_000 pending vs 默认 1_000_000 -> 清除
        let qDefault = try DatabaseQueue()
        try AppDBMigrations.migrate(qDefault, upTo: "0010_v1.13_drawing_default_style")
        try qDefault.write { db in
            try insertLegacyPending(db, accumulatedCapital: 100_000)
        }
        try AppDBMigrations.migrate(qDefault)
        #expect(try qDefault.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM pending_training") } == 0)
    }

    @Test("6. 触发器拒绝空 epoch_id、部分唯一索引拒绝双活跃期、迁移可幂等重跑")
    func test_triggersRejectNullEpochIdOnInsertAndUpdate() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue)
        // Idempotent repeated migrate
        try AppDBMigrations.migrate(queue)

        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO training_records
                      (training_set_filename, created_at, stock_code, stock_name,
                       start_year, start_month, total_capital, profit, return_rate,
                       max_drawdown, buy_count, sell_count, fee_snapshot, final_tick, epoch_id)
                    VALUES ('x.sqlite', 1, '000001', '平安', 2020, 1, 100, 0, 0, 0, 0, 0, '{}', 1, NULL)
                    """)
            }
        }

        try queue.write { db in
            let activeId = try Int64.fetchOne(db, sql: "SELECT id FROM training_epochs WHERE status = 'active'")!
            try db.execute(sql: """
                INSERT INTO training_records
                  (training_set_filename, created_at, stock_code, stock_name,
                   start_year, start_month, total_capital, profit, return_rate,
                   max_drawdown, buy_count, sell_count, fee_snapshot, final_tick, epoch_id)
                VALUES ('x.sqlite', 1, '000001', '平安', 2020, 1, 100, 0, 0, 0, 0, 0, '{}', 1, ?)
                """, arguments: [activeId])
        }

        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: "UPDATE training_records SET epoch_id = NULL")
            }
        }
    }

    @Test("6b. 唯一索引拒绝插入第二个 active 期")
    func test_singleActiveUniqueIndex_rejectsSecondActiveEpochInsert() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue)

        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO training_epochs
                      (epoch_number, initial_capital, started_at, status, revision)
                    VALUES (2, 100000, 2000, 'active', 1)
                    """)
            }
        }
    }
}
