import Foundation
@preconcurrency import GRDB
import KlineTrainerContracts

/// app.sqlite GRDB DatabaseMigrator 注册表。
/// **Schema 必须 mirror `ios/sql/app_schema_v1.sql`**（CI 脚本 `scripts/check_app_schema_drift.sh` 校验）。
/// 添加新 migration：注册到 `makeMigrator()` 末尾，新 ID 命名 `00NN_v<ver>_<purpose>`。
enum AppDBMigrations {

    /// v1.4 baseline schema DDL（与 ios/sql/app_schema_v1.sql 严格相等，不含注释头）。
    /// internal 暴露给 AppDBFixture 测试 helper。
    static let v1_4_baselineDDL: String = """
    PRAGMA user_version = 1;

    CREATE TABLE IF NOT EXISTS training_records (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        training_set_filename TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        stock_code TEXT NOT NULL,
        stock_name TEXT NOT NULL,
        start_year INTEGER NOT NULL,
        start_month INTEGER NOT NULL,
        total_capital REAL NOT NULL,
        profit REAL NOT NULL,
        return_rate REAL NOT NULL,
        max_drawdown REAL NOT NULL,
        buy_count INTEGER NOT NULL,
        sell_count INTEGER NOT NULL,
        fee_snapshot TEXT NOT NULL,
        final_tick INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE IF NOT EXISTS trade_operations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        record_id INTEGER NOT NULL REFERENCES training_records(id),
        global_tick INTEGER NOT NULL,
        period TEXT NOT NULL,
        direction TEXT NOT NULL,
        price REAL NOT NULL,
        shares INTEGER NOT NULL,
        position_tier TEXT NOT NULL,
        commission REAL NOT NULL,
        stamp_duty REAL NOT NULL,
        total_cost REAL NOT NULL,
        created_at INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS drawings (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        record_id INTEGER NOT NULL REFERENCES training_records(id),
        tool_type TEXT NOT NULL,
        panel_position INTEGER NOT NULL,
        is_extended INTEGER NOT NULL DEFAULT 0,
        anchors TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS pending_training (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        training_set_filename TEXT NOT NULL,
        global_tick_index INTEGER NOT NULL,
        upper_period TEXT NOT NULL,
        lower_period TEXT NOT NULL,
        position_data TEXT NOT NULL,
        fee_snapshot TEXT NOT NULL,
        trade_operations TEXT NOT NULL,
        drawings TEXT NOT NULL,
        started_at INTEGER NOT NULL,
        accumulated_capital REAL NOT NULL,
        cash_balance REAL NOT NULL,
        drawdown TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS download_acceptance_journal (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        training_set_id INTEGER NOT NULL,
        lease_id TEXT NOT NULL,
        state TEXT NOT NULL,
        state_entered_at INTEGER NOT NULL,
        last_error TEXT,
        sqlite_local_path TEXT,
        content_hash CHAR(8),
        UNIQUE (training_set_id, lease_id)
    );

    CREATE INDEX IF NOT EXISTS idx_journal_state ON download_acceptance_journal(state);
    """

    private final class MigrationRunState: @unchecked Sendable {
        private let lock = NSLock()
        private var markedFresh = false

        func markFresh() {
            lock.lock()
            defer { lock.unlock() }
            markedFresh = true
        }

