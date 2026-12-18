import Testing
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@MainActor
@Suite("migration 0013：immutable cache manifest 建表、回填、约束与无 512 上限")
struct Migration0013Tests {

    @Test("0013 升级路径：保留历史 records/pending/replay/journal，建 cache_objects & cache_bindings 并按 legacy_unbound 回填且 user_version == 11")
    func upgradeFromV10_createsManifestTablesBackfillsLegacyUnboundAndPreservesJournal() throws {
        let queue = try DatabaseQueue()
        let migrator = AppDBMigrations.makeMigrator()
        try migrator.migrate(queue, upTo: "0012_v1.19_trainingset_clock")
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 10)

        let preTables = try queue.read { db in
            try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table' AND name IN ('cache_objects', 'cache_bindings')
                """)
        }
        #expect(preTables.isEmpty)

        try queue.write { db in
            let epochId = try Int64.fetchOne(db, sql: "SELECT id FROM training_epochs WHERE status = 'active' LIMIT 1") ?? 1
            for (idx, fname) in ["same_v2.sqlite", "same_v2.sqlite", ""].enumerated() {
                try db.execute(sql: """
                    INSERT INTO training_records
                      (training_set_filename, training_set_schema_version, created_at, stock_code, stock_name,
                       start_year, start_month, total_capital, profit, return_rate,
                       max_drawdown, buy_count, sell_count, fee_snapshot, final_tick,
                       session_key, epoch_id)
                    VALUES (?, 2, ?, '600519', '贵州茅台',
                            2023, 5, 100000.0, 100.0, 0.001,
                            -0.01, 1, 1, '{"commissionRate":0.0001,"minCommissionEnabled":true}', 40,
                            ?, ?)
                    """, arguments: [fname, 1000 + idx, "sk-rec-\(idx)", epochId])
            }
            let recId = db.lastInsertedRowID

            try db.execute(sql: """
                INSERT INTO pending_training
                  (id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings,
                   started_at, accumulated_capital, cash_balance, drawdown, session_key,
                   epoch_id, epoch_revision)
                VALUES (1, 'p_v3.sqlite', 3, 12, '60m', 'daily', 'BwA=',
                        '{"commissionRate":0.0001,"minCommissionEnabled":true}', '[]', '[]',
                        123, 100000.0, 95000.0, '{"peakCapital":100000,"maxDrawdown":0}', 'sk-legacy-p',
                        ?, 1)
                """, arguments: [epochId])

            try db.execute(sql: """
                INSERT INTO pending_replay
                  (id, record_id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings,
                   started_at, accumulated_capital, cash_balance, drawdown)
                VALUES (1, ?, 'r_v2.sqlite', 2, 8, '60m', 'daily', 'BwA=',
                        '{"commissionRate":0.0001,"minCommissionEnabled":true}', '[]', '[]',
                        456, 100000.0, 96000.0, '{"peakCapital":100000,"maxDrawdown":0}')
                """, arguments: [recId])

            try db.execute(sql: """
                INSERT INTO download_acceptance_journal
                  (training_set_id, lease_id, state, state_entered_at, last_error, sqlite_local_path, content_hash)
                VALUES (42, 'lease-v10', 'stored', 1700000000, NULL, '/tmp/42__set.sqlite', 'deadbeef')
                """)
        }

        try migrator.migrate(queue)
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 11)

        try queue.read { db in
            let tables = try String.fetchAll(db, sql: """
                SELECT name FROM sqlite_master
                WHERE type = 'table' AND name IN ('cache_objects', 'cache_bindings')
                ORDER BY name
                """)
            #expect(tables == ["cache_bindings", "cache_objects"])

            let idxCount = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM sqlite_master
                WHERE type = 'index' AND name = 'idx_cache_bindings_sha_installed'
                """) ?? 0
            #expect(idxCount == 1)

            let bindings = try Row.fetchAll(db, sql: """
                SELECT logical_filename, schema_version, bound_sha256, training_set_id,
                       binding_state, is_installed, has_local_owner
                FROM cache_bindings
                ORDER BY logical_filename ASC, schema_version ASC
                """)
            #expect(bindings.count == 3)
            let expectedKeys: [(String, Int)] = [
                ("p_v3.sqlite", 3),
                ("r_v2.sqlite", 2),
                ("same_v2.sqlite", 2),
            ]
            for (row, exp) in zip(bindings, expectedKeys) {
                #expect((row["logical_filename"] as String) == exp.0)
                #expect((row["schema_version"] as Int) == exp.1)
                #expect((row["bound_sha256"] as String?) == nil)
                #expect((row["training_set_id"] as Int?) == nil)
                #expect((row["binding_state"] as String) == "legacy_unbound")
                #expect((row["is_installed"] as Int) == 0)
                #expect((row["has_local_owner"] as Int) == 0)
            }

            let journalCols = try Row.fetchAll(db, sql: "PRAGMA table_info(download_acceptance_journal)")
                .map { $0["name"] as String }
            #expect(journalCols.contains("content_sha256"))
            #expect(journalCols.contains("logical_filename"))
            #expect(journalCols.contains("schema_version"))

