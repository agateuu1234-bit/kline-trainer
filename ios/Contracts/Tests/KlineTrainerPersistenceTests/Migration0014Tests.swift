import Testing
import Foundation
@preconcurrency import GRDB
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

@MainActor
@Suite("migration 0014：versioned ledger 可加列、无回填、严格配对与触发器约束")
struct Migration0014Tests {

    private static let validDigest = String(repeating: "a", count: 64)

    @Test("0014 升级无损保留 v2(.m3) 与迁移前 v3(.m1) 记录与 pending，新列全 NULL 且 user_version == 12")
    func upgradeFromV11_preservesLegacyAndPre0014V3WithNullVersionColumns() throws {
        let queue = try DatabaseQueue()
        let migrator = AppDBMigrations.makeMigrator()
        try migrator.migrate(queue, upTo: "0013_v1.25_immutable_cache_manifest")
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 11)

        let preRecordCols = try queue.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(training_records)").map { $0["name"] as String }
        }
        #expect(!preRecordCols.contains("closing_cash"))
        #expect(!preRecordCols.contains("writer_version"))
        #expect(!preRecordCols.contains("epoch_revision"))
        #expect(!preRecordCols.contains("settlement_request_digest"))

        let prePendingCols = try queue.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(pending_training)").map { $0["name"] as String }
        }
        #expect(!prePendingCols.contains("writer_version"))

        let preReplayCols = try queue.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(pending_replay)").map { $0["name"] as String }
        }
        #expect(!preReplayCols.contains("writer_version"))
        #expect(!preReplayCols.contains("replay_session_key"))

        var v2RecId: Int64 = 0
        var v3RecId: Int64 = 0
        try queue.write { db in
            let epochId = try Int64.fetchOne(db, sql: "SELECT id FROM training_epochs WHERE status = 'active' LIMIT 1") ?? 1
            try db.execute(sql: """
                INSERT INTO training_records
                  (training_set_filename, training_set_schema_version, created_at, stock_code, stock_name,
                   start_year, start_month, total_capital, profit, return_rate,
                   max_drawdown, buy_count, sell_count, fee_snapshot, final_tick,
                   session_key, epoch_id)
                VALUES ('legacy_v2.sqlite', 2, 1000, '600519', '贵州茅台',
                        2023, 5, 100000.0, 1200.0, 0.012,
                        -0.02, 1, 1, '{"commissionRate":0.0001,"minCommissionEnabled":true}', 40,
                        'sk-v2-rec', ?)
                """, arguments: [epochId])
            v2RecId = db.lastInsertedRowID

            try db.execute(sql: """
                INSERT INTO training_records
                  (training_set_filename, training_set_schema_version, created_at, stock_code, stock_name,
                   start_year, start_month, total_capital, profit, return_rate,
                   max_drawdown, buy_count, sell_count, fee_snapshot, final_tick,
                   session_key, epoch_id)
                VALUES ('pre0014_v3.sqlite', 3, 2000, '999003', '测试V3',
                        2026, 1, 1e20, -1e20, -1.0,
                        -0.5, 1, 1, '{"commissionRate":0.0,"minCommissionEnabled":false}', 80,
                        'sk-v3-rec', ?)
                """, arguments: [epochId])
            v3RecId = db.lastInsertedRowID

            try db.execute(sql: """
                INSERT INTO pending_training
                  (id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings,
                   started_at, accumulated_capital, cash_balance, drawdown, session_key,
                   epoch_id, epoch_revision)
                VALUES (1, 'pre0014_v3.sqlite', 3, 12, '60m', 'daily', 'BwA=',
                        '{"commissionRate":0.0001,"minCommissionEnabled":true}', '[]', '[]',
                        123, 100000.0, 95000.0, '{"peakCapital":100000,"maxDrawdown":0}', 'sk-pre-p',
                        ?, 1)
                """, arguments: [epochId])

            try db.execute(sql: """
                INSERT INTO pending_replay
                  (id, record_id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings,
                   started_at, accumulated_capital, cash_balance, drawdown)
                VALUES (1, ?, 'pre0014_v3.sqlite', 3, 20, '60m', 'daily', 'BwA=',
                        '{"commissionRate":0.0,"minCommissionEnabled":false}', '[]', '[]',
                        456, 1e20, 99.95, '{"peakCapital":1e20,"maxDrawdown":0}')
                """, arguments: [v3RecId])
        }

        try migrator.migrate(queue)
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 12)

        try queue.read { db in
            let recRows = try Row.fetchAll(db, sql: """
                SELECT id, training_set_filename, training_set_schema_version,
                       closing_cash, writer_version, epoch_revision, settlement_request_digest
                FROM training_records
                ORDER BY id ASC
                """)
            #expect(recRows.count == 2)
            #expect((recRows[0]["id"] as Int64) == v2RecId)
            #expect((recRows[0]["training_set_schema_version"] as Int) == 2)
            #expect((recRows[1]["id"] as Int64) == v3RecId)
            #expect((recRows[1]["training_set_schema_version"] as Int) == 3)
            for row in recRows {
                #expect((row["closing_cash"] as Double?) == nil)
                #expect((row["writer_version"] as Int?) == nil)
                #expect((row["epoch_revision"] as Int64?) == nil)
                #expect((row["settlement_request_digest"] as String?) == nil)
            }

            let pendingRow = try #require(try Row.fetchOne(db, sql: """
                SELECT training_set_filename, training_set_schema_version, session_key, writer_version
                FROM pending_training WHERE id = 1
                """))
            #expect((pendingRow["training_set_filename"] as String) == "pre0014_v3.sqlite")
            #expect((pendingRow["training_set_schema_version"] as Int) == 3)
            #expect((pendingRow["session_key"] as String) == "sk-pre-p")
            #expect((pendingRow["writer_version"] as Int?) == nil)

            let replayRow = try #require(try Row.fetchOne(db, sql: """
                SELECT record_id, training_set_filename, training_set_schema_version,
                       writer_version, replay_session_key
                FROM pending_replay WHERE id = 1
                """))
            #expect((replayRow["record_id"] as Int64) == v3RecId)
            #expect((replayRow["training_set_filename"] as String) == "pre0014_v3.sqlite")
            #expect((replayRow["training_set_schema_version"] as Int) == 3)
            #expect((replayRow["writer_version"] as Int?) == nil)
            #expect((replayRow["replay_session_key"] as String?) == nil)
        }

        // Idempotent re-run preserves user_version == 12 and rows
        try AppDBMigrations.migrate(queue)
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 12)
        #expect(try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM training_records") } == 2)
    }

    @Test("0014 触发器与 CHECK 拦截半残配对、schema != 3 打 v1、及 v1 缺失 epoch_revision/digest/session_key/replay_session_key")
    func triggersRejectHalfPairedOrInvalidVersionedRows() throws {
        let queue = try DatabaseQueue()
        try AppDBMigrations.migrate(queue)
        #expect(try queue.read { try Int.fetchOne($0, sql: "PRAGMA user_version") } == 12)

        let epochId = try queue.read { db in
            try Int64.fetchOne(db, sql: "SELECT id FROM training_epochs WHERE status = 'active' LIMIT 1") ?? 1
        }

        // 1) Valid training_records inserts: v1 (.m1) and legacy (v2 / v3)
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO training_records
                  (training_set_filename, training_set_schema_version, created_at, stock_code, stock_name,
                   start_year, start_month, total_capital, profit, return_rate,
                   max_drawdown, buy_count, sell_count, fee_snapshot, final_tick,
                   session_key, epoch_id, closing_cash, writer_version, epoch_revision, settlement_request_digest)
                VALUES ('v3.sqlite', 3, 1000, '600519', '贵州茅台', 2026, 1,
                        1e20, -1e20, -1.0, -0.5, 1, 1, '{"commissionRate":0.0,"minCommissionEnabled":false}',
                        20, 'sk-v1-ok', ?, 99.95, 1, 1, ?)
                """, arguments: [epochId, Self.validDigest])

            try db.execute(sql: """
                INSERT INTO training_records
                  (training_set_filename, training_set_schema_version, created_at, stock_code, stock_name,
                   start_year, start_month, total_capital, profit, return_rate,
                   max_drawdown, buy_count, sell_count, fee_snapshot, final_tick,
                   session_key, epoch_id, closing_cash, writer_version, epoch_revision, settlement_request_digest)
                VALUES ('v2.sqlite', 2, 1001, '600519', '贵州茅台', 2023, 1,
                        100000.0, 0.0, 0.0, 0.0, 0, 0, '{"commissionRate":0.0001,"minCommissionEnabled":true}',
                        10, NULL, ?, NULL, NULL, NULL, NULL)
                """, arguments: [epochId])
        }

        // 2) Invalid training_records INSERTs
        let invalidRecordInserts: [(String, StatementArguments)] = [
            // Half-paired: closing_cash set, writer_version NULL
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-1', ?, 100.0, NULL, NULL, NULL)", [epochId]),
            // Half-paired: writer_version=1, closing_cash NULL
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-2', ?, NULL, 1, 1, ?)", [epochId, Self.validDigest]),
            // Legacy writer_version=NULL with non-NULL epoch_revision
            ("('a.sqlite', 2, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-3', ?, NULL, NULL, 1, NULL)", [epochId]),
            // Legacy writer_version=NULL with non-NULL digest
            ("('a.sqlite', 2, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-4', ?, NULL, NULL, NULL, ?)", [epochId, Self.validDigest]),
            // v1 on schema_version = 2 (.m3)
            ("('a.sqlite', 2, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-5', ?, 100.0, 1, 1, ?)", [epochId, Self.validDigest]),
            // v1 missing epoch_revision
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-6', ?, 100.0, 1, NULL, ?)", [epochId, Self.validDigest]),
            // v1 epoch_revision < 1
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-7', ?, 100.0, 1, 0, ?)", [epochId, Self.validDigest]),
            // v1 missing settlement_request_digest
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-8', ?, 100.0, 1, 1, NULL)", [epochId]),
            // v1 uppercase/short/non-hex digest
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-9', ?, 100.0, 1, 1, ?)", [epochId, String(repeating: "A", count: 64)]),
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-10', ?, 100.0, 1, 1, 'abc')", [epochId]),
            // v1 missing or blank or BLOB session_key
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, NULL, ?, 100.0, 1, 1, ?)", [epochId, Self.validDigest]),
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, '   ', ?, 100.0, 1, 1, ?)", [epochId, Self.validDigest]),
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, ?, ?, 100.0, 1, 1, ?)", [Data([0x73, 0x6b]), epochId, Self.validDigest]),
            // Negative / +Inf / text closing_cash and unknown writer_version
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-11', ?, -0.01, 1, 1, ?)", [epochId, Self.validDigest]),
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-12', ?, 9e999, 1, 1, ?)", [epochId, Self.validDigest]),
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-13', ?, 'not-a-num', 1, 1, ?)", [epochId, Self.validDigest]),
            ("('a.sqlite', 3, 10, 'C', 'N', 2026, 1, 100, 0, 0, 0, 0, 0, '{}', 1, 'sk-14', ?, 100.0, 2, 1, ?)", [epochId, Self.validDigest]),
        ]

        for (valuesClause, args) in invalidRecordInserts {
            #expect(throws: (any Error).self) {
                try queue.write { db in
                    try db.execute(sql: """
                        INSERT INTO training_records
                          (training_set_filename, training_set_schema_version, created_at, stock_code, stock_name,
                           start_year, start_month, total_capital, profit, return_rate,
                           max_drawdown, buy_count, sell_count, fee_snapshot, final_tick,
                           session_key, epoch_id, closing_cash, writer_version, epoch_revision, settlement_request_digest)
                        VALUES \(valuesClause)
                        """, arguments: args)
                }
            }
        }

        // 3) Invalid training_records UPDATEs (BEFORE UPDATE triggers)
        let recordUpdates: [String] = [
            "UPDATE training_records SET closing_cash = NULL WHERE session_key = 'sk-v1-ok'",
            "UPDATE training_records SET writer_version = NULL WHERE session_key = 'sk-v1-ok'",
            "UPDATE training_records SET training_set_schema_version = 2 WHERE session_key = 'sk-v1-ok'",
            "UPDATE training_records SET epoch_revision = NULL WHERE session_key = 'sk-v1-ok'",
            "UPDATE training_records SET settlement_request_digest = NULL WHERE session_key = 'sk-v1-ok'",
            "UPDATE training_records SET session_key = '  ' WHERE session_key = 'sk-v1-ok'",
            "UPDATE training_records SET epoch_revision = 1 WHERE session_key IS NULL",
            "UPDATE training_records SET closing_cash = 100.0 WHERE session_key IS NULL",
        ]
        for sql in recordUpdates {
            #expect(throws: (any Error).self) {
                try queue.write { db in try db.execute(sql: sql) }
            }
        }

        // 4) pending_training valid & invalid INSERT/UPDATE
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO pending_training
                  (id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings,
                   started_at, accumulated_capital, cash_balance, drawdown, session_key,
                   epoch_id, epoch_revision, writer_version)
                VALUES (1, 'v3.sqlite', 3, 5, '60m', 'daily', 'BwA=', '{}', '[]', '[]',
                        100, 100000.0, 100000.0, '{"peakCapital":100000,"maxDrawdown":0}',
                        'sk-pt-v1', ?, 1, 1)
                """, arguments: [epochId])
        }

        let invalidPendingOps: [(String, StatementArguments)] = [
            ("UPDATE pending_training SET training_set_schema_version = 2 WHERE id = 1", []),
            ("UPDATE pending_training SET session_key = NULL WHERE id = 1", []),
            ("UPDATE pending_training SET session_key = '   ' WHERE id = 1", []),
            ("UPDATE pending_training SET session_key = ? WHERE id = 1", [Data([0x61])]),
            ("UPDATE pending_training SET epoch_revision = NULL WHERE id = 1", []),
            ("UPDATE pending_training SET epoch_id = NULL WHERE id = 1", []),
            ("UPDATE pending_training SET writer_version = 2 WHERE id = 1", []),
        ]
        for (sql, args) in invalidPendingOps {
            #expect(throws: (any Error).self) {
                try queue.write { db in try db.execute(sql: sql, arguments: args) }
            }
        }

        try queue.write { db in try db.execute(sql: "DELETE FROM pending_training") }
        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO pending_training
                      (id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                       position_data, fee_snapshot, trade_operations, drawings,
                       started_at, accumulated_capital, cash_balance, drawdown, session_key,
                       epoch_id, epoch_revision, writer_version)
                    VALUES (1, 'v2.sqlite', 2, 5, '60m', 'daily', 'BwA=', '{}', '[]', '[]',
                            100, 100000.0, 100000.0, '{}', 'sk-pt-bad', ?, 1, 1)
                    """, arguments: [epochId])
            }
        }

        // 5) pending_replay valid & invalid INSERT/UPDATE
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO pending_replay
                  (id, record_id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                   position_data, fee_snapshot, trade_operations, drawings,
                   started_at, accumulated_capital, cash_balance, drawdown,
                   writer_version, replay_session_key)
                VALUES (1, 1, 'v3.sqlite', 3, 5, '60m', 'daily', 'BwA=', '{}', '[]', '[]',
                        100, 100000.0, 100000.0, '{"peakCapital":100000,"maxDrawdown":0}',
                        1, 'rsk-v1-ok')
                """)
        }

        let invalidReplayUpdates: [(String, StatementArguments)] = [
            ("UPDATE pending_replay SET training_set_schema_version = 2 WHERE id = 1", []),
            ("UPDATE pending_replay SET replay_session_key = NULL WHERE id = 1", []),
            ("UPDATE pending_replay SET replay_session_key = '  ' WHERE id = 1", []),
            ("UPDATE pending_replay SET replay_session_key = ? WHERE id = 1", [Data([0x72])]),
            ("UPDATE pending_replay SET writer_version = 2 WHERE id = 1", []),
        ]
        for (sql, args) in invalidReplayUpdates {
            #expect(throws: (any Error).self) {
                try queue.write { db in try db.execute(sql: sql, arguments: args) }
            }
        }

        try queue.write { db in try db.execute(sql: "DELETE FROM pending_replay") }
        #expect(throws: (any Error).self) {
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO pending_replay
                      (id, record_id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period,
                       position_data, fee_snapshot, trade_operations, drawings,
                       started_at, accumulated_capital, cash_balance, drawdown,
                       writer_version, replay_session_key)
                    VALUES (1, 1, 'v3.sqlite', 3, 5, '60m', 'daily', 'BwA=', '{}', '[]', '[]',
                            100, 100000.0, 100000.0, '{}', 1, NULL)
                    """)
            }
        }
    }
}