        func isFresh() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return markedFresh
        }
    }

    static func migrate(_ dbQueue: DatabaseQueue, upTo target: String? = nil) throws {
        let isFresh: Bool = try dbQueue.read { db in
            let hasMigrationsTable = try db.tableExists("grdb_migrations")
            let userVersion = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
            return !hasMigrationsTable && userVersion == 0
        }
        let migrator = makeMigrator(isFreshDatabase: isFresh)
        if let target {
            try migrator.migrate(dbQueue, upTo: target)
        } else {
            try migrator.migrate(dbQueue)
        }
    }

    static func makeMigrator(isFreshDatabase: Bool? = nil) -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        let runState = MigrationRunState()

        // 0001：v1.4 baseline schema（fresh install 一次性建表）
        migrator.registerMigration("0001_v1.4_baseline") { db in
            let hasRecordsTable = try db.tableExists("training_records")
            let userVersion = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
            if !hasRecordsTable && userVersion == 0 {
                runState.markFresh()
            }
            try db.execute(sql: v1_4_baselineDDL)
        }

        // 0003：v1.4 数据迁移（删 v1.3 残留 'leased' journal 行；spec §M0.1 L265-289）
        // fresh install 上为 no-op；跨版本升级（v1.3 → v1.4）必须执行
        migrator.registerMigration("0003_v1.4_purge_leased") { db in
            try db.execute(sql: "DELETE FROM download_acceptance_journal WHERE state = 'leased'")
        }

        // 0004：v1.6 session-key（RFC §4.7c，Wave 3 顺位 10a）
        // additive：pending_training + training_records 加 session_key 列；
        // records 列上 UNIQUE index = finalize retry 幂等锚（同 key 重试返已存 id，不重复入账）。
        // 既有 pending 行回填 fresh UUID（升级后 resume→finalize 全链路恒有 key）；
        // 既有 records 保持 NULL（历史记录无 retry 语义；SQLite UNIQUE 视 NULL 互异，多 NULL 合法）。
        migrator.registerMigration("0004_v1.6_session_key") { db in
            try db.execute(sql: "ALTER TABLE pending_training ADD COLUMN session_key TEXT")
            try db.execute(sql: "ALTER TABLE training_records ADD COLUMN session_key TEXT")
            try db.execute(sql: "UPDATE pending_training SET session_key = ? WHERE session_key IS NULL",
                           arguments: [UUID().uuidString])
            try db.execute(sql: """
                CREATE UNIQUE INDEX IF NOT EXISTS idx_training_records_session_key
                ON training_records(session_key)
                """)
            try db.execute(sql: "PRAGMA user_version = 2")
        }

        // 0005：RFC-A A4 资金权威化数据迁移（user_version 2→3）。
        // 仅 key='total_capital' 单键回填 = 末条记录(total_capital+profit)，排序对齐 statistics()
        // (created_at DESC, id DESC) 防同时间戳非确定性。无记录则不动（保留默认 10 万）。
        // 禁止无 WHERE 的 UPDATE settings（会覆盖 commission/主题等所有键 → DB 判损）。
        migrator.registerMigration("0005_v1.7_capital_authoritative") { db in
            if let row = try Row.fetchOne(db, sql: """
                SELECT total_capital, profit FROM training_records
                ORDER BY created_at DESC, id DESC LIMIT 1
                """) {
                let tc: Double = row["total_capital"]
                let p: Double = row["profit"]
                // codex R-plan-8-2：非有限（溢出）跳过写、保留默认（否则 loadSettings 判 .dbCorrupted + 版本号挡重试）。
                // codex R-plan-13-1：负派生值 floor 到 0（与 finalize 同口径，权威资金不得为负）。
                if (tc + p).isFinite {
                    let authoritative = max(0, tc + p)
                    try db.execute(sql:
                        "INSERT OR REPLACE INTO settings(key, value) VALUES ('total_capital', ?)",
                        arguments: [String(authoritative)])
                }
            }
            // codex R-plan-16-1/19-1：清理 legacy 腐坏的非负 settings 键（负/非有限/畸形）为安全默认（无记录也清）——
            // 否则升级后 loadSettings 的「拒负/拒畸形 fail-closed」会让老用户开局即 .dbCorrupted brick。
            // **total_capital 与 commission_rate 都是非负量、parseDouble 都已拒负 → 两键对称清理**。
            // 缺失 → 不写（loadSettings 缺键默认）；合法非负有限 → 不动；其余（负/非有限/非数字）→ 写默认。
            func cleanNonNegativeSettingKey(_ key: String, default def: Double) throws {
                guard let txt = try String.fetchOne(db, sql:
                    "SELECT value FROM settings WHERE key = ?", arguments: [key]) else { return }
                if let v = Double(txt), v.isFinite, v >= 0 { return }   // 合法 → 不动
                try db.execute(sql: "INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                               arguments: [key, String(def)])
            }
            try cleanNonNegativeSettingKey("total_capital", default: AppSettings.defaultTotalCapital)
            try cleanNonNegativeSettingKey("commission_rate", default: AppSettings.default.commissionRate)
            try db.execute(sql: "PRAGMA user_version = 3")
        }

        // 0006：replay 续局持久化（新需求10，v1.8）。additive：新建 pending_replay 单行表
        // （CHECK(id=1)），与 pending_training 同构 + record_id（来源历史记录），无 session_key
        // （replay 不写 training_records、无 finalize 幂等）。**只走 migration，不动 v1_4_baselineDDL/
        // app_schema_v1.sql（v1.4 冻结基线，drift-checked）**。fresh install 经 0001→…→0006 链建全表。
        migrator.registerMigration("0006_v1.8_pending_replay") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS pending_replay (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    record_id INTEGER NOT NULL,
                    training_set_filename TEXT NOT NULL,
                    global_tick_index INTEGER NOT NULL,
                    upper_period TEXT NOT NULL,
                    lower_period TEXT NOT NULL,
                    position_data TEXT NOT NULL,
                    fee_snapshot TEXT NOT NULL,
                    trade_operations TEXT NOT NULL,
                    drawings TEXT NOT NULL,
                    started_at INTEGER NOT NULL,
                    accumulated_capital REAL NOT NULL,
                    cash_balance REAL NOT NULL,
                    drawdown TEXT NOT NULL
                )
                """)
            try db.execute(sql: "PRAGMA user_version = 4")
        }

        // 0007：复盘存档 per-record（review-redesign RFC，v1.9）。additive：新建 review_archive
        // 单记录行表（record_id PK + ON DELETE CASCADE）。working 两列同生同灭由 CHECK 强制（防半行）。
        // 只走 migration，不动 v1_4_baselineDDL / app_schema_v1.sql（v1.4 冻结基线，drift-checked）。
        migrator.registerMigration("0007_v1.9_review_archive") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS review_archive (
                    record_id INTEGER PRIMARY KEY REFERENCES training_records(id) ON DELETE CASCADE,
                    saved_drawings TEXT,
                    working_step_tick INTEGER,
                    working_drawings TEXT,
                    updated_at INTEGER NOT NULL,
                    CHECK ((working_step_tick IS NULL) = (working_drawings IS NULL))
                )
                """)
            try db.execute(sql: "PRAGMA user_version = 5")
        }

        // 0008：整改④ 训练记录画线 revealTick 持久化（v1.10）。additive：drawings 表加 reveal_tick 列。
        // 只走 migration，不动 v1_4_baselineDDL/app_schema_v1.sql（v1.4 冻结基线，drift-checked）。
        migrator.registerMigration("0008_v1.10_drawing_reveal_tick") { db in
            try db.execute(sql: "ALTER TABLE drawings ADD COLUMN reveal_tick INTEGER NOT NULL DEFAULT 0")
            try db.execute(sql: "PRAGMA user_version = 6")
        }

        // 0009：画线样式/文本/身份持久化（画线工具扩充 P1a，v1.11）。drawings 加 style_json（样式束）+
        // draw_uuid（跨层防碰撞身份，D16/D20）。draw_uuid 须【DB 层强制非空唯一】——SQLite 无法 ALTER ADD
        // 带 NOT NULL/CHECK/UNIQUE 到有数据的表，故【建新表 + 回填拷贝 + 换名】重建（保留原列/PK/FK）。
        // 只走 migration，不动 v1_4_baselineDDL/app_schema_v1.sql（v1.4 冻结基线，drift-checked）。
        // FK：drawings 仅有【出边】(record_id→training_records)、无表引用 drawings，重建安全；GRDB
        // registerMigration 默认 foreignKeyChecks 即 .deferred（此 GRDB 6.29.3 无
        // registerMigrationWithDeferredForeignKeyCheck 方法，plain registerMigration 已是同效果）。
        migrator.registerMigration("0009_v1.11_drawing_style") { db in
            try db.execute(sql: """
                CREATE TABLE drawings_new (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    record_id INTEGER NOT NULL REFERENCES training_records(id),
                    tool_type TEXT NOT NULL,
                    panel_position INTEGER NOT NULL,
                    is_extended INTEGER NOT NULL DEFAULT 0,
                    anchors TEXT NOT NULL,
                    reveal_tick INTEGER NOT NULL DEFAULT 0,
                    style_json TEXT,
                    draw_uuid TEXT NOT NULL CHECK(draw_uuid <> '') UNIQUE
                )
                """)
            // 拷贝旧行：style_json 置 NULL；draw_uuid 确定性回填 legacy-<record_id>-<id>（天然唯一非空）。
            try db.execute(sql: """
                INSERT INTO drawings_new
                    (id, record_id, tool_type, panel_position, is_extended, anchors, reveal_tick, style_json, draw_uuid)
                SELECT id, record_id, tool_type, panel_position, is_extended, anchors, reveal_tick, NULL,
                       'legacy-' || record_id || '-' || id
                FROM drawings
                """)
            // 防御性校验：回填后无空 draw_uuid（回填保证；异常则迁移 fail，D20）。
            let bad = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM drawings_new WHERE draw_uuid IS NULL OR draw_uuid = ''") ?? 0
            guard bad == 0 else { throw AppError.persistence(.dbCorrupted) }
            try db.execute(sql: "DROP TABLE drawings")
            try db.execute(sql: "ALTER TABLE drawings_new RENAME TO drawings")
            try db.execute(sql: "PRAGMA user_version = 7")
        }

        // 0010：本局画线默认样式持久化（v1.12→1.13）。additive：两张 pending 表各加**可空** TEXT 列，
        // 故直接 ALTER ADD 即可（对比 0009 需要 NOT NULL/UNIQUE 才走「建新表+回填+换名」）。
        // 只走 migration，不动 v1_4_baselineDDL/app_schema_v1.sql（v1.4 冻结基线，drift-checked）。
        migrator.registerMigration("0010_v1.13_drawing_default_style") { db in
            try db.execute(sql: "ALTER TABLE pending_training ADD COLUMN drawing_default_style TEXT")
            try db.execute(sql: "ALTER TABLE pending_replay ADD COLUMN drawing_default_style TEXT")
            try db.execute(sql: "PRAGMA user_version = 8")
        }

        // 0011：资金轮次与战绩存档（v1.17→1.18）。
        migrator.registerMigration("0011_v1.18_training_epochs") { db in
            try migrate0011TrainingEpochs(db, effectiveIsFresh: isFreshDatabase ?? runState.isFresh())
        }

        return migrator
    }

    private struct LegacyRecordSlice {
        let createdAt: Int64
        let totalCapital: Double
        let profit: Double
    }

    private static func migrate0011TrainingEpochs(_ db: Database, effectiveIsFresh: Bool) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS training_epochs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                epoch_number INTEGER NOT NULL UNIQUE CHECK(epoch_number >= 1),
                custom_name TEXT,
                note TEXT,
                initial_capital REAL NOT NULL CHECK(initial_capital > 0),
                started_at INTEGER NOT NULL,
                ended_at INTEGER,
                status TEXT NOT NULL CHECK(status IN ('active', 'archived')),
                revision INTEGER NOT NULL DEFAULT 1 CHECK(revision >= 1),
                CHECK ((status = 'active' AND ended_at IS NULL) OR (status = 'archived' AND ended_at IS NOT NULL))
            );

            CREATE UNIQUE INDEX IF NOT EXISTS idx_training_epochs_single_active
            ON training_epochs(status) WHERE status = 'active';

            CREATE TABLE IF NOT EXISTS training_epoch_sequence (
                id INTEGER PRIMARY KEY CHECK(id = 1),
                next_number INTEGER NOT NULL CHECK(next_number >= 1),
                allows_missing_total_capital INTEGER NOT NULL DEFAULT 0 CHECK(allows_missing_total_capital IN (0, 1))
            );
            """)

        let recRows = try Row.fetchAll(db, sql: """
            SELECT id, created_at, total_capital, profit
            FROM training_records
            ORDER BY id ASC
            """)
        let recs: [LegacyRecordSlice] = recRows.map { row in
            LegacyRecordSlice(
                createdAt: row["created_at"],
                totalCapital: row["total_capital"],
                profit: row["profit"]
            )
        }
        let settingsRowCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings") ?? 0
        let initialRaw = try String.fetchOne(
            db, sql: "SELECT value FROM settings WHERE key = 'initial_capital'")
        let totalRaw = try String.fetchOne(
            db, sql: "SELECT value FROM settings WHERE key = 'total_capital'")
        let pendingRow = try Row.fetchOne(
            db, sql: "SELECT accumulated_capital FROM pending_training WHERE id = 1")
        let hasPending = pendingRow != nil
        let pendingAccumulated: Double? = pendingRow?["accumulated_capital"]

        let isPristineFreshInstall = effectiveIsFresh && recs.isEmpty && settingsRowCount == 0 && !hasPending

        let validInitial: Double = {
            if let initialRaw, let parsed = Double(initialRaw), parsed.isFinite, parsed > 0 {
                return parsed
            }
            return AppSettings.defaultTotalCapital
        }()
        if !isPristineFreshInstall, let initialRaw {
            let parsed = Double(initialRaw)
            if parsed == nil || !(parsed?.isFinite == true && (parsed ?? 0) > 0) {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO settings (key, value) VALUES ('initial_capital', ?)",
                    arguments: [String(validInitial)])
            }
        }

        let legacyEpochId: Int64
        let currentActiveEpochId: Int64
        var pendingCompatible = false

        if isPristineFreshInstall {
            let now = Int64(Date().timeIntervalSince1970)
            try db.execute(sql: """
                INSERT INTO training_epochs
                  (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                VALUES (1, NULL, NULL, ?, ?, NULL, 'active', 1)
                """, arguments: [AppSettings.defaultTotalCapital, now])
            legacyEpochId = db.lastInsertedRowID
            currentActiveEpochId = legacyEpochId
            try db.execute(sql: """
                INSERT INTO training_epoch_sequence (id, next_number, allows_missing_total_capital)
                VALUES (1, 2, 1)
                """)
        } else if recs.isEmpty {
            let liveTotal: Double
            if let totalRaw, let parsed = Double(totalRaw), parsed.isFinite, parsed >= 0 {
                liveTotal = parsed
            } else {
                liveTotal = validInitial
                try db.execute(
                    sql: "INSERT OR REPLACE INTO settings (key, value) VALUES ('total_capital', ?)",
                    arguments: [String(validInitial)])
            }
            let epoch1Initial = liveTotal > 0 ? liveTotal : validInitial
            let now = Int64(Date().timeIntervalSince1970)
            try db.execute(sql: """
                INSERT INTO training_epochs
                  (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                VALUES (1, NULL, NULL, ?, ?, NULL, 'active', 1)
                """, arguments: [epoch1Initial, now])
            legacyEpochId = db.lastInsertedRowID
            currentActiveEpochId = legacyEpochId
            try db.execute(sql: """
                INSERT INTO training_epoch_sequence (id, next_number, allows_missing_total_capital)
                VALUES (1, 2, 0)
                """)
            if let pendingAccumulated {
                pendingCompatible = LedgerNumericBounds.openingCapitalMatches(
                    pendingAccumulated, expected: liveTotal)
            }
        } else {
            let firstRec = recs[0]
            let epoch1Initial = (firstRec.totalCapital.isFinite && firstRec.totalCapital > 0)
                ? firstRec.totalCapital : validInitial
            let epoch1StartedAt = recs.map(\.createdAt).min() ?? firstRec.createdAt

            var canonical = epoch1Initial
            var allStepsIntact = true
            let lastRec = recs[recs.count - 1]
            let lastRecordEnding: Double = {
                let sum = lastRec.totalCapital + lastRec.profit
                if lastRec.totalCapital.isFinite, lastRec.totalCapital >= 0,
                   lastRec.profit.isFinite, sum.isFinite {
                    return max(0, sum)
                }
                return validInitial
            }()

            for rec in recs {
                let recEnding = rec.totalCapital + rec.profit
                let nextCanonical = canonical + rec.profit
                guard rec.totalCapital.isFinite, rec.totalCapital >= 0,
                      rec.profit.isFinite, recEnding.isFinite, nextCanonical.isFinite,
                      abs(rec.totalCapital - canonical) <= LedgerNumericBounds.openingCapitalTolerance else {
                    allStepsIntact = false
                    break
                }
                canonical = max(0, nextCanonical)
            }

            let liveTotal: Double
            if let totalRaw, let parsed = Double(totalRaw), parsed.isFinite, parsed >= 0 {
                liveTotal = parsed
            } else if totalRaw == nil {
                liveTotal = allStepsIntact ? canonical : lastRecordEnding
                try db.execute(
                    sql: "INSERT OR REPLACE INTO settings (key, value) VALUES ('total_capital', ?)",
                    arguments: [String(liveTotal)])
            } else {
                liveTotal = allStepsIntact ? canonical : validInitial
                try db.execute(
                    sql: "INSERT OR REPLACE INTO settings (key, value) VALUES ('total_capital', ?)",
                    arguments: [String(liveTotal)])
            }

            let chainIntact = allStepsIntact
                && abs(liveTotal - canonical) <= LedgerNumericBounds.openingCapitalTolerance

            if chainIntact {
                try db.execute(sql: """
                    INSERT INTO training_epochs
                      (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                    VALUES (1, NULL, NULL, ?, ?, NULL, 'active', 1)
                    """, arguments: [epoch1Initial, epoch1StartedAt])
                legacyEpochId = db.lastInsertedRowID
                currentActiveEpochId = legacyEpochId
                try db.execute(sql: """
                    INSERT INTO training_epoch_sequence (id, next_number, allows_missing_total_capital)
                    VALUES (1, 2, 0)
                    """)
            } else {
                let endedAt1 = max(epoch1StartedAt, recs.map(\.createdAt).max() ?? epoch1StartedAt)
                try db.execute(sql: """
                    INSERT INTO training_epochs
                      (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                    VALUES (1, NULL, NULL, ?, ?, ?, 'archived', 1)
                    """, arguments: [epoch1Initial, epoch1StartedAt, endedAt1])
                legacyEpochId = db.lastInsertedRowID

                let newEpochInitial = liveTotal > 0 ? liveTotal : validInitial
                let startedAt2 = max(endedAt1, Int64(Date().timeIntervalSince1970))
                try db.execute(sql: """
                    INSERT INTO training_epochs
                      (epoch_number, custom_name, note, initial_capital, started_at, ended_at, status, revision)
                    VALUES (2, NULL, NULL, ?, ?, NULL, 'active', 1)
                    """, arguments: [newEpochInitial, startedAt2])
                currentActiveEpochId = db.lastInsertedRowID
                try db.execute(sql: """
                    INSERT INTO training_epoch_sequence (id, next_number, allows_missing_total_capital)
                    VALUES (1, 3, 0)
                    """)
            }

            if let pendingAccumulated {
                pendingCompatible = LedgerNumericBounds.openingCapitalMatches(
                    pendingAccumulated, expected: liveTotal)
            }
        }

        if hasPending && !pendingCompatible {
            try db.execute(sql: "DELETE FROM pending_training WHERE id = 1")
        }

        try db.execute(sql: """
            ALTER TABLE training_records ADD COLUMN epoch_id INTEGER REFERENCES training_epochs(id);
            """)
        try db.execute(
            sql: "UPDATE training_records SET epoch_id = ? WHERE epoch_id IS NULL",
            arguments: [legacyEpochId])

        try db.execute(sql: """
            ALTER TABLE pending_training ADD COLUMN epoch_id INTEGER REFERENCES training_epochs(id);
            ALTER TABLE pending_training ADD COLUMN epoch_revision INTEGER;
            """)
        if hasPending && pendingCompatible {
            try db.execute(
                sql: "UPDATE pending_training SET epoch_id = ?, epoch_revision = 1 WHERE id = 1 AND epoch_id IS NULL",
                arguments: [currentActiveEpochId])
        }

        let nullEpochCount = try Int.fetchOne(
            db, sql: "SELECT COUNT(*) FROM training_records WHERE epoch_id IS NULL") ?? 0
        guard nullEpochCount == 0 else {
            throw AppError.persistence(.dbCorrupted)
        }

        try db.execute(sql: """
            CREATE TRIGGER IF NOT EXISTS trg_training_records_epoch_id_not_null_insert
            BEFORE INSERT ON training_records
            FOR EACH ROW
            WHEN NEW.epoch_id IS NULL
            BEGIN
                SELECT RAISE(ABORT, 'training_records.epoch_id cannot be NULL');
            END;

            CREATE TRIGGER IF NOT EXISTS trg_training_records_epoch_id_not_null_update
            BEFORE UPDATE OF epoch_id ON training_records
            FOR EACH ROW
            WHEN NEW.epoch_id IS NULL
            BEGIN
                SELECT RAISE(ABORT, 'training_records.epoch_id cannot be NULL');
            END;

            CREATE INDEX IF NOT EXISTS idx_training_records_epoch_created
            ON training_records(epoch_id, created_at DESC, id DESC);

            CREATE INDEX IF NOT EXISTS idx_trade_operations_record_id
            ON trade_operations(record_id, id ASC);

            CREATE INDEX IF NOT EXISTS idx_drawings_record_id
            ON drawings(record_id, id ASC);

            PRAGMA user_version = 9;
            """)
    }
}