            let jRow = try #require(try Row.fetchOne(db, sql: """
                SELECT state, sqlite_local_path, content_hash, content_sha256, logical_filename, schema_version
                FROM download_acceptance_journal
                WHERE training_set_id = 42 AND lease_id = 'lease-v10'
                """))
            #expect((jRow["state"] as String) == "stored")
            #expect((jRow["sqlite_local_path"] as String?) == "/tmp/42__set.sqlite")
            #expect((jRow["content_hash"] as String?) == "deadbeef")
            #expect((jRow["content_sha256"] as String?) == nil)
            #expect((jRow["logical_filename"] as String?) == nil)
            #expect((jRow["schema_version"] as Int?) == nil)

            #expect((try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM training_records")) == 3)
            #expect((try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pending_training")) == 1)
            #expect((try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pending_replay")) == 1)
        }
    }

    @Test("0013 约束与无 512 上限：CHECK 拦截非法 sha256/schemaVersion/state，插入 >512 条绑定全部保留")
    func schemaConstraintsAndNo512Cap() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue)
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 11)

        let validSha = String(repeating: "a", count: 64)
        let invalidShortSha = "abc"
        let invalidUpperSha = String(repeating: "A", count: 64)
        let invalidNonHexSha = String(repeating: "z", count: 64)

        // cache_objects CHECK guards
        for badSha in [invalidShortSha, invalidUpperSha, invalidNonHexSha] {
            #expect(throws: (any Error).self) {
                try queue.write { db in
                    try db.execute(sql: """
                        INSERT INTO cache_objects
                          (content_sha256, storage_rel_path, schema_version, byte_size,
                           stock_code, stock_name, start_datetime, end_datetime,
                           last_accessed_at_ns, created_at)
                        VALUES (?, 'objects/bad.sqlite', 3, 1024, '600519', '茅台', 100, 200, 10, 10)
                        """, arguments: [badSha])
                }
            }
        }

        // schema_version < 2 rejected
        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO cache_objects
                      (content_sha256, storage_rel_path, schema_version, byte_size,
                       stock_code, stock_name, start_datetime, end_datetime,
                       last_accessed_at_ns, created_at)
                    VALUES (?, 'objects/v1.sqlite', 1, 1024, '600519', '茅台', 100, 200, 10, 10)
                    """, arguments: [validSha])
            }
        }

        // byte_size <= 0 rejected
        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO cache_objects
                      (content_sha256, storage_rel_path, schema_version, byte_size,
                       stock_code, stock_name, start_datetime, end_datetime,
                       last_accessed_at_ns, created_at)
                    VALUES (?, 'objects/empty.sqlite', 3, 0, '600519', '茅台', 100, 200, 10, 10)
                    """, arguments: [validSha])
            }
        }

        // cache_bindings CHECK guards
        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO cache_bindings
                      (logical_filename, schema_version, bound_sha256, training_set_id,
                       binding_state, is_installed, has_local_owner)
                    VALUES ('bad_state.sqlite', 3, NULL, NULL, 'unknown_state', 0, 0)
                    """)
            }
        }
        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO cache_bindings
                      (logical_filename, schema_version, bound_sha256, training_set_id,
                       binding_state, is_installed, has_local_owner)
                    VALUES ('bound_no_sha.sqlite', 3, NULL, NULL, 'bound', 1, 0)
                    """)
            }
        }
        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO cache_bindings
                      (logical_filename, schema_version, bound_sha256, training_set_id,
                       binding_state, is_installed, has_local_owner)
                    VALUES ('bad_ver.sqlite', 1, NULL, NULL, 'legacy_unbound', 0, 0)
                    """)
            }
        }

        // >512 bindings all retained (no 512 cap)
        try queue.write { db in
            for i in 0..<600 {
                try db.execute(sql: """
                    INSERT INTO cache_bindings
                      (logical_filename, schema_version, bound_sha256, training_set_id,
                       binding_state, is_installed, has_local_owner)
                    VALUES (?, 3, ?, ?, 'bound', 0, 0)
                    """, arguments: ["item_\(i).sqlite", validSha, i + 1])
            }
        }
        let total = try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cache_bindings") }
        #expect(total == 600)
    }

    @Test("0013 migrator 重跑幂等且保留既有 manifest 行")
    func migratorIsIdempotent_preservingManifestRows() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue)
        let sha = String(repeating: "b", count: 64)
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO cache_objects
                  (content_sha256, storage_rel_path, schema_version, byte_size,
                   stock_code, stock_name, start_datetime, end_datetime,
                   last_accessed_at_ns, created_at)
                VALUES (?, 'objects/b.sqlite', 3, 2048, '000001.SZ', '平安银行', 1700000000, 1700086400, 500, 100)
                """, arguments: [sha])
            try db.execute(sql: """
                INSERT INTO cache_bindings
                  (logical_filename, schema_version, bound_sha256, training_set_id,
                   binding_state, is_installed, has_local_owner)
                VALUES ('000001.SZ_1700000000.sqlite', 3, ?, 10, 'bound', 1, 1)
                """, arguments: [sha])
        }
        try AppDBMigrations.migrate(queue)
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 11)
        #expect(try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cache_objects") } == 1)
        #expect(try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cache_bindings") } == 1)
    }
}
